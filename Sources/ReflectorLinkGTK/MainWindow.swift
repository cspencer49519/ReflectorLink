import AppCore
import CGtk
import DStarCore
import Foundation
import Observation

/// The main window: a sidebar (Dashboard, Last Heard, Favorites, Log) like the macOS app. Widgets are built once;
/// `render()` copies the model into them whenever an observed property changes.
@MainActor
final class MainWindow {
    let model: AppModel
    let window: W
    private var settings: SettingsWindow?
    /// True while render() writes into widgets, so their change signals don't write back.
    private var rendering = false

    // Header
    private let pills = Gtk.hbox(6)
    private var pillLabels: [W] = []

    // Dashboard
    private var modeToggles: [RadioMode: W] = [:]
    private let modeWarning = Gtk.label("", "rl-warn")
    private let nowCard = Gtk.vbox(4)
    private let nowTitle = Gtk.label("Idle", "rl-idle")
    private let nowSuffix = Gtk.label("", "rl-suffix")
    private let nowName = Gtk.label("", "rl-dim")
    private let nowDetail = Gtk.label("", "rl-dim")
    private let nowExtras = Gtk.label("", "rl-dim", "rl-mono")

    // Radio card
    private let portDropdown: W
    private var portChoices: [RadioChoice?] = []
    private var portLabels: [String] = []
    private let portRefresh: W
    private let connectButton: W
    private let radioDot = Gtk.dot()
    private let radioStatus = Gtk.label("", "rl-dim")
    private let modemGrid = rl_grid(6, 12)!
    private let modemDescription = Gtk.label("")
    private let modemModes = Gtk.label("")
    private let modemBuffer = rl_level_bar(127)!
    private let modemHelp = Gtk.label(AppModel.modemHelp, "rl-dim", "rl-small")

    // Right-hand card per mode
    private let linkStack = rl_stack()!

    // D-STAR reflector card
    private let callsignBox = Gtk.vbox(6)
    private let callsignEntry = rl_entry("Callsign")!
    private var kindToggles: [ReflectorKind: W] = [:]
    private let reflectorEntry = rl_entry("Reflector")!
    private let reflectorDropdown: W
    private var reflectorNames: [String] = []
    private let moduleDropdown: W
    private let favoriteButton: W
    private let linkButton: W
    private let unlinkButton: W
    private let linkDot = Gtk.dot()
    private let linkStatus = Gtk.label("", "rl-dim")
    private let linkDetail = Gtk.label("", "rl-dim", "rl-small", "rl-mono")
    private let hostsUpdated = Gtk.label("", "rl-dim", "rl-small")
    private let hostsSpinner = rl_spinner()!
    private let hostsRefresh: W

    // BrandMeister card
    private let dmrSetup = Gtk.vbox(6)
    private let masterDropdown: W
    private var masterHosts: [String] = []
    private var masterLabels: [String] = []
    private let dmrConnect: W
    private let dmrDot = Gtk.dot()
    private let dmrStatus = Gtk.label("", "rl-dim")
    private let dmrInfo = Gtk.label("", "rl-dim", "rl-small", "rl-mono")

    // YSF / FCS / P25 / NXDN / M17 card
    private let modeCardTitle = Gtk.label("", "rl-title")
    private let ysfToggles = Gtk.hbox(0)
    private let ysfButton = rl_toggle("YSF reflectors")!
    private let fcsButton = rl_toggle("FCS rooms")!
    private let modeSearch = rl_entry("Search")!
    private let modeList = rl_list_box(1)!
    private var modeListIDs: [String] = []
    private var modeListKey = ""
    private let customHostBox = Gtk.hbox(8)
    private let customHostEntry = rl_entry(nil)!
    private let customHostAdd: W
    private let customHostRemove: W
    private let customHostError = Gtk.label("", "rl-error", "rl-small")
    private let m17ModuleBox = Gtk.hbox(8)
    private let m17ModuleDropdown: W
    private let modeLinkButton: W
    private let modeDot = Gtk.dot()
    private let modeStatus = Gtk.label("", "rl-dim")
    private let modeDetail = Gtk.label("", "rl-dim", "rl-small", "rl-mono")
    private let modeCount = Gtk.label("", "rl-dim", "rl-small")
    private let modeSpinner = rl_spinner()!
    private let modeRefresh: W

    // Last heard, favorites, log
    private let heardList = rl_list_box(0)!
    private var heardKey = ""
    private let favoritesList = rl_list_box(0)!
    private var favoritesKey = ""
    private let favoriteEntry = rl_entry("Add, e.g. XLX007 B or REF001C")!
    private let logView = rl_text_view()!
    private let logScroll: W
    private var logLastID: UUID?
    private var logLines = 0
    private let traceCheck = rl_check("Packet trace")!

