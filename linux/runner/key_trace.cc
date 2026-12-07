#include "key_trace.h"

#include <stdio.h>

namespace {

FILE* g_out = nullptr;
GtkWindow* g_window = nullptr;
GtkWidget* g_view = nullptr;

gchar* trace_path(const gchar* value) {
  g_autofree gchar* dir = nullptr;
  if (g_path_is_absolute(value)) {
    dir = g_strdup(value);
  } else {
    const gchar* xdg = g_getenv("XDG_CONFIG_HOME");
    g_autofree gchar* base =
        xdg != nullptr && *xdg != '\0'
            ? g_strdup(xdg)
            : g_build_filename(g_get_home_dir(), ".config", nullptr);
    dir = g_build_filename(base, "waydir", "logs", nullptr);
  }
  g_mkdir_with_parents(dir, 0700);
  return g_build_filename(dir, "key-trace-native.log", nullptr);
}

const gchar* key_label(guint keyval) {
  if (gdk_keyval_to_unicode(keyval) > 0x20) return "char";
  const gchar* name = gdk_keyval_name(keyval);
  return name != nullptr ? name : "?";
}

void write_line(const gchar* stage, const gchar* detail) {
  if (g_out == nullptr) return;
  g_autoptr(GDateTime) now = g_date_time_new_now_local();
  g_autofree gchar* ts = g_date_time_format(now, "%H:%M:%S.%f");
  GtkWidget* focus = gtk_window_get_focus(g_window);
  GtkWidget* grab = gtk_grab_get_current();
  fprintf(g_out,
          "%s native %s %s focus=%s%s active=%d toplevel=%d grab=%s\n", ts,
          stage, detail,
          focus == nullptr ? "none" : G_OBJECT_TYPE_NAME(focus),
          focus == g_view ? "(view)" : "", gtk_window_is_active(g_window),
          gtk_window_has_toplevel_focus(g_window),
          grab == nullptr ? "none" : G_OBJECT_TYPE_NAME(grab));
  fflush(g_out);
}

gboolean on_key(GtkWidget*, GdkEventKey* event, gpointer stage) {
  g_autofree gchar* detail = g_strdup_printf(
      "%s %s code=%u state=0x%x group=%u send=%d",
      event->type == GDK_KEY_PRESS ? "down" : "up", key_label(event->keyval),
      event->hardware_keycode, event->state, event->group, event->send_event);
  write_line(static_cast<const gchar*>(stage), detail);
  return FALSE;
}

gboolean on_focus(GtkWidget*, GdkEventFocus* event, gpointer) {
  write_line("window", event->in ? "focus-in" : "focus-out");
  return FALSE;
}

void on_set_focus(GtkWindow*, GtkWidget* widget, gpointer) {
  write_line("window", widget == nullptr ? "set-focus none" : "set-focus");
}

void on_keys_changed(GdkKeymap*, gpointer) {
  write_line("keymap", "keys-changed");
}

void on_grab_notify(GtkWidget*, gboolean was_grabbed, gpointer) {
  write_line("view", was_grabbed ? "grab-released" : "grab-taken");
}

}

void key_trace_install(GtkWindow* window, GtkWidget* view) {
  const gchar* value = g_getenv("WAYDIR_KEY_TRACE");
  if (value == nullptr || *value == '\0' || g_strcmp0(value, "0") == 0) return;
  g_autofree gchar* path = trace_path(value);
  g_out = fopen(path, "a");
  if (g_out == nullptr) return;
  g_window = window;
  g_view = view;
  g_signal_connect(window, "key-press-event", G_CALLBACK(on_key),
                   const_cast<gchar*>("window"));
  g_signal_connect(window, "key-release-event", G_CALLBACK(on_key),
                   const_cast<gchar*>("window"));
  g_signal_connect(view, "key-press-event", G_CALLBACK(on_key),
                   const_cast<gchar*>("view"));
  g_signal_connect(view, "key-release-event", G_CALLBACK(on_key),
                   const_cast<gchar*>("view"));
  g_signal_connect(window, "focus-in-event", G_CALLBACK(on_focus), nullptr);
  g_signal_connect(window, "focus-out-event", G_CALLBACK(on_focus), nullptr);
  g_signal_connect(window, "set-focus", G_CALLBACK(on_set_focus), nullptr);
  g_signal_connect(view, "grab-notify", G_CALLBACK(on_grab_notify), nullptr);
  g_signal_connect(gdk_keymap_get_for_display(gdk_display_get_default()),
                   "keys-changed", G_CALLBACK(on_keys_changed), nullptr);
  write_line("trace", "start");
}
