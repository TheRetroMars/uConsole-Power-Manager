#include "upm_tray_core.h"
#include <fcntl.h>
#include <glib-unix.h>
#include <gtk/gtk.h>
#include <libayatana-appindicator/app-indicator.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/file.h>
#include <sys/stat.h>
#include <sys/wait.h>
#include <unistd.h>

#define PATH_CONF "/etc/upm/upm.conf"
#define PATH_PROFILES "/etc/upm/profiles.conf"
#define PATH_ACTIVE_MODE "/var/lib/upm/active_mode"
#define PATH_RUNTIME_STATE "/run/upm/runtime_state"
#define PATH_BATT_LOCK "/run/upm/upm_battery.lock"
#define PATH_I18N_DIR "/opt/upm/i18n"
#define PATH_PKEXEC "/usr/bin/pkexec"
#define PATH_UI_HELPER "/usr/local/libexec/upm-ui-helper"

typedef struct {
  int idx;
  const char *field;
  int val;
} SetAct;

static AppIndicator *g_ind = NULL;
static int g_lock_fd = -1;
static guint g_refresh_id = 0;
static GFileMonitor *g_mon_run = NULL;
static GFileMonitor *g_mon_run_parent = NULL;
static GFileMonitor *g_mon_state = NULL;
static GFileMonitor *g_mon_state_parent = NULL;
static GFileMonitor *g_mon_etc = NULL;
static UpmTrayState g_st;

static void schedule_refresh(void);

static void on_child_exit(GPid pid, gint status, gpointer data) {
  (void)data;
  if (!WIFEXITED(status) || WEXITSTATUS(status) != 0) {
    fprintf(stderr, "upm-tray: pkexec helper exited with status %d\n",
            WIFEXITED(status) ? WEXITSTATUS(status) : -1);
  }
  g_spawn_close_pid(pid);
}

static void spawn_helper(char **argv) {
  GPid pid = 0;
  GError *err = NULL;
  if (!g_spawn_async(NULL, argv, NULL, G_SPAWN_DO_NOT_REAP_CHILD,
                     NULL, NULL, &pid, &err)) {
    fprintf(stderr, "upm-tray: spawn failed: %s\n",
            err ? err->message : "unknown");
    if (err) g_error_free(err);
    return;
  }
  g_child_watch_add(pid, on_child_exit, NULL);
}

static void free_action(gpointer data, GClosure *closure) {
  (void)closure;
  g_free(data);
}

static void on_mode_select(GtkMenuItem *item, gpointer data) {
  (void)item;
  char *argv[] = {
    PATH_PKEXEC, PATH_UI_HELPER, "mode", (char *)data, NULL
  };
  spawn_helper(argv);
}

static void on_set_profile(GtkMenuItem *item, gpointer data) {
  (void)item;
  SetAct *a = (SetAct *)data;
  char val_buf[16];
  snprintf(val_buf, sizeof(val_buf), "%d", a->val);
  char *argv[] = {
    PATH_PKEXEC, PATH_UI_HELPER, "set-profile",
    (char *)g_st.profiles[a->idx].key, (char *)a->field, val_buf, NULL
  };
  spawn_helper(argv);
}

static void on_reset_profile(GtkMenuItem *item, gpointer data) {
  (void)item;
  int idx = GPOINTER_TO_INT(data);
  char *argv[] = {
    PATH_PKEXEC, PATH_UI_HELPER, "reset-profile",
    (char *)g_st.profiles[idx].key, NULL
  };
  spawn_helper(argv);
}

static void add_info(GtkWidget *menu, const char *text) {
  GtkWidget *it = gtk_menu_item_new_with_label(text);
  gtk_menu_shell_append(GTK_MENU_SHELL(menu), it);
}

