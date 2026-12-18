// GTK 4 for the Linux front end (flags from pkg-config gtk4). Small inline wrappers take GtkWidget* everywhere, so
// the Swift side never needs GTK's cast macros, and route signals to Swift through one C callback type.
#include <gtk/gtk.h>

typedef void (*rl_fn)(void* ctx);

typedef struct {
	rl_fn fn;
	rl_fn release;
	void* ctx;
} rl_closure;

static void rl_closure_free(gpointer data, GClosure* closure)
{
	(void)closure;
	rl_closure* c = (rl_closure*)data;
	if (c->release != NULL)
		c->release(c->ctx);
	g_free(c);
}

static void rl_tramp1(gpointer a, gpointer data) { (void)a; rl_closure* c = (rl_closure*)data; c->fn(c->ctx); }
static void rl_tramp2(gpointer a, gpointer b, gpointer data) { (void)a; (void)b; rl_closure* c = (rl_closure*)data; c->fn(c->ctx); }
static gboolean rl_tramp1_false(gpointer a, gpointer data) { (void)a; rl_closure* c = (rl_closure*)data; c->fn(c->ctx); return FALSE; }

/// arity: user arguments of the signal besides the instance (0: clicked, activate, changed; 1: notify::x, row-selected).
/// returnsFalse: for gboolean signals such as close-request.
static inline gulong rl_connect(gpointer instance, const char* signal, int arity, int returnsFalse, rl_fn fn, rl_fn release, void* ctx)
{
	rl_closure* c = g_new0(rl_closure, 1);
	c->fn = fn;
	c->release = release;
	c->ctx = ctx;
	GCallback cb = returnsFalse ? G_CALLBACK(rl_tramp1_false) : (arity == 1 ? G_CALLBACK(rl_tramp2) : G_CALLBACK(rl_tramp1));
	return g_signal_connect_data(instance, signal, cb, c, rl_closure_free, (GConnectFlags)0);
}

static gboolean rl_timeout_tramp(gpointer data) { rl_closure* c = (rl_closure*)data; c->fn(c->ctx); return G_SOURCE_CONTINUE; }
static inline guint rl_timeout(guint ms, rl_fn fn, void* ctx)
{
	rl_closure* c = g_new0(rl_closure, 1);
	c->fn = fn;
	c->ctx = ctx;
	return g_timeout_add(ms, rl_timeout_tramp, c);
}

// Application and windows
static inline GtkApplication* rl_application_new(const char* id) { return gtk_application_new(id, (GApplicationFlags)0); }
static inline int rl_application_run(GtkApplication* app) { return g_application_run(G_APPLICATION(app), 0, NULL); }
static inline GtkWidget* rl_app_window_new(GtkApplication* app) { return gtk_application_window_new(app); }
static inline GtkWidget* rl_window_new(void) { return gtk_window_new(); }
static inline void rl_window_set_title(GtkWidget* w, const char* t) { gtk_window_set_title(GTK_WINDOW(w), t); }
static inline void rl_window_set_default_size(GtkWidget* w, int width, int height) { gtk_window_set_default_size(GTK_WINDOW(w), width, height); }
static inline void rl_window_set_child(GtkWidget* w, GtkWidget* child) { gtk_window_set_child(GTK_WINDOW(w), child); }
static inline void rl_window_set_titlebar(GtkWidget* w, GtkWidget* bar) { gtk_window_set_titlebar(GTK_WINDOW(w), bar); }
static inline void rl_window_present(GtkWidget* w) { gtk_window_present(GTK_WINDOW(w)); }
static inline void rl_window_set_transient_for(GtkWidget* w, GtkWidget* parent) { gtk_window_set_transient_for(GTK_WINDOW(w), GTK_WINDOW(parent)); }
static inline void rl_window_set_hide_on_close(GtkWidget* w) { gtk_window_set_hide_on_close(GTK_WINDOW(w), TRUE); }
static inline void rl_window_set_modal(GtkWidget* w) { gtk_window_set_modal(GTK_WINDOW(w), TRUE); }

