// Win32 shim for the Windows front end. See include/CWin32.h.
#include "CWin32.h"

#if defined(_WIN32)

#ifndef UNICODE
#define UNICODE
#endif
#ifndef _UNICODE
#define _UNICODE
#endif
#include <windows.h>
#include <commctrl.h>
#include <shellapi.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <wchar.h>

static rl_event_fn g_event;
static rl_tick_fn g_tick;
static rl_layout_fn g_layout;
static HINSTANCE g_instance;
static HWND g_main;
static HWND g_tooltip;
static HBRUSH g_background;
static HFONT g_font, g_bold, g_big, g_mono, g_small, g_title;
static double g_scale = 1.0;
static int g_minWidth, g_minHeight;
static const wchar_t* const g_class = L"ReflectorLinkWindow";

static wchar_t* wide(const char* s)
{
	if (s == NULL)
		s = "";
	int n = MultiByteToWideChar(CP_UTF8, 0, s, -1, NULL, 0);
	wchar_t* w = (wchar_t*)malloc(sizeof(wchar_t) * (size_t)(n > 0 ? n : 1));
	if (n <= 0 || MultiByteToWideChar(CP_UTF8, 0, s, -1, w, n) == 0)
		w[0] = 0;
	return w;
}

// MARK: - Setup

/// Common controls v6 (themed controls) through an activation context built from a temporary manifest, so the
/// executable needs no embedded manifest.
static void activate_common_controls(void)
{
	static const char manifest[] =
	    "<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?>"
	    "<assembly xmlns=\"urn:schemas-microsoft-com:asm.v1\" manifestVersion=\"1.0\">"
	    "<dependency><dependentAssembly><assemblyIdentity type=\"win32\" name=\"Microsoft.Windows.Common-Controls\" "
	    "version=\"6.0.0.0\" processorArchitecture=\"*\" publicKeyToken=\"6595b64144ccf1df\" language=\"*\"/>"
	    "</dependentAssembly></dependency></assembly>";
	wchar_t dir[MAX_PATH], path[MAX_PATH];
	if (GetTempPathW(MAX_PATH, dir) == 0)
		return;
	_snwprintf(path, MAX_PATH, L"%lsReflectorLink-%lu.manifest", dir, (unsigned long)GetCurrentProcessId());
	path[MAX_PATH - 1] = 0;
	HANDLE f = CreateFileW(path, GENERIC_WRITE, 0, NULL, CREATE_ALWAYS, FILE_ATTRIBUTE_TEMPORARY, NULL);
	if (f == INVALID_HANDLE_VALUE)
		return;
	DWORD written = 0;
	WriteFile(f, manifest, (DWORD)(sizeof(manifest) - 1), &written, NULL);
	CloseHandle(f);
	ACTCTXW ctx;
	memset(&ctx, 0, sizeof(ctx));
	ctx.cbSize = sizeof(ctx);
	ctx.lpSource = path;
	HANDLE h = CreateActCtxW(&ctx);
	DeleteFileW(path);
	if (h != INVALID_HANDLE_VALUE) {
		ULONG_PTR cookie = 0;
		ActivateActCtx(h, &cookie);
	}
	// Load comctl32 under the context (v6) and register its classes.
	HMODULE cc = LoadLibraryW(L"comctl32.dll");
	if (cc != NULL) {
		typedef BOOL(WINAPI * InitEx)(const INITCOMMONCONTROLSEX*);
		InitEx init = (InitEx)(void*)GetProcAddress(cc, "InitCommonControlsEx");
		if (init != NULL) {
			INITCOMMONCONTROLSEX icc;
			icc.dwSize = sizeof(icc);
			icc.dwICC = ICC_STANDARD_CLASSES | ICC_LISTVIEW_CLASSES | ICC_TAB_CLASSES | ICC_PROGRESS_CLASS | ICC_BAR_CLASSES;
			init(&icc);
		}
	}
}

