import AppCore
import CWin32
import DStarCore
import Foundation

/// Settings in four tabs, as in the macOS app: General, Radio, Digital modes, APRS.
@MainActor
final class SettingsWindow {
    private let model: AppModel
    private let window: H
    private let tabs: H
    private var panels: [H] = []
    private var rows: [[(label: H?, control: H, height: Double)]] = []
    private var renderers: [@MainActor () -> Void] = []
    private var rendering = false
    private var panel: H!

    private static let width = 600.0, height = 600.0

    init(model: AppModel, owner: H) {
        self.model = model
        window = rl_win_tool("ReflectorLink Settings", Win.px(SettingsWindow.width), Win.px(SettingsWindow.height), owner)!
        var weakSelf: (() -> SettingsWindow?)!
        tabs = Win.tabs(window, ["General", "Radio", "Digital modes", "APRS"], buttons: false) { i in weakSelf()?.show(i) }
        weakSelf = { [weak self] in self }
        general()
        radio()
        digital()
        aprs()
        Win.layouts[window] = { [weak self] _, _ in self?.layout() }
        layout()
        show(0)
        render()
    }

    func present() {
        render()
        rl_win_show(window)
    }

    func render() {
        rendering = true
        defer { rendering = false }
        for r in renderers { r() }
    }

    private func show(_ i: Int) {
        rl_win_tabs_select(tabs, Int32(i))
        for (n, p) in panels.enumerated() { Win.show(p, n == i) }
    }

    private func layout() {
        let w = SettingsWindow.width, h = SettingsWindow.height
        Win.move(tabs, 8, 8, w - 16, h - 16)
        let top = 8 + Win.dip(rl_win_tabs_strip(tabs)) + 8
        for (i, p) in panels.enumerated() {
            Win.move(p, 20, top, w - 40, h - top - 20)
            var y = 4.0
            for r in rows[i] {
                if let l = r.label {
                    Win.move(l, 0, y + 3, 230, 22)
                    Win.move(r.control, 240, y, w - 40 - 240, r.height)
                } else {
                    Win.move(r.control, 0, y, w - 40, r.height)
                }
                y += r.height + 8
            }
        }
    }

    // MARK: Pages

    private func general() {
        page()
        section("Station")
        entry("Callsign", mono: true, get: { $0.settings.callsign }, set: {
            $0.settings.callsign = String($1.uppercased().filter { !$0.isWhitespace }.prefix(8))
        })
        choice("Gateway module", AppModel.modules, get: { AppModel.modules.firstIndex(of: $0.settings.module) ?? 3 },
               set: { $0.settings.module = AppModel.modules[$1] })
        note(lines: 2) { $0.callsignHelp }
        section("Network")
        check("Use DExtra for XRF reflectors", get: { $0.settings.xrfUseDExtra }, set: { $0.settings.xrfUseDExtra = $1 })
        note("XLX-based XRFs also accept D-Plus; classic XRF servers need DExtra (port 30001).")
        check("Fill lost network frames with silence", get: { $0.settings.fillLostFrames }, set: { $0.settings.fillLostFrames = $1 })
        check("Look up names on radioid.net", get: { $0.lookupNames }, set: { $0.lookupNames = $1 })
    }

    private func radio() {
        page()
        section("Serial / USB")
        check("Raise DTR and RTS on open", get: { $0.raiseDTR }, set: { $0.raiseDTR = $1 })
        note("On by default, like pyserial and DroidStar. Turn off to leave them low.")
        number("Frequency sent with SET_FREQ (Hz)", get: { Double($0.settings.frequencyHz) },
               set: { if $1 >= 0, $1 <= 4_000_000_000 { $0.settings.frequencyHz = UInt32($1) } })
        section("Feedback on the radio")
        check("Spoken link announcements", get: { $0.settings.announcements }, set: { $0.settings.announcements = $1 })
        check("Confirmation burst after you unkey", get: { $0.settings.confirmTX }, set: { $0.settings.confirmTX = $1 })
        section("Bluetooth")
        number("DCS/XLX TX prebuffer (ms)", get: { Double($0.settings.bluetoothPrebufferMs) },
               set: { if $1 >= 0, $1 <= 1000 { $0.settings.bluetoothPrebufferMs = Int($1) } })
        note(lines: 3, "Bluetooth delivers frames in bursts; this holds 500 ms of audio before sending to DCS/XLX. Paired radios are listed in the port menu (the Serial Port service is found automatically); a Bluetooth COM port also works.")
    }

