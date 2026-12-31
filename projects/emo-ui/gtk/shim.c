// shim.c — the GTK 4 vocabulary `ui_gtk.emo` declares.
//
// Every verb is one C symbol. GTK is already C, so this file is thinner
// than the AppKit shim: three things still need it — the "clicked" and
// "changed" signal handlers, because `g_signal_connect` takes a function
// pointer Emo cannot produce, and the sink's function-pointer pair,
// which the compiler expands from the `ui.Events` interface (`CHECK.md`).
// The layout, the tree walk, and the event loop are Emo side.
//
// Frames are placed from the window's top-left, the same origin the box
// model in `box.emo` measures from, and GtkFixed's own origin, so
// `ui_place` applies x and y unchanged.
//
// A frame keeps the widgets the diff continues — `ui_place` moves a
// widget already on the canvas — and `ui_set_text` and `ui_remove` are
// the two verbs a kept frame needs beside it. A kept field's text is
// written back only where it differs from the model's, and the write is
// flagged so the "changed" signal it fires is not delivered as typing.
//
//   EMO_GUI_AUTOTEST=1 ./app    runs the script's steps in order, a
//                               tag clicked and `tag=text` typed into
//                               the field carrying the tag, then quits
//                               — the corpus gate runs with no one at
//                               the keyboard

#include <gtk/gtk.h>

#include <stdlib.h>
#include <string.h>

// The compiler's own declarations for every foreign def above. A
// signature that drifts on either side now fails at cc time.
#include "emo_defs.h"

static GtkWidget *g_window = NULL;
static GtkWidget *g_canvas = NULL;
// The size the window was made with. GTK answers 0 from
// gtk_widget_get_width until the window manager allocates the window —
// which on a headless run is not before the first paint — so the
// window's facts fall back to the requested size until there is one.
static int g_requested_w = 0;
static int g_requested_h = 0;
static GMainLoop *g_loop = NULL;

// The widgets this process made. A frame keeps the widgets the diff
// continues, and the number is how a gate sees it: EMO_GUI_COUNT names a
// file the autotest writes it to as the run leaves — never one of the
// program's own streams, whose bytes are the program's.
static int g_made = 0;

typedef void (*emo_sink_fn)(int64_t tag, const char *text, int64_t key,
                            void *userdata);
static emo_sink_fn g_sink = NULL;
static void *g_sink_data = NULL;

// The pointer sink (step 97): the second single-method interface.
typedef void (*emo_point_fn)(int64_t tag, int64_t code, double x, double y,
                             double dx, double dy, void *userdata);
static emo_point_fn g_point = NULL;
static void *g_point_data = NULL;

// Set while `ui_set_text` writes a field's text programmatically, so
// the "changed" signal the write fires is not delivered as typing.
static int g_setting_text = 0;

static int g_autotest_requested = 0;
static gboolean emo_autotest_tick(gpointer data);
static void emo_entry_changed(GtkEditable *editable, gpointer user_data);
static gboolean emo_entry_key(GtkEventControllerKey *controller,
                              guint keyval, guint keycode,
                              GdkModifierType state, gpointer user_data);

// The tag table is the tree itself: a control carries whatever tag the
// last frame gave it, so a button is whichever canvas button carries
// the tag now. Only the widgets `ui_connect` tags carry the datum — a
// label never does, and an unset datum reads as 0, so a click for tag 0
// must not resolve to one.
static GtkWidget *emo_button_with_tag(int64_t tag) {
  for (GtkWidget *w = gtk_widget_get_first_child(g_canvas); w != NULL;
       w = gtk_widget_get_next_sibling(w)) {
    if (GTK_IS_BUTTON(w) &&
        (int64_t)(intptr_t)g_object_get_data(G_OBJECT(w), "emo-tag") == tag) {
      return w;
    }
  }
  return NULL;
}

// The field carrying a tag, for the script's typed steps: whichever
// canvas entry carries it now.
static GtkWidget *emo_entry_with_tag(int64_t tag) {
  for (GtkWidget *w = gtk_widget_get_first_child(g_canvas); w != NULL;
       w = gtk_widget_get_next_sibling(w)) {
    if (GTK_IS_ENTRY(w) &&
        (int64_t)(intptr_t)g_object_get_data(G_OBJECT(w), "emo-tag") == tag) {
      return w;
    }
  }
  return NULL;
}

// Closing the window ends the run, the way the AppKit shim terminates
// after its last window closes.
static gboolean emo_close_request(GtkWindow *window, gpointer data) {
  (void)window;
  (void)data;
  if (g_loop != NULL) {
    g_main_loop_quit(g_loop);
  }
  return FALSE;
}

// ---- The ten verbs -----------------------------------------------------

int64_t ui_window_make(const char *title, double w, double h) {
  // The count's file is emptied with the window, so a run that never
  // reaches its end leaves none of a run before's.
  const char *count_path = getenv("EMO_GUI_COUNT");
  if (count_path != NULL) {
    FILE *count = fopen(count_path, "w");
    if (count != NULL) {
      fclose(count);
    }
  }
  gtk_init();
  g_window = gtk_window_new();
  gtk_window_set_title(GTK_WINDOW(g_window), title);
  gtk_window_set_default_size(GTK_WINDOW(g_window), (int)w, (int)h);
  g_requested_w = (int)w;
  g_requested_h = (int)h;
  g_canvas = gtk_fixed_new();
  gtk_window_set_child(GTK_WINDOW(g_window), g_canvas);
  g_signal_connect(G_OBJECT(g_window), "close-request",
                   G_CALLBACK(emo_close_request), NULL);
  return (int64_t)(intptr_t)g_window;
}