static void set_dpi_awareness(void)
{
	HMODULE user = GetModuleHandleW(L"user32.dll");
	typedef BOOL(WINAPI * SetCtx)(HANDLE);
	SetCtx set = user ? (SetCtx)(void*)GetProcAddress(user, "SetProcessDpiAwarenessContext") : NULL;
	if (set != NULL)
		set((HANDLE)(INT_PTR)-2); // DPI_AWARENESS_CONTEXT_SYSTEM_AWARE
	else
		SetProcessDPIAware();
	HDC dc = GetDC(NULL);
	g_scale = GetDeviceCaps(dc, LOGPIXELSY) / 96.0;
	ReleaseDC(NULL, dc);
}

static HFONT font_from(LOGFONTW lf, double size, int weight, const wchar_t* face)
{
	lf.lfHeight = (LONG)(lf.lfHeight * size);
	if (weight)
		lf.lfWeight = weight;
	if (face)
		wcsncpy(lf.lfFaceName, face, LF_FACESIZE - 1);
	lf.lfQuality = CLEARTYPE_QUALITY;
	return CreateFontIndirectW(&lf);
}

static void create_fonts(void)
{
	NONCLIENTMETRICSW m;
	memset(&m, 0, sizeof(m));
	m.cbSize = sizeof(m);
	SystemParametersInfoW(SPI_GETNONCLIENTMETRICS, sizeof(m), &m, 0);
	LOGFONTW lf = m.lfMessageFont;
	g_font = font_from(lf, 1.0, 0, NULL);
	g_bold = font_from(lf, 1.0, FW_SEMIBOLD, NULL);
	g_title = font_from(lf, 1.2, FW_SEMIBOLD, NULL);
	g_big = font_from(lf, 2.4, FW_BOLD, L"Consolas");
	g_mono = font_from(lf, 1.0, 0, L"Consolas");
	g_small = font_from(lf, 0.88, 0, NULL);
}

static COLORREF tone_color(int tone)
{
	switch (tone) {
	case RL_TONE_GREEN: return RGB(36, 140, 60);
	case RL_TONE_ORANGE: return RGB(190, 110, 0);
	case RL_TONE_RED: return RGB(200, 40, 40);
	case RL_TONE_DIM: return RGB(105, 105, 105);
	default: return GetSysColor(COLOR_WINDOWTEXT);
	}
}

static LRESULT CALLBACK window_proc(HWND h, UINT msg, WPARAM wp, LPARAM lp)
{
	switch (msg) {
	case WM_COMMAND:
		if (lp != 0 && g_event != NULL)
			g_event((int)LOWORD(wp), (int)HIWORD(wp));
		return 0;
	case WM_NOTIFY: {
		NMHDR* n = (NMHDR*)lp;
		if (g_event == NULL || n == NULL)
			break;
		if (n->code == TCN_SELCHANGE) {
			g_event((int)n->idFrom, RL_EVENT_TAB);
		} else if (n->code == LVN_ITEMCHANGED) {
			NMLISTVIEW* v = (NMLISTVIEW*)lp;
			if ((v->uChanged & LVIF_STATE) && (v->uNewState & LVIS_SELECTED) && !(v->uOldState & LVIS_SELECTED))
				g_event((int)n->idFrom, RL_EVENT_ROW);
		} else if (n->code == NM_DBLCLK) {
			g_event((int)n->idFrom, RL_EVENT_ACTIVATE);
		}
		break;
	}
	case WM_CTLCOLORSTATIC: {
		HDC dc = (HDC)wp;
		HWND control = (HWND)lp;
		SetTextColor(dc, tone_color((int)(INT_PTR)GetPropW(control, L"rlTone")));
		SetBkColor(dc, GetSysColor(COLOR_WINDOW));
		return (LRESULT)g_background;
	}
	case WM_ERASEBKGND: {
		RECT r;
		GetClientRect(h, &r);
		FillRect((HDC)wp, &r, g_background);
		return 1;
	}
	case WM_SIZE:
		if (g_layout != NULL && GetParent(h) == NULL)
			g_layout(h, LOWORD(lp), HIWORD(lp));
		else if (g_layout != NULL && (GetWindowLongW(h, GWL_STYLE) & WS_CHILD) == 0)
			g_layout(h, LOWORD(lp), HIWORD(lp));
		return 0;
	case WM_GETMINMAXINFO:
		if (h == g_main && g_minWidth > 0) {
			MINMAXINFO* mm = (MINMAXINFO*)lp;
			mm->ptMinTrackSize.x = g_minWidth;
			mm->ptMinTrackSize.y = g_minHeight;
		}
		return 0;
	case WM_TIMER:
		if (g_tick != NULL)
			g_tick();
		return 0;
	case WM_CLOSE:
		if (h != g_main) {
			ShowWindow(h, SW_HIDE);
			return 0;
		}
		break;
	case WM_DESTROY:
		if (h == g_main)
			PostQuitMessage(0);
		return 0;
	}
	return DefWindowProcW(h, msg, wp, lp);
}