// Containers
static inline GtkWidget* rl_box(int vertical, int spacing) { return gtk_box_new(vertical ? GTK_ORIENTATION_VERTICAL : GTK_ORIENTATION_HORIZONTAL, spacing); }
static inline void rl_box_append(GtkWidget* box, GtkWidget* child) { gtk_box_append(GTK_BOX(box), child); }
static inline void rl_box_remove(GtkWidget* box, GtkWidget* child) { gtk_box_remove(GTK_BOX(box), child); }
static inline GtkWidget* rl_grid(int rowSpacing, int columnSpacing)
{
	GtkWidget* g = gtk_grid_new();
	gtk_grid_set_row_spacing(GTK_GRID(g), rowSpacing);
	gtk_grid_set_column_spacing(GTK_GRID(g), columnSpacing);
	return g;
}
static inline void rl_grid_attach(GtkWidget* g, GtkWidget* child, int column, int row, int width) { gtk_grid_attach(GTK_GRID(g), child, column, row, width, 1); }
static inline GtkWidget* rl_scrolled(GtkWidget* child)
{
	GtkWidget* s = gtk_scrolled_window_new();
	gtk_scrolled_window_set_child(GTK_SCROLLED_WINDOW(s), child);
	gtk_scrolled_window_set_policy(GTK_SCROLLED_WINDOW(s), GTK_POLICY_AUTOMATIC, GTK_POLICY_AUTOMATIC);
	return s;
}
static inline void rl_scrolled_to_end(GtkWidget* s)
{
	GtkAdjustment* a = gtk_scrolled_window_get_vadjustment(GTK_SCROLLED_WINDOW(s));
	gtk_adjustment_set_value(a, gtk_adjustment_get_upper(a));
}
static inline GtkWidget* rl_stack(void) { return gtk_stack_new(); }
static inline void rl_stack_add(GtkWidget* s, GtkWidget* child, const char* name, const char* title) { gtk_stack_add_titled(GTK_STACK(s), child, name, title); }
static inline void rl_stack_show(GtkWidget* s, const char* name) { gtk_stack_set_visible_child_name(GTK_STACK(s), name); }
static inline GtkWidget* rl_stack_sidebar(GtkWidget* stack)
{
	GtkWidget* sb = gtk_stack_sidebar_new();
	gtk_stack_sidebar_set_stack(GTK_STACK_SIDEBAR(sb), GTK_STACK(stack));
	return sb;
}
static inline GtkWidget* rl_notebook(void) { return gtk_notebook_new(); }
static inline void rl_notebook_add(GtkWidget* n, GtkWidget* page, const char* title) { gtk_notebook_append_page(GTK_NOTEBOOK(n), page, gtk_label_new(title)); }
static inline GtkWidget* rl_header_bar(void) { return gtk_header_bar_new(); }
static inline void rl_header_pack_start(GtkWidget* h, GtkWidget* w) { gtk_header_bar_pack_start(GTK_HEADER_BAR(h), w); }
static inline void rl_header_pack_end(GtkWidget* h, GtkWidget* w) { gtk_header_bar_pack_end(GTK_HEADER_BAR(h), w); }

