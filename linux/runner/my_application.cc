#include "my_application.h"

#include <flutter_linux/flutter_linux.h>
#ifdef GDK_WINDOWING_X11
#include <gdk/gdkx.h>
#endif

#include "flutter/generated_plugin_registrant.h"

struct _MyApplication {
  GtkApplication parent_instance;
  char** dart_entrypoint_arguments;
  FlMethodChannel* screen_security_channel;
};

G_DEFINE_TYPE(MyApplication, my_application, GTK_TYPE_APPLICATION)

static void send_window_active(MyApplication* self, gboolean is_active) {
  if (!self->screen_security_channel) return;
  g_autoptr(FlValue) active_val = fl_value_new_bool(is_active);
  fl_method_channel_invoke_method(self->screen_security_channel,
                                  "windowActiveChanged", active_val, nullptr,
                                  nullptr, nullptr);
}

// Notifies Flutter immediately whenever the GTK window loses/regains active
// focus (Alt+Tab, region-select screenshot overlay, Activities, etc.)
static void on_window_is_active_changed(GtkWindow* window,
                                        GParamSpec* pspec,
                                        MyApplication* self) {
  send_window_active(self, gtk_window_is_active(window));
}

// Also catches compositor grabs such as the Alt+Space window menu popup,
// where GtkWindow::is-active can stay TRUE while input focus leaves the view.
static gboolean on_view_focus_out(GtkWidget* widget,
                                  GdkEventFocus* event,
                                  MyApplication* self) {
  send_window_active(self, FALSE);
  return FALSE;
}

static gboolean on_view_focus_in(GtkWidget* widget,
                                 GdkEventFocus* event,
                                 MyApplication* self) {
  GtkWindow* window = GTK_WINDOW(gtk_widget_get_toplevel(widget));
  if (gtk_window_is_active(window)) {
    send_window_active(self, TRUE);
  }
  return FALSE;
}

// Sends pointer inside/outside transitions (excluding internal child crossings)
// so strict privacy mode on Linux can blur the moment the cursor moves off
// the window toward a screenshot button, tray icon, or top bar.
static gboolean on_view_leave_notify(GtkWidget* widget,
                                     GdkEventCrossing* event,
                                     MyApplication* self) {
  if (event->detail == GDK_NOTIFY_INFERIOR) return FALSE;
  if (!self->screen_security_channel) return FALSE;
  g_autoptr(FlValue) inside_val = fl_value_new_bool(FALSE);
  fl_method_channel_invoke_method(self->screen_security_channel,
                                  "windowPointerChanged", inside_val, nullptr,
                                  nullptr, nullptr);
  return FALSE;
}

static gboolean on_view_enter_notify(GtkWidget* widget,
                                     GdkEventCrossing* event,
                                     MyApplication* self) {
  if (event->detail == GDK_NOTIFY_INFERIOR) return FALSE;
  if (!self->screen_security_channel) return FALSE;
  g_autoptr(FlValue) inside_val = fl_value_new_bool(TRUE);
  fl_method_channel_invoke_method(self->screen_security_channel,
                                  "windowPointerChanged", inside_val, nullptr,
                                  nullptr, nullptr);
  return FALSE;
}

static void on_screen_security_method_call(FlMethodChannel* channel,
                                           FlMethodCall* method_call,
                                           gpointer user_data) {
  const gchar* method = fl_method_call_get_name(method_call);
  if (g_strcmp0(method, "setProtected") == 0) {
    // Linux X11/Wayland does not expose a hard OS screenshot-block API.
    // Focus-based blur is always pushed via `windowActiveChanged`.
    g_autoptr(FlValue) result = fl_value_new_bool(FALSE);
    fl_method_call_respond_success(method_call, result, nullptr);
    return;
  }
  fl_method_call_respond_not_implemented(method_call, nullptr);
}

// Called when first Flutter frame received.
static void first_frame_cb(MyApplication* self, FlView* view) {
  gtk_widget_show(gtk_widget_get_toplevel(GTK_WIDGET(view)));
}

