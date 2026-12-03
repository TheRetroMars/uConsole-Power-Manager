// SPDX-License-Identifier: GPL-2.0
#define pr_fmt(fmt) KBUILD_MODNAME ": " fmt

#include <linux/cpufreq.h>
#include <linux/device.h>
#include <linux/err.h>
#include <linux/i2c.h>
#include <linux/init.h>
#include <linux/interrupt.h>
#include <linux/jiffies.h>
#include <linux/kdev_t.h>
#include <linux/kobject.h>
#include <linux/kstrtox.h>
#include <linux/ktime.h>
#include <linux/mfd/axp20x.h>
#include <linux/minmax.h>
#include <linux/module.h>
#include <linux/mutex.h>
#include <linux/of.h>
#include <linux/pm_qos.h>
#include <linux/regmap.h>
#include <linux/slab.h>
#include <linux/string.h>
#include <linux/suspend.h>
#include <linux/sysfs.h>
#include <linux/workqueue.h>

#define UPM_MON_API_VERSION		"1.0"
#define UPM_MON_DEFAULT_FREQ_KHZ	1500000U
#define UPM_MON_DEFAULT_HOLD_MS		3000U
#define UPM_MON_MIN_HOLD_MS		100U
#define UPM_MON_MAX_HOLD_MS		60000U
#define UPM_MON_RESUME_MASK_MS		2000U
#define UPM_MON_E6_LVL1_MASK		0xf0U
#define UPM_MON_MIN_LOW_PWR_PCT		5U
#define UPM_MON_MAX_LOW_PWR_PCT		20U

struct upm_mon_state {
	struct mutex lock; /* protects state fields, settings, and qos_req */
	struct class *cls;
	struct device *dev;
	struct device *pmic_dev;
	struct regmap *regmap;
	int virq;
	unsigned int orig_e6_val;
	bool has_orig_e6;
	u32 low_pwr_level_pct;
	struct workqueue_struct *wq;
	struct delayed_work restore_work;
	struct freq_qos_request qos_req;
	struct notifier_block pm_nb;
	bool enabled;
	bool exiting;
	bool suspending;
	bool throttled;
	bool has_irq_ts;
	u64 last_irq_ns;
	bool resume_mask_active;
	unsigned long resume_mask_until_jiffies;
	u32 throttle_freq_khz;
	u32 min_freq_khz;
	u32 max_freq_khz;
	u32 hold_ms;
	u64 alerts;
	u64 seq;
	u64 last_ts_ms;
	const char *last_reason;
};

static struct upm_mon_state *g_state;

static void upm_mon_emit_uevent(struct device *dev, const char *event,
				const char *reason, u32 freq_khz, u64 seq)
{
	char ev_buf[48];
	char rsn_buf[48];
	char freq_buf[32];
	char seq_buf[32];
	char *envp[5];

	snprintf(ev_buf, sizeof(ev_buf), "UPM_EVENT=%s", event);
	snprintf(rsn_buf, sizeof(rsn_buf), "UPM_REASON=%s", reason);
	snprintf(freq_buf, sizeof(freq_buf), "UPM_FREQ_KHZ=%u", freq_khz);
	snprintf(seq_buf, sizeof(seq_buf), "UPM_SEQ=%llu", seq);

	envp[0] = ev_buf;
	envp[1] = rsn_buf;
	envp[2] = freq_buf;
	envp[3] = seq_buf;
	envp[4] = NULL;

	kobject_uevent_env(&dev->kobj, KOBJ_CHANGE, envp);
}

static void upm_mon_restore_work_fn(struct work_struct *work)
{
	struct upm_mon_state *st = container_of(to_delayed_work(work),
						struct upm_mon_state,
						restore_work);
	struct device *dev = NULL;
	bool should_emit = false;
	const char *reason = "none";
	u32 freq = 0;
	u64 seq = 0;

	mutex_lock(&st->lock);
	if (!st->throttled) {
		mutex_unlock(&st->lock);
		return;
	}

	freq_qos_update_request(&st->qos_req, FREQ_QOS_MAX_DEFAULT_VALUE);
	st->throttled = false;

	if (!st->exiting && !st->suspending && st->dev) {
		st->seq++;
		seq = st->seq;
		freq = st->max_freq_khz;
		reason = st->last_reason;
		dev = st->dev;
		should_emit = true;
	}
	mutex_unlock(&st->lock);

	if (should_emit) {
		pr_info("throttle exit reason=%s seq=%llu\n", reason, seq);
		upm_mon_emit_uevent(dev, "throttle_exit", reason, freq, seq);
	}
}