static GtkWidget *build_profile_sub(int idx) {
  UpmProfile *p = &g_st.profiles[idx];
  GtkWidget *sub = gtk_menu_new();
  char buf[96];

  for (int i = 0; i < 3; i++) {
    snprintf(buf, sizeof(buf), "%s%s: %d%s",
             p->cores == kUpmCores[i] ? "● " : "  ",
             g_st.ui.cores, kUpmCores[i], g_st.ui.core_unit);
    GtkWidget *it = gtk_menu_item_new_with_label(buf);
    SetAct *a = g_new(SetAct, 1);
    a->idx = idx; a->field = "cores"; a->val = kUpmCores[i];
    g_signal_connect_data(it, "activate", G_CALLBACK(on_set_profile),
                          a, free_action, 0);
    gtk_menu_shell_append(GTK_MENU_SHELL(sub), it);
  }
  gtk_menu_shell_append(GTK_MENU_SHELL(sub), gtk_separator_menu_item_new());

  for (int i = 0; i < 5; i++) {
    snprintf(buf, sizeof(buf), "%s%s: %s",
             p->freq == kUpmFreqs[i] ? "● " : "  ",
             g_st.ui.freq, upm_fmt_ghz(kUpmFreqs[i]));
    GtkWidget *it = gtk_menu_item_new_with_label(buf);
    SetAct *a = g_new(SetAct, 1);
    a->idx = idx; a->field = "freq"; a->val = kUpmFreqs[i];
    g_signal_connect_data(it, "activate", G_CALLBACK(on_set_profile),
                          a, free_action, 0);
    gtk_menu_shell_append(GTK_MENU_SHELL(sub), it);
  }
  gtk_menu_shell_append(GTK_MENU_SHELL(sub), gtk_separator_menu_item_new());

  for (int i = 0; i < 5; i++) {
    snprintf(buf, sizeof(buf), "%s%s: %d",
             p->bright == kUpmBrights[i] ? "● " : "  ",
             g_st.ui.bright, kUpmBrights[i]);
    GtkWidget *it = gtk_menu_item_new_with_label(buf);
    SetAct *a = g_new(SetAct, 1);
    a->idx = idx; a->field = "bright"; a->val = kUpmBrights[i];
    g_signal_connect_data(it, "activate", G_CALLBACK(on_set_profile),
                          a, free_action, 0);
    gtk_menu_shell_append(GTK_MENU_SHELL(sub), it);
  }
  gtk_menu_shell_append(GTK_MENU_SHELL(sub), gtk_separator_menu_item_new());

  GtkWidget *rst = gtk_menu_item_new_with_label(g_st.ui.reset);
  g_signal_connect(rst, "activate", G_CALLBACK(on_reset_profile),
                   GINT_TO_POINTER(idx));
  gtk_menu_shell_append(GTK_MENU_SHELL(sub), rst);
  return sub;
}

