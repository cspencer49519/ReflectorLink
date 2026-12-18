import AppCore
import CWin32
import DStarCore
import Foundation
import Observation

/// The main window: page tabs (Dashboard, Last Heard, Favorites, Log) over a status bar showing radio, link and
/// QSO state. Controls are created once; render() copies the model into them after every observed change.
@MainActor
final class MainWindow {
    let model: AppModel
    let window: H
    private var settings: SettingsWindow?
    private var rendering = false
    private var size = (w: 1000.0, h: 700.0)
    private var layoutKey = ""

    private let pageTabs: H
    private let settingsButton: H
    private let refreshButton: H
    private let statusBar: H
    private var pages: [H] = []

    // Dashboard
    private let dashboard: H
    private let modeTabs: H
    private let modeWarning: H
    private let nowGroup: H
    private let nowCall: H
    private let nowSuffix: H
    private let nowName: H
    private let nowDetail: H
    private let nowExtras: H

    // Radio card
    private let radioGroup: H
    private let portCombo: H
    private var portChoices: [RadioChoice?] = []
    private var portLabels: [String] = []
    private let portRefresh: H
    private let connectButton: H
    private let radioStatus: H
    private let modemLabels: [H]
    private let modemDescription: H
    private let modemModes: H
    private let modemBuffer: H
    private let modemHelp: H

    // D-STAR reflector card
    private let reflectorPanel: H
    private let reflectorGroup: H
    private let callsignWarn: H
    private let callsignEdit: H
    private let callsignSave: H
    private let kindTabs: H
    private let reflectorEdit: H
    private let reflectorCombo: H
    private var reflectorNames: [String] = []
    private let moduleLabel: H
    private let moduleCombo: H
    private let favoriteButton: H
    private let linkButton: H
    private let unlinkButton: H
    private let linkStatus: H
    private let linkDetail: H
    private let hostsUpdated: H
    private let hostsRefresh: H

    // BrandMeister card
    private let dmrPanel: H
    private let dmrGroup: H
    private let dmrWarn: H
    private let dmrOpenSettings: H
    private let masterCombo: H
    private var masterLabels: [String] = []
    private let masterRefresh: H
    private let dmrConnect: H
    private let dmrStatus: H
    private let dmrInfo: H
    private let dmrHelp: H

    // YSF / FCS / P25 / NXDN / M17 card
    private let modePanel: H
    private let modeGroup: H
    private let ysfTabs: H
    private let modeSearch: H
    private let modeList: H
    private var modeListIDs: [String] = []
    private var modeListKey = ""
    private let customHostEdit: H
    private let customHostAdd: H
    private let customHostRemove: H
    private let customHostError: H
    private var customError: String?
    private var customCue = ""
    private let m17Label: H
    private let m17Combo: H
    private let modeLink: H
    private let modeStatus: H
    private let modeDetail: H
    private let modeCount: H
    private let modeRefresh: H

    // Last heard, favorites, log
    private let heardPanel: H
    private let heardList: H
    private var heardKey = ""
    private let favoritesPanel: H
    private let favoritesList: H
    private var favoritesKey = ""
    private let favoriteLink: H
    private let favoriteUp: H
    private let favoriteRemove: H
    private let favoriteEdit: H
    private let favoriteAdd: H
    private let logPanel: H
    private let traceCheck: H
    private let logCopy: H
    private let logClear: H
    private let logFolder: H
    private let logEdit: H
    private var logLastID: UUID?

