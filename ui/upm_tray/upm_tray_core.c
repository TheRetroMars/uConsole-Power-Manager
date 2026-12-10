#include "upm_tray_core.h"
#include <ctype.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>

const int kUpmCores[3] = { 1, 2, 4 };
const int kUpmFreqs[5] = {
  1500000, 1700000, 2000000, 2200000, 2400000
};
const int kUpmBrights[5] = { 2, 3, 5, 7, 9 };

static void copy_str(char *dst, size_t sz, const char *src) {
  snprintf(dst, sz, "%s", src);
}

static char *trim_ws(char *s) {
  while (*s && isspace((unsigned char)*s)) s++;
  size_t len = strlen(s);
  while (len > 0 && isspace((unsigned char)s[len - 1])) s[--len] = '\0';
  return s;
}

int upm_parse_kv_line(char *line, char **out_k, char **out_v) {
  char *p = trim_ws(line);
  if (*p == '\0' || *p == '#') return 0;
  char *eq = strchr(p, '=');
  if (!eq) return 0;
  *eq = '\0';
  char *k = trim_ws(p);
  char *v = trim_ws(eq + 1);
  size_t vl = strlen(v);
  if (vl >= 2 && ((v[0] == '"' && v[vl - 1] == '"')
      || (v[0] == '\'' && v[vl - 1] == '\''))) {
    v[vl - 1] = '\0';
    v++;
  } else {
    char *hash = strchr(v, '#');
    if (hash) {
      *hash = '\0';
      v = trim_ws(v);
    }
  }
  if (*k == '\0') return 0;
  *out_k = k;
  *out_v = v;
  return 1;
}

static int valid_cores(int v) {
  return v == 1 || v == 2 || v == 4;
}

static int valid_freq(int v) {
  for (int i = 0; i < 5; i++) {
    if (kUpmFreqs[i] == v) return 1;
  }
  return 0;
}

static int parse_pos_int(const char *s, int *out) {
  if (!s || *s == '\0') return 0;
  char *end = NULL;
  long v = strtol(s, &end, 10);
  if (*end != '\0' || v < 0 || v > 10000000) return 0;
  *out = (int)v;
  return 1;
}

static void init_ui_defaults(UpmUiStrings *u) {
  copy_str(u->mode_auto, sizeof(u->mode_auto), "Auto");
  copy_str(u->mode_ac, sizeof(u->mode_ac), "AC Power");
  copy_str(u->mode_normal, sizeof(u->mode_normal), "Normal");
  copy_str(u->mode_powersave, sizeof(u->mode_powersave), "Powersave");
  copy_str(u->mode_custom, sizeof(u->mode_custom), "Custom");
  copy_str(u->mode_ultra, sizeof(u->mode_ultra), "Ultra");
  copy_str(u->reset, sizeof(u->reset), "Reset Defaults");
  copy_str(u->status, sizeof(u->status), "Status");
  copy_str(u->cores, sizeof(u->cores), "Cores");
  copy_str(u->core_unit, sizeof(u->core_unit), "c");
  copy_str(u->freq, sizeof(u->freq), "Freq");
  copy_str(u->bright, sizeof(u->bright), "Bright");
  copy_str(u->configure, sizeof(u->configure), "Configure");
  copy_str(u->readonly_tag, sizeof(u->readonly_tag), "[Read-Only]");
  copy_str(u->auto_tag, sizeof(u->auto_tag), "Auto");
  copy_str(u->override_tag, sizeof(u->override_tag), "Override");
  copy_str(u->stopped, sizeof(u->stopped), "Stopped");
}

void upm_load_conf(UpmTrayState *st, const char *conf_path) {
  copy_str(st->ui_lang, sizeof(st->ui_lang), "auto");
  st->ultra_cores = 1;
  st->ultra_freq = 1500000;
  st->ultra_bright = 2;
  FILE *fp = fopen(conf_path, "r");
  if (!fp) return;
  char line[256];
  while (fgets(line, sizeof(line), fp)) {
    char *k = NULL, *v = NULL;
    int iv = 0;
    if (!upm_parse_kv_line(line, &k, &v)) continue;
    if (strcmp(k, "UPM_UI_LANG") == 0) {
      if (strcmp(v, "auto") == 0 || strcmp(v, "en") == 0
          || strcmp(v, "zh_TW") == 0) {
        copy_str(st->ui_lang, sizeof(st->ui_lang), v);
      }
    } else if (strcmp(k, "UPM_ULTRA_CORES") == 0
               && parse_pos_int(v, &iv) && valid_cores(iv)) {
      st->ultra_cores = iv;
    } else if (strcmp(k, "UPM_ULTRA_FREQ") == 0
               && parse_pos_int(v, &iv) && valid_freq(iv)) {
      st->ultra_freq = iv;
    } else if (strcmp(k, "UPM_ULTRA_BRIGHT") == 0
               && parse_pos_int(v, &iv) && iv >= 2 && iv <= 9) {
      st->ultra_bright = iv;
    }
  }
  fclose(fp);
}

