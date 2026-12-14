import AppCore
import CWin32
import Foundation

/// A Win32 window or control.
typealias H = UnsafeMutableRawPointer

/// Control factory and event routing over CWin32. Coordinates are DIPs, scaled to pixels here.
@MainActor
enum Win {
    private static var nextID: Int32 = 100
    private static var handlers: [Int32: @MainActor (Int32) -> Void] = [:]
    static var layouts: [H: @MainActor (Double, Double) -> Void] = [:]
    static var scale = 1.0

    static func start() {
        rl_win_init(eventCallback, tickCallback, layoutCallback)
        scale = rl_win_scale()
    }

    static func handle(_ id: Int32, _ code: Int32) { handlers[id]?(code) }

    private static func register(_ handler: @escaping @MainActor (Int32) -> Void) -> Int32 {
        nextID += 1
        handlers[nextID] = handler
        return nextID
    }

    static func px(_ dip: Double) -> Int32 { Int32((dip * scale).rounded()) }
    static func dip(_ px: Int32) -> Double { Double(px) / scale }

    // MARK: Controls

    static let clicked: Int32 = 0       // BN_CLICKED
    static let selChange: Int32 = 1     // CBN_SELCHANGE
    static let editChange: Int32 = 0x300 // EN_CHANGE

    static func button(_ parent: H, _ text: String, isDefault: Bool = false, _ action: @escaping @MainActor () -> Void) -> H {
        let id = register { if $0 == clicked { action() } }
        return rl_win_button(parent, id, text, isDefault ? 1 : 0)!
    }

    static func label(_ parent: H, _ text: String = "", _ style: Int32 = 0) -> H {
        rl_win_label(parent, 0, text, style)!
    }

    static func group(_ parent: H, _ title: String) -> H { rl_win_group(parent, title)! }

    static func edit(_ parent: H, style: Int32 = 0, _ onChange: @escaping @MainActor (String) -> Void = { _ in }) -> H {
        var h: H?
        let id = register { code in if code == editChange, let h { onChange(text(h)) } }
        h = rl_win_edit(parent, id, style)!
        return h!
    }

    static func combo(_ parent: H, _ onSelect: @escaping @MainActor (Int) -> Void) -> H {
        var h: H?
        let id = register { code in if code == selChange, let h { onSelect(Int(rl_win_combo_selected(h))) } }
        h = rl_win_combo(parent, id)!
        return h!
    }

    static func check(_ parent: H, _ title: String, _ onToggle: @escaping @MainActor (Bool) -> Void) -> H {
        var h: H?
        let id = register { code in if code == clicked, let h { onToggle(rl_win_check_get(h) != 0) } }
        h = rl_win_check(parent, id, title)!
        return h!
    }

    static func tabs(_ parent: H, _ names: [String], buttons: Bool, _ onSelect: @escaping @MainActor (Int) -> Void) -> H {
        var h: H?
        let id = register { code in if code == Int32(RL_EVENT_TAB), let h { onSelect(Int(rl_win_tabs_selected(h))) } }
        h = withCStrings(names) { rl_win_tabs(parent, id, $0, Int32(names.count), buttons ? 1 : 0) }!
        return h!
    }

    static func list(_ parent: H, columns: [String], widths: [Int32], header: Bool = true,
                     onSelect: @escaping @MainActor (Int) -> Void = { _ in },
                     onActivate: @escaping @MainActor (Int) -> Void = { _ in }) -> H {
        var h: H?
        let id = register { code in
            guard let h else { return }
            if code == Int32(RL_EVENT_ROW) { onSelect(Int(rl_win_list_selected(h))) }
            if code == Int32(RL_EVENT_ACTIVATE) { onActivate(Int(rl_win_list_selected(h))) }
        }
        h = withCStrings(columns) { cols in
            widths.withUnsafeBufferPointer { rl_win_list(parent, id, cols, $0.baseAddress, Int32(columns.count), header ? 1 : 0) }
        }!
        return h!
    }

    // MARK: Values

    static func text(_ h: H) -> String {
        var buf = [CChar](repeating: 0, count: 4096)
        let n = rl_win_get_text(h, &buf, 4096)
        return String(decoding: buf[0..<Int(max(0, n))].map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }

    static func setItems(_ combo: H, _ items: [String]) {
        withCStrings(items) { rl_win_combo_items(combo, $0, Int32(items.count)) }
    }

    static func setRows(_ list: H, _ rows: [[String]]) {
        let cols = rows.first?.count ?? 1
        let flat = rows.flatMap { $0 }
        withCStrings(flat) { rl_win_list_rows(list, $0, Int32(rows.count), Int32(cols)) }
    }

    static func tone(_ h: H, _ t: Tone) {
        switch t {
        case .on: rl_win_tone(h, Int32(RL_TONE_GREEN))
        case .busy: rl_win_tone(h, Int32(RL_TONE_ORANGE))
        case .alert: rl_win_tone(h, Int32(RL_TONE_RED))
        case .off: rl_win_tone(h, Int32(RL_TONE_DIM))
        }
    }

    static func show(_ h: H, _ on: Bool) { rl_win_visible(h, on ? 1 : 0) }
    static func enable(_ h: H, _ on: Bool) { rl_win_enable(h, on ? 1 : 0) }

    static func move(_ h: H, _ x: Double, _ y: Double, _ w: Double, _ hgt: Double) {
        rl_win_move(h, px(x), px(y), px(max(w, 1)), px(max(hgt, 1)))
    }

    static func withCStrings<R>(_ strings: [String], _ body: (UnsafePointer<UnsafePointer<CChar>?>?) -> R) -> R {
        let c = strings.map { strdup($0) }
        defer { c.forEach { free($0) } }
        return c.withUnsafeBufferPointer { buf in
            buf.baseAddress!.withMemoryRebound(to: UnsafePointer<CChar>?.self, capacity: max(1, strings.count)) { body($0) }
        }
    }
}

private let eventCallback: rl_event_fn = { id, code in
    MainActor.assumeIsolated { Win.handle(id, code) }
}

/// Swift's main actor runs on the main dispatch queue, which the Win32 message loop does not service: every 10 ms
/// the Foundation run loop takes one pass, which drains it.
private let tickCallback: rl_tick_fn = {
    _ = RunLoop.main.run(mode: .default, before: Date())
}

private let layoutCallback: rl_layout_fn = { window, w, h in
    guard let window else { return }
    MainActor.assumeIsolated { Win.layouts[window]?(Win.dip(w), Win.dip(h)) }
}

/// Places controls left to right in rows, top to bottom (DIPs).
struct Flow {
    var x: Double
    var y: Double
    let width: Double
    var gap = 8.0

    init(x: Double, y: Double, width: Double) {
        self.x = x
        self.y = y
        self.width = width
    }

    /// Lays out one row; a nil width shares what the fixed widths leave.
    @MainActor
    mutating func row(_ height: Double = 26, _ items: [(H, Double?)], rowGap: Double = 10) {
        let fixed = items.compactMap(\.1).reduce(0, +) + gap * Double(max(0, items.count - 1))
        let flexCount = Double(items.filter { $0.1 == nil }.count)
        let flex = flexCount > 0 ? max(20, (width - fixed) / flexCount) : 0
        var cx = x
        for (h, w) in items {
            let iw = w ?? flex
            Win.move(h, cx, y, iw, height)
            cx += iw + gap
        }
        y += height + rowGap
    }

    /// One control spanning the row.
    @MainActor
    mutating func full(_ h: H, _ height: Double = 26, rowGap: Double = 10) { row(height, [(h, nil)], rowGap: rowGap) }
}