int64_t ui_label_make(const char *text) {
  g_made++;
  GtkWidget *label = gtk_label_new(text);
  gtk_label_set_xalign(GTK_LABEL(label), 0.0);
  return (int64_t)(intptr_t)label;
}

int64_t ui_button_make(const char *text) {
  g_made++;
  return (int64_t)(intptr_t)gtk_button_new_with_label(text);
}

// An editable field. The initial text is set before `ui_run` stores the
// sink, so the "changed" signal the write fires delivers to no one; a
// later write is the flagged one in `ui_set_text`.
int64_t ui_entry_make(const char *text) {
  g_made++;
  GtkWidget *entry = gtk_entry_new();
  gtk_editable_set_text(GTK_EDITABLE(entry), text);
  g_signal_connect(G_OBJECT(entry), "changed",
                   G_CALLBACK(emo_entry_changed), NULL);
  GtkEventControllerKey *keys = gtk_event_controller_key_new();
  g_signal_connect(G_OBJECT(keys), "key-pressed",
                   G_CALLBACK(emo_entry_key), NULL);
  gtk_widget_add_controller(GTK_WIDGET(entry), GTK_EVENT_CONTROLLER(keys));
  return (int64_t)(intptr_t)entry;
}

// ---- The canvas (step 96) ---------------------------------------------
//
// A canvas node is a drawing area over a cairo image surface. The verbs
// draw into the surface; the area's draw function blits it, and
// `ui_canvas_flush` queues the redraw. Cairo's surface origin is already
// the top-left, the origin `box.emo` measures from.

static void emo_canvas_draw(GtkDrawingArea *area, cairo_t *cr, int width,
                            int height, gpointer data) {
  (void)width;
  (void)height;
  (void)data;
  cairo_surface_t *surface = g_object_get_data(G_OBJECT(area), "emo-surface");
  if (surface != NULL) {
    cairo_set_source_surface(cr, surface, 0, 0);
    cairo_paint(cr);
  }
}

static void emo_rgba(cairo_t *cr, int64_t r, int64_t g, int64_t b,
                     int64_t a) {
  cairo_set_source_rgba(cr, (double)(r & 255) / 255.0,
                        (double)(g & 255) / 255.0,
                        (double)(b & 255) / 255.0,
                        (double)(a & 255) / 255.0);
}

// The tag a canvas delivers its pointer events on (step 97), carried on
// the widget.
void ui_canvas_tag(int64_t child, int64_t tag) {
  GtkWidget *widget = (GtkWidget *)(intptr_t)child;
  g_object_set_data(G_OBJECT(widget), "emo-tag", (gpointer)(intptr_t)tag);
}

// One pointer event from a controller. GTK's child coordinates are
// already the canvas's top-left origin, so no flip is needed; the
// modifiers are the GDK masks mapped onto the core's four bits.
static void emo_point_emit(GtkWidget *widget, GtkEventController *ctrl,
                           int64_t kind, double x, double y, double dx,
                           double dy) {
  if (g_point == NULL) {
    return;
  }
  int64_t tag =
      (int64_t)(intptr_t)g_object_get_data(G_OBJECT(widget), "emo-tag");
  if (tag < 0) {
    return;
  }
  GdkModifierType state = 0;
  GdkEvent *event = gtk_event_controller_get_current_event(ctrl);
  if (event != NULL) {
    state = gdk_event_get_modifier_state(event);
  }
  int64_t mods = 0;
  if (state & GDK_SHIFT_MASK) mods |= 1;
  if (state & GDK_CONTROL_MASK) mods |= 2;
  if (state & GDK_ALT_MASK) mods |= 4;
  if (state & GDK_SUPER_MASK) mods |= 8;
  g_point(tag, (mods << 8) | kind, x, y, dx, dy, g_point_data);
}

static void emo_canvas_motion(GtkEventControllerMotion *ctrl, double x,
                              double y, gpointer data) {
  emo_point_emit(GTK_WIDGET(data), GTK_EVENT_CONTROLLER(ctrl), 1, x, y, 0.0,
                 0.0);
}

static void emo_canvas_enter(GtkEventControllerMotion *ctrl, double x,
                             double y, gpointer data) {
  emo_point_emit(GTK_WIDGET(data), GTK_EVENT_CONTROLLER(ctrl), 5, x, y, 0.0,
                 0.0);
}

static void emo_canvas_leave(GtkEventControllerMotion *ctrl, gpointer data) {
  emo_point_emit(GTK_WIDGET(data), GTK_EVENT_CONTROLLER(ctrl), 6, 0.0, 0.0,
                 0.0, 0.0);
}

static void emo_canvas_pressed(GtkGestureClick *gesture, int n_press, double x,
                               double y, gpointer data) {
  (void)n_press;
  emo_point_emit(GTK_WIDGET(data), GTK_EVENT_CONTROLLER(gesture), 2, x, y,
                 0.0, 0.0);
}

static void emo_canvas_released(GtkGestureClick *gesture, int n_press,
                                double x, double y, gpointer data) {
  (void)n_press;
  emo_point_emit(GTK_WIDGET(data), GTK_EVENT_CONTROLLER(gesture), 3, x, y,
                 0.0, 0.0);
}

