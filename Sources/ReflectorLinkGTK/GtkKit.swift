import AppCore
import CGtk
import Foundation

/// Every GTK widget is handled as a GtkWidget*; CGtk's rl_* wrappers do the casts.
typealias W = UnsafeMutablePointer<GtkWidget>

/// A Swift closure behind a GTK signal or timeout.
private final class Callback {
    let fn: @MainActor () -> Void
    init(_ fn: @escaping @MainActor () -> Void) { self.fn = fn }
}

private let invoke: rl_fn = { ctx in
    let cb = Unmanaged<Callback>.fromOpaque(ctx!).takeUnretainedValue()
    MainActor.assumeIsolated { cb.fn() }
}

private let release: rl_fn = { ctx in
    Unmanaged<Callback>.fromOpaque(ctx!).release()
}

enum Gtk {
    /// Connects `signal`; `arity` is the number of signal arguments between the instance and user data.
    static func on(_ w: UnsafeMutableRawPointer, _ signal: String, arity: Int32 = 0, returnsFalse: Bool = false,
                   _ fn: @escaping @MainActor () -> Void) {
        let ctx = Unmanaged.passRetained(Callback(fn)).toOpaque()
        _ = rl_connect(w, signal, arity, returnsFalse ? 1 : 0, invoke, release, ctx)
    }

    static func on(_ w: W, _ signal: String, arity: Int32 = 0, returnsFalse: Bool = false, _ fn: @escaping @MainActor () -> Void) {
        on(UnsafeMutableRawPointer(w), signal, arity: arity, returnsFalse: returnsFalse, fn)
    }

    static func every(ms: UInt32, _ fn: @escaping @MainActor () -> Void) {
        let ctx = Unmanaged.passRetained(Callback(fn)).toOpaque()
        _ = rl_timeout(ms, invoke, ctx)
    }

    // MARK: Builders

    static func vbox(_ spacing: Int32 = 8, _ children: [W] = []) -> W {
        let b = rl_box(1, spacing)!
        for c in children { rl_box_append(b, c) }
        return b
    }

    static func hbox(_ spacing: Int32 = 8, _ children: [W] = []) -> W {
        let b = rl_box(0, spacing)!
        for c in children { rl_box_append(b, c) }
        return b
    }

    static func label(_ text: String = "", _ classes: String...) -> W {
        let l = rl_label(text)!
        for c in classes { rl_add_class(l, c) }
        return l
    }

    static func button(_ text: String, _ fn: @escaping @MainActor () -> Void) -> W {
        let b = rl_button(text)!
        on(b, "clicked", fn)
        return b
    }

    static func iconButton(_ icon: String, tooltip: String, _ fn: @escaping @MainActor () -> Void) -> W {
        let b = rl_icon_button(icon)!
        rl_tooltip(b, tooltip)
        on(b, "clicked", fn)
        return b
    }

    /// A 10 px status dot.
    static func dot() -> W {
        let d = rl_box(0, 0)!
        rl_add_class(d, "rl-dot")
        rl_size(d, 10, 10)
        rl_valign(d, 3)
        rl_halign(d, 3)
        return d
    }

    /// Dot + state text, right-aligned in the remaining width; long texts are cut with the whole in a tooltip.
    static func status(_ dot: W, _ label: W) -> W {
        rl_label_ellipsize(label)
        rl_label_xalign(label, 1)
        rl_hexpand(label, 1)
        return hbox(8, [label, dot])
    }

    static func setStatus(_ label: W, _ text: String) {
        rl_label_set(label, text)
        rl_tooltip(label, text)
    }

    static func spacer() -> W {
        let s = rl_box(0, 0)!
        rl_hexpand(s, 1)
        return s
    }

    /// A rounded, bordered panel with a bold title.
    static func card(_ title: String, _ content: W) -> W {
        let c = vbox(12, [label(title, "rl-title"), content])
        rl_add_class(c, "rl-card")
        rl_hexpand(c, 1)
        rl_valign(c, 1)
        return c
    }

    static func dropdown(searchable: Bool = false, _ onSelect: @escaping @MainActor (Int) -> Void) -> W {
        let d = rl_dropdown(searchable ? 1 : 0)!
        on(d, "notify::selected", arity: 1) { onSelect(Int(rl_dropdown_selected(d))) }
        return d
    }

    static func setItems(_ d: W, _ items: [String]) {
        let c = items.map { strdup($0) }
        defer { c.forEach { free($0) } }
        c.withUnsafeBufferPointer { buf in
            buf.baseAddress?.withMemoryRebound(to: UnsafePointer<CChar>?.self, capacity: items.count) {
                rl_dropdown_set_items(d, $0, Int32(items.count))
            }
        }
        if items.isEmpty { rl_dropdown_set_items(d, nil, 0) }
    }

    static func text(_ e: W) -> String { String(cString: rl_text(e)) }

    /// Sets an entry's text only when it differs (keeps the cursor while typing).
    static func setText(_ e: W, _ s: String) { if text(e) != s { rl_text_set(e, s) } }

    static let tones = ["rl-green", "rl-orange", "rl-red"]

    /// Green, orange, red or neutral.
    static func tone(_ w: W, _ t: Tone) {
        let cls: String?
        switch t {
        case .on: cls = "rl-green"
        case .busy: cls = "rl-orange"
        case .alert: cls = "rl-red"
        case .off: cls = nil
        }
        for c in tones where c != cls { rl_remove_class(w, c) }
        if let cls { rl_add_class(w, cls) }
    }

    static let css = """
    .rl-card { border: 1px solid alpha(currentColor, 0.15); border-radius: 12px; padding: 16px;
               background-color: alpha(currentColor, 0.03); }
    .rl-now { border-width: 2px; }
    .rl-now.rl-rx { border-color: #2e9e44; }
    .rl-now.rl-tx { border-color: #d03030; }
    .rl-title { font-weight: bold; font-size: 1.1em; }
    .rl-call { font-family: monospace; font-size: 30px; font-weight: bold; }
    .rl-idle { font-size: 26px; font-weight: 600; opacity: 0.55; }
    .rl-suffix { font-family: monospace; font-size: 18px; opacity: 0.6; }
    .rl-dim { opacity: 0.65; }
    .rl-small { font-size: 0.85em; }
    .rl-mono { font-family: monospace; }
    .rl-warn { color: #c77c00; font-weight: 600; }
    .rl-error { color: #d03030; }
    .rl-pill { border-radius: 999px; padding: 3px 10px; font-size: 0.85em; font-weight: 600;
               background-color: alpha(currentColor, 0.1); }
    .rl-pill.rl-green { color: #2e9e44; background-color: alpha(#2e9e44, 0.15); }
    .rl-pill.rl-orange { color: #c77c00; background-color: alpha(#d08000, 0.15); }
    .rl-pill.rl-red { color: #d03030; background-color: alpha(#d03030, 0.15); }
    .rl-dot { min-width: 10px; min-height: 10px; border-radius: 5px; background-color: alpha(currentColor, 0.3); }
    .rl-dot.rl-green { background-color: #2e9e44; }
    .rl-dot.rl-orange { background-color: #d08000; }
    .rl-dot.rl-red { background-color: #d03030; }
    .rl-up { color: #d03030; }
    .rl-down { color: #2e9e44; }
    .rl-header { font-weight: bold; opacity: 0.7; }
    """
}