void rl_win_init(rl_event_fn event, rl_tick_fn tick, rl_layout_fn layout)
{
	g_event = event;
	g_tick = tick;
	g_layout = layout;
	g_instance = GetModuleHandleW(NULL);
	set_dpi_awareness();
	activate_common_controls();
	create_fonts();
	g_background = GetSysColorBrush(COLOR_WINDOW);
	WNDCLASSEXW wc;
	memset(&wc, 0, sizeof(wc));
	wc.cbSize = sizeof(wc);
	wc.lpfnWndProc = window_proc;
	wc.hInstance = g_instance;
	wc.hCursor = LoadCursorW(NULL, (LPCWSTR)IDC_ARROW);
	wc.hIcon = LoadIconW(NULL, (LPCWSTR)IDI_APPLICATION);
	wc.hbrBackground = g_background;
	wc.lpszClassName = g_class;
	RegisterClassExW(&wc);
}

double rl_win_scale(void) { return g_scale; }

static HWND top_level(const char* title, int width, int height, DWORD style, HWND owner)
{
	wchar_t* t = wide(title);
	RECT r = {0, 0, width, height};
	AdjustWindowRectEx(&r, style, FALSE, 0);
	HWND h = CreateWindowExW(0, g_class, t, style | WS_CLIPCHILDREN, CW_USEDEFAULT, CW_USEDEFAULT, r.right - r.left,
	                         r.bottom - r.top, owner, NULL, g_instance, NULL);
	free(t);
	return h;
}

rl_hwnd rl_win_main(const char* title, int width, int height, int minWidth, int minHeight)
{
	g_main = top_level(title, width, height, WS_OVERLAPPEDWINDOW, NULL);
	RECT r = {0, 0, minWidth, minHeight};
	AdjustWindowRectEx(&r, WS_OVERLAPPEDWINDOW, FALSE, 0);
	g_minWidth = r.right - r.left;
	g_minHeight = r.bottom - r.top;
	g_tooltip = CreateWindowExW(WS_EX_TOPMOST, TOOLTIPS_CLASSW, NULL, WS_POPUP | TTS_ALWAYSTIP | TTS_NOPREFIX,
	                            CW_USEDEFAULT, CW_USEDEFAULT, CW_USEDEFAULT, CW_USEDEFAULT, g_main, NULL, g_instance, NULL);
	SendMessageW(g_tooltip, TTM_SETMAXTIPWIDTH, 0, (LPARAM)(400 * g_scale));
	SetTimer(g_main, 1, 10, NULL);
	return g_main;
}

rl_hwnd rl_win_tool(const char* title, int width, int height, rl_hwnd owner)
{
	return top_level(title, width, height, WS_OVERLAPPED | WS_CAPTION | WS_SYSMENU | WS_MINIMIZEBOX, (HWND)owner);
}

void rl_win_show(rl_hwnd w)
{
	ShowWindow((HWND)w, SW_SHOW);
	SetForegroundWindow((HWND)w);
	UpdateWindow((HWND)w);
}

int rl_win_run(void)
{
	MSG msg;
	while (GetMessageW(&msg, NULL, 0, 0) > 0) {
		HWND root = GetAncestor(msg.hwnd, GA_ROOT);
		if (root != NULL && IsDialogMessageW(root, &msg))
			continue;
		TranslateMessage(&msg);
		DispatchMessageW(&msg);
	}
	return (int)msg.wParam;
}

void rl_win_client_size(rl_hwnd w, int* width, int* height)
{
	RECT r;
	GetClientRect((HWND)w, &r);
	*width = r.right;
	*height = r.bottom;
}

// MARK: - Controls

