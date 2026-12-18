// Win32 and common controls (v6) for the Windows front end, behind plain C calls with UTF-8 strings and pixel
// coordinates. Windows only; the Swift side lays out controls and maps control IDs to actions.
#ifndef CWIN32_H
#define CWIN32_H

#ifdef __cplusplus
extern "C" {
#endif

typedef void* rl_hwnd;

/// code: a WM_COMMAND notification (BN_CLICKED 0, EN_CHANGE 0x300, CBN_SELCHANGE 1), or RL_EVENT_*.
typedef void (*rl_event_fn)(int id, int code);
typedef void (*rl_tick_fn)(void);
/// A top-level window's client area changed size (pixels).
typedef void (*rl_layout_fn)(rl_hwnd window, int width, int height);

enum {
	RL_EVENT_TAB = 1000,      // tab control selection changed
	RL_EVENT_ROW = 1001,      // list view row selected
	RL_EVENT_ACTIVATE = 1002, // list view row double-clicked
};

enum { // label and edit styles
	RL_BOLD = 1, RL_BIG = 2, RL_MONO = 4, RL_SMALL = 8, RL_RIGHT = 16, RL_TITLE = 32, RL_ELLIPSIS = 64,
	RL_PASSWORD = 256, RL_LOG = 512,
};

enum { RL_TONE_NORMAL = 0, RL_TONE_GREEN = 1, RL_TONE_ORANGE = 2, RL_TONE_RED = 3, RL_TONE_DIM = 4 };

/// Activates common controls v6, sets DPI awareness, creates fonts and window classes. Call first.
void rl_win_init(rl_event_fn event, rl_tick_fn tick, rl_layout_fn layout);
/// Pixels per DIP (system DPI / 96).
double rl_win_scale(void);
rl_hwnd rl_win_main(const char* title, int width, int height, int minWidth, int minHeight);
/// An owned, fixed-size window that hides on close (settings).
rl_hwnd rl_win_tool(const char* title, int width, int height, rl_hwnd owner);
void rl_win_show(rl_hwnd w);
/// Runs the message loop with a 10 ms tick until the main window closes; returns the exit code.
int rl_win_run(void);
void rl_win_client_size(rl_hwnd w, int* width, int* height);

rl_hwnd rl_win_panel(rl_hwnd parent);
rl_hwnd rl_win_group(rl_hwnd parent, const char* title);
rl_hwnd rl_win_label(rl_hwnd parent, int id, const char* text, int style);
rl_hwnd rl_win_button(rl_hwnd parent, int id, const char* text, int isDefault);
rl_hwnd rl_win_check(rl_hwnd parent, int id, const char* text);
rl_hwnd rl_win_edit(rl_hwnd parent, int id, int style);
rl_hwnd rl_win_combo(rl_hwnd parent, int id);
rl_hwnd rl_win_tabs(rl_hwnd parent, int id, const char* const* names, int count, int buttons);
rl_hwnd rl_win_list(rl_hwnd parent, int id, const char* const* columns, const int* widths, int count, int showHeader);
rl_hwnd rl_win_progress(rl_hwnd parent, int max);
rl_hwnd rl_win_statusbar(rl_hwnd parent, const int* widths, int count);

void rl_win_move(rl_hwnd w, int x, int y, int width, int height);
/// Height of the tab strip of a tab control (pixels).
int rl_win_tabs_strip(rl_hwnd tabs);
void rl_win_set_text(rl_hwnd w, const char* text);
/// UTF-8 text into buffer; returns the byte count.
int rl_win_get_text(rl_hwnd w, char* buffer, int capacity);
/// Grey hint text shown in an empty edit control.
void rl_win_edit_cue(rl_hwnd w, const char* text);
void rl_win_enable(rl_hwnd w, int on);
void rl_win_visible(rl_hwnd w, int on);
void rl_win_tone(rl_hwnd w, int tone);
void rl_win_tooltip(rl_hwnd w, const char* text);
void rl_win_combo_items(rl_hwnd w, const char* const* items, int count);
int rl_win_combo_selected(rl_hwnd w);
void rl_win_combo_select(rl_hwnd w, int index);
int rl_win_check_get(rl_hwnd w);
void rl_win_check_set(rl_hwnd w, int on);
int rl_win_tabs_selected(rl_hwnd w);
void rl_win_tabs_select(rl_hwnd w, int index);
/// Replaces every row: cells is rows × columns, row-major.
void rl_win_list_rows(rl_hwnd w, const char* const* cells, int rows, int columns);
int rl_win_list_selected(rl_hwnd w);
void rl_win_list_select(rl_hwnd w, int index);
void rl_win_list_fit(rl_hwnd w);
void rl_win_progress_set(rl_hwnd w, int value);
void rl_win_status_text(rl_hwnd w, int part, const char* text);
void rl_win_log_append(rl_hwnd w, const char* text);
void rl_win_log_clear(rl_hwnd w);
void rl_win_copy(const char* text);
/// Opens a file or folder with its default handler (Explorer for a folder); returns 1 on success.
int rl_win_open(const char* path);
void rl_win_focus(rl_hwnd w);

#ifdef __cplusplus
}
#endif

#endif
