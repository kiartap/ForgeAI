#include "my_application.h"

#include <flutter_linux/flutter_linux.h>
#include <unistd.h>
#include <cstdio>
#include <cstdlib>
#include <string>

#include "flutter/generated_plugin_registrant.h"

struct _MyApplication {
  GtkApplication parent_instance;
  char** dart_entrypoint_arguments;
};

G_DEFINE_TYPE(MyApplication, my_application, GTK_TYPE_APPLICATION)

// Called when first Flutter frame received.

// ── 窗口几何持久化 + 图标 ───────────────────────────────────────────
static std::string window_state_path() {
  const char* xdg = g_getenv("XDG_CONFIG_HOME");
  const char* home = g_getenv("HOME");
  std::string base;
  if (xdg && *xdg) {
    base = xdg;
  } else {
    base = std::string(home ? home : ".") + "/.config";
  }
  return base + "/ForgeAI/window.conf";
}

static void save_window_geometry(GtkWindow* window) {
  if (!window) return;
  int w = 0, h = 0, x = 0, y = 0;
  gtk_window_get_size(window, &w, &h);
  gtk_window_get_position(window, &x, &y);
  if (w < 400 || h < 300) return;  // 最小化/异常状态不写入
  std::string path = window_state_path();
  std::string dir = path.substr(0, path.find_last_of('/'));
  g_mkdir_with_parents(dir.c_str(), 0755);
  FILE* f = std::fopen(path.c_str(), "w");
  if (!f) return;
  GdkWindow* gw = gtk_widget_get_window(GTK_WIDGET(window));
  int maximized = (gw && (gdk_window_get_state(gw) & GDK_WINDOW_STATE_MAXIMIZED)) ? 1 : 0;
  std::fprintf(f, "x=%d\ny=%d\nw=%d\nh=%d\nmaximized=%d\n", x, y, w, h, maximized);
  std::fclose(f);
}

static void load_window_geometry(int* x, int* y, int* w, int* h, int* maximized) {
  *x = -1; *y = -1; *w = 1360; *h = 860; *maximized = 0;
  std::string path = window_state_path();
  g_autofree gchar* contents = nullptr;
  if (!g_file_get_contents(path.c_str(), &contents, nullptr, nullptr)) return;
  g_auto(GStrv) lines = g_strsplit(contents, "\n", -1);
  for (int i = 0; lines[i]; i++) {
    g_auto(GStrv) kv = g_strsplit(lines[i], "=", 2);
    if (!kv[0] || !kv[1]) continue;
    int v = atoi(kv[1]);
    if (g_strcmp0(kv[0], "x") == 0) *x = v;
    else if (g_strcmp0(kv[0], "y") == 0) *y = v;
    else if (g_strcmp0(kv[0], "w") == 0) *w = v;
    else if (g_strcmp0(kv[0], "h") == 0) *h = v;
    else if (g_strcmp0(kv[0], "maximized") == 0) *maximized = v;
  }
  if (*w < 980) *w = 980;
  if (*h < 640) *h = 640;
}

static gboolean on_window_delete(GtkWidget* widget, GdkEvent* event, gpointer data) {
  save_window_geometry(GTK_WINDOW(widget));
  return FALSE;
}

static guint g_pending_save = 0;

static gboolean save_geometry_timeout(gpointer data) {
  g_pending_save = 0;
  GtkWindow* window = GTK_WINDOW(data);
  if (gtk_widget_get_window(GTK_WIDGET(window))) {
    GdkWindowState state = gdk_window_get_state(gtk_widget_get_window(GTK_WIDGET(window)));
    if (!(state & (GDK_WINDOW_STATE_MAXIMIZED | GDK_WINDOW_STATE_ICONIFIED))) {
      save_window_geometry(window);
    }
  }
  g_object_unref(window);
  return G_SOURCE_REMOVE;
}