// A wheel's deltas are the event's; the position is 0,0 — the surface
// under the pointer is the same canvas, and a zoom reads the delta.
static gboolean emo_canvas_scroll(GtkEventControllerScroll *ctrl, double dx,
                                  double dy, gpointer data) {
  emo_point_emit(GTK_WIDGET(data), GTK_EVENT_CONTROLLER(ctrl), 4, 0.0, 0.0,
                 dx, dy);
  return FALSE;
}

int64_t ui_canvas_make(double w, double h) {
  g_made++;
  int pw = (int)w;
  int ph = (int)h;
  if (pw < 1) pw = 1;
  if (ph < 1) ph = 1;
  GtkWidget *area = gtk_drawing_area_new();
  gtk_widget_set_size_request(area, pw, ph);
  cairo_surface_t *surface =
      cairo_image_surface_create(CAIRO_FORMAT_ARGB32, pw, ph);
  g_object_set_data_full(G_OBJECT(area), "emo-surface", surface,
                         (GDestroyNotify)cairo_surface_destroy);
  gtk_drawing_area_set_draw_func(GTK_DRAWING_AREA(area), emo_canvas_draw, NULL,
                                 NULL);
  g_object_set_data(G_OBJECT(area), "emo-tag", (gpointer)(intptr_t)-1);
  GtkEventController *motion = gtk_event_controller_motion_new();
  g_signal_connect(motion, "motion", G_CALLBACK(emo_canvas_motion), area);
  g_signal_connect(motion, "enter", G_CALLBACK(emo_canvas_enter), area);
  g_signal_connect(motion, "leave", G_CALLBACK(emo_canvas_leave), area);
  gtk_widget_add_controller(area, motion);
  GtkGesture *click = gtk_gesture_click_new();
  g_signal_connect(click, "pressed", G_CALLBACK(emo_canvas_pressed), area);
  g_signal_connect(click, "released", G_CALLBACK(emo_canvas_released), area);
  gtk_widget_add_controller(area, GTK_EVENT_CONTROLLER(click));
  GtkEventController *scroll = gtk_event_controller_scroll_new(
      GTK_EVENT_CONTROLLER_SCROLL_BOTH_AXES);
  g_signal_connect(scroll, "scroll", G_CALLBACK(emo_canvas_scroll), area);
  gtk_widget_add_controller(area, scroll);
  return (int64_t)(intptr_t)area;
}

void ui_canvas_clear(int64_t child) {
  GtkWidget *widget = (GtkWidget *)(intptr_t)child;
  cairo_surface_t *surface = g_object_get_data(G_OBJECT(widget), "emo-surface");
  cairo_t *cr = cairo_create(surface);
  cairo_save(cr);
  cairo_set_operator(cr, CAIRO_OPERATOR_CLEAR);
  cairo_paint(cr);
  cairo_restore(cr);
  cairo_destroy(cr);
}

void ui_canvas_rect(int64_t child, double x, double y, double w, double h,
                    int64_t r, int64_t g, int64_t b, int64_t a) {
  GtkWidget *widget = (GtkWidget *)(intptr_t)child;
  cairo_surface_t *surface = g_object_get_data(G_OBJECT(widget), "emo-surface");
  cairo_t *cr = cairo_create(surface);
  emo_rgba(cr, r, g, b, a);
  cairo_rectangle(cr, x, y, w, h);
  cairo_fill(cr);
  cairo_destroy(cr);
}

void ui_canvas_line(int64_t child, double x1, double y1, double x2, double y2,
                    double width, int64_t r, int64_t g, int64_t b,
                    int64_t a) {
  GtkWidget *widget = (GtkWidget *)(intptr_t)child;
  cairo_surface_t *surface = g_object_get_data(G_OBJECT(widget), "emo-surface");
  cairo_t *cr = cairo_create(surface);
  emo_rgba(cr, r, g, b, a);
  cairo_set_line_width(cr, width);
  cairo_move_to(cr, x1, y1);
  cairo_line_to(cr, x2, y2);
  cairo_stroke(cr);
  cairo_destroy(cr);
}

// The pen is the baseline, which is the current point cairo's text takes;
// the anchor moves it sideways by the measured width.
void ui_canvas_text(int64_t child, double x, double y, const char *body,
                    double size, int64_t anchor, int64_t weight, int64_t r,
                    int64_t g, int64_t b, int64_t a) {
  GtkWidget *widget = (GtkWidget *)(intptr_t)child;
  cairo_surface_t *surface = g_object_get_data(G_OBJECT(widget), "emo-surface");
  cairo_t *cr = cairo_create(surface);
  emo_rgba(cr, r, g, b, a);
  cairo_select_font_face(cr, "sans-serif", CAIRO_FONT_SLANT_NORMAL,
                         weight == 1 ? CAIRO_FONT_WEIGHT_BOLD
                                     : CAIRO_FONT_WEIGHT_NORMAL);
  cairo_set_font_size(cr, size);
  cairo_text_extents_t extents;
  cairo_text_extents(cr, body, &extents);
  double ox = x;
  if (anchor == 1) ox -= extents.width / 2.0;
  if (anchor == 2) ox -= extents.width;
  cairo_move_to(cr, ox, y);
  cairo_show_text(cr, body);
  cairo_destroy(cr);
}