// Implements GApplication::activate.
static void my_application_activate(GApplication* application) {
  MyApplication* self = MY_APPLICATION(application);
  GtkWindow* window =
      GTK_WINDOW(gtk_application_window_new(GTK_APPLICATION(application)));

  // Use a header bar when running in GNOME as this is the common style used
  // by applications and is the setup most users will be using (e.g. Ubuntu
  // desktop).
  // If running on X and not using GNOME then just use a traditional title bar
  // in case the window manager does more exotic layout, e.g. tiling.
  // If running on Wayland assume the header bar will work (may need changing
  // if future cases occur).
  gboolean use_header_bar = TRUE;
#ifdef GDK_WINDOWING_X11
  GdkScreen* screen = gtk_window_get_screen(window);
  if (GDK_IS_X11_SCREEN(screen)) {
    const gchar* wm_name = gdk_x11_screen_get_window_manager_name(screen);
    if (g_strcmp0(wm_name, "GNOME Shell") != 0) {
      use_header_bar = FALSE;
    }
  }
#endif
  if (use_header_bar) {
    GtkHeaderBar* header_bar = GTK_HEADER_BAR(gtk_header_bar_new());
    gtk_widget_show(GTK_WIDGET(header_bar));
    gtk_header_bar_set_title(header_bar, "Inkveil");
    gtk_header_bar_set_show_close_button(header_bar, TRUE);
    gtk_window_set_titlebar(window, GTK_WIDGET(header_bar));
  } else {
    gtk_window_set_title(window, "Inkveil");
  }

  gtk_window_set_default_size(window, 1280, 720);

  g_autoptr(FlDartProject) project = fl_dart_project_new();
  fl_dart_project_set_dart_entrypoint_arguments(
      project, self->dart_entrypoint_arguments);

  FlView* view = fl_view_new(project);
  GdkRGBA background_color;
  // Background defaults to black, override it here if necessary, e.g. #00000000
  // for transparent.
  gdk_rgba_parse(&background_color, "#000000");
  fl_view_set_background_color(view, &background_color);
  gtk_widget_show(GTK_WIDGET(view));
  gtk_container_add(GTK_CONTAINER(window), GTK_WIDGET(view));

  // Show the window when Flutter renders.
  // Requires the view to be realized so we can start rendering.
  g_signal_connect_swapped(view, "first-frame", G_CALLBACK(first_frame_cb),
                           self);
  gtk_widget_realize(GTK_WIDGET(view));

  fl_register_plugins(FL_PLUGIN_REGISTRY(view));

  g_autoptr(FlStandardMethodCodec) codec = fl_standard_method_codec_new();
  self->screen_security_channel = fl_method_channel_new(
      fl_engine_get_binary_messenger(fl_view_get_engine(view)),
      "inkveil/screen_security", FL_METHOD_CODEC(codec));
  fl_method_channel_set_method_call_handler(self->screen_security_channel,
                                            on_screen_security_method_call,
                                            self, nullptr);
  g_signal_connect(window, "notify::is-active",
                   G_CALLBACK(on_window_is_active_changed), self);
  g_signal_connect(GTK_WIDGET(view), "focus-out-event",
                   G_CALLBACK(on_view_focus_out), self);
  g_signal_connect(GTK_WIDGET(view), "focus-in-event",
                   G_CALLBACK(on_view_focus_in), self);
  gtk_widget_add_events(GTK_WIDGET(view),
                        GDK_ENTER_NOTIFY_MASK | GDK_LEAVE_NOTIFY_MASK);
  g_signal_connect(GTK_WIDGET(view), "leave-notify-event",
                   G_CALLBACK(on_view_leave_notify), self);
  g_signal_connect(GTK_WIDGET(view), "enter-notify-event",
                   G_CALLBACK(on_view_enter_notify), self);

  gtk_widget_grab_focus(GTK_WIDGET(view));
}

// Implements GApplication::local_command_line.
static gboolean my_application_local_command_line(GApplication* application,
                                                  gchar*** arguments,
                                                  int* exit_status) {
  MyApplication* self = MY_APPLICATION(application);
  // Strip out the first argument as it is the binary name.
  self->dart_entrypoint_arguments = g_strdupv(*arguments + 1);

  g_autoptr(GError) error = nullptr;
  if (!g_application_register(application, nullptr, &error)) {
    g_warning("Failed to register: %s", error->message);
    *exit_status = 1;
    return TRUE;
  }

  g_application_activate(application);
  *exit_status = 0;

  return TRUE;
}

// Implements GApplication::startup.
static void my_application_startup(GApplication* application) {
  // MyApplication* self = MY_APPLICATION(object);

  // Perform any actions required at application startup.

  G_APPLICATION_CLASS(my_application_parent_class)->startup(application);
}

// Implements GApplication::shutdown.
static void my_application_shutdown(GApplication* application) {
  // MyApplication* self = MY_APPLICATION(object);

  // Perform any actions required at application shutdown.

  G_APPLICATION_CLASS(my_application_parent_class)->shutdown(application);
}

// Implements GObject::dispose.
static void my_application_dispose(GObject* object) {
  MyApplication* self = MY_APPLICATION(object);
  g_clear_object(&self->screen_security_channel);
  g_clear_pointer(&self->dart_entrypoint_arguments, g_strfreev);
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
  // Set the program name to the application ID, which helps various systems
  // like GTK and desktop environments map this running application to its
  // corresponding .desktop file. This ensures better integration by allowing
  // the application to be recognized beyond its binary name.
  g_set_prgname(APPLICATION_ID);

  return MY_APPLICATION(g_object_new(my_application_get_type(),
                                     "application-id", APPLICATION_ID, "flags",
                                     G_APPLICATION_NON_UNIQUE, nullptr));
}