// Controls
static inline GtkWidget* rl_label(const char* text)
{
	GtkWidget* l = gtk_label_new(text);
	gtk_label_set_xalign(GTK_LABEL(l), 0);
	return l;
}
static inline void rl_label_set(GtkWidget* l, const char* text) { gtk_label_set_text(GTK_LABEL(l), text); }
static inline void rl_label_wrap(GtkWidget* l, int chars)
{
	gtk_label_set_wrap(GTK_LABEL(l), TRUE);
	gtk_label_set_max_width_chars(GTK_LABEL(l), chars);
}
static inline void rl_label_selectable(GtkWidget* l) { gtk_label_set_selectable(GTK_LABEL(l), TRUE); }
static inline void rl_label_ellipsize(GtkWidget* l) { gtk_label_set_ellipsize(GTK_LABEL(l), PANGO_ELLIPSIZE_END); }
static inline void rl_label_xalign(GtkWidget* l, float x) { gtk_label_set_xalign(GTK_LABEL(l), x); }
static inline GtkWidget* rl_button(const char* label) { return gtk_button_new_with_label(label); }
static inline GtkWidget* rl_icon_button(const char* icon) { return gtk_button_new_from_icon_name(icon); }
static inline void rl_button_set_label(GtkWidget* b, const char* label) { gtk_button_set_label(GTK_BUTTON(b), label); }
static inline void rl_button_set_icon(GtkWidget* b, const char* icon) { gtk_button_set_icon_name(GTK_BUTTON(b), icon); }
static inline GtkWidget* rl_toggle(const char* label) { return gtk_toggle_button_new_with_label(label); }
static inline void rl_toggle_group(GtkWidget* t, GtkWidget* group) { gtk_toggle_button_set_group(GTK_TOGGLE_BUTTON(t), GTK_TOGGLE_BUTTON(group)); }
static inline int rl_toggle_active(GtkWidget* t) { return gtk_toggle_button_get_active(GTK_TOGGLE_BUTTON(t)); }
static inline void rl_toggle_set(GtkWidget* t, int on) { gtk_toggle_button_set_active(GTK_TOGGLE_BUTTON(t), on); }
static inline GtkWidget* rl_check(const char* label) { return gtk_check_button_new_with_label(label); }
static inline int rl_check_active(GtkWidget* c) { return gtk_check_button_get_active(GTK_CHECK_BUTTON(c)); }
static inline void rl_check_set(GtkWidget* c, int on) { gtk_check_button_set_active(GTK_CHECK_BUTTON(c), on); }
static inline GtkWidget* rl_entry(const char* placeholder)
{
	GtkWidget* e = gtk_entry_new();
	if (placeholder != NULL)
		gtk_entry_set_placeholder_text(GTK_ENTRY(e), placeholder);
	return e;
}
static inline GtkWidget* rl_password_entry(void)
{
	GtkWidget* e = gtk_password_entry_new();
	gtk_password_entry_set_show_peek_icon(GTK_PASSWORD_ENTRY(e), TRUE);
	return e;
}
static inline const char* rl_text(GtkWidget* e) { return gtk_editable_get_text(GTK_EDITABLE(e)); }
static inline void rl_text_set(GtkWidget* e, const char* t) { gtk_editable_set_text(GTK_EDITABLE(e), t); }
/// Opens a file or folder with the desktop's default application (the file manager for a folder).
static inline int rl_open_path(const char* path)
{
	char* uri = g_filename_to_uri(path, NULL, NULL);
	if (uri == NULL)
		return 0;
	gboolean ok = g_app_info_launch_default_for_uri(uri, NULL, NULL);
	g_free(uri);
	return ok ? 1 : 0;
}
static inline void rl_entry_placeholder(GtkWidget* e, const char* p) { gtk_entry_set_placeholder_text(GTK_ENTRY(e), p); }
static inline void rl_entry_width(GtkWidget* e, int chars) { gtk_editable_set_width_chars(GTK_EDITABLE(e), chars); }
static inline GtkWidget* rl_spin(double min, double max, double step) { return gtk_spin_button_new_with_range(min, max, step); }
static inline double rl_spin_value(GtkWidget* s) { return gtk_spin_button_get_value(GTK_SPIN_BUTTON(s)); }
static inline void rl_spin_set(GtkWidget* s, double v) { gtk_spin_button_set_value(GTK_SPIN_BUTTON(s), v); }
static inline void rl_spin_digits(GtkWidget* s, int d) { gtk_spin_button_set_digits(GTK_SPIN_BUTTON(s), (guint)d); }
static inline GtkWidget* rl_level_bar(double max) { return gtk_level_bar_new_for_interval(0, max); }
static inline void rl_level_set(GtkWidget* l, double v) { gtk_level_bar_set_value(GTK_LEVEL_BAR(l), v); }
static inline GtkWidget* rl_spinner(void) { return gtk_spinner_new(); }
static inline void rl_spinner_set(GtkWidget* s, int on) { gtk_spinner_set_spinning(GTK_SPINNER(s), on); }

// Drop-downs over a GtkStringList, optionally searchable.
static inline GtkWidget* rl_dropdown(int searchable)
{
	GtkStringList* list = gtk_string_list_new(NULL);
	GtkExpression* expr = gtk_property_expression_new(GTK_TYPE_STRING_OBJECT, NULL, "string");
	GtkWidget* d = gtk_drop_down_new(G_LIST_MODEL(list), expr);
	gtk_drop_down_set_enable_search(GTK_DROP_DOWN(d), searchable);
	return d;
}
static inline void rl_dropdown_set_items(GtkWidget* d, const char* const* items, int count)
{
	GtkStringList* list = GTK_STRING_LIST(gtk_drop_down_get_model(GTK_DROP_DOWN(d)));
	guint n = g_list_model_get_n_items(G_LIST_MODEL(list));
	gtk_string_list_splice(list, 0, n, (const char* const*)NULL);
	for (int i = 0; i < count; i++)
		gtk_string_list_append(list, items[i]);
}
static inline int rl_dropdown_selected(GtkWidget* d)
{
	guint s = gtk_drop_down_get_selected(GTK_DROP_DOWN(d));
	return s == GTK_INVALID_LIST_POSITION ? -1 : (int)s;
}
static inline void rl_dropdown_select(GtkWidget* d, int i) { gtk_drop_down_set_selected(GTK_DROP_DOWN(d), i < 0 ? GTK_INVALID_LIST_POSITION : (guint)i); }