void ui_canvas_flush(int64_t child) {
  GtkWidget *widget = (GtkWidget *)(intptr_t)child;
  gtk_widget_queue_draw(widget);
}

// The application's focus decision (step 98): the field takes the
// keyboard, and its caret is placed after.
void ui_focus(int64_t child) {
  GtkWidget *widget = (GtkWidget *)(intptr_t)child;
  gtk_widget_grab_focus(widget);
}

void ui_set_selection(int64_t child, int64_t caret) {
  GtkWidget *widget = (GtkWidget *)(intptr_t)child;
  if (!GTK_IS_ENTRY(widget)) {
    return;
  }
  const char *text = gtk_editable_get_text(GTK_EDITABLE(widget));
  int len = (int)strlen(text);
  int at = caret < 0 ? 0 : (int)caret;
  if (at > len) {
    at = len;
  }
  gtk_editable_select_region(GTK_EDITABLE(widget), at, at);
}

// Place a widget at a frame: one already on the canvas moves, and a new
// one is put there.
void ui_place(int64_t child, double x, double y, double w, double h) {
  GtkWidget *widget = (GtkWidget *)(intptr_t)child;
  gtk_widget_set_size_request(widget, (int)w, (int)h);
  if (gtk_widget_get_parent(widget) == g_canvas) {
    gtk_fixed_move(GTK_FIXED(g_canvas), widget, (int)x, (int)y);
  } else {
    gtk_fixed_put(GTK_FIXED(g_canvas), widget, (int)x, (int)y);
  }
}

// A kept widget shows the frame's text: a button's label, a label's
// own, and a field's only where it differs from the model's — the
// keystrokes typed since the last frame stay. The write is flagged, so
// the "changed" signal it fires is not delivered as typing.
void ui_set_text(int64_t child, const char *text) {
  GtkWidget *widget = (GtkWidget *)(intptr_t)child;
  if (GTK_IS_BUTTON(widget)) {
    gtk_button_set_label(GTK_BUTTON(widget), text);
  } else if (GTK_IS_ENTRY(widget)) {
    const char *current = gtk_editable_get_text(GTK_EDITABLE(widget));
    if (g_strcmp0(current, text) == 0) {
      return;
    }
    g_setting_text = 1;
    gtk_editable_set_text(GTK_EDITABLE(widget), text);
    g_setting_text = 0;
  } else {
    gtk_label_set_text(GTK_LABEL(widget), text);
  }
}

// A widget no frame keeps leaves the canvas, unparented rather than
// hidden, and nothing else is touched: that is what lets the others keep
// their state.
void ui_remove(int64_t child) {
  gtk_fixed_remove(GTK_FIXED(g_canvas), (GtkWidget *)(intptr_t)child);
}

static void emo_clicked(GtkButton *button, gpointer user_data) {
  (void)user_data;
  if (g_sink != NULL) {
    // The tag is read as the click lands, so a kept button can take a
    // new one between frames. A click carries no text and no key.
    g_sink(
        (int64_t)(intptr_t)g_object_get_data(G_OBJECT(button), "emo-tag"), "",
        0, g_sink_data);
  }
}

// A field's typed text: the tag is whatever the frame gave the entry
// last, and the text is the entry's own. A programmatic write arrives
// flagged and delivers to no one.
static void emo_entry_changed(GtkEditable *editable, gpointer user_data) {
  (void)user_data;
  if (g_sink != NULL && !g_setting_text) {
    g_sink(
        (int64_t)(intptr_t)g_object_get_data(G_OBJECT(GTK_WIDGET(editable)),
                                             "emo-tag"),
        gtk_editable_get_text(editable), 0, g_sink_data);
  }
}

// The keys a field hands the application: Enter and Escape, the two the
// toolkit does not consume as editing. Every other key propagates — the
// controller returns FALSE and the entry edits itself, arriving as the
// "changed" signal's text instead.
static gboolean emo_entry_key(GtkEventControllerKey *controller,
                              guint keyval, guint keycode,
                              GdkModifierType state, gpointer user_data) {
  (void)controller;
  (void)keycode;
  (void)state;
  (void)user_data;
  GtkWidget *entry = gtk_event_controller_get_widget(
      GTK_EVENT_CONTROLLER(controller));
  int64_t key = 0;
  if (keyval == GDK_KEY_Return || keyval == GDK_KEY_KP_Enter) {
    key = 10;
  } else if (keyval == GDK_KEY_Escape) {
    key = 27;
  } else if (keyval == GDK_KEY_Tab || keyval == GDK_KEY_KP_Tab) {
    // The application's focus move (step 98): consumed, so GTK's own
    // traversal never moves it twice.
    key = 9;
  } else if (keyval == GDK_KEY_ISO_Left_Tab) {
    key = 1017;
  } else {
    return FALSE;
  }
  if (g_sink != NULL) {
    g_sink(
        (int64_t)(intptr_t)g_object_get_data(G_OBJECT(entry), "emo-tag"), "",
        key, g_sink_data);
  }
  return TRUE;
}