static void rebuild_ui(void) {
  upm_load_conf(&g_st, PATH_CONF);
  upm_load_i18n(&g_st, PATH_I18N_DIR);
  upm_load_profiles(&g_st, PATH_PROFILES);
  upm_load_runtime(&g_st, PATH_ACTIVE_MODE, PATH_BATT_LOCK,
                   PATH_RUNTIME_STATE);

  app_indicator_set_icon_full(g_ind, upm_pick_icon(&g_st), "UPM");

  GtkWidget *menu = gtk_menu_new();
  char buf[192];

  if (!g_st.daemon_alive || g_st.eff_mode[0] == '\0') {
    snprintf(buf, sizeof(buf), "%s: %s", g_st.ui.status, g_st.ui.stopped);
    add_info(menu, buf);
    add_info(menu, "—");
  } else {
    const char *tag = g_st.ui.auto_tag;
    if (strcmp(g_st.eff_mode, "ultra") == 0
        || strcmp(g_st.active_mode, "auto") != 0) {
      tag = g_st.ui.override_tag;
    }
    snprintf(buf, sizeof(buf), "%s: %s (%s)",
             g_st.ui.status, upm_mode_label(&g_st, g_st.eff_mode), tag);
    add_info(menu, buf);
    int c = g_st.ultra_cores, f = g_st.ultra_freq, b = g_st.ultra_bright;
    for (int i = 0; i < 4; i++) {
      if (strcmp(g_st.eff_mode, g_st.profiles[i].key) == 0) {
        c = g_st.profiles[i].cores;
        f = g_st.profiles[i].freq;
        b = g_st.profiles[i].bright;
      }
    }
    snprintf(buf, sizeof(buf), "%d%s %s | %s %d",
             c, g_st.ui.core_unit, upm_fmt_ghz(f), g_st.ui.bright, b);
    add_info(menu, buf);
  }

  gtk_menu_shell_append(GTK_MENU_SHELL(menu), gtk_separator_menu_item_new());

  const char *mkeys[3] = { "auto", "powersave", "custom" };
  const char *mlbls[3] = {
    g_st.ui.mode_auto, g_st.ui.mode_powersave, g_st.ui.mode_custom
  };
  for (int i = 0; i < 3; i++) {
    snprintf(buf, sizeof(buf), "%s%s",
             strcmp(g_st.active_mode, mkeys[i]) == 0 ? "● " : "  ", mlbls[i]);
    GtkWidget *it = gtk_menu_item_new_with_label(buf);
    g_signal_connect(it, "activate", G_CALLBACK(on_mode_select),
                     (gpointer)mkeys[i]);
    gtk_menu_shell_append(GTK_MENU_SHELL(menu), it);
  }

  gtk_menu_shell_append(GTK_MENU_SHELL(menu), gtk_separator_menu_item_new());

  for (int i = 0; i < 4; i++) {
    snprintf(buf, sizeof(buf), "%s: %s",
             g_st.ui.configure, upm_mode_label(&g_st, g_st.profiles[i].key));
    GtkWidget *pi = gtk_menu_item_new_with_label(buf);
    gtk_menu_item_set_submenu(GTK_MENU_ITEM(pi), build_profile_sub(i));
    gtk_menu_shell_append(GTK_MENU_SHELL(menu), pi);
  }

  snprintf(buf, sizeof(buf), "%s %s: %d%s %s | %s %d",
           g_st.ui.mode_ultra, g_st.ui.readonly_tag,
           g_st.ultra_cores, g_st.ui.core_unit, upm_fmt_ghz(g_st.ultra_freq),
           g_st.ui.bright, g_st.ultra_bright);
  add_info(menu, buf);

  gtk_widget_show_all(menu);
  app_indicator_set_menu(g_ind, GTK_MENU(menu));
}

static gboolean do_refresh(gpointer data) {
  (void)data;
  g_refresh_id = 0;
  rebuild_ui();
  return G_SOURCE_REMOVE;
}

static void schedule_refresh(void) {
  if (g_refresh_id != 0) return;
  g_refresh_id = g_timeout_add(100, do_refresh, NULL);
}

static gboolean is_target_file(GFile *f) {
  if (!f) return FALSE;
  char *bn = g_file_get_basename(f);
  if (!bn) return FALSE;
  gboolean hit = (strcmp(bn, "runtime_state") == 0
                  || strcmp(bn, "upm_battery.lock") == 0
                  || strcmp(bn, "active_mode") == 0
                  || strcmp(bn, "profiles.conf") == 0
                  || strcmp(bn, "upm.conf") == 0);
  g_free(bn);
  return hit;
}

static void on_dir_changed(GFileMonitor *mon, GFile *f, GFile *other,
                           GFileMonitorEvent ev, gpointer data) {
  (void)mon;
  (void)data;
  if (ev != G_FILE_MONITOR_EVENT_CREATED
      && ev != G_FILE_MONITOR_EVENT_CHANGED
      && ev != G_FILE_MONITOR_EVENT_CHANGES_DONE_HINT
      && ev != G_FILE_MONITOR_EVENT_DELETED
      && ev != G_FILE_MONITOR_EVENT_RENAMED
      && ev != G_FILE_MONITOR_EVENT_MOVED_IN) {
    return;
  }
  if (is_target_file(f) || is_target_file(other)) {
    schedule_refresh();
  }
}

static GFileMonitor *watch_dir(const char *path) {
  struct stat st;
  if (stat(path, &st) != 0 || !S_ISDIR(st.st_mode)) return NULL;
  GFile *gf = g_file_new_for_path(path);
  GFileMonitor *m = g_file_monitor_directory(
      gf, G_FILE_MONITOR_NONE, NULL, NULL);
  g_object_unref(gf);
  if (m) g_signal_connect(m, "changed", G_CALLBACK(on_dir_changed), NULL);
  return m;
}