    init(model: AppModel) {
        self.model = model
        let s = Win.self
        let main = rl_win_main("ReflectorLink", s.px(1000), s.px(700), s.px(900), s.px(640))!
        window = main
        var weakSelf: (() -> MainWindow?)!

        pageTabs = s.tabs(main, ["Dashboard", "Last Heard", "Favorites", "Log"], buttons: false) { i in
            weakSelf()?.showPage(i)
        }
        settingsButton = s.button(main, "Settings…") { weakSelf()?.showSettings() }
        refreshButton = s.button(main, "Refresh lists") {
            guard let m = weakSelf()?.model else { return }
            Task { await m.refreshHosts() }
            Task { await m.refreshModeHosts() }
        }
        statusBar = [Int32(170), 330, 120].withUnsafeBufferPointer { rl_win_statusbar(main, $0.baseAddress, 3)! }

        // Dashboard
        dashboard = rl_win_panel(main)!
        let d = dashboard
        modeTabs = s.tabs(d, RadioMode.allCases.map(\.rawValue), buttons: true) { i in
            guard let w = weakSelf(), !w.rendering else { return }
            w.model.settings.mode = RadioMode.allCases[i]
        }
        modeWarning = s.label(d, "", Int32(RL_SMALL))
        rl_win_tone(modeWarning, Int32(RL_TONE_ORANGE))
        nowGroup = s.group(d, "Now")
        nowCall = s.label(d, "Idle", Int32(RL_BIG))
        nowSuffix = s.label(d, "", Int32(RL_MONO))
        nowName = s.label(d, "", Int32(RL_ELLIPSIS))
        nowDetail = s.label(d, "")
        nowExtras = s.label(d, "", Int32(RL_MONO) | Int32(RL_RIGHT))
        for l in [nowSuffix, nowName, nowDetail, nowExtras] { rl_win_tone(l, Int32(RL_TONE_DIM)) }

        radioGroup = s.group(d, "Radio")
        portCombo = s.combo(d) { i in
            guard let w = weakSelf(), !w.rendering, i >= 0, i < w.portChoices.count else { return }
            w.model.radioChoice = w.portChoices[i]
        }
        portRefresh = s.button(d, "↻") { weakSelf()?.model.refreshDevices() }
        rl_win_tooltip(portRefresh, "Rescan serial ports and paired Bluetooth devices")
        connectButton = s.button(d, "Connect", isDefault: true) {
            guard let m = weakSelf()?.model else { return }
            if m.radioActive { m.disconnectRadio() } else { m.connectRadio() }
        }
        radioStatus = s.label(d, "", Int32(RL_RIGHT) | Int32(RL_ELLIPSIS))
        modemLabels = ["Modem", "Modes", "Buffer"].map { s.label(d, $0) }
        for l in modemLabels { rl_win_tone(l, Int32(RL_TONE_DIM)) }
        modemDescription = s.label(d, "")
        modemModes = s.label(d, "")
        modemBuffer = rl_win_progress(d, 127)!
        rl_win_tooltip(modemBuffer, "D-STAR frames of free space the radio reports; frames are held while it is ≤ 32")
        modemHelp = s.label(d, AppModel.modemHelp, Int32(RL_SMALL))
        rl_win_tone(modemHelp, Int32(RL_TONE_DIM))

        // D-STAR
        reflectorPanel = rl_win_panel(d)!
        let r = reflectorPanel
        reflectorGroup = s.group(r, "Reflector")
        callsignWarn = s.label(r, "Enter your callsign to link", Int32(RL_BOLD))
        rl_win_tone(callsignWarn, Int32(RL_TONE_ORANGE))
        callsignEdit = s.edit(r, style: Int32(RL_MONO))
        callsignSave = s.button(r, "Save callsign") {
            guard let w = weakSelf() else { return }
            let t = Win.text(w.callsignEdit)
            if t.trimmingCharacters(in: .whitespaces).count >= 3 { w.model.setCallsign(t) }
        }
        kindTabs = s.tabs(r, ReflectorKind.allCases.map(\.rawValue), buttons: true) { i in
            guard let w = weakSelf(), !w.rendering else { return }
            w.model.selectKind(ReflectorKind.allCases[i])
        }
        reflectorEdit = s.edit(r, style: Int32(RL_MONO)) { t in
            guard let w = weakSelf(), !w.rendering else { return }
            w.model.selectedName = t
        }
        reflectorCombo = s.combo(r) { i in
            guard let w = weakSelf(), !w.rendering, i >= 0, i < w.reflectorNames.count else { return }
            w.model.selectedName = w.reflectorNames[i]
        }
        rl_win_tooltip(reflectorCombo, "Browse reflectors (type the first characters to jump)")
        moduleLabel = s.label(r, "Module")
        rl_win_tone(moduleLabel, Int32(RL_TONE_DIM))
        moduleCombo = s.combo(r) { i in
            guard let w = weakSelf(), !w.rendering, i >= 0 else { return }
            w.model.selectedModule = AppModel.modules[i]
        }
        s.setItems(moduleCombo, AppModel.modules)
        favoriteButton = s.button(r, "☆") {
            guard let m = weakSelf()?.model else { return }
            m.normalizeSelection()
            m.toggleFavorite(m.selectedFavoriteKey)
        }
        rl_win_tooltip(favoriteButton, "Add to favorites")
        linkButton = s.button(r, "Link", isDefault: true) { weakSelf()?.model.linkSelected() }
        unlinkButton = s.button(r, "Unlink") { weakSelf()?.model.unlink() }
        linkStatus = s.label(r, "", Int32(RL_RIGHT) | Int32(RL_ELLIPSIS))
        linkDetail = s.label(r, "", Int32(RL_MONO) | Int32(RL_ELLIPSIS))
        rl_win_tone(linkDetail, Int32(RL_TONE_DIM))
        hostsUpdated = s.label(r, "", Int32(RL_SMALL))
        rl_win_tone(hostsUpdated, Int32(RL_TONE_DIM))
        hostsRefresh = s.button(r, "Refresh") {
            guard let m = weakSelf()?.model else { return }
            Task { await m.refreshHosts() }
        }

        // BrandMeister
        dmrPanel = rl_win_panel(d)!
        let b = dmrPanel
        dmrGroup = s.group(b, "BrandMeister")
        dmrWarn = s.label(b, "Set your DMR ID and hotspot password in Settings → Digital modes", Int32(RL_BOLD))
        rl_win_tone(dmrWarn, Int32(RL_TONE_ORANGE))
        dmrOpenSettings = s.button(b, "Open Settings") { weakSelf()?.showSettings() }
        masterCombo = s.combo(b) { i in
            guard let w = weakSelf(), !w.rendering, i >= 1, i - 1 < w.model.bmMasters.count else { return }
            w.model.selectMaster(w.model.bmMasters[i - 1])
        }
        masterRefresh = s.button(b, "↻") {
            guard let m = weakSelf()?.model else { return }
            Task { await m.refreshMasters() }
        }
        rl_win_tooltip(masterRefresh, "Reload the BrandMeister master list")
        dmrConnect = s.button(b, "Connect", isDefault: true) {
            guard let m = weakSelf()?.model else { return }
            if m.dmrLinkState.isActive { m.disconnectDMR() } else { m.connectDMR() }
        }
        dmrStatus = s.label(b, "", Int32(RL_RIGHT) | Int32(RL_ELLIPSIS))
        dmrInfo = s.label(b, "", Int32(RL_MONO))
        rl_win_tone(dmrInfo, Int32(RL_TONE_DIM))
        dmrHelp = s.label(b, AppModel.dmrHelp, Int32(RL_SMALL))
        rl_win_tone(dmrHelp, Int32(RL_TONE_DIM))

        // Other modes
        modePanel = rl_win_panel(d)!
        let p = modePanel
        modeGroup = s.group(p, "System Fusion")
        ysfTabs = s.tabs(p, ["YSF reflectors", "FCS rooms"], buttons: true) { i in
            guard let w = weakSelf(), !w.rendering else { return }
            w.model.ysfNetwork = i == 0 ? .ysf : .fcs
        }
        modeSearch = s.edit(p) { _ in weakSelf()?.renderModeList() }
        modeList = s.list(p, columns: ["Entry"], widths: [400], header: false, onSelect: { i in
            guard let w = weakSelf(), !w.rendering, let n = w.model.currentModeNetwork, i >= 0, i < w.modeListIDs.count else { return }
            w.model.modeSelection[n.rawValue] = w.modeListIDs[i]
        }, onActivate: { _ in
            guard let m = weakSelf()?.model, !m.modeLinkState.isActive else { return }
            m.linkMode()
        })
        customHostEdit = s.edit(p, style: Int32(RL_MONO)) { t in
            guard let w = weakSelf() else { return }
            Win.enable(w.customHostAdd, !t.trimmingCharacters(in: .whitespaces).isEmpty)
        }
        rl_win_tooltip(customHostEdit, AppModel.customHostHelp)
        customHostAdd = s.button(p, "Add") { weakSelf()?.addCustomHost() }
        Win.enable(customHostAdd, false)
        customHostRemove = s.button(p, "Remove") { weakSelf()?.model.removeSelectedCustomHost() }
        rl_win_tooltip(customHostRemove, "Remove the selected custom host")
        customHostError = s.label(p, "", Int32(RL_SMALL) | Int32(RL_ELLIPSIS))
        rl_win_tone(customHostError, Int32(RL_TONE_RED))
        m17Label = s.label(p, "Module")
        rl_win_tone(m17Label, Int32(RL_TONE_DIM))
        m17Combo = s.combo(p) { i in
            guard let w = weakSelf(), !w.rendering, i >= 0 else { return }
            w.model.m17Module = AppModel.modules[i]
        }
        s.setItems(m17Combo, AppModel.modules)
        modeLink = s.button(p, "Link", isDefault: true) {
            guard let m = weakSelf()?.model else { return }
            if m.modeLinkState.isActive { m.unlinkMode() } else { m.linkMode() }
        }
        modeStatus = s.label(p, "", Int32(RL_RIGHT) | Int32(RL_ELLIPSIS))
        modeDetail = s.label(p, "", Int32(RL_MONO) | Int32(RL_ELLIPSIS))
        rl_win_tone(modeDetail, Int32(RL_TONE_DIM))
        modeCount = s.label(p, "", Int32(RL_SMALL))
        rl_win_tone(modeCount, Int32(RL_TONE_DIM))
        modeRefresh = s.button(p, "Refresh") {
            guard let m = weakSelf()?.model else { return }
            Task { await m.refreshModeHosts() }
        }

        // Last heard
        heardPanel = rl_win_panel(main)!
        heardList = s.list(heardPanel, columns: ["Time", "Call", "Suffix", "Name", "Via", ""], widths: [80, 100, 60, 280, 130, 30])

        // Favorites
        favoritesPanel = rl_win_panel(main)!
        let f = favoritesPanel
        favoritesList = s.list(f, columns: ["Favorite", "Status"], widths: [160, 120], onActivate: { i in
            guard let m = weakSelf()?.model, i >= 0, i < m.favorites.count else { return }
            m.link(favorite: m.favorites[i])
        })
        favoriteLink = s.button(f, "Link") {
            guard let w = weakSelf() else { return }
            let i = Int(rl_win_list_selected(w.favoritesList))
            if i >= 0, i < w.model.favorites.count { w.model.link(favorite: w.model.favorites[i]) }
        }
        favoriteUp = s.button(f, "Move up") {
            guard let w = weakSelf() else { return }
            let i = Int(rl_win_list_selected(w.favoritesList))
            if i > 0, i < w.model.favorites.count {
                w.model.favorites.swapAt(i, i - 1)
                rl_win_list_select(w.favoritesList, Int32(i - 1))
            }
        }
        favoriteRemove = s.button(f, "Remove") {
            guard let w = weakSelf() else { return }
            let i = Int(rl_win_list_selected(w.favoritesList))
            if i >= 0, i < w.model.favorites.count { w.model.favorites.remove(at: i) }
        }
        favoriteEdit = s.edit(f, style: Int32(RL_MONO))
        favoriteAdd = s.button(f, "Add") {
            guard let w = weakSelf() else { return }
            if w.model.addFavorite(Win.text(w.favoriteEdit)) { rl_win_set_text(w.favoriteEdit, "") }
        }

        // Log
        logPanel = rl_win_panel(main)!
        traceCheck = s.check(logPanel, "Packet trace") { on in
            guard let w = weakSelf(), !w.rendering else { return }
            w.model.settings.trafficLog = on
        }
        rl_win_tooltip(traceCheck, "Log every serial and network packet in hex")
        logCopy = s.button(logPanel, "Copy") {
            guard let m = weakSelf()?.model else { return }
            rl_win_copy(m.logText)
        }
        logClear = s.button(logPanel, "Clear") { weakSelf()?.model.clearLog() }
        rl_win_tooltip(logClear, "Clear this view; the log file keeps everything")
        logFolder = s.button(logPanel, "Open Log Folder") {
            guard let m = weakSelf()?.model else { return }
            m.logFile.flush()
            try? FileManager.default.createDirectory(at: m.logFile.directory, withIntermediateDirectories: true)
            if rl_win_open(m.logFolderText) == 0 {
                m.append("Log files are in \(m.logFolderText)")
            }
        }
        rl_win_tooltip(logFolder, "\(model.logFolderText): a file a day, the last \(LogFile.keepDays) days kept")
        logEdit = s.edit(logPanel, style: Int32(RL_LOG))

        pages = [dashboard, heardPanel, favoritesPanel, logPanel]
        weakSelf = { [weak self] in self }
        Win.layouts[window] = { [weak self] w, h in
            self?.size = (w, h)
            self?.layout()
        }
        if model.settings.callsign.isEmpty { model.append("Set your callsign in Settings before linking.") }
        showPage(0)
        observe()
    }