    private func digital() {
        page()
        section("BrandMeister")
        number("DMR ID", get: { Double($0.settings.dmr.dmrId) }, set: { if $1 >= 0, $1 <= 16_777_215 { $0.settings.dmr.dmrId = UInt32($1) } })
        entry("Hotspot password", password: true, get: { $0.dmrPassword }, set: { $0.dmrPassword = $1 })
        entry("Callsign", mono: true, get: { $0.settings.dmr.callsign }, set: { $0.settings.dmr.callsign = $1 })
        number("Talkgroup to listen to (0 = none)", get: { Double($0.settings.dmr.talkgroup) },
               set: { if $1 >= 0, $1 <= 16_777_215 { $0.settings.dmr.talkgroup = UInt32($1) } })
        note(lines: 3, "ReflectorLink connects with BrandMeister's Open DMR Terminal Protocol as your plain DMR ID. The password is the hotspot security password set in BrandMeister SelfCare, not your account password; it is stored in the Windows Credential Manager. Keying up on a talkgroup subscribes you to it.")
        number("Colour code", get: { Double($0.settings.dmr.colorCode) }, set: { if $1 >= 0, $1 <= 15 { $0.settings.dmr.colorCode = UInt8($1) } })
        section("P25, NXDN and M17")
        entry("P25 NAC (hex)", mono: true, get: { String(format: "%03X", $0.settings.p25NAC) }, set: {
            if let v = UInt32($1, radix: 16), v <= 0xFFF { $0.settings.p25NAC = v }
        })
        number("NXDN ID", get: { Double($0.settings.nxdnId) }, set: { if $1 >= 0, $1 <= 65_535 { $0.settings.nxdnId = UInt32($1) } })
        number("NXDN RAN", get: { Double($0.settings.nxdnRAN) }, set: { if $1 >= 0, $1 <= 63 { $0.settings.nxdnRAN = UInt32($1) } })
        number("M17 CAN", get: { Double($0.settings.m17CAN) }, set: { if $1 >= 0, $1 <= 15 { $0.settings.m17CAN = UInt32($1) } })
        section("Shown on BrandMeister")
        entry("Location", get: { $0.settings.dmr.location }, set: { $0.settings.dmr.location = $1 })
        entry("Description", get: { $0.settings.dmr.description }, set: { $0.settings.dmr.description = $1 })
        number("Latitude", digits: 4, get: { $0.settings.dmr.latitude }, set: { if abs($1) <= 90 { $0.settings.dmr.latitude = $1 } })
        number("Longitude", digits: 4, get: { $0.settings.dmr.longitude }, set: { if abs($1) <= 180 { $0.settings.dmr.longitude = $1 } })
    }

    private func aprs() {
        page()
        section("APRS-IS")
        check("Send D-PRS positions to APRS-IS", get: { $0.settings.aprsEnabled }, set: { $0.settings.aprsEnabled = $1 })
        entry("Server", get: { $0.settings.aprsServer }, set: { $0.settings.aprsServer = $1 })
        number("Port", get: { Double($0.settings.aprsPort) }, set: { if $1 >= 1, $1 <= 65_535 { $0.settings.aprsPort = UInt16($1) } })
        note(lines: 2, "Positions the radio sends in its slow data while you transmit are forwarded at most once a minute.")
    }

    // MARK: Form builders

    private func page() {
        panel = rl_win_panel(window)!
        panels.append(panel)
        rows.append([])
    }

    private func add(_ label: String?, _ control: H, height: Double = 24) {
        let l = label.map { Win.label(panel, $0) }
        rows[rows.count - 1].append((l, control, height))
    }

    private func section(_ title: String) { add(nil, Win.label(panel, title, Int32(RL_TITLE)), height: 24) }

    private func note(lines: Double = 1, _ text: String) { note(lines: lines) { _ in text } }

    private func note(lines: Double = 1, _ text: @escaping @MainActor (AppModel) -> String) {
        let l = Win.label(panel, "", Int32(RL_SMALL))
        rl_win_tone(l, Int32(RL_TONE_DIM))
        add(nil, l, height: 16 * lines)
        renderers.append { [unowned self] in rl_win_set_text(l, text(model)) }
    }

    private func entry(_ label: String, mono: Bool = false, password: Bool = false, get: @escaping @MainActor (AppModel) -> String,
                       set: @escaping @MainActor (AppModel, String) -> Void) {
        var weakSelf: (() -> SettingsWindow?)!
        let style = (mono ? Int32(RL_MONO) : 0) | (password ? Int32(RL_PASSWORD) : 0)
        let e = Win.edit(panel, style: style) { t in
            guard let w = weakSelf(), !w.rendering else { return }
            set(w.model, t)
        }
        weakSelf = { [weak self] in self }
        add(label, e)
        renderers.append { [unowned self] in rl_win_set_text(e, get(model)) }
    }

    /// A number field; text that doesn't parse is left alone until it does.
    private func number(_ label: String, digits: Int = 0, get: @escaping @MainActor (AppModel) -> Double,
                        set: @escaping @MainActor (AppModel, Double) -> Void) {
        var weakSelf: (() -> SettingsWindow?)!
        let e = Win.edit(panel) { t in
            guard let w = weakSelf(), !w.rendering, let v = Double(t.trimmingCharacters(in: .whitespaces)) else { return }
            set(w.model, v)
        }
        weakSelf = { [weak self] in self }
        add(label, e)
        renderers.append { [unowned self] in
            let current = Double(Win.text(e).trimmingCharacters(in: .whitespaces))
            let v = get(model)
            if current.map({ abs($0 - v) > 1e-9 }) ?? true {
                rl_win_set_text(e, digits == 0 ? String(Int64(v)) : String(format: "%.\(digits)f", v))
            }
        }
    }

    private func check(_ label: String, get: @escaping @MainActor (AppModel) -> Bool,
                       set: @escaping @MainActor (AppModel, Bool) -> Void) {
        var weakSelf: (() -> SettingsWindow?)!
        let c = Win.check(panel, label) { on in
            guard let w = weakSelf(), !w.rendering else { return }
            set(w.model, on)
        }
        weakSelf = { [weak self] in self }
        add(nil, c, height: 22)
        renderers.append { [unowned self] in rl_win_check_set(c, get(model) ? 1 : 0) }
    }

    private func choice(_ label: String, _ items: [String], get: @escaping @MainActor (AppModel) -> Int,
                        set: @escaping @MainActor (AppModel, Int) -> Void) {
        var weakSelf: (() -> SettingsWindow?)!
        let c = Win.combo(panel) { i in
            guard let w = weakSelf(), !w.rendering, i >= 0 else { return }
            set(w.model, i)
        }
        weakSelf = { [weak self] in self }
        Win.setItems(c, items)
        add(label, c)
        renderers.append { [unowned self] in rl_win_combo_select(c, Int32(get(model))) }
    }
}