// A control's tag is whatever the frame gave it last. A button's click
// handler is connected once: the verb runs again for a kept button
// whose event changed, and a second handler would deliver one click
// twice. A field's "changed" handler is connected at `ui_entry_make`.
void ui_connect(int64_t child, int64_t tag) {
  GtkWidget *widget = (GtkWidget *)(intptr_t)child;
  g_object_set_data(G_OBJECT(widget), "emo-tag", (gpointer)(intptr_t)tag);
  if (GTK_IS_BUTTON(widget) &&
      g_object_get_data(G_OBJECT(widget), "emo-connected") == NULL) {
    g_object_set_data(G_OBJECT(widget), "emo-connected", GINT_TO_POINTER(1));
    g_signal_connect(G_OBJECT(widget), "clicked", G_CALLBACK(emo_clicked),
                     NULL);
  }
}

int64_t ui_root(void) { return (int64_t)(intptr_t)g_canvas; }

// ---- The look (step 100) ------------------------------------------------
//
// A widget's ink, fill, type and border. The colour crosses as four
// channels in the packed word's order (alpha in the top byte), the same the
// canvas verbs take. GTK 4 styles a widget through CSS, so each call records
// that widget's declarations in one display-wide provider — the widget is
// reached by a class unique to it — and reloads the sheet. One provider for
// the whole window means a widget's later call rewrites its own rule and
// leaves its neighbours' alone, and the sheet is the same bytes on every
// run because the classes are handed out in frame order.

static GtkCssProvider *g_look_css = NULL;
// class -> (property -> value), the widget's current declarations. A
// frame restyles its widgets every frame, so a row that accumulated
// would grow without end — and one truncated past the snprintf's buffer
// would leave a half rgba() behind, which the parser refuses on every
// later reload. A property's new value replaces its old one, so the row
// is the widget's current declarations and no longer.
static GHashTable *g_look_rules = NULL;

// Each widget needs a class unique to itself for the sheet to reach one node.
// A static counter names them, and the class is added once.
static void emo_name_widget(GtkWidget *widget) {
  if (g_object_get_data(G_OBJECT(widget), "emo-class") == NULL) {
    static int next = 0;
    next++;
    char name[32];
    snprintf(name, sizeof(name), "emo-w%d", next);
    gtk_widget_add_css_class(widget, name);
    g_object_set_data_full(G_OBJECT(widget), "emo-class", g_strdup(name),
                           g_free);
  }
}

// The rules table's per-class value: a (prop -> value) table, freed with
// its strings.
static GHashTable *emo_props_new(void) {
  return g_hash_table_new_full(g_str_hash, g_str_equal, g_free, g_free);
}

static void emo_sheet_rebuild(void) {
  GString *sheet = g_string_new("");
  GList *keys = g_hash_table_get_keys(g_look_rules);
  for (GList *k = keys; k != NULL; k = k->next) {
    const char *cls = (const char *)k->data;
    GHashTable *props =
        (GHashTable *)g_hash_table_lookup(g_look_rules, cls);
    g_string_append_printf(sheet, ".%s {", cls);
    GList *ps = g_hash_table_get_keys(props);
    for (GList *p = ps; p != NULL; p = p->next) {
      const char *prop = (const char *)p->data;
      const char *value = (const char *)g_hash_table_lookup(props, prop);
      g_string_append_printf(sheet, " %s: %s;", prop, value);
    }
    g_list_free(ps);
    g_string_append(sheet, " }\n");
  }
  g_list_free(keys);
  gtk_css_provider_load_from_string(g_look_css, sheet->str);
  g_string_free(sheet, TRUE);
}

// A widget's declarations, kept under its class as one property per
// call: a call replaces its property's value and the sheet is rebuilt.
static void emo_style_set(GtkWidget *widget, const char *prop,
                          const char *value) {
  if (g_look_css == NULL) {
    g_look_css = gtk_css_provider_new();
    gtk_style_context_add_provider_for_display(
        gtk_widget_get_display(widget), GTK_STYLE_PROVIDER(g_look_css),
        GTK_STYLE_PROVIDER_PRIORITY_USER);
  }
  if (g_look_rules == NULL) {
    g_look_rules = g_hash_table_new_full(g_str_hash, g_str_equal, g_free,
        (GDestroyNotify)g_hash_table_destroy);
  }
  emo_name_widget(widget);
  const char *cls = (const char *)g_object_get_data(G_OBJECT(widget),
                                                    "emo-class");
  GHashTable *props = (GHashTable *)g_hash_table_lookup(g_look_rules, cls);
  if (props == NULL) {
    props = emo_props_new();
    g_hash_table_replace(g_look_rules, g_strdup(cls), props);
  }
  g_hash_table_replace(props, g_strdup(prop), g_strdup(value));
  emo_sheet_rebuild();
}

// A property leaves the widget's rule when the style stops asking for it
// (a gradient replaced by a flat fill, and the other way round).
static void emo_style_clear(GtkWidget *widget, const char *prop) {
  if (g_look_rules == NULL) {
    return;
  }
  const char *cls = (const char *)g_object_get_data(G_OBJECT(widget),
                                                    "emo-class");
  if (cls == NULL) {
    return;
  }
  GHashTable *props = (GHashTable *)g_hash_table_lookup(g_look_rules, cls);
  if (props == NULL) {
    return;
  }
  if (g_hash_table_remove(props, prop)) {
    emo_sheet_rebuild();
  }
}

void ui_set_color(int64_t child, int64_t r, int64_t g, int64_t b, int64_t a) {
  GtkWidget *widget = (GtkWidget *)(intptr_t)child;
  char value[128];
  snprintf(value, sizeof(value), "rgba(%d, %d, %d, %.3f)", (int)(r & 255),
           (int)(g & 255), (int)(b & 255), (double)(a & 255) / 255.0);
  emo_style_set(widget, "color", value);
}