static int upm_mon_trigger_throttle(struct upm_mon_state *st,
				    struct device *dev, const char *reason)
{
	u64 t0, t1, delta_us, seq;
	u32 freq, hold_ms;
	int ret;

	mutex_lock(&st->lock);
	if (st->exiting) {
		mutex_unlock(&st->lock);
		return -ENODEV;
	}
	if (!st->enabled) {
		mutex_unlock(&st->lock);
		return -EPERM;
	}
	if (st->suspending) {
		mutex_unlock(&st->lock);
		return -EBUSY;
	}

	freq = st->throttle_freq_khz;
	hold_ms = st->hold_ms;
	t0 = ktime_get_ns();
	ret = freq_qos_update_request(&st->qos_req, freq);
	t1 = ktime_get_ns();
	if (ret < 0) {
		mutex_unlock(&st->lock);
		pr_err("freq_qos_update_request failed: %d\n", ret);
		return ret;
	}

	delta_us = (t1 - t0) / NSEC_PER_USEC;
	st->throttled = true;
	st->alerts++;
	st->seq++;
	st->last_ts_ms = ktime_to_ms(ktime_get_boottime());
	st->last_reason = reason;
	seq = st->seq;
	mod_delayed_work(st->wq, &st->restore_work, msecs_to_jiffies(hold_ms));
	mutex_unlock(&st->lock);

	pr_info("throttle enter reason=%s freq=%u kHz delta_us=%llu\n",
		reason, freq, delta_us);
	upm_mon_emit_uevent(dev, "throttle_enter", reason, freq, seq);
	return 0;
}

static int upm_mon_pm_notify(struct notifier_block *nb,
			     unsigned long action, void *data)
{
	struct upm_mon_state *st = container_of(nb, struct upm_mon_state,
						pm_nb);

	switch (action) {
	case PM_SUSPEND_PREPARE:
		mutex_lock(&st->lock);
		st->suspending = true;
		mutex_unlock(&st->lock);

		cancel_delayed_work_sync(&st->restore_work);

		mutex_lock(&st->lock);
		if (st->throttled) {
			freq_qos_update_request(&st->qos_req,
						FREQ_QOS_MAX_DEFAULT_VALUE);
			st->throttled = false;
		}
		mutex_unlock(&st->lock);
		break;
	case PM_POST_SUSPEND:
		mutex_lock(&st->lock);
		if (st->regmap && st->has_orig_e6) {
			unsigned int bits = (st->low_pwr_level_pct -
					     UPM_MON_MIN_LOW_PWR_PCT) << 4;
			int ret;

			ret = regmap_write_bits(st->regmap,
						AXP22X_BATLOW_THRES1,
						UPM_MON_E6_LVL1_MASK, bits);
			if (ret)
				pr_warn("failed to re-apply 0xE6: %d\n", ret);
		}
		st->resume_mask_until_jiffies =
			jiffies + msecs_to_jiffies(UPM_MON_RESUME_MASK_MS);
		st->resume_mask_active = true;
		st->suspending = false;
		mutex_unlock(&st->lock);
		break;
	default:
		break;
	}

	return NOTIFY_OK;
}

