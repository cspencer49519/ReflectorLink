import AppCore
import CGtk
import DStarCore
import Foundation

/// Settings in four tabs, as in the macOS app: General, Radio, Digital modes, APRS.
@MainActor
final class SettingsWindow {
    private let model: AppModel
    private let window: W
    private var renderers: [@MainActor () -> Void] = []
    private var rendering = false
    private var grid: W!
    private var row: Int32 = 0

    init(model: AppModel, parent: W) {
        self.model = model
        window = rl_window_new()!
        rl_window_set_title(window, "ReflectorLink Settings")
        rl_window_set_default_size(window, 560, 520)
        rl_window_set_transient_for(window, parent)
        rl_window_set_hide_on_close(window)

        let tabs = rl_notebook()!
        rl_notebook_add(tabs, general(), "General")
        rl_notebook_add(tabs, radio(), "Radio")
        rl_notebook_add(tabs, digital(), "Digital modes")
        rl_notebook_add(tabs, aprs(), "APRS")
        rl_window_set_child(window, tabs)
        render()
    }

    func present() { rl_window_present(window) }

    func render() {
        rendering = true
        defer { rendering = false }
        for r in renderers { r() }
    }

    // MARK: Pages

    private func general() -> W {
        page()
        section("Station")
        entry("Callsign", mono: true, get: { $0.settings.callsign }, set: {
            $0.settings.callsign = String($1.uppercased().filter { !$0.isWhitespace }.prefix(8))
        })
        choice("Gateway module", AppModel.modules, get: { AppModel.modules.firstIndex(of: $0.settings.module) ?? 3 },
               set: { $0.settings.module = AppModel.modules[$1] })
        note { $0.callsignHelp }
        section("Network")
        check("Use DExtra for XRF reflectors", get: { $0.settings.xrfUseDExtra }, set: { $0.settings.xrfUseDExtra = $1 })
        note("XLX-based XRFs also accept D-Plus; classic XRF servers need DExtra (port 30001).")
        check("Fill lost network frames with silence", get: { $0.settings.fillLostFrames }, set: { $0.settings.fillLostFrames = $1 })
        check("Look up names on radioid.net", get: { $0.lookupNames }, set: { $0.lookupNames = $1 })
        return finish()
    }

    private func radio() -> W {
        page()
        section("Serial / USB")
        check("Raise DTR and RTS on open", get: { $0.raiseDTR }, set: { $0.raiseDTR = $1 })
        note("On by default, like pyserial and DroidStar. Turn off to leave them low.")
        spin("Frequency sent with SET_FREQ (Hz)", 0, 4_000_000_000, 5000, get: { Double($0.settings.frequencyHz) },
             set: { $0.settings.frequencyHz = UInt32($1) })
        section("Feedback on the radio")
        check("Spoken link announcements", get: { $0.settings.announcements }, set: { $0.settings.announcements = $1 })
        check("Confirmation burst after you unkey", get: { $0.settings.confirmTX }, set: { $0.settings.confirmTX = $1 })
        section("Bluetooth")
        spin("DCS/XLX TX prebuffer (ms)", 0, 1000, 100, get: { Double($0.settings.bluetoothPrebufferMs) },
             set: { $0.settings.bluetoothPrebufferMs = Int($1) })
        note("Bluetooth delivers frames in bursts; this holds 500 ms of audio before sending to DCS/XLX.")
        #if os(Linux)
        note("Bluetooth devices paired with bluetoothctl are listed in the port menu (the app finds the Serial Port channel by SDP). An rfcomm tty bound by hand also works.")
        #endif
        return finish()
    }

    private func digital() -> W {
        page()
        section("BrandMeister")
        spin("DMR ID", 0, 16_777_215, 1, get: { Double($0.settings.dmr.dmrId) }, set: { $0.settings.dmr.dmrId = UInt32($1) })
        password("Hotspot password", get: { $0.dmrPassword }, set: { $0.dmrPassword = $1 })
        entry("Callsign", mono: true, get: { $0.settings.dmr.callsign }, set: { $0.settings.dmr.callsign = $1 })
        spin("Talkgroup to listen to (0 = none)", 0, 16_777_215, 1, get: { Double($0.settings.dmr.talkgroup) },
             set: { $0.settings.dmr.talkgroup = UInt32($1) })
        note { _ in
            "ReflectorLink connects with BrandMeister's Open DMR Terminal Protocol as your plain DMR ID. The password is the hotspot security password set in BrandMeister SelfCare, not your account password; it is stored \(SettingsWindow.secretPlace). Keying up on a talkgroup subscribes you to it."
        }
        section("Air interface")
        spin("Colour code", 0, 15, 1, get: { Double($0.settings.dmr.colorCode) }, set: { $0.settings.dmr.colorCode = UInt8($1) })
        note("Simplex (DMO) on timeslot 2, like an MMDVM simplex hotspot.")
        section("P25, NXDN and M17")
        entry("P25 NAC (hex)", mono: true, get: { String(format: "%03X", $0.settings.p25NAC) }, set: {
            if let v = UInt32($1, radix: 16), v <= 0xFFF { $0.settings.p25NAC = v }
        })
        spin("NXDN ID", 0, 65_535, 1, get: { Double($0.settings.nxdnId) }, set: { $0.settings.nxdnId = UInt32($1) })
        spin("NXDN RAN", 0, 63, 1, get: { Double($0.settings.nxdnRAN) }, set: { $0.settings.nxdnRAN = UInt32($1) })
        spin("M17 CAN", 0, 15, 1, get: { Double($0.settings.m17CAN) }, set: { $0.settings.m17CAN = UInt32($1) })
        note("P25 uses your DMR ID. NAC 293, RAN 1 and CAN 0 are the MMDVMHost defaults; YSF and M17 need only your callsign.")
        section("Shown on BrandMeister")
        entry("Location", get: { $0.settings.dmr.location }, set: { $0.settings.dmr.location = $1 })
        entry("Description", get: { $0.settings.dmr.description }, set: { $0.settings.dmr.description = $1 })
        spin("Latitude", -90, 90, 0.0001, digits: 4, get: { $0.settings.dmr.latitude }, set: { $0.settings.dmr.latitude = $1 })
        spin("Longitude", -180, 180, 0.0001, digits: 4, get: { $0.settings.dmr.longitude }, set: { $0.settings.dmr.longitude = $1 })
        entry("Options (RPTO, optional)", get: { $0.settings.dmr.options }, set: { $0.settings.dmr.options = $1 })
        return finish()
    }

