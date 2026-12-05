#include "my_application.h"

#include "desktop_session.h"

#include <flutter_linux/flutter_linux.h>

#include "flutter/generated_plugin_registrant.h"

// Maprisma AI Monitor's window: single-instance (com.maprisma.AiMonitor),
// RGBA visual for ~/.config/maprisma/windows.json transparency/blur on COSMIC,
// KDE Plasma, and Hyprland, `--toggle` action, workarea-clamped size restore,
// Hyprland-safe window_geometry(), and the "maprisma-ai-monitor/window" channel.

struct _MyApplication {
  GtkApplication parent_instance;
  char** dart_entrypoint_arguments;
  FlMethodChannel* window_channel;
};

G_DEFINE_TYPE(MyApplication, my_application, GTK_TYPE_APPLICATION)

static GtkWindow* main_window(GApplication* application) {
  GList* windows = gtk_application_get_windows(GTK_APPLICATION(application));
  return windows == nullptr ? nullptr : GTK_WINDOW(windows->data);
}

static GdkMonitor* size_monitor(GtkWindow* window) {
  GdkDisplay* display = gtk_widget_get_display(GTK_WIDGET(window));
  GdkWindow* gdk_window = gtk_widget_get_window(GTK_WIDGET(window));
  if (gdk_window != nullptr && gtk_widget_get_mapped(GTK_WIDGET(window))) {
    GdkMonitor* at = gdk_display_get_monitor_at_window(display, gdk_window);
    if (at != nullptr) return at;
  }
  GdkMonitor* best = nullptr;
  gint best_area = 0;
  for (gint i = 0; i < gdk_display_get_n_monitors(display); i++) {
    GdkMonitor* monitor = gdk_display_get_monitor(display, i);
    GdkRectangle area;
    gdk_monitor_get_workarea(monitor, &area);
    if (area.width * area.height > best_area) {
      best = monitor;
      best_area = area.width * area.height;
    }
  }
  return best;
}

static void resize_clamped(GtkWindow* window, gint width, gint height) {
  GdkMonitor* monitor = size_monitor(window);
  if (monitor != nullptr) {
    GdkRectangle area;
    gdk_monitor_get_workarea(monitor, &area);
    if (area.width > 0) width = MIN(width, area.width);
    if (area.height > 0) height = MIN(height, area.height);
  }
  gtk_window_resize(window, MAX(width, 420), MAX(height, 320));
}

// {width, height, free}: Hyprland marks floating windows MAXIMIZED|TILED too,
// so on Hyprland only FULLSCREEN blocks saving; on KDE Plasma and COSMIC,
// FULLSCREEN | MAXIMIZED | TILED all block saving the restored floating size.
static FlValue* window_geometry(GtkWindow* window) {
  gint width = 0, height = 0;
  gtk_window_get_size(window, &width, &height);
  GdkWindow* gdk_window = gtk_widget_get_window(GTK_WIDGET(window));
  GdkWindowState state =
      gdk_window != nullptr ? gdk_window_get_state(gdk_window) : (GdkWindowState)0;
  GdkWindowState busy = (GdkWindowState)(GDK_WINDOW_STATE_FULLSCREEN |
      (maprisma_on_hyprland() ? 0 : (GDK_WINDOW_STATE_MAXIMIZED | GDK_WINDOW_STATE_TILED)));
  gboolean free = gtk_widget_get_visible(GTK_WIDGET(window)) && (state & busy) == 0;
  FlValue* map = fl_value_new_map();
  fl_value_set_string_take(map, "width", fl_value_new_int(width));
  fl_value_set_string_take(map, "height", fl_value_new_int(height));
  fl_value_set_string_take(map, "free", fl_value_new_bool(free));
  return map;
}

