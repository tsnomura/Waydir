#include "key_trace.h"

#include <stdio.h>

#ifdef GDK_WINDOWING_X11
#include <X11/Xlib.h>
#include <X11/extensions/XInput2.h>
#include <gdk/gdkx.h>
#endif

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

GdkDevice* keyboard() {
  GdkSeat* seat = gdk_display_get_default_seat(gdk_display_get_default());
  return seat == nullptr ? nullptr : gdk_seat_get_keyboard(seat);
}

gchar* grab_state() {
  GdkDevice* kbd = keyboard();
  GtkWidget* grab = gtk_grab_get_current();
  GtkWidget* device_grab =
      kbd == nullptr ? nullptr
                     : gtk_window_group_get_current_device_grab(
                           gtk_window_get_group(g_window), kbd);
  gboolean gdk_grabbed =
      kbd != nullptr &&
      gdk_display_device_is_grabbed(gdk_display_get_default(), kbd);
  return g_strdup_printf(
      "grab=%s device_grab=%s gdk_kbd_grab=%d",
      grab == nullptr ? "none" : G_OBJECT_TYPE_NAME(grab),
      device_grab == nullptr ? "none" : G_OBJECT_TYPE_NAME(device_grab),
      gdk_grabbed);
}

void write_raw(const gchar* text) {
  if (g_out == nullptr) return;
  g_autoptr(GDateTime) now = g_date_time_new_now_local();
  g_autofree gchar* ts = g_date_time_format(now, "%H:%M:%S.%f");
  fprintf(g_out, "%s native %s\n", ts, text);
  fflush(g_out);
}

void write_line(const gchar* stage, const gchar* detail) {
  GtkWidget* focus = gtk_window_get_focus(g_window);
  g_autofree gchar* grabs = grab_state();
  g_autofree gchar* text = g_strdup_printf(
      "%s %s focus=%s%s active=%d toplevel=%d %s", stage, detail,
      focus == nullptr ? "none" : G_OBJECT_TYPE_NAME(focus),
      focus == g_view ? "(view)" : "", gtk_window_is_active(g_window),
      gtk_window_has_toplevel_focus(g_window), grabs);
  write_raw(text);
}

const gchar* window_label(GdkWindow* window) {
  if (window == nullptr) return "none";
  gpointer data = nullptr;
  gdk_window_get_user_data(window, &data);
  if (data == nullptr) return "no-widget";
  if (data == g_window) return "toplevel";
  return G_OBJECT_TYPE_NAME(data);
}

void on_gdk_event(GdkEvent* event, gpointer) {
  switch (event->type) {
    case GDK_KEY_PRESS:
    case GDK_KEY_RELEASE: {
      GdkDevice* device = gdk_event_get_source_device(event);
      g_autofree gchar* detail = g_strdup_printf(
          "%s %s code=%u target=%s device=%s",
          event->type == GDK_KEY_PRESS ? "down" : "up",
          key_label(event->key.keyval), event->key.hardware_keycode,
          window_label(event->any.window),
          device == nullptr ? "none" : gdk_device_get_name(device));
      write_line("gdk", detail);
      break;
    }
    case GDK_GRAB_BROKEN: {
      g_autofree gchar* detail = g_strdup_printf(
          "grab-broken keyboard=%d implicit=%d target=%s",
          event->grab_broken.keyboard, event->grab_broken.implicit,
          window_label(event->any.window));
      write_line("gdk", detail);
      break;
    }
    case GDK_FOCUS_CHANGE: {
      g_autofree gchar* detail = g_strdup_printf(
          "focus-%s target=%s", event->focus_change.in ? "in" : "out",
          window_label(event->any.window));
      write_line("gdk", detail);
      break;
    }
    default:
      break;
  }
  gtk_main_do_event(event);
}

#ifdef GDK_WINDOWING_X11
GdkFilterReturn on_xevent(GdkXEvent* raw, GdkEvent*, gpointer) {
  XEvent* xevent = static_cast<XEvent*>(raw);
  if (xevent->type == KeyPress || xevent->type == KeyRelease) {
    g_autofree gchar* detail = g_strdup_printf(
        "core %s code=%u window=0x%lx", xevent->type == KeyPress ? "down" : "up",
        xevent->xkey.keycode, xevent->xkey.window);
    write_line("x11", detail);
  } else if (xevent->type == GenericEvent) {
    XGenericEventCookie* cookie = &xevent->xcookie;
    if ((cookie->evtype == XI_KeyPress || cookie->evtype == XI_KeyRelease) &&
        cookie->data != nullptr) {
      auto* ev = static_cast<XIDeviceEvent*>(cookie->data);
      g_autofree gchar* detail = g_strdup_printf(
          "xi2 %s code=%d window=0x%lx device=%d source=%d",
          cookie->evtype == XI_KeyPress ? "down" : "up", ev->detail,
          ev->event, ev->deviceid, ev->sourceid);
      write_line("x11", detail);
    } else if ((cookie->evtype == XI_FocusIn ||
                cookie->evtype == XI_FocusOut) &&
               cookie->data != nullptr) {
      auto* ev = static_cast<XIFocusInEvent*>(cookie->data);
      g_autofree gchar* detail = g_strdup_printf(
          "xi2 %s window=0x%lx mode=%d detail=%d",
          cookie->evtype == XI_FocusIn ? "focus-in" : "focus-out", ev->event,
          ev->mode, ev->detail);
      write_line("x11", detail);
    } else if (cookie->evtype == XI_HierarchyChanged ||
               cookie->evtype == XI_DeviceChanged) {
      write_line("x11", cookie->evtype == XI_HierarchyChanged
                            ? "xi2 hierarchy-changed"
                            : "xi2 device-changed");
    }
  } else if (xevent->type == FocusIn || xevent->type == FocusOut) {
    g_autofree gchar* detail = g_strdup_printf(
        "%s window=0x%lx mode=%d detail=%d",
        xevent->type == FocusIn ? "focus-in" : "focus-out",
        xevent->xfocus.window, xevent->xfocus.mode, xevent->xfocus.detail);
    write_line("x11", detail);
  }
  return GDK_FILTER_CONTINUE;
}
#endif

gchar* g_last_grabs = nullptr;

gboolean poll_grabs(gpointer) {
  g_autofree gchar* now = grab_state();
  if (g_strcmp0(now, g_last_grabs) != 0) {
    g_free(g_last_grabs);
    g_last_grabs = g_strdup(now);
    write_line("poll", "grab-changed");
  }
  return G_SOURCE_CONTINUE;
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
  gdk_event_handler_set(on_gdk_event, nullptr, nullptr);
#ifdef GDK_WINDOWING_X11
  if (GDK_IS_X11_DISPLAY(gdk_display_get_default())) {
    gdk_window_add_filter(nullptr, on_xevent, nullptr);
  }
#endif
  g_last_grabs = grab_state();
  g_timeout_add_seconds(1, poll_grabs, nullptr);
  write_line("trace", "start");
}
