#ifndef UPM_TRAY_CORE_H
#define UPM_TRAY_CORE_H

#include <stddef.h>

typedef struct {
  const char *key;
  int cores;
  int freq;
  int bright;
} UpmProfile;

typedef struct {
  char mode_auto[32];
  char mode_ac[32];
  char mode_normal[32];
  char mode_powersave[32];
  char mode_custom[32];
  char mode_ultra[32];
  char reset[32];
  char status[32];
  char cores[32];
  char core_unit[16];
  char freq[32];
  char bright[32];
  char configure[32];
  char readonly_tag[32];
  char auto_tag[32];
  char override_tag[32];
  char stopped[32];
} UpmUiStrings;

typedef struct {
  UpmProfile profiles[4];
  char ui_lang[16];
  int ultra_cores;
  int ultra_freq;
  int ultra_bright;
  char active_mode[16];
  char eff_mode[16];
  int daemon_alive;
  UpmUiStrings ui;
} UpmTrayState;

extern const int kUpmCores[3];
extern const int kUpmFreqs[5];
extern const int kUpmBrights[5];

int upm_parse_kv_line(char *line, char **out_k, char **out_v);
void upm_load_conf(UpmTrayState *st, const char *conf_path);
void upm_load_i18n(UpmTrayState *st, const char *i18n_dir);
void upm_load_profiles(UpmTrayState *st, const char *prof_path);
void upm_load_runtime(UpmTrayState *st, const char *act_path,
                      const char *lock_path, const char *rt_path);
const char *upm_fmt_ghz(int khz);
const char *upm_mode_label(const UpmTrayState *st, const char *m);
const char *upm_pick_icon(const UpmTrayState *st);

#endif