    init(app: UnsafeMutablePointer<GtkApplication>, model: AppModel) {
        self.model = model
        window = rl_app_window_new(app)!
        rl_window_set_title(window, "ReflectorLink")
        rl_window_set_default_size(window, 1000, 700)

        // Widgets with actions need `model` captured weakly through self; create them first.
        portDropdown = rl_dropdown(0)!
        portRefresh = rl_icon_button("view-refresh-symbolic")!
        connectButton = rl_button("Connect")!
        reflectorDropdown = rl_dropdown(1)!
        moduleDropdown = rl_dropdown(0)!
        favoriteButton = rl_button("☆")!
        linkButton = rl_button("Link")!
        unlinkButton = rl_button("Unlink")!
        hostsRefresh = rl_button("Refresh")!
        masterDropdown = rl_dropdown(1)!
        dmrConnect = rl_button("Connect")!
        m17ModuleDropdown = rl_dropdown(0)!
        modeLinkButton = rl_button("Link")!
        customHostAdd = rl_button("Add")!
        customHostRemove = rl_button("Remove")!
        modeRefresh = rl_button("Refresh")!
        logScroll = rl_scrolled(logView)!

        rl_load_css(Gtk.css)
        build()
        if model.settings.callsign.isEmpty { model.append("Set your callsign in Settings before linking.") }
        observe()
    }

    // MARK: - Layout

    private func build() {
        let header = rl_header_bar()!
        let settingsButton = Gtk.iconButton("emblem-system-symbolic", tooltip: "Settings") { [weak self] in self?.showSettings() }
        rl_header_pack_start(header, settingsButton)
        let refreshLists = Gtk.iconButton("view-refresh-symbolic", tooltip: "Refresh reflector lists") { [weak self] in
            guard let m = self?.model else { return }
            Task { await m.refreshHosts() }
            Task { await m.refreshModeHosts() }
        }
        rl_header_pack_start(header, refreshLists)
        rl_valign(pills, 3)
        rl_header_pack_end(header, pills)
        rl_window_set_titlebar(window, header)

        let stack = rl_stack()!
        rl_stack_add(stack, rl_scrolled(dashboard())!, "dashboard", "Dashboard")
        rl_stack_add(stack, heardPage(), "heard", "Last Heard")
        rl_stack_add(stack, favoritesPage(), "favorites", "Favorites")
        rl_stack_add(stack, logPage(), "log", "Log")
        rl_hexpand(stack, 1)
        rl_vexpand(stack, 1)
        let sidebar = rl_stack_sidebar(stack)!
        rl_size(sidebar, 170, -1)
        rl_window_set_child(window, Gtk.hbox(0, [sidebar, stack]))
    }

    private func dashboard() -> W {
        // Mode switcher (segmented)
        let modes = Gtk.hbox(0)
        rl_add_class(modes, "linked")
        var first: W?
        for m in RadioMode.allCases {
            let t = rl_toggle(m.rawValue)!
            if let first { rl_toggle_group(t, first) } else { first = t }
            Gtk.on(t, "toggled") { [weak self] in
                guard let self, !rendering, rl_toggle_active(t) != 0 else { return }
                model.settings.mode = m
            }
            modeToggles[m] = t
            rl_box_append(modes, t)
        }
        rl_label_wrap(modeWarning, 60)
        let top = Gtk.hbox(12, [modes, modeWarning])

        // Now playing
        let callRow = Gtk.hbox(8, [nowTitle, nowSuffix])
        rl_valign(nowSuffix, 2)
        let left = Gtk.vbox(4, [callRow, nowName, nowDetail])
        rl_hexpand(left, 1)
        rl_label_xalign(nowExtras, 1)
        rl_label_selectable(nowExtras)
        let row = Gtk.hbox(20, [left, nowExtras])
        rl_box_append(nowCard, row)
        rl_add_class(nowCard, "rl-card")
        rl_add_class(nowCard, "rl-now")

        let cards = Gtk.hbox(16, [radioCard(), linkStack])
        rl_hexpand(linkStack, 1)
        rl_stack_add(linkStack, reflectorCard(), "dstar", "D-STAR")
        rl_stack_add(linkStack, brandMeisterCard(), "dmr", "DMR")
        rl_stack_add(linkStack, modeLinkCard(), "mode", "Modes")

        let page = Gtk.vbox(16, [top, nowCard, cards])
        rl_margin(page, 20)
        return page
    }