static irqreturn_t upm_mon_irq_thread(int irq, void *data)
{
	struct upm_mon_state *st = data;
	struct device *dev = NULL;
	u64 now_ns, t0, t1, delta_us, seq;
	unsigned int fg_val = 0;
	u32 freq, hold_ms;
	int ret;

	mutex_lock(&st->lock);
	if (!st->enabled || st->exiting || st->suspending) {
		mutex_unlock(&st->lock);
		return IRQ_HANDLED;
	}
	if (st->resume_mask_active) {
		if (time_before(jiffies, st->resume_mask_until_jiffies)) {
			mutex_unlock(&st->lock);
			return IRQ_HANDLED;
		}
		st->resume_mask_active = false;
	}

	now_ns = ktime_get_ns();
	if (st->has_irq_ts && (now_ns - st->last_irq_ns) < NSEC_PER_SEC) {
		if (st->throttled)
			mod_delayed_work(st->wq, &st->restore_work,
					 msecs_to_jiffies(st->hold_ms));
		mutex_unlock(&st->lock);
		pr_warn_ratelimited("low_pwr_lvl1 IRQ rate-limited\n");
		return IRQ_HANDLED;
	}

	freq = st->throttle_freq_khz;
	hold_ms = st->hold_ms;
	t0 = ktime_get_ns();
	ret = freq_qos_update_request(&st->qos_req, freq);
	t1 = ktime_get_ns();
	if (ret < 0) {
		mutex_unlock(&st->lock);
		pr_err_ratelimited("freq_qos_update_request failed: %d\n", ret);
		return IRQ_HANDLED;
	}

	delta_us = (t1 - t0) / NSEC_PER_USEC;
	st->throttled = true;
	st->has_irq_ts = true;
	st->last_irq_ns = now_ns;
	st->alerts++;
	st->seq++;
	st->last_ts_ms = ktime_to_ms(ktime_get_boottime());
	st->last_reason = "low_pwr_lvl1";
	seq = st->seq;
	dev = st->dev;
	mod_delayed_work(st->wq, &st->restore_work, msecs_to_jiffies(hold_ms));
	mutex_unlock(&st->lock);

	pr_info("throttle enter reason=%s freq=%u kHz delta_us=%llu\n",
		"low_pwr_lvl1", freq, delta_us);

	ret = regmap_read(st->regmap, AXP20X_FG_RES, &fg_val);
	if (ret)
		pr_warn_ratelimited("regmap_read(0xB9) failed: %d\n", ret);
	else
		pr_info("low_pwr_lvl1 fg=0x%02x cap=%u%%\n",
			fg_val, fg_val & 0x7f);

	if (dev)
		upm_mon_emit_uevent(dev, "throttle_enter", "low_pwr_lvl1",
				    freq, seq);

	return IRQ_HANDLED;
}

static ssize_t api_version_show(struct device *dev,
				struct device_attribute *attr, char *buf)
{
	return sysfs_emit(buf, "%s\n", UPM_MON_API_VERSION);
}
static DEVICE_ATTR_RO(api_version);

static ssize_t enable_show(struct device *dev,
			   struct device_attribute *attr, char *buf)
{
	struct upm_mon_state *st = dev_get_drvdata(dev);
	bool enabled;

	mutex_lock(&st->lock);
	enabled = st->enabled;
	mutex_unlock(&st->lock);

	return sysfs_emit(buf, "%u\n", enabled ? 1U : 0U);
}

static ssize_t enable_store(struct device *dev,
			    struct device_attribute *attr,
			    const char *buf, size_t count)
{
	struct upm_mon_state *st = dev_get_drvdata(dev);
	bool emit_exit = false;
	const char *reason = "none";
	unsigned int val;
	u32 freq = 0;
	u64 seq = 0;
	int ret;

	ret = kstrtouint(buf, 10, &val);
	if (ret || val > 1)
		return -EINVAL;

	mutex_lock(&st->lock);
	if (st->exiting) {
		mutex_unlock(&st->lock);
		return -ENODEV;
	}
	st->enabled = (val == 1);
	if (!st->enabled)
		st->has_irq_ts = false;
	if (!st->enabled && st->throttled) {
		cancel_delayed_work(&st->restore_work);
		freq_qos_update_request(&st->qos_req,
					FREQ_QOS_MAX_DEFAULT_VALUE);
		st->throttled = false;
		st->seq++;
		seq = st->seq;
		freq = st->max_freq_khz;
		reason = st->last_reason;
		emit_exit = true;
	}
	mutex_unlock(&st->lock);

	if (emit_exit)
		upm_mon_emit_uevent(dev, "throttle_exit", reason, freq, seq);

	return count;
}
static DEVICE_ATTR_RW(enable);

static ssize_t throttle_freq_khz_show(struct device *dev,
				      struct device_attribute *attr, char *buf)
{
	struct upm_mon_state *st = dev_get_drvdata(dev);
	u32 freq;