static gboolean on_configure(GtkWidget* widget, GdkEventConfigure* event, gpointer data) {
  if (g_pending_save) {
    g_source_remove(g_pending_save);
    g_pending_save = 0;
  }
  g_pending_save = g_timeout_add(700, save_geometry_timeout, g_object_ref(widget));
  return FALSE;
}

static void apply_app_icon(GtkWindow* window) {
  g_autofree gchar* exe = g_file_read_link("/proc/self/exe", nullptr);
  if (!exe) return;
  std::string dir(exe);
  size_t slash = dir.find_last_of('/');
  if (slash != std::string::npos) dir = dir.substr(0, slash);
  const char* rels[] = {
      "/data/flutter_assets/assets/icon/app_icon_128.png",
      "/../share/forgeai/data/flutter_assets/assets/icon/app_icon_128.png",
  };
  for (const char* rel : rels) {
    std::string p = dir + rel;
    if (!g_file_test(p.c_str(), G_FILE_TEST_EXISTS)) continue;
    g_autoptr(GError) err = nullptr;
    g_autoptr(GdkPixbuf) pix = gdk_pixbuf_new_from_file(p.c_str(), &err);
    if (pix) {
      gtk_window_set_icon(window, pix);
      return;
    }
  }
}


static void first_frame_cb(MyApplication* self, FlView* view) {
  gtk_widget_show(gtk_widget_get_toplevel(GTK_WIDGET(view)));
}

// Implements GApplication::activate.
static void my_application_activate(GApplication* application) {
  MyApplication* self = MY_APPLICATION(application);

  GtkWindow* window =
      GTK_WINDOW(gtk_application_window_new(GTK_APPLICATION(application)));
  int wx, wy, ww, wh, maximized;
  load_window_geometry(&wx, &wy, &ww, &wh, &maximized);
  gtk_window_set_default_size(window, ww, wh);
  if (wx >= 0 && wy >= 0) gtk_window_move(window, wx, wy);

  GdkGeometry hints;
  hints.min_width = 980;
  hints.min_height = 640;
  gtk_window_set_geometry_hints(window, nullptr, &hints, GDK_HINT_MIN_SIZE);
  apply_app_icon(window);
  g_signal_connect(window, "delete-event", G_CALLBACK(on_window_delete), nullptr);
  g_signal_connect(window, "configure-event", G_CALLBACK(on_configure), nullptr);
  if (maximized) gtk_window_maximize(window);

  // If you want to use a header bar, uncomment the following lines.
  // Header bars are commonly used in GNOME based desktop environments and
  // allow additional widgets to be added to the title bar.
  // See https://docs.gtk.org/gtk3/class.HeaderBar.html
  // GtkHeaderBar* header_bar = GTK_HEADER_BAR(gtk_header_bar_new());
  // gtk_widget_show(GTK_WIDGET(header_bar));
  // gtk_header_bar_set_show_close_button(header_bar, TRUE);
  // gtk_window_set_titlebar(window, GTK_WIDGET(header_bar));

  gtk_window_set_title(window, "ForgeAI");

  g_autoptr(FlDartProject) project = fl_dart_project_new();
  fl_dart_project_set_dart_entrypoint_arguments(
      project, self->dart_entrypoint_arguments);

  FlView* view = fl_view_new(project);
  GdkRGBA background_color;
  // Background defaults to black, override it here if necessary, e.g. #00000000
  // for transparent.
  gdk_rgba_parse(&background_color, "#FFFFFF");
  fl_view_set_background_color(view, &background_color);
  gtk_widget_show(GTK_WIDGET(view));
  gtk_container_add(GTK_CONTAINER(window), GTK_WIDGET(view));

  // Show the window when Flutter renders.
  // Requires the view to be realized so we can start rendering.
  g_signal_connect_swapped(view, "first-frame", G_CALLBACK(first_frame_cb),
                           self);
  gtk_widget_realize(GTK_WIDGET(view));

  fl_register_plugins(FL_PLUGIN_REGISTRY(view));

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