    private func radioCard() -> W {
        Gtk.on(portDropdown, "notify::selected", arity: 1) { [weak self] in
            guard let self, !rendering else { return }
            let i = Int(rl_dropdown_selected(portDropdown))
            if i >= 0, i < portChoices.count { model.radioChoice = portChoices[i] }
        }
        rl_hexpand(portDropdown, 1)
        rl_tooltip(portRefresh, "Rescan serial ports and paired Bluetooth devices")
        Gtk.on(portRefresh, "clicked") { [weak self] in self?.model.refreshDevices() }
        Gtk.on(connectButton, "clicked") { [weak self] in
            guard let m = self?.model else { return }
            if m.radioActive { m.disconnectRadio() } else { m.connectRadio() }
        }
        let status = Gtk.hbox(8, [connectButton, Gtk.status(radioDot, radioStatus)])

        rl_grid_attach(modemGrid, Gtk.label("Modem", "rl-dim"), 0, 0, 1)
        rl_grid_attach(modemGrid, modemDescription, 1, 0, 1)
        rl_grid_attach(modemGrid, Gtk.label("Modes", "rl-dim"), 0, 1, 1)
        rl_grid_attach(modemGrid, modemModes, 1, 1, 1)
        rl_grid_attach(modemGrid, Gtk.label("Buffer", "rl-dim"), 0, 2, 1)
        rl_grid_attach(modemGrid, modemBuffer, 1, 2, 1)
        rl_label_selectable(modemDescription)
        rl_label_wrap(modemDescription, 34)
        rl_size(modemBuffer, 140, -1)
        rl_valign(modemBuffer, 3)
        rl_tooltip(modemBuffer, "D-STAR frames of free space the radio reports; frames are held while it is ≤ 32")
        rl_label_wrap(modemHelp, 40)

        let body = Gtk.vbox(12, [Gtk.hbox(8, [portDropdown, portRefresh]), status, modemGrid, modemHelp])
        let card = Gtk.card("Radio", body)
        rl_size(card, 340, -1)
        return card
    }

    private func reflectorCard() -> W {
        let warn = Gtk.label("Enter your callsign to link", "rl-warn")
        rl_add_class(callsignEntry, "rl-mono")
        Gtk.on(callsignEntry, "activate") { [weak self] in self?.saveCallsign() }
        let save = Gtk.button("Save callsign") { [weak self] in self?.saveCallsign() }
        rl_box_append(callsignBox, warn)
        rl_box_append(callsignBox, Gtk.hbox(8, [callsignEntry, save]))

        let kinds = Gtk.hbox(0)
        rl_add_class(kinds, "linked")
        var first: W?
        for k in ReflectorKind.allCases {
            let t = rl_toggle(k.rawValue)!
            if let first { rl_toggle_group(t, first) } else { first = t }
            Gtk.on(t, "toggled") { [weak self] in
                guard let self, !rendering, rl_toggle_active(t) != 0 else { return }
                model.selectKind(k)
            }
            kindToggles[k] = t
            rl_box_append(kinds, t)
        }

        rl_add_class(reflectorEntry, "rl-mono")
        rl_entry_width(reflectorEntry, 9)
        Gtk.on(reflectorEntry, "changed") { [weak self] in
            guard let self, !rendering else { return }
            model.selectedName = Gtk.text(reflectorEntry)
        }
        Gtk.on(reflectorEntry, "activate") { [weak self] in self?.model.normalizeSelection() }
        rl_tooltip(reflectorDropdown, "Browse reflectors (type to search)")
        rl_hexpand(reflectorDropdown, 1)
        Gtk.on(reflectorDropdown, "notify::selected", arity: 1) { [weak self] in
            guard let self, !rendering else { return }
            let i = Int(rl_dropdown_selected(reflectorDropdown))
            if i >= 0, i < reflectorNames.count { model.selectedName = reflectorNames[i] }
        }
        Gtk.setItems(moduleDropdown, AppModel.modules)
        Gtk.on(moduleDropdown, "notify::selected", arity: 1) { [weak self] in
            guard let self, !rendering else { return }
            let i = Int(rl_dropdown_selected(moduleDropdown))
            if i >= 0 { model.selectedModule = AppModel.modules[i] }
        }
        rl_tooltip(favoriteButton, "Add to favorites")
        Gtk.on(favoriteButton, "clicked") { [weak self] in
            guard let m = self?.model else { return }
            m.toggleFavorite(m.selectedFavoriteKey)
        }
        let pick = Gtk.hbox(8, [reflectorEntry, reflectorDropdown, Gtk.label("Module", "rl-dim"), moduleDropdown, favoriteButton])

        rl_add_class(linkButton, "suggested-action")
        Gtk.on(linkButton, "clicked") { [weak self] in self?.model.linkSelected() }
        Gtk.on(unlinkButton, "clicked") { [weak self] in self?.model.unlink() }
        let actions = Gtk.hbox(8, [linkButton, unlinkButton, Gtk.status(linkDot, linkStatus)])
        rl_label_selectable(linkDetail)

        Gtk.on(hostsRefresh, "clicked") { [weak self] in
            guard let m = self?.model else { return }
            Task { await m.refreshHosts() }
        }
        rl_add_class(hostsRefresh, "rl-small")
        let lists = Gtk.hbox(8, [hostsUpdated, Gtk.spacer(), hostsSpinner, hostsRefresh])

        let body = Gtk.vbox(12, [callsignBox, kinds, pick, actions, linkDetail, lists])
        return Gtk.card("Reflector", body)
    }