	mutex_lock(&st->lock);
	freq = st->throttle_freq_khz;
	mutex_unlock(&st->lock);

	return sysfs_emit(buf, "%u\n", freq);
}

static ssize_t throttle_freq_khz_store(struct device *dev,
				       struct device_attribute *attr,
				       const char *buf, size_t count)
{
	struct upm_mon_state *st = dev_get_drvdata(dev);
	u32 val;
	int ret;

	ret = kstrtou32(buf, 10, &val);
	if (ret || val == 0)
		return -EINVAL;

	mutex_lock(&st->lock);
	if (st->exiting) {
		mutex_unlock(&st->lock);
		return -ENODEV;
	}
	st->throttle_freq_khz = clamp(val, st->min_freq_khz, st->max_freq_khz);
	mutex_unlock(&st->lock);

	return count;
}
static DEVICE_ATTR_RW(throttle_freq_khz);

static ssize_t hold_ms_show(struct device *dev,
			    struct device_attribute *attr, char *buf)
{
	struct upm_mon_state *st = dev_get_drvdata(dev);
	u32 hold;

	mutex_lock(&st->lock);
	hold = st->hold_ms;
	mutex_unlock(&st->lock);

	return sysfs_emit(buf, "%u\n", hold);
}

static ssize_t hold_ms_store(struct device *dev,
			     struct device_attribute *attr,
			     const char *buf, size_t count)
{
	struct upm_mon_state *st = dev_get_drvdata(dev);
	u32 val;
	int ret;

	ret = kstrtou32(buf, 10, &val);
	if (ret || val < UPM_MON_MIN_HOLD_MS || val > UPM_MON_MAX_HOLD_MS)
		return -EINVAL;

	mutex_lock(&st->lock);
	if (st->exiting) {
		mutex_unlock(&st->lock);
		return -ENODEV;
	}
	st->hold_ms = val;
	mutex_unlock(&st->lock);

	return count;
}
static DEVICE_ATTR_RW(hold_ms);

static ssize_t status_show(struct device *dev,
			   struct device_attribute *attr, char *buf)
{
	struct upm_mon_state *st = dev_get_drvdata(dev);
	const char *state_str;
	const char *reason;
	u64 alerts, last_ts_ms, seq;

	mutex_lock(&st->lock);
	state_str = st->throttled ? "throttled" : "normal";
	alerts = st->alerts;
	last_ts_ms = st->last_ts_ms;
	reason = st->last_reason;
	seq = st->seq;
	mutex_unlock(&st->lock);

	return sysfs_emit(buf,
	"state=%s alerts=%llu last_ts_ms=%llu last_reason=%s seq=%llu\n",
	state_str, alerts, last_ts_ms, reason, seq);
}
static DEVICE_ATTR_RO(status);

static ssize_t inject_test_store(struct device *dev,
				 struct device_attribute *attr,
				 const char *buf, size_t count)
{
	struct upm_mon_state *st = dev_get_drvdata(dev);
	unsigned int val;
	int ret;

	ret = kstrtouint(buf, 10, &val);
	if (ret || val != 1)
		return -EINVAL;

	ret = upm_mon_trigger_throttle(st, dev, "inject_test");
	if (ret)
		return ret;

	return count;
}
static DEVICE_ATTR_WO(inject_test);

static ssize_t low_pwr_level_pct_show(struct device *dev,
				      struct device_attribute *attr, char *buf)
{
	struct upm_mon_state *st = dev_get_drvdata(dev);
	u32 pct;

	mutex_lock(&st->lock);
	pct = st->low_pwr_level_pct;
	mutex_unlock(&st->lock);

	return sysfs_emit(buf, "%u\n", pct);
}