void ui_set_fill(int64_t child, int64_t r, int64_t g, int64_t b, int64_t a) {
  GtkWidget *widget = (GtkWidget *)(intptr_t)child;
  char value[128];
  snprintf(value, sizeof(value), "rgba(%d, %d, %d, %.3f)", (int)(r & 255),
           (int)(g & 255), (int)(b & 255), (double)(a & 255) / 255.0);
  emo_style_clear(widget, "background-image");
  emo_style_set(widget, "background-color", value);
}

// A family and a size; size 0.0 keeps the widget's own. A bold weight is
// the CSS weight, so a family and a weight together still cross.
// A label's wrap mode (step 105): 0 clips one line, 1 wraps between
// words, 2 truncates the tail on one line.
void ui_set_wrap(int64_t child, int64_t mode) {
  GtkWidget *widget = (GtkWidget *)(intptr_t)child;
  if (widget == NULL || !GTK_IS_LABEL(widget)) {
    return;
  }
  GtkLabel *label = GTK_LABEL(widget);
  if (mode == 2) {
    gtk_label_set_wrap(label, FALSE);
    gtk_label_set_ellipsize(label, PANGO_ELLIPSIZE_END);
    gtk_label_set_lines(label, 1);
  } else if (mode == 1) {
    gtk_label_set_ellipsize(label, PANGO_ELLIPSIZE_NONE);
    gtk_label_set_wrap(label, TRUE);
    gtk_label_set_wrap_mode(label, PANGO_WRAP_WORD_CHAR);
    gtk_label_set_lines(label, -1);
  } else {
    gtk_label_set_wrap(label, FALSE);
    gtk_label_set_ellipsize(label, PANGO_ELLIPSIZE_NONE);
    gtk_label_set_lines(label, 1);
  }
}

void ui_set_font(int64_t child, const char *family_utf8, double size,
                 bool bold) {
  GtkWidget *widget = (GtkWidget *)(intptr_t)child;
  if (family_utf8 != NULL && family_utf8[0] != '\0') {
    char value[256];
    snprintf(value, sizeof(value), "\"%s\"", family_utf8);
    emo_style_set(widget, "font-family", value);
  }
  if (size > 0.0) {
    char value[64];
    snprintf(value, sizeof(value), "%.1fpx", size);
    emo_style_set(widget, "font-size", value);
  }
  if (bold) {
    emo_style_set(widget, "font-weight", "bold");
  }
}

// GTK 4 draws a CSS border inside the widget's box; a zero width removes it,
// and the colour's opaque channel is the CSS alpha.
void ui_set_border(int64_t child, double width, int64_t r, int64_t g,
                   int64_t b, int64_t a) {
  GtkWidget *widget = (GtkWidget *)(intptr_t)child;
  char value[192];
  if (width <= 0.0) {
    emo_style_set(widget, "border", "none");
  } else {
    snprintf(value, sizeof(value), "%.1fpx solid rgba(%d, %d, %d, %.3f)",
             width, (int)(r & 255), (int)(g & 255), (int)(b & 255),
             (double)(a & 255) / 255.0);
    emo_style_set(widget, "border", value);
  }
}

// ---- The rich look (step 108) ------------------------------------------
//
// The gradient is a CSS background image, the shadow a CSS box shadow,
// the italic face the CSS font style and the run's seat the widget's own
// horizontal alignment.

void ui_set_gradient(int64_t child, int64_t r0, int64_t g0, int64_t b0,
                     int64_t a0, int64_t r1, int64_t g1, int64_t b1,
                     int64_t a1, bool vertical) {
  GtkWidget *widget = (GtkWidget *)(intptr_t)child;
  char value[320];
  snprintf(value, sizeof(value),
           "linear-gradient(to %s, rgba(%d, %d, %d, %.3f), "
           "rgba(%d, %d, %d, %.3f))",
           vertical ? "bottom" : "right", (int)(r0 & 255), (int)(g0 & 255),
           (int)(b0 & 255), (double)(a0 & 255) / 255.0, (int)(r1 & 255),
           (int)(g1 & 255), (int)(b1 & 255), (double)(a1 & 255) / 255.0);
  emo_style_clear(widget, "background-color");
  emo_style_set(widget, "background-image", value);
}

void ui_set_italic(int64_t child, bool italic) {
  GtkWidget *widget = (GtkWidget *)(intptr_t)child;
  emo_style_set(widget, "font-style", italic ? "italic" : "normal");
}

void ui_set_shadow(int64_t child, int64_t r, int64_t g, int64_t b, int64_t a,
                   double radius, double dx, double dy) {
  GtkWidget *widget = (GtkWidget *)(intptr_t)child;
  char value[256];
  snprintf(value, sizeof(value),
           "%.1fpx %.1fpx %.1fpx rgba(%d, %d, %d, %.3f)", dx, dy, radius,
           (int)(r & 255), (int)(g & 255), (int)(b & 255),
           (double)(a & 255) / 255.0);
  emo_style_set(widget, "box-shadow", value);
}