    private func saveCallsign() {
        let s = Gtk.text(callsignEntry)
        guard s.trimmingCharacters(in: .whitespaces).count >= 3 else { return }
        model.setCallsign(s)
    }

    private func brandMeisterCard() -> W {
        let warn = Gtk.label("Set your DMR ID and hotspot password in Settings → Digital modes", "rl-warn")
        rl_label_wrap(warn, 40)
        let open = Gtk.button("Open Settings") { [weak self] in self?.showSettings() }
        rl_halign(open, 1)
        rl_box_append(dmrSetup, warn)
        rl_box_append(dmrSetup, open)

        rl_hexpand(masterDropdown, 1)
        Gtk.on(masterDropdown, "notify::selected", arity: 1) { [weak self] in
            guard let self, !rendering else { return }
            let i = Int(rl_dropdown_selected(masterDropdown)) - 1
            if i >= 0, i < model.bmMasters.count { model.selectMaster(model.bmMasters[i]) }
        }
        let reload = Gtk.iconButton("view-refresh-symbolic", tooltip: "Reload the BrandMeister master list") { [weak self] in
            guard let m = self?.model else { return }
            Task { await m.refreshMasters() }
        }
        rl_add_class(dmrConnect, "suggested-action")
        Gtk.on(dmrConnect, "clicked") { [weak self] in
            guard let m = self?.model else { return }
            if m.dmrLinkState.isActive { m.disconnectDMR() } else { m.connectDMR() }
        }
        let help = Gtk.label(AppModel.dmrHelp, "rl-dim", "rl-small")
        rl_label_wrap(help, 40)
        let body = Gtk.vbox(12, [dmrSetup, Gtk.hbox(8, [masterDropdown, reload]),
                                 Gtk.hbox(8, [dmrConnect, Gtk.status(dmrDot, dmrStatus)]), dmrInfo, help])
        return Gtk.card("BrandMeister", body)
    }

    private func modeLinkCard() -> W {
        rl_add_class(ysfToggles, "linked")
        rl_toggle_group(fcsButton, ysfButton)
        rl_box_append(ysfToggles, ysfButton)
        rl_box_append(ysfToggles, fcsButton)
        Gtk.on(ysfButton, "toggled") { [weak self] in
            guard let self, !rendering, rl_toggle_active(ysfButton) != 0 else { return }
            model.ysfNetwork = .ysf
        }
        Gtk.on(fcsButton, "toggled") { [weak self] in
            guard let self, !rendering, rl_toggle_active(fcsButton) != 0 else { return }
            model.ysfNetwork = .fcs
        }
        Gtk.on(modeSearch, "changed") { [weak self] in self?.renderModeList() }
        Gtk.on(modeList, "row-selected", arity: 1) { [weak self] in
            guard let self, !rendering, let n = model.currentModeNetwork else { return }
            let i = Int(rl_list_box_selected(modeList))
            if i >= 0, i < modeListIDs.count { model.modeSelection[n.rawValue] = modeListIDs[i] }
        }
        let scroll = rl_scrolled(modeList)!
        rl_size(scroll, -1, 170)
        rl_add_class(scroll, "frame")

        rl_add_class(customHostEntry, "rl-mono")
        rl_hexpand(customHostEntry, 1)
        rl_tooltip(customHostEntry, AppModel.customHostHelp)
        rl_tooltip(customHostRemove, "Remove the selected custom host")
        Gtk.on(customHostEntry, "activate") { [weak self] in self?.addCustomHost() }
        Gtk.on(customHostEntry, "changed") { [weak self] in
            guard let self else { return }
            rl_sensitive(customHostAdd, Gtk.text(customHostEntry).trimmingCharacters(in: .whitespaces).isEmpty ? 0 : 1)
        }
        Gtk.on(customHostAdd, "clicked") { [weak self] in self?.addCustomHost() }
        Gtk.on(customHostRemove, "clicked") { [weak self] in self?.model.removeSelectedCustomHost() }
        rl_sensitive(customHostAdd, 0)
        rl_box_append(customHostBox, customHostEntry)
        rl_box_append(customHostBox, customHostAdd)
        rl_box_append(customHostBox, customHostRemove)
        rl_label_wrap(customHostError, 40)
        rl_visible(customHostError, 0)

        Gtk.setItems(m17ModuleDropdown, AppModel.modules)
        Gtk.on(m17ModuleDropdown, "notify::selected", arity: 1) { [weak self] in
            guard let self, !rendering else { return }
            let i = Int(rl_dropdown_selected(m17ModuleDropdown))
            if i >= 0 { model.m17Module = AppModel.modules[i] }
        }
        rl_box_append(m17ModuleBox, Gtk.label("Module", "rl-dim"))
        rl_box_append(m17ModuleBox, m17ModuleDropdown)

        rl_add_class(modeLinkButton, "suggested-action")
        Gtk.on(modeLinkButton, "clicked") { [weak self] in
            guard let m = self?.model else { return }
            if m.modeLinkState.isActive { m.unlinkMode() } else { m.linkMode() }
        }
        rl_label_selectable(modeDetail)
        Gtk.on(modeRefresh, "clicked") { [weak self] in
            guard let m = self?.model else { return }
            Task { await m.refreshModeHosts() }
        }
        let body = Gtk.vbox(12, [modeCardTitle, ysfToggles, modeSearch, scroll, customHostBox, customHostError, m17ModuleBox,
                                 Gtk.hbox(8, [modeLinkButton, Gtk.status(modeDot, modeStatus)]), modeDetail,
                                 Gtk.hbox(8, [modeCount, Gtk.spacer(), modeSpinner, modeRefresh])])
        rl_add_class(body, "rl-card")
        rl_hexpand(body, 1)
        rl_valign(body, 1)
        return body
    }