void upm_load_i18n(UpmTrayState *st, const char *i18n_dir) {
  UpmUiStrings *u = &st->ui;
  init_ui_defaults(u);
  const char *lang = st->ui_lang;
  if (strcmp(lang, "auto") == 0) {
    const char *loc = getenv("LC_ALL");
    if (!loc || !*loc) loc = getenv("LC_MESSAGES");
    if (!loc || !*loc) loc = getenv("LANG");
    lang = (loc && strncmp(loc, "zh_TW", 5) == 0) ? "zh_TW" : "en";
  }
  char path[256];
  snprintf(path, sizeof(path), "%s/%s.sh", i18n_dir, lang);
  FILE *fp = fopen(path, "r");
  if (!fp) return;
  char line[256];
  while (fgets(line, sizeof(line), fp)) {
    char *k = NULL, *v = NULL;
    if (!upm_parse_kv_line(line, &k, &v)) continue;
    if (strcmp(k, "UPM_UI_MODE_AUTO") == 0)
      copy_str(u->mode_auto, sizeof(u->mode_auto), v);
    else if (strcmp(k, "UPM_UI_MODE_AC") == 0)
      copy_str(u->mode_ac, sizeof(u->mode_ac), v);
    else if (strcmp(k, "UPM_UI_MODE_NORMAL") == 0)
      copy_str(u->mode_normal, sizeof(u->mode_normal), v);
    else if (strcmp(k, "UPM_UI_MODE_POWERSAVE") == 0)
      copy_str(u->mode_powersave, sizeof(u->mode_powersave), v);
    else if (strcmp(k, "UPM_UI_MODE_CUSTOM") == 0)
      copy_str(u->mode_custom, sizeof(u->mode_custom), v);
    else if (strcmp(k, "UPM_UI_MODE_ULTRA") == 0)
      copy_str(u->mode_ultra, sizeof(u->mode_ultra), v);
    else if (strcmp(k, "UPM_UI_RESET") == 0)
      copy_str(u->reset, sizeof(u->reset), v);
    else if (strcmp(k, "UPM_UI_STATUS") == 0)
      copy_str(u->status, sizeof(u->status), v);
    else if (strcmp(k, "UPM_UI_CORES") == 0)
      copy_str(u->cores, sizeof(u->cores), v);
    else if (strcmp(k, "UPM_UI_CORE_UNIT") == 0)
      copy_str(u->core_unit, sizeof(u->core_unit), v);
    else if (strcmp(k, "UPM_UI_FREQ") == 0)
      copy_str(u->freq, sizeof(u->freq), v);
    else if (strcmp(k, "UPM_UI_BRIGHT") == 0)
      copy_str(u->bright, sizeof(u->bright), v);
    else if (strcmp(k, "UPM_UI_CONFIGURE") == 0)
      copy_str(u->configure, sizeof(u->configure), v);
    else if (strcmp(k, "UPM_UI_READONLY") == 0)
      copy_str(u->readonly_tag, sizeof(u->readonly_tag), v);
    else if (strcmp(k, "UPM_UI_AUTO_TAG") == 0)
      copy_str(u->auto_tag, sizeof(u->auto_tag), v);
    else if (strcmp(k, "UPM_UI_OVERRIDE_TAG") == 0)
      copy_str(u->override_tag, sizeof(u->override_tag), v);
    else if (strcmp(k, "UPM_UI_STOPPED") == 0)
      copy_str(u->stopped, sizeof(u->stopped), v);
  }
  fclose(fp);
}

