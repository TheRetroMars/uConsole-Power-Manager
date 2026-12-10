#include "upm_tray_core.h"
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

static int g_pass = 0;
static int g_fail = 0;

static void check_eq_int(int exp, int got, const char *msg) {
  if (exp == got) {
    g_pass++;
    printf("  PASS: %s\n", msg);
  } else {
    g_fail++;
    fprintf(stderr, "FAIL: %s (expected=%d got=%d)\n", msg, exp, got);
  }
}

static void check_eq_str(const char *exp, const char *got, const char *msg) {
  if (strcmp(exp, got) == 0) {
    g_pass++;
    printf("  PASS: %s\n", msg);
  } else {
    g_fail++;
    fprintf(stderr, "FAIL: %s (expected='%s' got='%s')\n", msg, exp, got);
  }
}

static void write_text(const char *path, const char *content) {
  FILE *fp = fopen(path, "w");
  if (!fp) {
    fprintf(stderr, "FATAL: cannot write %s\n", path);
    exit(1);
  }
  fputs(content, fp);
  fclose(fp);
}

static void test_kv_parser(void) {
  char b1[] = "  UPM_UI_LANG = \"zh_TW\"  \r\n";
  char b2[] = "UPM_ULTRA_CORES=2 # inline comment\n";
  char b3[] = "  # pure comment\n";
  char b4[] = "NO_EQUALS_LINE\n";
  char *k = NULL, *v = NULL;

  check_eq_int(1, upm_parse_kv_line(b1, &k, &v), "T-C-01 quoted kv");
  check_eq_str("UPM_UI_LANG", k, "T-C-01 key");
  check_eq_str("zh_TW", v, "T-C-01 unquoted val");
  check_eq_int(1, upm_parse_kv_line(b2, &k, &v), "T-C-01 inline comment");
  check_eq_str("2", v, "T-C-01 stripped inline comment");
  check_eq_int(0, upm_parse_kv_line(b3, &k, &v), "T-C-01 skip comment");
  check_eq_int(0, upm_parse_kv_line(b4, &k, &v), "T-C-01 skip no-eq");
}

static void test_conf_and_profiles(const char *dir) {
  UpmTrayState st;
  char p_conf[256], p_prof[256];
  snprintf(p_conf, sizeof(p_conf), "%s/upm.conf", dir);
  snprintf(p_prof, sizeof(p_prof), "%s/profiles.conf", dir);

  write_text(p_conf,
             "UPM_UI_LANG=\"zh_TW\"\n"
             "UPM_ULTRA_CORES=2\n"
             "UPM_ULTRA_FREQ=1700000\n"
             "UPM_ULTRA_BRIGHT=3\n");
  upm_load_conf(&st, p_conf);
  check_eq_str("zh_TW", st.ui_lang, "T-C-02 load lang");
  check_eq_int(2, st.ultra_cores, "T-C-02 load ultra cores");
  check_eq_int(1700000, st.ultra_freq, "T-C-02 load ultra freq");
  check_eq_int(3, st.ultra_bright, "T-C-02 load ultra bright");

  write_text(p_conf,
             "UPM_UI_LANG=bad\n"
             "UPM_ULTRA_CORES=3\n"
             "UPM_ULTRA_FREQ=1600000\n"
             "UPM_ULTRA_BRIGHT=99\n");
  upm_load_conf(&st, p_conf);
  check_eq_str("auto", st.ui_lang, "T-C-02 invalid lang fallback");
  check_eq_int(1, st.ultra_cores, "T-C-02 invalid cores fallback");
  check_eq_int(1500000, st.ultra_freq, "T-C-02 invalid freq fallback");
  check_eq_int(2, st.ultra_bright, "T-C-02 invalid bright fallback");

  write_text(p_prof,
             "UPM_PROFILE_AC_BRIGHT=$(touch /tmp/pwn)\n"
             "UPM_PROFILE_NORMAL_BRIGHT=6\n"
             "UPM_PROFILE_POWERSAVE_CORES=1\n"
             "UPM_PROFILE_CUSTOM_FREQ=2000000\n");
  upm_load_profiles(&st, p_prof);
  check_eq_int(5, st.profiles[0].bright, "T-C-03 injection fallback 5");
  check_eq_int(6, st.profiles[1].bright, "T-C-03 hotkey bright 6");
  check_eq_int(1, st.profiles[2].cores, "T-C-03 powersave cores 1");
  check_eq_int(2000000, st.profiles[3].freq, "T-C-03 custom freq");

  unlink(p_prof);
  upm_load_profiles(&st, p_prof);
  check_eq_int(4, st.profiles[0].cores, "T-C-03 missing file default");
}