    func present() {
        var w: Int32 = 0, h: Int32 = 0
        rl_win_client_size(window, &w, &h)
        size = (Win.dip(w), Win.dip(h))
        layout()
        rl_win_show(window)
    }

    private func showPage(_ i: Int) {
        rl_win_tabs_select(pageTabs, Int32(i))
        for (n, p) in pages.enumerated() { Win.show(p, n == i) }
    }

    private func showSettings() {
        if settings == nil { settings = SettingsWindow(model: model, owner: window) }
        settings?.present()
    }

    // MARK: - Layout

    private func layout() {
        let (w, h) = size
        let s = Win.self
        s.move(pageTabs, 8, 8, w - 16, h - 8 - 30)
        s.move(refreshButton, w - 16 - 110 - 8 - 100, 6, 110, 26)
        s.move(settingsButton, w - 16 - 100, 6, 100, 26)
        rl_win_move(statusBar, 0, 0, 0, 0)
        let strip = Win.dip(rl_win_tabs_strip(pageTabs))
        let top = 8 + strip + 6
        let pageH = h - top - 32
        for p in pages { s.move(p, 14, top, w - 28, pageH) }
        layoutDashboard(width: w - 28)
        layoutLists(width: w - 28, height: pageH)
        layoutKey = currentLayoutKey
    }