static HWND child(HWND parent, int id, const wchar_t* cls, const char* text, DWORD style, DWORD exStyle, HFONT font)
{
	wchar_t* t = wide(text);
	HWND h = CreateWindowExW(exStyle, cls, t, WS_CHILD | WS_VISIBLE | WS_CLIPSIBLINGS | style, 0, 0, 10, 10, parent,
	                         (HMENU)(INT_PTR)id, g_instance, NULL);
	free(t);
	SendMessageW(h, WM_SETFONT, (WPARAM)(font ? font : g_font), TRUE);
	// New child windows go below their older siblings; put each one on top, so a card's frame (sent to the bottom
	// in rl_win_group) never covers the controls created after it.
	SetWindowPos(h, HWND_TOP, 0, 0, 0, 0, SWP_NOMOVE | SWP_NOSIZE | SWP_NOACTIVATE);
	return h;
}

rl_hwnd rl_win_panel(rl_hwnd parent)
{
	HWND h = CreateWindowExW(WS_EX_CONTROLPARENT, g_class, L"", WS_CHILD | WS_VISIBLE | WS_CLIPCHILDREN | WS_CLIPSIBLINGS,
	                         0, 0, 10, 10, (HWND)parent, NULL, g_instance, NULL);
	SetWindowPos(h, HWND_TOP, 0, 0, 0, 0, SWP_NOMOVE | SWP_NOSIZE | SWP_NOACTIVATE);
	return h;
}

rl_hwnd rl_win_group(rl_hwnd parent, const char* title)
{
	HWND h = child((HWND)parent, 0, L"BUTTON", title, BS_GROUPBOX, 0, g_bold);
	SetWindowPos(h, HWND_BOTTOM, 0, 0, 0, 0, SWP_NOMOVE | SWP_NOSIZE | SWP_NOACTIVATE);
	return h;
}

rl_hwnd rl_win_label(rl_hwnd parent, int id, const char* text, int style)
{
	HFONT f = g_font;
	if (style & RL_BIG)
		f = g_big;
	else if (style & RL_TITLE)
		f = g_title;
	else if (style & RL_BOLD)
		f = g_bold;
	else if (style & RL_MONO)
		f = g_mono;
	else if (style & RL_SMALL)
		f = g_small;
	DWORD s = SS_NOPREFIX | ((style & RL_RIGHT) ? SS_RIGHT : SS_LEFT) | ((style & RL_ELLIPSIS) ? SS_ENDELLIPSIS : 0) | SS_NOTIFY;
	return child((HWND)parent, id, L"STATIC", text, s, 0, f);
}

rl_hwnd rl_win_button(rl_hwnd parent, int id, const char* text, int isDefault)
{
	return child((HWND)parent, id, L"BUTTON", text, WS_TABSTOP | (isDefault ? BS_DEFPUSHBUTTON : BS_PUSHBUTTON), 0, NULL);
}

rl_hwnd rl_win_check(rl_hwnd parent, int id, const char* text)
{
	return child((HWND)parent, id, L"BUTTON", text, WS_TABSTOP | BS_AUTOCHECKBOX, 0, NULL);
}

rl_hwnd rl_win_edit(rl_hwnd parent, int id, int style)
{
	DWORD s = WS_TABSTOP | ES_AUTOHSCROLL;
	if (style & RL_PASSWORD)
		s |= ES_PASSWORD;
	if (style & RL_LOG)
		s = ES_MULTILINE | ES_READONLY | WS_VSCROLL | ES_AUTOVSCROLL;
	HWND h = child((HWND)parent, id, L"EDIT", "", s, WS_EX_CLIENTEDGE, (style & (RL_MONO | RL_LOG)) ? g_mono : g_font);
	if (style & RL_LOG)
		SendMessageW(h, EM_SETLIMITTEXT, 8 * 1024 * 1024, 0);
	return h;
}

rl_hwnd rl_win_combo(rl_hwnd parent, int id)
{
	return child((HWND)parent, id, L"COMBOBOX", "", WS_TABSTOP | CBS_DROPDOWNLIST | WS_VSCROLL, 0, NULL);
}