// List boxes
static inline GtkWidget* rl_list_box(int selectable)
{
	GtkWidget* l = gtk_list_box_new();
	gtk_list_box_set_selection_mode(GTK_LIST_BOX(l), selectable ? GTK_SELECTION_SINGLE : GTK_SELECTION_NONE);
	return l;
}
static inline void rl_list_box_clear(GtkWidget* l) { gtk_list_box_remove_all(GTK_LIST_BOX(l)); }
static inline void rl_list_box_append(GtkWidget* l, GtkWidget* row) { gtk_list_box_append(GTK_LIST_BOX(l), row); }
static inline void rl_list_box_set_placeholder(GtkWidget* l, GtkWidget* p) { gtk_list_box_set_placeholder(GTK_LIST_BOX(l), p); }
static inline int rl_list_box_selected(GtkWidget* l)
{
	GtkListBoxRow* r = gtk_list_box_get_selected_row(GTK_LIST_BOX(l));
	return r == NULL ? -1 : gtk_list_box_row_get_index(r);
}
static inline void rl_list_box_select(GtkWidget* l, int i)
{
	GtkListBoxRow* r = i < 0 ? NULL : gtk_list_box_get_row_at_index(GTK_LIST_BOX(l), i);
	if (r == NULL)
		gtk_list_box_unselect_all(GTK_LIST_BOX(l));
	else
		gtk_list_box_select_row(GTK_LIST_BOX(l), r);
}

// Text view (the log)
static inline GtkWidget* rl_text_view(void)
{
	GtkWidget* t = gtk_text_view_new();
	gtk_text_view_set_editable(GTK_TEXT_VIEW(t), FALSE);
	gtk_text_view_set_monospace(GTK_TEXT_VIEW(t), TRUE);
	gtk_text_view_set_cursor_visible(GTK_TEXT_VIEW(t), FALSE);
	gtk_text_view_set_wrap_mode(GTK_TEXT_VIEW(t), GTK_WRAP_WORD_CHAR);
	return t;
}
static inline void rl_text_view_append(GtkWidget* t, const char* text)
{
	GtkTextBuffer* b = gtk_text_view_get_buffer(GTK_TEXT_VIEW(t));
	GtkTextIter end;
	gtk_text_buffer_get_end_iter(b, &end);
	gtk_text_buffer_insert(b, &end, text, -1);
}
static inline void rl_text_view_clear(GtkWidget* t) { gtk_text_buffer_set_text(gtk_text_view_get_buffer(GTK_TEXT_VIEW(t)), "", 0); }
/// Drops the first `lines` lines (keeps the log bounded).
static inline void rl_text_view_trim(GtkWidget* t, int lines)
{
	GtkTextBuffer* b = gtk_text_view_get_buffer(GTK_TEXT_VIEW(t));
	GtkTextIter start, cut;
	gtk_text_buffer_get_start_iter(b, &start);
	gtk_text_buffer_get_iter_at_line(b, &cut, lines);
	gtk_text_buffer_delete(b, &start, &cut);
}

// Widget properties
static inline void rl_sensitive(GtkWidget* w, int on) { gtk_widget_set_sensitive(w, on); }
static inline void rl_visible(GtkWidget* w, int on) { gtk_widget_set_visible(w, on); }
static inline void rl_hexpand(GtkWidget* w, int on) { gtk_widget_set_hexpand(w, on); }
static inline void rl_vexpand(GtkWidget* w, int on) { gtk_widget_set_vexpand(w, on); }
static inline void rl_halign(GtkWidget* w, int a) { gtk_widget_set_halign(w, (GtkAlign)a); }
static inline void rl_valign(GtkWidget* w, int a) { gtk_widget_set_valign(w, (GtkAlign)a); }
static inline void rl_size(GtkWidget* w, int width, int height) { gtk_widget_set_size_request(w, width, height); }
static inline void rl_margin(GtkWidget* w, int m)
{
	gtk_widget_set_margin_top(w, m);
	gtk_widget_set_margin_bottom(w, m);
	gtk_widget_set_margin_start(w, m);
	gtk_widget_set_margin_end(w, m);
}
static inline void rl_tooltip(GtkWidget* w, const char* t) { gtk_widget_set_tooltip_text(w, t); }
static inline void rl_add_class(GtkWidget* w, const char* c) { gtk_widget_add_css_class(w, c); }
static inline void rl_remove_class(GtkWidget* w, const char* c) { gtk_widget_remove_css_class(w, c); }

static inline void rl_load_css(const char* css)
{
	GtkCssProvider* p = gtk_css_provider_new();
	gtk_css_provider_load_from_string(p, css);
	gtk_style_context_add_provider_for_display(gdk_display_get_default(), GTK_STYLE_PROVIDER(p), GTK_STYLE_PROVIDER_PRIORITY_APPLICATION);
}
static inline void rl_copy_text(GtkWidget* w, const char* text) { gdk_clipboard_set_text(gtk_widget_get_clipboard(w), text); }