    /// What changes the dashboard's arrangement.
    private var currentLayoutKey: String {
        let m = model
        return "\(m.settings.mode)|\(m.settings.callsign.isEmpty)|\(m.radioVersion != nil)|\(m.radioConnected)|\(m.dmrNeedsSetup)|\(m.modemWarning != nil)|\(m.canAddCustomHost)|\(customError != nil)"
    }

    private func layoutDashboard(width W: Double) {
        let s = Win.self
        let m = model
        s.move(modeTabs, 0, 4, 6 * 72, 28)
        s.move(modeWarning, 6 * 72 + 16, 4, W - 6 * 72 - 16, 34)

        // Now playing
        s.move(nowGroup, 0, 44, W, 104)
        s.move(nowCall, 16, 66, 330, 50)
        s.move(nowSuffix, 350, 88, 90, 22)
        s.move(nowName, 16, 118, 420, 22)
        s.move(nowDetail, 450, 66, W - 466, 22)
        s.move(nowExtras, 450, 92, W - 466, 46)

        // Radio card
        let gy = 160.0, gw = 350.0
        var f = Flow(x: 14, y: gy + 26, width: gw - 28)
        f.row(26, [(portCombo, nil), (portRefresh, 32)])
        f.row(28, [(connectButton, 110), (radioStatus, nil)])
        let hasVersion = m.radioVersion != nil
        for c in modemLabels + [modemDescription, modemModes, modemBuffer] { s.show(c, hasVersion) }
        s.show(modemHelp, !hasVersion && m.radioConnected)
        if hasVersion {
            f.row(36, [(modemLabels[0], 60), (modemDescription, nil)], rowGap: 4)
            f.row(20, [(modemLabels[1], 60), (modemModes, nil)], rowGap: 6)
            f.row(16, [(modemLabels[2], 60), (modemBuffer, 150)])
        } else if m.radioConnected {
            f.full(modemHelp, 64)
        }
        s.move(radioGroup, 0, gy, gw, max(f.y - gy + 4, 120))

        // Right-hand card
        let rx = gw + 14, rw = W - rx
        for p in [reflectorPanel, dmrPanel, modePanel] { s.move(p, rx, gy, rw, 420) }
        s.show(reflectorPanel, m.settings.mode == .dstar)
        s.show(dmrPanel, m.settings.mode == .dmr)
        s.show(modePanel, ![.dstar, .dmr].contains(m.settings.mode))

        // D-STAR
        f = Flow(x: 14, y: 26, width: rw - 28)
        let needCall = m.settings.callsign.isEmpty
        for c in [callsignWarn, callsignEdit, callsignSave] { s.show(c, needCall) }
        if needCall {
            f.full(callsignWarn, 20, rowGap: 4)
            f.row(26, [(callsignEdit, 160), (callsignSave, 120)])
        }
        f.row(28, [(kindTabs, 4 * 60)])
        f.row(26, [(reflectorEdit, 100), (reflectorCombo, nil), (moduleLabel, 48), (moduleCombo, 56), (favoriteButton, 32)])
        f.row(28, [(linkButton, 90), (unlinkButton, 90), (linkStatus, nil)])
        f.full(linkDetail, 20, rowGap: 6)
        f.row(26, [(hostsUpdated, nil), (hostsRefresh, 90)])
        s.move(reflectorGroup, 0, 0, rw, f.y + 4)

        // BrandMeister
        f = Flow(x: 14, y: 26, width: rw - 28)
        s.show(dmrWarn, m.dmrNeedsSetup)
        s.show(dmrOpenSettings, m.dmrNeedsSetup)
        if m.dmrNeedsSetup {
            f.full(dmrWarn, 36, rowGap: 4)
            f.row(26, [(dmrOpenSettings, 130)])
        }
        f.row(26, [(masterCombo, nil), (masterRefresh, 32)])
        f.row(28, [(dmrConnect, 110), (dmrStatus, nil)])
        f.full(dmrInfo, 20, rowGap: 6)
        f.full(dmrHelp, 36)
        s.move(dmrGroup, 0, 0, rw, f.y + 4)

        // Other modes
        f = Flow(x: 14, y: 26, width: rw - 28)
        let isYSF = m.settings.mode == .ysf, isM17 = m.settings.mode == .m17
        s.show(ysfTabs, isYSF)
        if isYSF { f.row(28, [(ysfTabs, 260)]) }
        f.full(modeSearch, 24)
        f.full(modeList, 160)
        rl_win_list_fit(modeList)
        let custom = m.canAddCustomHost
        for h in [customHostEdit, customHostAdd, customHostRemove] { s.show(h, custom) }
        if custom { f.row(26, [(customHostEdit, nil), (customHostAdd, 70), (customHostRemove, 80)], rowGap: customError == nil ? 10 : 4) }
        s.show(customHostError, custom && customError != nil)
        if custom, customError != nil { f.full(customHostError, 20) }
        s.show(m17Label, isM17)
        s.show(m17Combo, isM17)
        if isM17 { f.row(26, [(m17Label, 56), (m17Combo, 70)]) }
        f.row(28, [(modeLink, 110), (modeStatus, nil)])
        f.full(modeDetail, 20, rowGap: 6)
        f.row(26, [(modeCount, nil), (modeRefresh, 90)])
        s.move(modeGroup, 0, 0, rw, f.y + 4)
    }