rl_hwnd rl_win_tabs(rl_hwnd parent, int id, const char* const* names, int count, int buttons)
{
	HWND h = child((HWND)parent, id, WC_TABCONTROLW, "", WS_TABSTOP | (buttons ? (TCS_BUTTONS | TCS_FLATBUTTONS) : 0), 0, NULL);
	for (int i = 0; i < count; i++) {
		wchar_t* t = wide(names[i]);
		TCITEMW item;
		memset(&item, 0, sizeof(item));
		item.mask = TCIF_TEXT;
		item.pszText = t;
		SendMessageW(h, TCM_INSERTITEMW, (WPARAM)i, (LPARAM)&item);
		free(t);
	}
	return h;
}

int rl_win_tabs_strip(rl_hwnd tabs)
{
	RECT r = {0, 0, 400, 400};
	SendMessageW((HWND)tabs, TCM_ADJUSTRECT, FALSE, (LPARAM)&r);
	return r.top;
}

rl_hwnd rl_win_list(rl_hwnd parent, int id, const char* const* columns, const int* widths, int count, int showHeader)
{
	DWORD s = WS_TABSTOP | LVS_REPORT | LVS_SINGLESEL | LVS_SHOWSELALWAYS | LVS_NOSORTHEADER | (showHeader ? 0 : LVS_NOCOLUMNHEADER);
	HWND h = child((HWND)parent, id, WC_LISTVIEWW, "", s, WS_EX_CLIENTEDGE, NULL);
	SendMessageW(h, LVM_SETEXTENDEDLISTVIEWSTYLE, 0, LVS_EX_FULLROWSELECT | LVS_EX_DOUBLEBUFFER);
	for (int i = 0; i < count; i++) {
		wchar_t* t = wide(columns[i]);
		LVCOLUMNW c;
		memset(&c, 0, sizeof(c));
		c.mask = LVCF_TEXT | LVCF_WIDTH;
		c.pszText = t;
		c.cx = (int)(widths[i] * g_scale);
		SendMessageW(h, LVM_INSERTCOLUMNW, (WPARAM)i, (LPARAM)&c);
		free(t);
	}
	return h;
}

rl_hwnd rl_win_progress(rl_hwnd parent, int max)
{
	HWND h = child((HWND)parent, 0, PROGRESS_CLASSW, "", 0, 0, NULL);
	SendMessageW(h, PBM_SETRANGE32, 0, max);
	return h;
}

rl_hwnd rl_win_statusbar(rl_hwnd parent, const int* widths, int count)
{
	HWND h = child((HWND)parent, 0, STATUSCLASSNAMEW, "", SBARS_SIZEGRIP, 0, NULL);
	int edges[16];
	int x = 0;
	for (int i = 0; i < count && i < 16; i++) {
		x += (int)(widths[i] * g_scale);
		edges[i] = (i == count - 1) ? -1 : x;
	}
	SendMessageW(h, SB_SETPARTS, (WPARAM)count, (LPARAM)edges);
	return h;
}

// MARK: - Changing controls

void rl_win_move(rl_hwnd w, int x, int y, int width, int height)
{
	wchar_t cls[32] = L"";
	GetClassNameW((HWND)w, cls, 32);
	// A drop-down's height includes its list.
	if (_wcsicmp(cls, L"COMBOBOX") == 0)
		height = (int)(320 * g_scale);
	if (_wcsicmp(cls, STATUSCLASSNAMEW) == 0) {
		SendMessageW((HWND)w, WM_SIZE, 0, 0);
		return;
	}
	SetWindowPos((HWND)w, NULL, x, y, width, height, SWP_NOZORDER | SWP_NOACTIVATE);
}

void rl_win_set_text(rl_hwnd w, const char* text)
{
	wchar_t* t = wide(text);
	int n = GetWindowTextLengthW((HWND)w);
	wchar_t* old = (wchar_t*)malloc(sizeof(wchar_t) * (size_t)(n + 1));
	GetWindowTextW((HWND)w, old, n + 1);
	if (wcscmp(old, t) != 0)
		SetWindowTextW((HWND)w, t);
	free(old);
	free(t);
}

int rl_win_get_text(rl_hwnd w, char* buffer, int capacity)
{
	int n = GetWindowTextLengthW((HWND)w);
	wchar_t* t = (wchar_t*)malloc(sizeof(wchar_t) * (size_t)(n + 1));
	GetWindowTextW((HWND)w, t, n + 1);
	int bytes = WideCharToMultiByte(CP_UTF8, 0, t, -1, buffer, capacity, NULL, NULL);
	free(t);
	if (bytes <= 0) {
		if (capacity > 0)
			buffer[0] = 0;
		return 0;
	}
	return bytes - 1;
}