static void window_call_cb(FlMethodChannel* channel, FlMethodCall* call,
                           gpointer user_data) {
  g_autoptr(FlMethodResponse) response = nullptr;
  const gchar* name = fl_method_call_get_name(call);
  FlValue* args = fl_method_call_get_args(call);
  if (g_strcmp0(name, "titlebar") == 0) {
    if (args != nullptr && fl_value_get_type(args) == FL_VALUE_TYPE_BOOL) {
      g_object_set(gtk_settings_get_default(), "gtk-application-prefer-dark-theme",
                   fl_value_get_bool(args), nullptr);
    }
    response = FL_METHOD_RESPONSE(fl_method_success_response_new(nullptr));
  } else if (g_strcmp0(name, "hide") == 0) {
    GtkWindow* window = main_window(g_application_get_default());
    if (window != nullptr) gtk_widget_hide(GTK_WIDGET(window));
    response = FL_METHOD_RESPONSE(fl_method_success_response_new(nullptr));
  } else if (g_strcmp0(name, "close") == 0) {
    GtkWindow* window = main_window(g_application_get_default());
    if (window != nullptr) gtk_window_close(window);
    response = FL_METHOD_RESPONSE(fl_method_success_response_new(nullptr));
  } else if (g_strcmp0(name, "size") == 0) {
    GtkWindow* window = main_window(g_application_get_default());
    if (window != nullptr && args != nullptr && fl_value_get_type(args) == FL_VALUE_TYPE_LIST &&
        fl_value_get_length(args) == 2 &&
        fl_value_get_type(fl_value_get_list_value(args, 0)) == FL_VALUE_TYPE_INT &&
        fl_value_get_type(fl_value_get_list_value(args, 1)) == FL_VALUE_TYPE_INT) {
      resize_clamped(window, (gint)fl_value_get_int(fl_value_get_list_value(args, 0)),
                     (gint)fl_value_get_int(fl_value_get_list_value(args, 1)));
    }
    response = FL_METHOD_RESPONSE(fl_method_success_response_new(nullptr));
  } else if (g_strcmp0(name, "title") == 0) {
    GtkWindow* window = main_window(g_application_get_default());
    if (window != nullptr && args != nullptr && fl_value_get_type(args) == FL_VALUE_TYPE_STRING) {
      const gchar* title = fl_value_get_string(args);
      gtk_window_set_title(window, title);
      GtkWidget* bar = gtk_window_get_titlebar(window);
      if (bar != nullptr && GTK_IS_HEADER_BAR(bar)) {
        gtk_header_bar_set_title(GTK_HEADER_BAR(bar), title);
      }
    }
    response = FL_METHOD_RESPONSE(fl_method_success_response_new(nullptr));
  } else if (g_strcmp0(name, "geometry") == 0) {
    GtkWindow* window = main_window(g_application_get_default());
    g_autoptr(FlValue) geometry = window != nullptr ? window_geometry(window) : fl_value_new_null();
    response = FL_METHOD_RESPONSE(fl_method_success_response_new(geometry));
  } else {
    response = FL_METHOD_RESPONSE(fl_method_not_implemented_response_new());
  }
  fl_method_call_respond(call, response, nullptr);
}

static void first_frame_cb(MyApplication* self, FlView* view) {
  gtk_widget_show(gtk_widget_get_toplevel(GTK_WIDGET(view)));
}

static void my_application_activate(GApplication* application) {
  MyApplication* self = MY_APPLICATION(application);
  GtkWindow* existing = main_window(application);
  if (existing != nullptr) {
    gtk_widget_show(GTK_WIDGET(existing));
    gtk_window_present(existing);
    return;
  }

  GtkWindow* window =
      GTK_WINDOW(gtk_application_window_new(GTK_APPLICATION(application)));

  // RGBA visual so ~/.config/maprisma/windows.json transparency/blur works on
  // COSMIC, KDE Plasma, and Hyprland (GTK header bar stays solid). Guarded on
  // gdk_screen_is_composited() so non-composited X11 sessions stay opaque.
  GdkScreen* screen = gtk_widget_get_screen(GTK_WIDGET(window));
  GdkVisual* rgba_visual =
      (screen != nullptr && gdk_screen_is_composited(screen))
          ? gdk_screen_get_rgba_visual(screen)
          : nullptr;
  if (rgba_visual != nullptr) {
    gtk_widget_set_visual(GTK_WIDGET(window), rgba_visual);
    gtk_widget_set_app_paintable(GTK_WIDGET(window), TRUE);
  }

  GtkHeaderBar* header_bar = GTK_HEADER_BAR(gtk_header_bar_new());
  gtk_widget_show(GTK_WIDGET(header_bar));
  gtk_header_bar_set_title(header_bar, "Maprisma AI Monitor");
  gtk_header_bar_set_show_close_button(header_bar, TRUE);
  gtk_window_set_titlebar(window, GTK_WIDGET(header_bar));
  gtk_window_set_title(window, "Maprisma AI Monitor");
  gtk_window_set_default_size(window, 960, 680);
  gtk_window_set_icon_name(window, APPLICATION_ID);

  g_autoptr(FlDartProject) project = fl_dart_project_new();
  fl_dart_project_set_dart_entrypoint_arguments(
      project, self->dart_entrypoint_arguments);

  FlView* view = fl_view_new(project);
  GdkRGBA background_color;
  gdk_rgba_parse(&background_color, "#000000");
  if (rgba_visual != nullptr) background_color.alpha = 0;
  fl_view_set_background_color(view, &background_color);
  gtk_widget_show(GTK_WIDGET(view));
  gtk_container_add(GTK_CONTAINER(window), GTK_WIDGET(view));

  g_signal_connect_swapped(view, "first-frame", G_CALLBACK(first_frame_cb),
                           self);
  gtk_widget_realize(GTK_WIDGET(view));

  fl_register_plugins(FL_PLUGIN_REGISTRY(view));

  g_autoptr(FlStandardMethodCodec) codec = fl_standard_method_codec_new();
  self->window_channel = fl_method_channel_new(
      fl_engine_get_binary_messenger(fl_view_get_engine(view)),
      "maprisma-ai-monitor/window", FL_METHOD_CODEC(codec));
  fl_method_channel_set_method_call_handler(
      self->window_channel, window_call_cb, self, nullptr);

  gtk_widget_grab_focus(GTK_WIDGET(view));
}