    private func addCustomHost() {
        let error = model.addCustomHost(Gtk.text(customHostEntry))
        rl_label_set(customHostError, error ?? "")
        rl_visible(customHostError, error == nil ? 0 : 1)
        if error == nil {
            rl_text_set(customHostEntry, "")
            rl_text_set(modeSearch, "")
        }
    }

    private func heardPage() -> W {
        let header = heardRow(["Time", "Call", "Suffix", "Name", "Via", ""], classes: ["rl-header"])
        rl_list_box_set_placeholder(heardList, Gtk.label("Nobody heard yet", "rl-dim"))
        let page = Gtk.vbox(6, [header, rl_scrolled(heardList)!])
        rl_vexpand(heardList, 1)
        rl_margin(page, 16)
        return page
    }

    private static let heardWidths: [Int32] = [80, 110, 60, -1, 140, 24]

    private func heardRow(_ cells: [String], classes: [String] = [], arrow: Bool? = nil) -> W {
        let row = Gtk.hbox(10)
        for (i, c) in cells.enumerated() {
            let l = Gtk.label(c)
            for cls in classes { rl_add_class(l, cls) }
            if i == 1 || i == 2 || i == 4 { rl_add_class(l, "rl-mono") }
            if i == 3 { rl_hexpand(l, 1); rl_label_ellipsize(l) }
            rl_size(l, MainWindow.heardWidths[i], -1)
            if i == 5, let up = arrow { rl_add_class(l, up ? "rl-up" : "rl-down") }
            rl_box_append(row, l)
        }
        rl_margin(row, 4)
        return row
    }

    private func favoritesPage() -> W {
        Gtk.on(favoriteEntry, "activate") { [weak self] in self?.addFavorite() }
        rl_hexpand(favoriteEntry, 1)
        let add = Gtk.button("Add") { [weak self] in self?.addFavorite() }
        rl_list_box_set_placeholder(favoritesList, Gtk.label("No favorites yet", "rl-dim"))
        let scroll = rl_scrolled(favoritesList)!
        rl_vexpand(scroll, 1)
        let page = Gtk.vbox(10, [scroll, Gtk.hbox(8, [favoriteEntry, add])])
        rl_margin(page, 16)
        return page
    }

    private func addFavorite() {
        if model.addFavorite(Gtk.text(favoriteEntry)) { rl_text_set(favoriteEntry, "") }
    }