void rl_win_edit_cue(rl_hwnd w, const char* text)
{
	wchar_t* t = wide(text);
	SendMessageW((HWND)w, EM_SETCUEBANNER, FALSE, (LPARAM)t);
	free(t);
}

void rl_win_enable(rl_hwnd w, int on)
{
	if ((IsWindowEnabled((HWND)w) ? 1 : 0) != (on ? 1 : 0))
		EnableWindow((HWND)w, on);
}

void rl_win_visible(rl_hwnd w, int on)
{
	if ((IsWindowVisible((HWND)w) ? 1 : 0) != (on ? 1 : 0) || !on)
		ShowWindow((HWND)w, on ? SW_SHOWNA : SW_HIDE);
}

void rl_win_tone(rl_hwnd w, int tone)
{
	if ((int)(INT_PTR)GetPropW((HWND)w, L"rlTone") == tone)
		return;
	SetPropW((HWND)w, L"rlTone", (HANDLE)(INT_PTR)tone);
	InvalidateRect((HWND)w, NULL, TRUE);
}

void rl_win_tooltip(rl_hwnd w, const char* text)
{
	if (g_tooltip == NULL)
		return;
	wchar_t* t = wide(text);
	TOOLINFOW ti;
	memset(&ti, 0, sizeof(ti));
	ti.cbSize = sizeof(ti);
	ti.uFlags = TTF_IDISHWND | TTF_SUBCLASS;
	ti.hwnd = GetParent((HWND)w);
	ti.uId = (UINT_PTR)w;
	ti.lpszText = t;
	if (!SendMessageW(g_tooltip, TTM_UPDATETIPTEXTW, 0, (LPARAM)&ti) || 1)
		SendMessageW(g_tooltip, TTM_ADDTOOLW, 0, (LPARAM)&ti);
	free(t);
}

void rl_win_combo_items(rl_hwnd w, const char* const* items, int count)
{
	SendMessageW((HWND)w, WM_SETREDRAW, FALSE, 0);
	SendMessageW((HWND)w, CB_RESETCONTENT, 0, 0);
	for (int i = 0; i < count; i++) {
		wchar_t* t = wide(items[i]);
		SendMessageW((HWND)w, CB_ADDSTRING, 0, (LPARAM)t);
		free(t);
	}
	SendMessageW((HWND)w, WM_SETREDRAW, TRUE, 0);
	InvalidateRect((HWND)w, NULL, TRUE);
}

int rl_win_combo_selected(rl_hwnd w) { return (int)SendMessageW((HWND)w, CB_GETCURSEL, 0, 0); }

void rl_win_combo_select(rl_hwnd w, int index)
{
	if (rl_win_combo_selected(w) != index)
		SendMessageW((HWND)w, CB_SETCURSEL, (WPARAM)index, 0);
}

int rl_win_check_get(rl_hwnd w) { return SendMessageW((HWND)w, BM_GETCHECK, 0, 0) == BST_CHECKED; }

void rl_win_check_set(rl_hwnd w, int on)
{
	if (rl_win_check_get(w) != (on ? 1 : 0))
		SendMessageW((HWND)w, BM_SETCHECK, on ? BST_CHECKED : BST_UNCHECKED, 0);
}

int rl_win_tabs_selected(rl_hwnd w) { return (int)SendMessageW((HWND)w, TCM_GETCURSEL, 0, 0); }

void rl_win_tabs_select(rl_hwnd w, int index)
{
	if (rl_win_tabs_selected(w) != index)
		SendMessageW((HWND)w, TCM_SETCURSEL, (WPARAM)index, 0);
}

