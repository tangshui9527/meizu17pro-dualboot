#include <stdio.h>
typedef void GSettings;
extern GSettings *g_settings_new(const char *schema_id);
extern int g_settings_set_boolean(GSettings *s, const char *key, int value);
extern int g_settings_get_boolean(GSettings *s, const char *key);
extern void g_settings_sync(void);
static void setb(const char *schema, const char *key) {
  GSettings *s = g_settings_new(schema);
  int before = g_settings_get_boolean(s, key);
  int ok = g_settings_set_boolean(s, key, 0);
  int after = g_settings_get_boolean(s, key);
  printf("%s %s: before=%d set_ok=%d after=%d\n", schema, key, before, ok, after);
}
int main(void) {
  setb("sm.puri.phosh.lockscreen", "require-unlock");
  setb("org.gnome.desktop.screensaver", "lock-enabled");
  g_settings_sync();
  return 0;
}