static ssize_t low_pwr_level_pct_store(struct device *dev,
				       struct device_attribute *attr,
				       const char *buf, size_t count)
{
	struct upm_mon_state *st = dev_get_drvdata(dev);
	unsigned int val_bits;
	u32 val;
	int ret;

	ret = kstrtou32(buf, 10, &val);
	if (ret || val < UPM_MON_MIN_LOW_PWR_PCT ||
	    val > UPM_MON_MAX_LOW_PWR_PCT)
		return -EINVAL;

	val_bits = (val - UPM_MON_MIN_LOW_PWR_PCT) << 4;

	mutex_lock(&st->lock);
	if (st->exiting) {
		mutex_unlock(&st->lock);
		return -ENODEV;
	}
	if (st->suspending) {
		mutex_unlock(&st->lock);
		return -EBUSY;
	}
	ret = regmap_update_bits(st->regmap, AXP22X_BATLOW_THRES1,
				 UPM_MON_E6_LVL1_MASK, val_bits);
	if (ret) {
		mutex_unlock(&st->lock);
		pr_err("failed to update 0xE6: %d\n", ret);
		return ret;
	}
	st->low_pwr_level_pct = val;
	mutex_unlock(&st->lock);

	return count;
}
static DEVICE_ATTR_RW(low_pwr_level_pct);

static struct attribute *upm_mon_attrs[] = {
	&dev_attr_api_version.attr,
	&dev_attr_enable.attr,
	&dev_attr_throttle_freq_khz.attr,
	&dev_attr_hold_ms.attr,
	&dev_attr_status.attr,
	&dev_attr_inject_test.attr,
	&dev_attr_low_pwr_level_pct.attr,
	NULL,
};
ATTRIBUTE_GROUPS(upm_mon);

static bool upm_mon_is_cm5(void)
{
	struct device_node *root;
	const char *model = NULL;
	bool match = false;

	root = of_find_node_by_path("/");
	if (!root)
		return false;

	if (!of_property_read_string(root, "model", &model) && model)
		match = strstr(model, "Compute Module 5") != NULL;

	of_node_put(root);
	return match;
}

static int upm_mon_find_axp228_cb(struct device *dev, void *data)
{
	struct upm_mon_state *st = data;
	struct axp20x_dev *axp20x;
	int virq;
	int ret = 0;

	if (!i2c_verify_client(dev))
		return 0;

	device_lock(dev);
	if (!dev->driver || !dev->driver->name ||
	    strcmp(dev->driver->name, "axp20x-i2c") != 0)
		goto out_unlock;

	axp20x = dev_get_drvdata(dev);
	if (!axp20x ||
	    (axp20x->variant != AXP223_ID && axp20x->variant != AXP221_ID) ||
	    !axp20x->regmap || !axp20x->regmap_irqc) {
		ret = -ENODEV;
		goto out_unlock;
	}

	virq = regmap_irq_get_virq(axp20x->regmap_irqc,
				   AXP22X_IRQ_LOW_PWR_LVL1);
	if (virq <= 0) {
		ret = -ENODEV;
		goto out_unlock;
	}

	get_device(dev);
	st->pmic_dev = dev;
	st->regmap = axp20x->regmap;
	st->virq = virq;
	ret = 1;

out_unlock:
	device_unlock(dev);
	return ret;
}

static void upm_mon_teardown(struct upm_mon_state *st, bool free_irq_first)
{
	if (free_irq_first && st->virq > 0)
		free_irq(st->virq, st);

	unregister_pm_notifier(&st->pm_nb);

	mutex_lock(&st->lock);
	st->exiting = true;
	st->enabled = false;
	mutex_unlock(&st->lock);

	cancel_delayed_work_sync(&st->restore_work);
	destroy_workqueue(st->wq);
	device_destroy(st->cls, MKDEV(0, 0));
	class_destroy(st->cls);
	if (freq_qos_request_active(&st->qos_req))
		freq_qos_remove_request(&st->qos_req);
	if (st->has_orig_e6 && st->regmap) {
		int ret = regmap_update_bits(st->regmap, AXP22X_BATLOW_THRES1,
					     UPM_MON_E6_LVL1_MASK,
					     st->orig_e6_val &
					     UPM_MON_E6_LVL1_MASK);
		if (ret)
			pr_warn("failed to restore 0xE6: %d\n", ret);
	}
	if (st->pmic_dev)
		put_device(st->pmic_dev);
	mutex_destroy(&st->lock);
	kfree(st);
}