void rl_win_list_rows(rl_hwnd w, const char* const* cells, int rows, int columns)
{
	HWND h = (HWND)w;
	SendMessageW(h, WM_SETREDRAW, FALSE, 0);
	SendMessageW(h, LVM_DELETEALLITEMS, 0, 0);
	for (int r = 0; r < rows; r++) {
		for (int c = 0; c < columns; c++) {
			wchar_t* t = wide(cells[r * columns + c]);
			LVITEMW item;
			memset(&item, 0, sizeof(item));
			item.mask = LVIF_TEXT;
			item.iItem = r;
			item.iSubItem = c;
			item.pszText = t;
			SendMessageW(h, c == 0 ? LVM_INSERTITEMW : LVM_SETITEMTEXTW, (WPARAM)r, (LPARAM)&item);
			free(t);
		}
	}
	SendMessageW(h, WM_SETREDRAW, TRUE, 0);
	InvalidateRect(h, NULL, TRUE);
}

int rl_win_list_selected(rl_hwnd w) { return (int)SendMessageW((HWND)w, LVM_GETNEXTITEM, (WPARAM)-1, LVNI_SELECTED); }

void rl_win_list_select(rl_hwnd w, int index)
{
	if (rl_win_list_selected(w) == index)
		return;
	LVITEMW item;
	memset(&item, 0, sizeof(item));
	item.stateMask = LVIS_SELECTED | LVIS_FOCUSED;
	item.state = 0;
	SendMessageW((HWND)w, LVM_SETITEMSTATE, (WPARAM)-1, (LPARAM)&item);
	if (index >= 0) {
		item.state = LVIS_SELECTED | LVIS_FOCUSED;
		SendMessageW((HWND)w, LVM_SETITEMSTATE, (WPARAM)index, (LPARAM)&item);
		SendMessageW((HWND)w, LVM_ENSUREVISIBLE, (WPARAM)index, FALSE);
	}
}

/// Stretches the last column over the remaining width.
void rl_win_list_fit(rl_hwnd w)
{
	HWND header = (HWND)SendMessageW((HWND)w, LVM_GETHEADER, 0, 0);
	int n = header ? (int)SendMessageW(header, HDM_GETITEMCOUNT, 0, 0) : 1;
	SendMessageW((HWND)w, LVM_SETCOLUMNWIDTH, (WPARAM)(n - 1), LVSCW_AUTOSIZE_USEHEADER);
}

void rl_win_progress_set(rl_hwnd w, int value) { SendMessageW((HWND)w, PBM_SETPOS, (WPARAM)value, 0); }

void rl_win_status_text(rl_hwnd w, int part, const char* text)
{
	wchar_t* t = wide(text);
	SendMessageW((HWND)w, SB_SETTEXTW, (WPARAM)part, (LPARAM)t);
	free(t);
}

void rl_win_log_append(rl_hwnd w, const char* text)
{
	wchar_t* t = wide(text);
	HWND h = (HWND)w;
	int n = GetWindowTextLengthW(h);
	if (n > 2 * 1024 * 1024) {
		// Drop the oldest half.
		SendMessageW(h, EM_SETSEL, 0, n / 2);
		SendMessageW(h, EM_REPLACESEL, FALSE, (LPARAM)L"");
		n = GetWindowTextLengthW(h);
	}
	SendMessageW(h, EM_SETSEL, (WPARAM)n, (LPARAM)n);
	SendMessageW(h, EM_REPLACESEL, FALSE, (LPARAM)t);
	SendMessageW(h, EM_SCROLLCARET, 0, 0);
	free(t);
}

void rl_win_log_clear(rl_hwnd w) { SetWindowTextW((HWND)w, L""); }

void rl_win_copy(const char* text)
{
	wchar_t* t = wide(text);
	size_t bytes = (wcslen(t) + 1) * sizeof(wchar_t);
	if (OpenClipboard(g_main)) {
		EmptyClipboard();
		HGLOBAL g = GlobalAlloc(GMEM_MOVEABLE, bytes);
		if (g != NULL) {
			memcpy(GlobalLock(g), t, bytes);
			GlobalUnlock(g);
			SetClipboardData(CF_UNICODETEXT, g);
		}
		CloseClipboard();
	}
	free(t);
}

void rl_win_focus(rl_hwnd w) { SetFocus((HWND)w); }

int rl_win_open(const char* path)
{
	wchar_t* p = wide(path);
	HINSTANCE r = ShellExecuteW(NULL, L"open", p, NULL, NULL, SW_SHOWNORMAL);
	free(p);
	return (INT_PTR)r > 32 ? 1 : 0;
}

#endif