    private func aprs() -> W {
        page()
        section("APRS-IS")
        check("Send D-PRS positions to APRS-IS", get: { $0.settings.aprsEnabled }, set: { $0.settings.aprsEnabled = $1 })
        entry("Server", get: { $0.settings.aprsServer }, set: { $0.settings.aprsServer = $1 })
        spin("Port", 1, 65_535, 1, get: { Double($0.settings.aprsPort) }, set: { $0.settings.aprsPort = UInt16($1) })
        note("Positions the radio sends in its slow data while you transmit are forwarded at most once a minute.")
        return finish()
    }

    static var secretPlace: String {
        #if os(Windows)
        "in the Windows Credential Manager"
        #else
        "in ~/.config/ReflectorLink/secrets.json, readable only by you"
        #endif
    }

    // MARK: Form builders

    private func page() {
        grid = rl_grid(8, 14)
        row = 0
        rl_margin(grid, 18)
    }

    private func finish() -> W { rl_scrolled(grid)! }

    private func add(_ label: String?, _ control: W) {
        if let label {
            let l = Gtk.label(label)
            rl_grid_attach(grid, l, 0, row, 1)
            rl_hexpand(control, 1)
            rl_grid_attach(grid, control, 1, row, 1)
        } else {
            rl_grid_attach(grid, control, 0, row, 2)
        }
        row += 1
    }

    private func section(_ title: String) {
        let l = Gtk.label(title, "rl-title")
        if row > 0 { rl_margin(l, 0); gtk_widget_set_margin_top(l, 10) }
        add(nil, l)
    }

    private func note(_ text: String) { note { _ in text } }

    private func note(_ text: @escaping @MainActor (AppModel) -> String) {
        let l = Gtk.label("", "rl-dim", "rl-small")
        rl_label_wrap(l, 70)
        add(nil, l)
        renderers.append { [unowned self] in rl_label_set(l, text(model)) }
    }

    private func entry(_ label: String, mono: Bool = false, get: @escaping @MainActor (AppModel) -> String,
                       set: @escaping @MainActor (AppModel, String) -> Void) {
        let e = rl_entry(nil)!
        if mono { rl_add_class(e, "rl-mono") }
        Gtk.on(e, "changed") { [unowned self] in if !rendering { set(model, Gtk.text(e)) } }
        add(label, e)
        renderers.append { [unowned self] in Gtk.setText(e, get(model)) }
    }

    private func password(_ label: String, get: @escaping @MainActor (AppModel) -> String,
                          set: @escaping @MainActor (AppModel, String) -> Void) {
        let e = rl_password_entry()!
        Gtk.on(e, "changed") { [unowned self] in if !rendering { set(model, Gtk.text(e)) } }
        add(label, e)
        renderers.append { [unowned self] in Gtk.setText(e, get(model)) }
    }

    private func check(_ label: String, get: @escaping @MainActor (AppModel) -> Bool,
                       set: @escaping @MainActor (AppModel, Bool) -> Void) {
        let c = rl_check(label)!
        Gtk.on(c, "toggled") { [unowned self] in if !rendering { set(model, rl_check_active(c) != 0) } }
        add(nil, c)
        renderers.append { [unowned self] in rl_check_set(c, get(model) ? 1 : 0) }
    }

    private func spin(_ label: String, _ min: Double, _ max: Double, _ step: Double, digits: Int32 = 0,
                      get: @escaping @MainActor (AppModel) -> Double, set: @escaping @MainActor (AppModel, Double) -> Void) {
        let s = rl_spin(min, max, step)!
        rl_spin_digits(s, digits)
        Gtk.on(s, "value-changed") { [unowned self] in if !rendering { set(model, rl_spin_value(s)) } }
        add(label, s)
        renderers.append { [unowned self] in
            let v = get(model)
            if abs(rl_spin_value(s) - v) > 1e-9 { rl_spin_set(s, v) }
        }
    }

    private func choice(_ label: String, _ items: [String], get: @escaping @MainActor (AppModel) -> Int,
                        set: @escaping @MainActor (AppModel, Int) -> Void) {
        let d = rl_dropdown(0)!
        Gtk.setItems(d, items)
        Gtk.on(d, "notify::selected", arity: 1) { [unowned self] in
            let i = Int(rl_dropdown_selected(d))
            if !rendering, i >= 0 { set(model, i) }
        }
        add(label, d)
        renderers.append { [unowned self] in rl_dropdown_select(d, Int32(get(model))) }
    }
}