void ui_set_text_align(int64_t child, int64_t mode) {
  GtkWidget *widget = (GtkWidget *)(intptr_t)child;
  float a = mode == 1 ? 0.5f : mode == 2 ? 1.0f : 0.0f;
  if (GTK_IS_LABEL(widget)) {
    gtk_label_set_xalign(GTK_LABEL(widget), a);
  } else if (GTK_IS_ENTRY(widget)) {
    gtk_editable_set_alignment(GTK_EDITABLE(widget), a);
  } else if (GTK_IS_BUTTON(widget)) {
    GtkWidget *inner = gtk_button_get_child(GTK_BUTTON(widget));
    if (inner != NULL && GTK_IS_LABEL(inner)) {
      gtk_label_set_xalign(GTK_LABEL(inner), a);
    }
  }
}

// ---- The clock (step 99) ------------------------------------------------
//
// The loop hands its subscription set to `ui_clock_clear` plus one verb
// per subscription. Each verb adds a `g_timeout_add` source to the GLib
// main context, so a tick fires on the toolkit's own loop. A delivery is
// the same sink pairing a click uses: the tag a frame registered, an
// empty text and no key — the loop's `update` sees a tick as it sees a
// click.
//
// A source's tag and whether it repeats ride one small struct; a
// repeating source answers `G_SOURCE_CONTINUE`, a one-shot
// `G_SOURCE_REMOVE` so it fires once. `schedule` replaces the set whole,
// and `ui_clock_clear` removes every source the old set named and frees
// its struct.

typedef struct {
  int64_t tag;
  gboolean repeats;
  guint id;
} emo_clock_source;

static GArray *g_clock_sources = NULL;

static gboolean emo_clock_fire(gpointer data) {
  emo_clock_source *src = (emo_clock_source *)data;
  // The delivery reschedules, and `ui_clock_clear` frees this struct; its
  // fields are read before the sink runs, and nothing after it touches
  // `src`. A removed-but-dispatching source is GLib's own case: the
  // dispatch finishes, then the source is destroyed.
  int64_t tag = src->tag;
  gboolean repeats = src->repeats;
  if (g_sink != NULL) {
    g_sink(tag, "", 0, g_sink_data);
  }
  return repeats ? G_SOURCE_CONTINUE : G_SOURCE_REMOVE;
}

static void emo_clock_add(int64_t tag, guint ms, gboolean repeats) {
  if (g_clock_sources == NULL) {
    g_clock_sources = g_array_new(FALSE, FALSE, sizeof(emo_clock_source *));
  }
  emo_clock_source *src = g_new0(emo_clock_source, 1);
  src->tag = tag;
  src->repeats = repeats;
  src->id = g_timeout_add(ms, emo_clock_fire, src);
  g_array_append_val(g_clock_sources, src);
}

void ui_clock_clear(void) {
  if (g_clock_sources == NULL) {
    return;
  }
  for (guint i = 0; i < g_clock_sources->len; i++) {
    emo_clock_source *src =
        g_array_index(g_clock_sources, emo_clock_source *, i);
    // A one-shot that already fired removed itself; its id is 0.
    if (src->id != 0) {
      g_source_remove(src->id);
    }
    g_free(src);
  }
  g_array_set_size(g_clock_sources, 0);
}

// A recurring timer: the tag every `ms`.
void ui_clock_timer(int64_t tag, int64_t ms) {
  emo_clock_add(tag, (guint)ms, TRUE);
}

// A one-shot: the tag once, after `ms`.
void ui_clock_after(int64_t tag, int64_t ms) {
  emo_clock_add(tag, (guint)ms, FALSE);
}

// A frame at the display's cadence: GTK 4 has no
// `requestAnimationFrame`, and a 60 Hz source is what an animation
// schedules between turns.
void ui_clock_frame(int64_t tag) { emo_clock_add(tag, 16, TRUE); }

// ---- The window's facts and gestures (step 104) -------------------------

double ui_window_width(void) {
  int w = g_window != NULL ? gtk_widget_get_width(g_window) : 0;
  if (w <= 0) {
    w = g_requested_w;
  }
  return (double)w;
}

double ui_window_height(void) {
  int h = g_window != NULL ? gtk_widget_get_height(g_window) : 0;
  if (h <= 0) {
    h = g_requested_h;
  }
  return (double)h;
}

// The resize tag the model's `on_resize` named, or -1. GTK 4's window has
// no size-changed signal, so a tick callback compares the widget's size
// with the last one it saw and delivers through the same sink a click
// uses.
static int64_t g_resize_tag = -1;

static gboolean emo_resize_tick(GtkWidget *widget, GdkFrameClock *clock,
                                gpointer data) {
  static int last_w = -1;
  static int last_h = -1;
  int w = gtk_widget_get_width(widget);
  int h = gtk_widget_get_height(widget);
  if (w != last_w || h != last_h) {
    last_w = w;
    last_h = h;
    if (g_resize_tag >= 0 && g_sink != NULL) {
      g_sink(g_resize_tag, "", 0, g_sink_data);
    }
  }
  return G_SOURCE_CONTINUE;
}

void ui_watch_resize(int64_t tag) {
  g_resize_tag = tag;
  static gboolean installed = FALSE;
  if (installed || g_window == NULL) {
    return;
  }
  installed = TRUE;
  gtk_widget_add_tick_callback(g_window, emo_resize_tick, NULL, NULL);
}

// The window's wheel (step 104): a scroll controller on the window sees
// every wheel event with the window point. The backend hit-tests its
// viewport regions and delivers the pointer itself.
typedef void (*emo_scroll_fn)(double x, double y, double dx, double dy,
                              void *userdata);
static emo_scroll_fn g_scroll = NULL;
static void *g_scroll_data = NULL;