static gboolean my_application_local_command_line(GApplication* application,
                                                  gchar*** arguments,
                                                  int* exit_status) {
  MyApplication* self = MY_APPLICATION(application);
  gboolean toggle = FALSE;
  g_autoptr(GPtrArray) words = g_ptr_array_new_with_free_func(g_free);
  for (gchar** arg = *arguments + 1; *arg != nullptr; arg++) {
    if (g_strcmp0(*arg, "--toggle") == 0) {
      toggle = TRUE;
    } else {
      g_ptr_array_add(words, g_strdup(*arg));
    }
  }
  g_ptr_array_add(words, nullptr);
  self->dart_entrypoint_arguments = g_strdupv((gchar**)words->pdata);

  g_autoptr(GError) error = nullptr;
  if (!g_application_register(application, nullptr, &error)) {
    g_warning("Failed to register: %s", error->message);
    *exit_status = 1;
    return TRUE;
  }

  if (g_application_get_is_remote(application)) {
    if (toggle) {
      g_action_group_activate_action(G_ACTION_GROUP(application), "toggle", nullptr);
    } else {
      g_application_activate(application);
    }
    *exit_status = 0;
    return TRUE;
  }

  g_application_activate(application);
  *exit_status = 0;
  return TRUE;
}

static void toggle_activated(GSimpleAction* action, GVariant* parameter,
                             gpointer user_data) {
  GApplication* application = G_APPLICATION(user_data);
  GtkWindow* window = main_window(application);
  // Hide only when the window is visible and currently focused; if it is
  // behind other windows or on another workspace, raise it instead.
  if (window != nullptr && gtk_widget_get_visible(GTK_WIDGET(window)) &&
      gtk_window_is_active(window)) {
    gtk_widget_hide(GTK_WIDGET(window));
    return;
  }
  g_application_activate(application);
}

static void my_application_startup(GApplication* application) {
  G_APPLICATION_CLASS(my_application_parent_class)->startup(application);
  g_autoptr(GSimpleAction) toggle = g_simple_action_new("toggle", nullptr);
  g_signal_connect(toggle, "activate", G_CALLBACK(toggle_activated), application);
  g_action_map_add_action(G_ACTION_MAP(application), G_ACTION(toggle));
}

static void my_application_shutdown(GApplication* application) {
  G_APPLICATION_CLASS(my_application_parent_class)->shutdown(application);
}

static void my_application_dispose(GObject* object) {
  MyApplication* self = MY_APPLICATION(object);
  g_clear_pointer(&self->dart_entrypoint_arguments, g_strfreev);
  g_clear_object(&self->window_channel);
  G_OBJECT_CLASS(my_application_parent_class)->dispose(object);
}

static void my_application_class_init(MyApplicationClass* klass) {
  G_APPLICATION_CLASS(klass)->activate = my_application_activate;
  G_APPLICATION_CLASS(klass)->local_command_line =
      my_application_local_command_line;
  G_APPLICATION_CLASS(klass)->startup = my_application_startup;
  G_APPLICATION_CLASS(klass)->shutdown = my_application_shutdown;
  G_OBJECT_CLASS(klass)->dispose = my_application_dispose;
}

static void my_application_init(MyApplication* self) {}

MyApplication* my_application_new() {
  g_set_prgname(APPLICATION_ID);
#if GLIB_CHECK_VERSION(2, 74, 0)
  const GApplicationFlags flags = G_APPLICATION_DEFAULT_FLAGS;
#else
  const GApplicationFlags flags = G_APPLICATION_FLAGS_NONE;
#endif
  return MY_APPLICATION(g_object_new(my_application_get_type(),
                                     "application-id", APPLICATION_ID, "flags",
                                     flags, nullptr));
}