static int __init upm_mon_init(void)
{
	struct cpufreq_policy *policy;
	struct upm_mon_state *st;
	struct device *dev;
	int ret;

	if (!upm_mon_is_cm5())
		return -ENODEV;

	st = kzalloc(sizeof(*st), GFP_KERNEL);
	if (!st)
		return -ENOMEM;

	mutex_init(&st->lock);
	st->enabled = false;
	st->exiting = false;
	st->suspending = false;
	st->throttled = false;
	st->has_irq_ts = false;
	st->resume_mask_active = false;
	st->hold_ms = UPM_MON_DEFAULT_HOLD_MS;
	st->last_reason = "none";

	ret = i2c_for_each_dev(st, upm_mon_find_axp228_cb);
	if (ret < 0)
		goto err_free;
	if (!st->pmic_dev) {
		ret = -ENODEV;
		goto err_free;
	}

	ret = regmap_read(st->regmap, AXP22X_BATLOW_THRES1, &st->orig_e6_val);
	if (ret)
		goto err_pmic;
	st->has_orig_e6 = true;
	st->low_pwr_level_pct = ((st->orig_e6_val >> 4) & 0x0fU) +
				UPM_MON_MIN_LOW_PWR_PCT;

	policy = cpufreq_cpu_get(0);
	if (!policy) {
		ret = -ENODEV;
		goto err_pmic;
	}
	st->min_freq_khz = policy->cpuinfo.min_freq;
	st->max_freq_khz = policy->cpuinfo.max_freq;
	st->throttle_freq_khz = clamp(UPM_MON_DEFAULT_FREQ_KHZ,
				      st->min_freq_khz, st->max_freq_khz);
	ret = freq_qos_add_request(&policy->constraints, &st->qos_req,
				   FREQ_QOS_MAX, FREQ_QOS_MAX_DEFAULT_VALUE);
	cpufreq_cpu_put(policy);
	if (ret < 0)
		goto err_pmic;

	st->wq = alloc_workqueue("upm_mon_wq", WQ_HIGHPRI | WQ_UNBOUND, 1);
	if (!st->wq) {
		ret = -ENOMEM;
		goto err_qos;
	}
	INIT_DELAYED_WORK(&st->restore_work, upm_mon_restore_work_fn);

	st->pm_nb.notifier_call = upm_mon_pm_notify;
	ret = register_pm_notifier(&st->pm_nb);
	if (ret)
		goto err_wq;

	st->cls = class_create("upm_mon");
	if (IS_ERR(st->cls)) {
		ret = PTR_ERR(st->cls);
		goto err_pm;
	}

	dev = device_create_with_groups(st->cls, NULL, MKDEV(0, 0), st,
					upm_mon_groups, "upm_mon0");
	if (IS_ERR(dev)) {
		ret = PTR_ERR(dev);
		goto err_cls;
	}
	mutex_lock(&st->lock);
	st->dev = dev;
	mutex_unlock(&st->lock);

	ret = request_threaded_irq(st->virq, NULL, upm_mon_irq_thread,
				   IRQF_ONESHOT, "upm_mon_low_pwr", st);
	if (ret) {
		upm_mon_teardown(st, false);
		return ret;
	}

	g_state = st;
	pr_info("initialized (cpufreq %u..%u kHz, virq=%d, low_pwr=%u%%)\n",
		st->min_freq_khz, st->max_freq_khz, st->virq,
		st->low_pwr_level_pct);
	return 0;

err_cls:
	class_destroy(st->cls);
err_pm:
	unregister_pm_notifier(&st->pm_nb);
err_wq:
	destroy_workqueue(st->wq);
err_qos:
	if (freq_qos_request_active(&st->qos_req))
		freq_qos_remove_request(&st->qos_req);
err_pmic:
	put_device(st->pmic_dev);
err_free:
	mutex_destroy(&st->lock);
	kfree(st);
	return ret;
}

static void __exit upm_mon_exit(void)
{
	struct upm_mon_state *st = g_state;

	if (!st)
		return;

	g_state = NULL;
	upm_mon_teardown(st, true);
	pr_info("unloaded\n");
}

module_init(upm_mon_init);
module_exit(upm_mon_exit);

MODULE_LICENSE("GPL");
MODULE_AUTHOR("uConsole-Power-Manager");
MODULE_DESCRIPTION("CM5 uConsole AXP228 low-power monitor");