static void test_i18n(const char *i18n_dir) {
  UpmTrayState st;
  snprintf(st.ui_lang, sizeof(st.ui_lang), "zh_TW");
  upm_load_i18n(&st, i18n_dir);
  check_eq_str("自動模式", st.ui.mode_auto, "T-C-04 zh_TW auto");
  check_eq_str("還原預設", st.ui.reset, "T-C-04 zh_TW reset");
  check_eq_str("[唯讀]", st.ui.readonly_tag, "T-C-04 zh_TW readonly");

  snprintf(st.ui_lang, sizeof(st.ui_lang), "en");
  upm_load_i18n(&st, i18n_dir);
  check_eq_str("Auto", st.ui.mode_auto, "T-C-04 en auto");
  check_eq_str("Reset Defaults", st.ui.reset, "T-C-04 en reset");
  check_eq_str("[Read-Only]", st.ui.readonly_tag, "T-C-04 en readonly");

  snprintf(st.ui_lang, sizeof(st.ui_lang), "en");
  upm_load_i18n(&st, "/nonexistent/i18n");
  check_eq_str("Stopped", st.ui.stopped, "T-C-04 missing dir fallback");
}

static void test_runtime_and_icons(const char *dir) {
  UpmTrayState st;
  char p_act[256], p_lock[256], p_rt[256], pid_s[32];
  snprintf(p_act, sizeof(p_act), "%s/active_mode", dir);
  snprintf(p_lock, sizeof(p_lock), "%s/upm_battery.lock", dir);
  snprintf(p_rt, sizeof(p_rt), "%s/runtime_state", dir);

  write_text(p_act, "bogus\n");
  write_text(p_lock, "");
  write_text(p_rt, "EFFECTIVE_MODE=ac\n");
  upm_load_runtime(&st, p_act, p_lock, p_rt);
  check_eq_str("auto", st.active_mode, "T-C-05 invalid active -> auto");
  check_eq_int(0, st.daemon_alive, "T-C-05 empty lock -> dead");
  check_eq_str("battery-missing", upm_pick_icon(&st), "T-C-06 stopped");

  write_text(p_act, "custom\n");
  snprintf(pid_s, sizeof(pid_s), "%d\n", (int)getpid());
  write_text(p_lock, pid_s);
  const char *modes[5] = {
    "ac", "normal", "powersave", "custom", "ultra"
  };
  const char *icons[5] = {
    "ac-adapter", "battery-good", "battery-low",
    "power-profile-performance-symbolic", "battery-caution"
  };
  for (int i = 0; i < 5; i++) {
    char rt[64];
    snprintf(rt, sizeof(rt), "EFFECTIVE_MODE=%s\n", modes[i]);
    write_text(p_rt, rt);
    upm_load_runtime(&st, p_act, p_lock, p_rt);
    check_eq_int(1, st.daemon_alive, "T-C-05 live pid");
    check_eq_str("custom", st.active_mode, "T-C-05 custom active");
    check_eq_str(icons[i], upm_pick_icon(&st), "T-C-06 6-state icon");
  }

  check_eq_str("1.5 GHz", upm_fmt_ghz(1500000), "T-C-07 fmt 1.5");
  check_eq_str("2.4 GHz", upm_fmt_ghz(2400000), "T-C-07 fmt 2.4");
  check_eq_str("? GHz", upm_fmt_ghz(999), "T-C-07 fmt unknown");
}

int main(int argc, char **argv) {
  if (argc < 3) {
    fprintf(stderr, "Usage: %s <sandbox_dir> <i18n_dir>\n", argv[0]);
    return 2;
  }
  test_kv_parser();
  test_conf_and_profiles(argv[1]);
  test_i18n(argv[2]);
  test_runtime_and_icons(argv[1]);
  printf("C unit tests: %d passed, %d failed\n", g_pass, g_fail);
  return g_fail == 0 ? 0 : 1;
}