    private func layoutLists(width W: Double, height H: Double) {
        let s = Win.self
        s.move(heardList, 0, 0, W, H)
        rl_win_list_fit(heardList)
        s.move(favoritesList, 0, 0, W - 130, H - 40)
        rl_win_list_fit(favoritesList)
        s.move(favoriteLink, W - 120, 0, 120, 28)
        s.move(favoriteUp, W - 120, 36, 120, 28)
        s.move(favoriteRemove, W - 120, 72, 120, 28)
        s.move(favoriteEdit, 0, H - 30, W - 130, 26)
        s.move(favoriteAdd, W - 120, H - 31, 120, 28)
        s.move(traceCheck, 0, 2, 160, 24)
        s.move(logCopy, W - 350, 0, 95, 28)
        s.move(logClear, W - 245, 0, 95, 28)
        s.move(logFolder, W - 140, 0, 140, 28)
        s.move(logEdit, 0, 36, W, H - 36)
    }

    // MARK: - Rendering

    private func observe() {
        withObservationTracking {
            render()
        } onChange: {
            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated { self?.observe() }
            }
        }
    }

    private func render() {
        rendering = true
        defer { rendering = false }
        let m = model
        if currentLayoutKey != layoutKey { layout() }

        let pills = m.statusPills
        for (i, p) in pills.enumerated() { rl_win_status_text(statusBar, Int32(i), p.text) }

        rl_win_tabs_select(modeTabs, Int32(RadioMode.allCases.firstIndex(of: m.settings.mode) ?? 0))
        rl_win_set_text(modeWarning, m.modemWarning ?? "")
        Win.show(modeWarning, m.modemWarning != nil)

        let t = m.talker
        rl_win_set_text(nowCall, m.nowPlayingTitle)
        Win.tone(nowCall, t.isEmpty ? .off : (t.fromRadio ? .alert : .on))
        rl_win_set_text(nowSuffix, t.suffix.isEmpty ? "" : "/" + t.suffix)
        rl_win_set_text(nowName, t.isEmpty ? "" : (m.name(for: t.call) ?? ""))
        rl_win_set_text(nowDetail, m.nowPlayingDetail)
        rl_win_set_text(nowExtras, m.nowPlayingExtras)
        rl_win_set_text(nowGroup, m.qso == .listening ? "Now" : (m.qso == .rx ? "Receiving" : "Transmitting"))

        renderRadio()
        switch m.settings.mode {
        case .dstar: renderReflector()
        case .dmr: renderBrandMeister()
        case .ysf, .p25, .nxdn, .m17: renderModeLink()
        }
        renderHeard()
        renderFavorites()
        renderLog()
        rl_win_check_set(traceCheck, m.settings.trafficLog ? 1 : 0)
        settings?.render()
    }

    private func status(_ label: H, _ text: String, _ tone: Tone) {
        rl_win_set_text(label, text)
        Win.tone(label, tone)
        rl_win_tooltip(label, text)
    }

    private func renderRadio() {
        let m = model
        let choices = m.radioChoices
        let labels = choices.map(\.label)
        if labels != portLabels {
            portLabels = labels
            portChoices = choices.map(\.choice)
            Win.setItems(portCombo, labels)
        }
        rl_win_combo_select(portCombo, Int32(portChoices.firstIndex(of: m.radioChoice) ?? 0))
        Win.enable(portCombo, !m.radioActive)
        Win.enable(portRefresh, !m.radioActive)
        rl_win_set_text(connectButton, m.radioActive ? "Disconnect" : "Connect")
        Win.enable(connectButton, m.radioActive || m.radioChoice != nil)
        status(radioStatus, m.radioState.label, m.radioDotTone)
        if let v = m.radioVersion {
            rl_win_set_text(modemDescription, v.description)
            rl_win_set_text(modemModes, m.modemModesText)
            rl_win_progress_set(modemBuffer, Int32(min(m.radioSpace, 127)))
        }
    }

    private func renderReflector() {
        let m = model
        rl_win_tabs_select(kindTabs, Int32(ReflectorKind.allCases.firstIndex(of: m.selectedKind) ?? 0))
        rl_win_set_text(reflectorEdit, m.selectedName)
        let names = m.reflectorNames[m.selectedKind] ?? []
        if names != reflectorNames {
            reflectorNames = names
            Win.setItems(reflectorCombo, names)
        }
        rl_win_combo_select(reflectorCombo, Int32(names.firstIndex(of: m.selectedName.uppercased()) ?? -1))
        Win.enable(reflectorCombo, !names.isEmpty)
        rl_win_combo_select(moduleCombo, Int32(AppModel.modules.firstIndex(of: m.selectedModule) ?? 1))
        rl_win_set_text(favoriteButton, m.favorites.contains(m.selectedFavoriteKey) ? "★" : "☆")
        Win.enable(linkButton, !m.settings.callsign.isEmpty)
        Win.enable(unlinkButton, m.linkTarget != nil)
        status(linkStatus, m.linkState.label, m.linkState.tone)
        rl_win_set_text(linkDetail, m.reflectorDetail ?? "")
        rl_win_set_text(hostsUpdated, m.refreshingHosts ? "Updating reflector lists…" : m.hostsUpdatedText)
        Win.enable(hostsRefresh, !m.refreshingHosts)
    }

    private func renderBrandMeister() {
        let m = model
        let labels = ["Choose a master…"] + m.bmMasters.map(\.label)
        if labels != masterLabels {
            masterLabels = labels
            Win.setItems(masterCombo, labels)
        }
        rl_win_combo_select(masterCombo, Int32((m.bmMasters.firstIndex { $0.address == m.settings.dmr.host } ?? -1) + 1))
        Win.enable(masterCombo, !m.dmrLinkState.isActive)
        rl_win_set_text(dmrConnect, m.dmrLinkState.isActive ? "Disconnect" : "Connect")
        Win.enable(dmrConnect, m.dmrLinkState.isActive || !(m.settings.dmr.host.isEmpty || m.dmrNeedsSetup))
        status(dmrStatus, m.dmrLinkState.label, m.dmrLinkState.tone)
        rl_win_set_text(dmrInfo, m.dmrInfo ?? "")
    }

    private func renderModeLink() {
        let m = model
        let network = m.currentModeNetwork ?? .ysf
        rl_win_set_text(modeGroup, m.modeCardTitle)
        rl_win_tabs_select(ysfTabs, m.ysfNetwork == .fcs ? 1 : 0)
        Win.enable(ysfTabs, !m.modeLinkState.isActive)
        renderModeList()
        if customCue != m.customHostPlaceholder {
            customCue = m.customHostPlaceholder
            rl_win_edit_cue(customHostEdit, customCue)
        }
        Win.enable(customHostRemove, m.selectedCustomHost != nil)
        rl_win_combo_select(m17Combo, Int32(AppModel.modules.firstIndex(of: m.m17Module) ?? 0))
        Win.enable(m17Combo, !m.modeLinkState.isActive)
        rl_win_set_text(modeLink, m.modeLinkState.isActive ? "Unlink" : "Link")
        Win.enable(modeLink, m.modeLinkState.isActive || (m.selectedEntry(network) != nil && !m.settings.callsign.isEmpty))
        status(modeStatus, m.modeLinkState.label, m.modeLinkState.tone)
        rl_win_set_text(modeDetail, m.modeTargetDetail ?? "")
        rl_win_set_text(modeCount, m.refreshingModeHosts ? "Updating host lists…" : m.modeEntriesCountText)
        Win.enable(modeRefresh, !m.refreshingModeHosts)
    }

    private func addCustomHost() {
        customError = model.addCustomHost(Win.text(customHostEdit))
        rl_win_set_text(customHostError, customError ?? "")
        if customError == nil {
            rl_win_set_text(customHostEdit, "")
            rl_win_set_text(modeSearch, "")
        }
        layout()
        render()
    }

    private func renderModeList() {
        let was = rendering
        rendering = true
        defer { rendering = was }
        let m = model
        let network = m.currentModeNetwork ?? .ysf
        let search = Win.text(modeSearch)
        let entries = m.modeEntries(matching: search)
        let custom = m.modeHosts.customEntries(network).map { "\($0.id)@\($0.host):\($0.port)" }.joined(separator: ",")
        let key = "\(network.rawValue)|\(search)|\(entries.count)|\(entries.first?.id ?? "")|\(custom)"
        if key != modeListKey {
            modeListKey = key
            modeListIDs = entries.map(\.id)
            Win.setRows(modeList, entries.map { [m.entryLabel($0)] })
            rl_win_list_fit(modeList)
        }
        let sel = m.modeSelection[network.rawValue].flatMap { modeListIDs.firstIndex(of: $0) } ?? -1
        rl_win_list_select(modeList, Int32(sel))
    }

    private func renderHeard() {
        let m = model
        let key = m.heard.map { "\($0.id)\($0.call)\(m.name(for: $0.call) ?? "")" }.joined()
        guard key != heardKey else { return }
        heardKey = key
        Win.setRows(heardList, m.heard.map { e in
            [AppModel.timeFormatter.string(from: e.date), e.call, e.suffix, m.name(for: e.call) ?? "", e.via, e.fromRadio ? "↑" : "↓"]
        })
    }

    private func renderFavorites() {
        let m = model
        let key = m.favorites.map { "\($0)\(m.isLinked(favorite: $0))" }.joined(separator: "|")
        guard key != favoritesKey else { return }
        favoritesKey = key
        let sel = rl_win_list_selected(favoritesList)
        Win.setRows(favoritesList, m.favorites.map { [$0, m.isLinked(favorite: $0) ? "✔ Linked" : ""] })
        if sel >= 0, Int(sel) < m.favorites.count { rl_win_list_select(favoritesList, sel) }
    }

    private func renderLog() {
        let log = model.log
        var start = 0
        if let last = logLastID {
            if let i = log.lastIndex(where: { $0.id == last }) {
                start = i + 1
            } else {
                rl_win_log_clear(logEdit)
            }
        }
        if log.isEmpty, logLastID != nil { rl_win_log_clear(logEdit) }
        guard start < log.count else { logLastID = log.last?.id; return }
        var text = ""
        for l in log[start...] { text += "\(AppModel.timeFormatter.string(from: l.date))  \(l.text)\r\n" }
        rl_win_log_append(logEdit, text)
        logLastID = log.last?.id
    }
}