static gboolean emo_window_scroll(GtkEventControllerScroll *ctrl, double dx,
                                  double dy, gpointer data) {
  if (g_scroll != NULL) {
    double x = 0.0;
    double y = 0.0;
    GdkEvent *event = gtk_event_controller_get_current_event(
        GTK_EVENT_CONTROLLER(ctrl));
    if (event != NULL) {
      gdk_event_get_position(event, &x, &y);
    }
    g_scroll(x, y, dx, dy, g_scroll_data);
  }
  return GDK_EVENT_PROPAGATE;
}

void ui_watch_scroll(emo_scroll_fn cb, void *data) {
  g_scroll = cb;
  g_scroll_data = data;
  static gboolean installed = FALSE;
  if (installed || g_window == NULL) {
    return;
  }
  installed = TRUE;
  GtkEventController *scroll = gtk_event_controller_scroll_new(
      GTK_EVENT_CONTROLLER_SCROLL_BOTH_AXES);
  g_signal_connect(scroll, "scroll", G_CALLBACK(emo_window_scroll), NULL);
  gtk_widget_add_controller(g_window, scroll);
}

// ---- The event loop -----------------------------------------------------

void ui_run(void (*events_cb)(int64_t __p0, const char *__p1, int64_t __p2,
                              void *userdata),
            void *events_data,
            void (*pointer_cb)(int64_t __p0, int64_t __p1, double __p2,
                               double __p3, double __p4, double __p5,
                               void *userdata),
            void *pointer_data) {
  g_sink = events_cb;
  g_sink_data = events_data;
  g_point = pointer_cb;
  g_point_data = pointer_data;
  g_loop = g_main_loop_new(NULL, FALSE);
  gtk_window_present(GTK_WINDOW(g_window));
  if (g_autotest_requested) {
    g_timeout_add(400, emo_autotest_tick, NULL);
  }
  g_main_loop_run(g_loop);
  g_main_loop_unref(g_loop);
  g_loop = NULL;
}

// ---- The self-driving script --------------------------------------------
//
// Steps run one per tick: a bare tag is a click on the control carrying
// it, `tag=text` types into the field carrying the tag — the text goes
// in through `gtk_editable_set_text` unflagged, so the "changed" signal
// delivers it exactly as a keystroke would — and `tag^key` presses a
// key on the field carrying the tag, the same delivery the key
// controller makes. The gate sets
// EMO_GUI_AUTOTEST and compares the application's stdout; a real run
// leaves the variable unset and `ui_autotest_arm` does nothing.

typedef struct {
  int64_t tag;
  char *text;
  int64_t key;
} emo_step;

static emo_step g_script[64];
static int g_script_len = 0;
static int g_script_pos = 0;

static gboolean emo_autotest_tick(gpointer data) {
  (void)data;
  if (g_script_pos < g_script_len) {
    emo_step step = g_script[g_script_pos++];
    if (step.text != NULL) {
      GtkWidget *entry = emo_entry_with_tag(step.tag);
      if (entry != NULL) {
        gtk_editable_set_text(GTK_EDITABLE(entry), step.text);
      }
    } else if (step.key != 0) {
      // The same delivery the key controller makes for a pressed key:
      // the tag the frame gave the field, the key as the number.
      GtkWidget *entry = emo_entry_with_tag(step.tag);
      if (entry != NULL && g_sink != NULL) {
        g_sink((int64_t)(intptr_t)g_object_get_data(G_OBJECT(entry),
                                                    "emo-tag"),
               "", step.key, g_sink_data);
      }
    } else {
      GtkWidget *button = emo_button_with_tag(step.tag);
      if (button != NULL) {
        g_signal_emit_by_name(G_OBJECT(button), "clicked");
      }
    }
    return G_SOURCE_CONTINUE;
  }
  const char *count_path = getenv("EMO_GUI_COUNT");
  if (count_path != NULL) {
    FILE *count = fopen(count_path, "w");
    if (count != NULL) {
      fprintf(count, "ui: made %d widgets\n", g_made);
      fclose(count);
    }
  }
  fflush(stdout);
  if (g_loop != NULL) {
    g_main_loop_quit(g_loop);
  }
  return G_SOURCE_REMOVE;
}

void ui_autotest_arm(const char *script) {
  if (getenv("EMO_GUI_AUTOTEST") == NULL) {
    return;
  }
  g_autotest_requested = 1;
  const char *p = script;
  while (*p != '\0' && g_script_len < 64) {
    char *end = NULL;
    long long v = strtoll(p, &end, 10);
    if (end == p) {
      break;
    }
    g_script[g_script_len].tag = (int64_t)v;
    g_script[g_script_len].text = NULL;
    g_script[g_script_len].key = 0;
    p = end;
    if (*p == '^') {
      p++;
      char *key_end = NULL;
      long long k = strtoll(p, &key_end, 10);
      if (key_end == p) {
        break;
      }
      g_script[g_script_len].key = (int64_t)k;
      p = key_end;
    } else if (*p == '=') {
      p++;
      const char *start = p;
      while (*p != '\0' && *p != ',') {
        p++;
      }
      size_t n = (size_t)(p - start);
      g_script[g_script_len].text = calloc(n + 1, 1);
      memcpy(g_script[g_script_len].text, start, n);
    }
    g_script_len++;
    if (*p == ',') {
      p++;
    }
  }
}