    private func logPage() -> W {
        Gtk.on(traceCheck, "toggled") { [weak self] in
            guard let self, !rendering else { return }
            model.settings.trafficLog = rl_check_active(traceCheck) != 0
        }
        rl_tooltip(traceCheck, "Log every serial and network packet in hex")
        let copy = Gtk.button("Copy") { [weak self] in
            guard let self else { return }
            rl_copy_text(window, model.logText)
        }
        let clear = Gtk.button("Clear") { [weak self] in self?.model.clearLog() }
        rl_tooltip(clear, "Clear this view; the log file keeps everything")
        let folder = Gtk.button("Open Log Folder") { [weak self] in
            guard let m = self?.model else { return }
            m.logFile.flush()
            try? FileManager.default.createDirectory(at: m.logFile.directory, withIntermediateDirectories: true)
            if rl_open_path(m.logFolderText) == 0 { m.append("Log files are in \(m.logFolderText)") }
        }
        rl_tooltip(folder, "\(model.logFolderText): a file a day, the last \(LogFile.keepDays) days kept")
        rl_vexpand(logScroll, 1)
        rl_margin(logView, 6)
        let page = Gtk.vbox(8, [Gtk.hbox(8, [traceCheck, Gtk.spacer(), copy, clear, folder]), logScroll])
        rl_margin(page, 16)
        return page
    }

    private func showSettings() {
        if settings == nil { settings = SettingsWindow(model: model, parent: window) }
        settings?.present()
    }

    func present() { rl_window_present(window) }

    // MARK: - Rendering

    /// Renders now and again after the next change to anything render() read.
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

        // Pills
        let p = m.statusPills
        while pillLabels.count < p.count {
            let l = Gtk.label("", "rl-pill")
            pillLabels.append(l)
            rl_box_append(pills, l)
        }
        for (i, pill) in p.enumerated() {
            rl_label_set(pillLabels[i], pill.text)
            Gtk.tone(pillLabels[i], pill.tone)
        }

        // Mode
        for (mode, t) in modeToggles { rl_toggle_set(t, mode == m.settings.mode ? 1 : 0) }
        rl_label_set(modeWarning, m.modemWarning ?? "")
        rl_visible(modeWarning, m.modemWarning == nil ? 0 : 1)

        // Now playing
        let t = m.talker
        rl_label_set(nowTitle, m.nowPlayingTitle)
        rl_remove_class(nowTitle, t.isEmpty ? "rl-call" : "rl-idle")
        rl_add_class(nowTitle, t.isEmpty ? "rl-idle" : "rl-call")
        rl_label_set(nowSuffix, t.suffix.isEmpty ? "" : "/" + t.suffix)
        let name = t.isEmpty ? nil : m.name(for: t.call)
        rl_label_set(nowName, name ?? "")
        rl_visible(nowName, name == nil ? 0 : 1)
        rl_label_set(nowDetail, m.nowPlayingDetail)
        rl_label_set(nowExtras, m.nowPlayingExtras)
        rl_remove_class(nowCard, m.qso == .rx ? "rl-tx" : "rl-rx")
        if m.qso == .listening { rl_remove_class(nowCard, "rl-rx"); rl_remove_class(nowCard, "rl-tx") }
        else { rl_add_class(nowCard, m.qso == .rx ? "rl-rx" : "rl-tx") }