static void on_parent_changed(GFileMonitor *mon, GFile *f, GFile *other,
                              GFileMonitorEvent ev, gpointer data) {
  (void)other;
  const char *target = (const char *)data;
  if (ev != G_FILE_MONITOR_EVENT_CREATED || !f) return;
  char *bn = g_file_get_basename(f);
  gboolean hit = (bn && strcmp(bn, "upm") == 0);
  g_free(bn);
  if (!hit) return;
  if (strcmp(target, "/run/upm") == 0 && !g_mon_run) {
    g_mon_run = watch_dir("/run/upm");
    if (g_mon_run && mon == g_mon_run_parent) {
      g_clear_object(&g_mon_run_parent);
    }
  } else if (strcmp(target, "/var/lib/upm") == 0 && !g_mon_state) {
    g_mon_state = watch_dir("/var/lib/upm");
    if (g_mon_state && mon == g_mon_state_parent) {
      g_clear_object(&g_mon_state_parent);
    }
  }
  schedule_refresh();
}

static void setup_monitors(void) {
  g_mon_etc = watch_dir("/etc/upm");
  g_mon_run = watch_dir("/run/upm");
  if (!g_mon_run) {
    GFile *gf = g_file_new_for_path("/run");
    g_mon_run_parent = g_file_monitor_directory(
        gf, G_FILE_MONITOR_NONE, NULL, NULL);
    g_object_unref(gf);
    if (g_mon_run_parent) {
      g_signal_connect(g_mon_run_parent, "changed",
                       G_CALLBACK(on_parent_changed), (gpointer)"/run/upm");
    }
  }
  g_mon_state = watch_dir("/var/lib/upm");
  if (!g_mon_state) {
    GFile *gf = g_file_new_for_path("/var/lib");
    g_mon_state_parent = g_file_monitor_directory(
        gf, G_FILE_MONITOR_NONE, NULL, NULL);
    g_object_unref(gf);
    if (g_mon_state_parent) {
      g_signal_connect(g_mon_state_parent, "changed",
                       G_CALLBACK(on_parent_changed),
                       (gpointer)"/var/lib/upm");
    }
  }
}

static gboolean acquire_single_instance(void) {
  const char *rdir = getenv("XDG_RUNTIME_DIR");
  if (!rdir || !*rdir) rdir = "/tmp";
  char lpath[256];
  snprintf(lpath, sizeof(lpath), "%s/upm-tray-%u.lock",
           rdir, (unsigned)getuid());
  g_lock_fd = open(lpath, O_CREAT | O_RDWR | O_NOFOLLOW | O_CLOEXEC, 0600);
  if (g_lock_fd < 0) return FALSE;
  if (flock(g_lock_fd, LOCK_EX | LOCK_NB) != 0) {
    close(g_lock_fd);
    g_lock_fd = -1;
    return FALSE;
  }
  return TRUE;
}

static gboolean on_term_signal(gpointer data) {
  (void)data;
  gtk_main_quit();
  return G_SOURCE_REMOVE;
}

int main(int argc, char **argv) {
  if (!acquire_single_instance()) return 0;
  gtk_init(&argc, &argv);

  g_unix_signal_add(SIGTERM, on_term_signal, NULL);
  g_unix_signal_add(SIGINT, on_term_signal, NULL);

  G_GNUC_BEGIN_IGNORE_DEPRECATIONS
  g_ind = app_indicator_new(
      "upm-tray", "battery-missing", APP_INDICATOR_CATEGORY_HARDWARE);
  G_GNUC_END_IGNORE_DEPRECATIONS
  app_indicator_set_status(g_ind, APP_INDICATOR_STATUS_ACTIVE);

  rebuild_ui();
  setup_monitors();
  gtk_main();

  g_clear_object(&g_mon_run);
  g_clear_object(&g_mon_run_parent);
  g_clear_object(&g_mon_state);
  g_clear_object(&g_mon_state_parent);
  g_clear_object(&g_mon_etc);
  g_clear_object(&g_ind);
  if (g_lock_fd >= 0) close(g_lock_fd);
  return 0;
}