void upm_load_profiles(UpmTrayState *st, const char *prof_path) {
  st->profiles[0] = (UpmProfile){ "ac",        4, 2400000, 5 };
  st->profiles[1] = (UpmProfile){ "normal",    4, 2400000, 5 };
  st->profiles[2] = (UpmProfile){ "powersave", 2, 1500000, 2 };
  st->profiles[3] = (UpmProfile){ "custom",    4, 2400000, 5 };
  FILE *fp = fopen(prof_path, "r");
  if (!fp) return;
  char line[256];
  while (fgets(line, sizeof(line), fp)) {
    char *k = NULL, *v = NULL;
    int iv = 0;
    if (!upm_parse_kv_line(line, &k, &v) || !parse_pos_int(v, &iv)) continue;
    int idx = -1;
    if (strncmp(k, "UPM_PROFILE_AC_", 15) == 0) idx = 0;
    else if (strncmp(k, "UPM_PROFILE_NORMAL_", 19) == 0) idx = 1;
    else if (strncmp(k, "UPM_PROFILE_POWERSAVE_", 22) == 0) idx = 2;
    else if (strncmp(k, "UPM_PROFILE_CUSTOM_", 19) == 0) idx = 3;
    if (idx < 0) continue;
    const char *suf = strrchr(k, '_');
    if (!suf) continue;
    if (strcmp(suf, "_CORES") == 0 && valid_cores(iv))
      st->profiles[idx].cores = iv;
    else if (strcmp(suf, "_FREQ") == 0 && valid_freq(iv))
      st->profiles[idx].freq = iv;
    else if (strcmp(suf, "_BRIGHT") == 0 && iv >= 2 && iv <= 9)
      st->profiles[idx].bright = iv;
  }
  fclose(fp);
}

void upm_load_runtime(UpmTrayState *st, const char *act_path,
                      const char *lock_path, const char *rt_path) {
  copy_str(st->active_mode, sizeof(st->active_mode), "auto");
  st->eff_mode[0] = '\0';
  st->daemon_alive = 0;

  FILE *fp = fopen(act_path, "r");
  if (fp) {
    char buf[64];
    if (fgets(buf, sizeof(buf), fp)) {
      char *m = trim_ws(buf);
      if (strcmp(m, "powersave") == 0 || strcmp(m, "custom") == 0)
        copy_str(st->active_mode, sizeof(st->active_mode), m);
    }
    fclose(fp);
  }

  fp = fopen(lock_path, "r");
  if (fp) {
    char buf[64];
    if (fgets(buf, sizeof(buf), fp)) {
      char *p = trim_ws(buf);
      int pid = 0;
      if (parse_pos_int(p, &pid) && pid > 0) {
        char proc[64];
        struct stat sbuf;
        snprintf(proc, sizeof(proc), "/proc/%d", pid);
        if (stat(proc, &sbuf) == 0 && S_ISDIR(sbuf.st_mode))
          st->daemon_alive = 1;
      }
    }
    fclose(fp);
  }

  if (!st->daemon_alive) return;
  fp = fopen(rt_path, "r");
  if (!fp) return;
  char line[256];
  while (fgets(line, sizeof(line), fp)) {
    char *k = NULL, *v = NULL;
    if (!upm_parse_kv_line(line, &k, &v)) continue;
    if (strcmp(k, "EFFECTIVE_MODE") == 0) {
      if (strcmp(v, "ac") == 0 || strcmp(v, "normal") == 0
          || strcmp(v, "powersave") == 0 || strcmp(v, "custom") == 0
          || strcmp(v, "ultra") == 0) {
        copy_str(st->eff_mode, sizeof(st->eff_mode), v);
      }
    }
  }
  fclose(fp);
}

const char *upm_fmt_ghz(int khz) {
  switch (khz) {
    case 1500000: return "1.5 GHz";
    case 1700000: return "1.7 GHz";
    case 2000000: return "2.0 GHz";
    case 2200000: return "2.2 GHz";
    case 2400000: return "2.4 GHz";
    default:      return "? GHz";
  }
}

const char *upm_mode_label(const UpmTrayState *st, const char *m) {
  if (strcmp(m, "ac") == 0) return st->ui.mode_ac;
  if (strcmp(m, "normal") == 0) return st->ui.mode_normal;
  if (strcmp(m, "powersave") == 0) return st->ui.mode_powersave;
  if (strcmp(m, "custom") == 0) return st->ui.mode_custom;
  if (strcmp(m, "ultra") == 0) return st->ui.mode_ultra;
  return st->ui.mode_auto;
}

const char *upm_pick_icon(const UpmTrayState *st) {
  if (!st->daemon_alive || st->eff_mode[0] == '\0') return "battery-missing";
  if (strcmp(st->eff_mode, "ac") == 0) return "ac-adapter";
  if (strcmp(st->eff_mode, "normal") == 0) return "battery-good";
  if (strcmp(st->eff_mode, "powersave") == 0) return "battery-low";
  if (strcmp(st->eff_mode, "custom") == 0)
    return "power-profile-performance-symbolic";
  if (strcmp(st->eff_mode, "ultra") == 0) return "battery-caution";
  return "battery-missing";
}