        renderRadio()
        switch m.settings.mode {
        case .dstar: rl_stack_show(linkStack, "dstar"); renderReflector()
        case .dmr: rl_stack_show(linkStack, "dmr"); renderBrandMeister()
        case .ysf, .p25, .nxdn, .m17: rl_stack_show(linkStack, "mode"); renderModeLink()
        }
        renderHeard()
        renderFavorites()
        renderLog()
        rl_check_set(traceCheck, m.settings.trafficLog ? 1 : 0)
        settings?.render()
    }

    private func renderRadio() {
        let m = model
        let choices = m.radioChoices
        let labels = choices.map(\.label)
        if labels != portLabels {
            portLabels = labels
            portChoices = choices.map(\.choice)
            Gtk.setItems(portDropdown, labels)
        }
        rl_dropdown_select(portDropdown, Int32(portChoices.firstIndex(of: m.radioChoice) ?? 0))
        rl_sensitive(portDropdown, m.radioActive ? 0 : 1)
        rl_sensitive(portRefresh, m.radioActive ? 0 : 1)
        rl_button_set_label(connectButton, m.radioActive ? "Disconnect" : "Connect")
        if m.radioActive { rl_remove_class(connectButton, "suggested-action") } else { rl_add_class(connectButton, "suggested-action") }
        rl_sensitive(connectButton, m.radioActive || m.radioChoice != nil ? 1 : 0)
        Gtk.tone(radioDot, m.radioDotTone)
        Gtk.setStatus(radioStatus, m.radioState.label)
        if let v = m.radioVersion {
            rl_visible(modemGrid, 1)
            rl_label_set(modemDescription, v.description)
            rl_label_set(modemModes, m.modemModesText)
            rl_level_set(modemBuffer, Double(min(m.radioSpace, 127)))
        } else {
            rl_visible(modemGrid, 0)
        }
        rl_visible(modemHelp, m.radioVersion == nil && m.radioConnected ? 1 : 0)
    }

    private func renderReflector() {
        let m = model
        rl_visible(callsignBox, m.settings.callsign.isEmpty ? 1 : 0)
        for (k, t) in kindToggles { rl_toggle_set(t, k == m.selectedKind ? 1 : 0) }
        Gtk.setText(reflectorEntry, m.selectedName)
        let names = m.reflectorNames[m.selectedKind] ?? []
        if names != reflectorNames {
            reflectorNames = names
            Gtk.setItems(reflectorDropdown, names)
        }
        rl_dropdown_select(reflectorDropdown, Int32(names.firstIndex(of: m.selectedName.uppercased()) ?? -1))
        rl_sensitive(reflectorDropdown, names.isEmpty ? 0 : 1)
        rl_dropdown_select(moduleDropdown, Int32(AppModel.modules.firstIndex(of: m.selectedModule) ?? 1))
        rl_button_set_label(favoriteButton, m.favorites.contains(m.selectedFavoriteKey) ? "★" : "☆")
        rl_sensitive(linkButton, m.settings.callsign.isEmpty ? 0 : 1)
        rl_tooltip(linkButton, m.settings.callsign.isEmpty ? "Enter your callsign first" : "Link to \(m.selectedName) \(m.selectedModule)")
        rl_sensitive(unlinkButton, m.linkTarget == nil ? 0 : 1)
        Gtk.tone(linkDot, m.linkState.tone)
        Gtk.setStatus(linkStatus, m.linkState.label)
        rl_label_set(linkDetail, m.reflectorDetail ?? "")
        rl_visible(linkDetail, m.reflectorDetail == nil ? 0 : 1)
        rl_label_set(hostsUpdated, m.hostsUpdatedText)
        rl_spinner_set(hostsSpinner, m.refreshingHosts ? 1 : 0)
        rl_sensitive(hostsRefresh, m.refreshingHosts ? 0 : 1)
    }

    private func renderBrandMeister() {
        let m = model
        let cfg = m.settings.dmr
        rl_visible(dmrSetup, m.dmrNeedsSetup ? 1 : 0)
        let labels = ["Choose a master…"] + m.bmMasters.map(\.label)
        if labels != masterLabels {
            masterLabels = labels
            Gtk.setItems(masterDropdown, labels)
        }
        rl_dropdown_select(masterDropdown, Int32((m.bmMasters.firstIndex { $0.address == cfg.host } ?? -1) + 1))
        rl_sensitive(masterDropdown, m.dmrLinkState.isActive ? 0 : 1)
        rl_button_set_label(dmrConnect, m.dmrLinkState.isActive ? "Disconnect" : "Connect")
        if m.dmrLinkState.isActive { rl_remove_class(dmrConnect, "suggested-action") } else { rl_add_class(dmrConnect, "suggested-action") }
        rl_sensitive(dmrConnect, m.dmrLinkState.isActive || !(cfg.host.isEmpty || m.dmrNeedsSetup) ? 1 : 0)
        Gtk.tone(dmrDot, m.dmrLinkState.tone)
        Gtk.setStatus(dmrStatus, m.dmrLinkState.label)
        rl_label_set(dmrInfo, m.dmrInfo ?? "")
    }

    private func renderModeLink() {
        let m = model
        let network = m.currentModeNetwork ?? .ysf
        rl_label_set(modeCardTitle, m.modeCardTitle)
        rl_visible(ysfToggles, m.settings.mode == .ysf ? 1 : 0)
        rl_toggle_set(ysfButton, m.ysfNetwork == .ysf ? 1 : 0)
        rl_toggle_set(fcsButton, m.ysfNetwork == .fcs ? 1 : 0)
        rl_sensitive(ysfToggles, m.modeLinkState.isActive ? 0 : 1)
        renderModeList()
        rl_visible(customHostBox, m.canAddCustomHost ? 1 : 0)
        if !m.canAddCustomHost { rl_visible(customHostError, 0) }
        rl_entry_placeholder(customHostEntry, m.customHostPlaceholder)
        rl_sensitive(customHostRemove, m.selectedCustomHost == nil ? 0 : 1)
        rl_visible(m17ModuleBox, network == .m17 ? 1 : 0)
        rl_dropdown_select(m17ModuleDropdown, Int32(AppModel.modules.firstIndex(of: m.m17Module) ?? 0))
        rl_sensitive(m17ModuleBox, m.modeLinkState.isActive ? 0 : 1)
        rl_button_set_label(modeLinkButton, m.modeLinkState.isActive ? "Unlink" : "Link")
        if m.modeLinkState.isActive { rl_remove_class(modeLinkButton, "suggested-action") } else { rl_add_class(modeLinkButton, "suggested-action") }
        rl_sensitive(modeLinkButton, m.modeLinkState.isActive || (m.selectedEntry(network) != nil && !m.settings.callsign.isEmpty) ? 1 : 0)
        Gtk.tone(modeDot, m.modeLinkState.tone)
        Gtk.setStatus(modeStatus, m.modeLinkState.label)
        rl_label_set(modeDetail, m.modeTargetDetail ?? "")
        rl_visible(modeDetail, m.modeTargetDetail == nil ? 0 : 1)
        rl_label_set(modeCount, m.modeEntriesCountText)
        rl_spinner_set(modeSpinner, m.refreshingModeHosts ? 1 : 0)
        rl_sensitive(modeRefresh, m.refreshingModeHosts ? 0 : 1)
    }

    /// Rebuilds the entry list when the network, search or list changes; keeps the selection in step.
    private func renderModeList() {
        let wasRendering = rendering
        rendering = true
        defer { rendering = wasRendering }
        let m = model
        let network = m.currentModeNetwork ?? .ysf
        let search = Gtk.text(modeSearch)
        let entries = m.modeEntries(matching: search)
        let custom = m.modeHosts.customEntries(network).map { "\($0.id)@\($0.host):\($0.port)" }.joined(separator: ",")
        let key = "\(network.rawValue)|\(search)|\(entries.count)|\(entries.first?.id ?? "")|\(custom)"
        if key != modeListKey {
            modeListKey = key
            modeListIDs = entries.map(\.id)
            rl_list_box_clear(modeList)
            for e in entries {
                let l = Gtk.label(m.entryLabel(e), "rl-mono")
                rl_label_ellipsize(l)
                rl_margin(l, 3)
                rl_list_box_append(modeList, l)
            }
        }
        let sel = m.modeSelection[network.rawValue].flatMap { modeListIDs.firstIndex(of: $0) } ?? -1
        if Int(rl_list_box_selected(modeList)) != sel { rl_list_box_select(modeList, Int32(sel)) }
    }

    private func renderHeard() {
        let m = model
        let key = m.heard.map { "\($0.id)\($0.call)\(m.name(for: $0.call) ?? "")" }.joined()
        guard key != heardKey else { return }
        heardKey = key
        rl_list_box_clear(heardList)
        for e in m.heard {
            let row = heardRow([AppModel.timeFormatter.string(from: e.date), e.call, e.suffix, m.name(for: e.call) ?? "",
                                e.via, e.fromRadio ? "↑" : "↓"], arrow: e.fromRadio)
            rl_list_box_append(heardList, row)
        }
    }

    private func renderFavorites() {
        let m = model
        let key = m.favorites.map { "\($0)\(m.isLinked(favorite: $0))" }.joined(separator: "|")
        guard key != favoritesKey else { return }
        favoritesKey = key
        rl_list_box_clear(favoritesList)
        for (i, f) in m.favorites.enumerated() {
            let name = Gtk.label(f, "rl-mono")
            rl_hexpand(name, 1)
            let linked = Gtk.label(m.isLinked(favorite: f) ? "✔ Linked" : "", "rl-down")
            let link = Gtk.button("Link") { [weak self] in self?.model.link(favorite: f) }
            let up = Gtk.iconButton("go-up-symbolic", tooltip: "Move up") { [weak self] in
                guard let m = self?.model, i > 0 else { return }
                m.favorites.swapAt(i, i - 1)
            }
            rl_sensitive(up, i > 0 ? 1 : 0)
            let remove = Gtk.iconButton("user-trash-symbolic", tooltip: "Remove") { [weak self] in
                guard let m = self?.model, i < m.favorites.count else { return }
                m.favorites.remove(at: i)
            }
            let row = Gtk.hbox(8, [name, linked, link, up, remove])
            rl_margin(row, 4)
            rl_list_box_append(favoritesList, row)
        }
    }

    private func renderLog() {
        let log = model.log
        var start = 0
        if let last = logLastID {
            if let i = log.lastIndex(where: { $0.id == last }) {
                start = i + 1
            } else {
                rl_text_view_clear(logView)
                logLines = 0
            }
        }
        guard start < log.count else {
            if log.isEmpty, logLastID != nil { rl_text_view_clear(logView); logLines = 0; logLastID = nil }
            return
        }
        var text = ""
        for l in log[start...] { text += "\(AppModel.timeFormatter.string(from: l.date))  \(l.text)\n" }
        rl_text_view_append(logView, text)
        logLines += log.count - start
        if logLines > 3500 {
            rl_text_view_trim(logView, 500)
            logLines -= 500
        }
        logLastID = log.last?.id
        let scroll = logScroll
        DispatchQueue.main.async { rl_scrolled_to_end(scroll) }
    }
}
