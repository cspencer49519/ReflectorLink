import AppCore
import DStarCore
import SwiftUI

enum Pane: String, CaseIterable, Identifiable {
    case dashboard = "Dashboard"
    case heard = "Last Heard"
    case favorites = "Favorites"
    case log = "Log"
    var id: String { rawValue }
    var icon: String {
        switch self {
        case .dashboard: return "dot.radiowaves.left.and.right"
        case .heard: return "person.wave.2"
        case .favorites: return "star"
        case .log: return "text.alignleft"
        }
    }
}

struct ContentView: View {
    @Environment(AppModel.self) private var model
    @State private var pane: Pane = .dashboard

    var body: some View {
        NavigationSplitView {
            List(Pane.allCases, selection: $pane) { p in
                Label(p.rawValue, systemImage: p.icon).tag(p)
            }
            .navigationSplitViewColumnWidth(min: 160, ideal: 180)
        } detail: {
            switch pane {
            case .dashboard: DashboardView()
            case .heard: LastHeardView()
            case .favorites: FavoritesView()
            case .log: LogView()
            }
        }
        .toolbar {
            ToolbarItem(placement: .status) { StatusPills() }
        }
        .onAppear {
            if model.settings.callsign.isEmpty { model.append("Set your callsign in Settings (⌘,) before linking.") }
        }
    }
}

struct StatusPills: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        HStack(spacing: 6) {
            Pill(text: model.radioConnected ? (model.radioVersion?.description.isEmpty == false ? "Radio" : "Radio") : "No radio",
                 color: model.radioConnected ? .green : .secondary)
            if model.settings.mode == .dmr {
                Pill(text: model.dmrLinkState == .linked ? model.settings.dmr.masterName : "BrandMeister off",
                     color: model.dmrLinkState == .linked ? .green : (model.dmrLinkState.isActive ? .orange : .secondary))
            } else if model.settings.mode != .dstar {
                Pill(text: model.modeTarget.map { "\($0.network.rawValue) \($0.label)" } ?? "Unlinked",
                     color: model.modeLinkState == .linked ? .green : (model.modeLinkState.isActive ? .orange : .secondary))
            } else {
                Pill(text: model.linkTarget?.destination.trimmingCharacters(in: .whitespaces) ?? "Unlinked",
                     color: model.linkState == .linked ? .green : (model.linkState.isActive ? .orange : .secondary))
            }
            Pill(text: model.qso.rawValue.uppercased(), color: model.qso == .rx ? .green : (model.qso == .tx ? .red : .secondary))
        }
    }
}

struct Pill: View {
    var text: String
    var color: Color
    var large = false
    var body: some View {
        Text(text)
            .font((large ? Font.callout : Font.caption).weight(.semibold))
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, large ? 10 : 8).padding(.vertical, large ? 4 : 3)
            .background(color.opacity(0.15), in: Capsule())
            .foregroundStyle(color == .secondary ? Color.secondary : color)
    }
}

/// Lays children out left to right at their natural size, wrapping to new rows.
struct FlowLayout: Layout {
    var spacing: CGFloat = 4

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = arrange(width: proposal.width ?? .infinity, subviews)
        let width = rows.map { $0.width }.max() ?? 0
        let height = rows.reduce(0) { $0 + $1.height } + spacing * CGFloat(max(0, rows.count - 1))
        return CGSize(width: width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for row in arrange(width: bounds.width, subviews) {
            var x = bounds.minX
            for i in row.items {
                let size = subviews[i].sizeThatFits(.unspecified)
                subviews[i].place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
                x += size.width + spacing
            }
            y += row.height + spacing
        }
    }

    private struct Row { var items: [Int] = []; var width: CGFloat = 0; var height: CGFloat = 0 }

    private func arrange(width: CGFloat, _ subviews: Subviews) -> [Row] {
        var rows: [Row] = [Row()]
        for i in subviews.indices {
            let size = subviews[i].sizeThatFits(.unspecified)
            let extra = rows[rows.count - 1].items.isEmpty ? size.width : size.width + spacing
            if rows[rows.count - 1].width + extra > width, !rows[rows.count - 1].items.isEmpty {
                rows.append(Row())
            }
            let gap = rows[rows.count - 1].items.isEmpty ? 0 : spacing
            rows[rows.count - 1].items.append(i)
            rows[rows.count - 1].width += size.width + gap
            rows[rows.count - 1].height = max(rows[rows.count - 1].height, size.height)
        }
        return rows
    }
}

// MARK: - Dashboard

struct DashboardView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        ScrollView {
            VStack(spacing: 16) {
                HStack {
                    Picker("Mode", selection: $model.settings.mode) {
                        ForEach(RadioMode.allCases) { Text($0.rawValue).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .frame(width: 440)
                    .labelsHidden()
                    if !model.modemSupports(model.settings.mode) {
                        Label("This modem doesn't report \(model.settings.mode.rawValue), so this traffic can't reach the radio yet.",
                              systemImage: "exclamationmark.triangle.fill")
                            .font(.callout).foregroundStyle(.orange)
                    }
                    Spacer()
                }
                NowPlayingCard()
                HStack(alignment: .top, spacing: 16) {
                    RadioCard()
                    switch model.settings.mode {
                    case .dstar: ReflectorCard()
                    case .dmr: BrandMeisterCard()
                    case .ysf, .p25, .nxdn, .m17: ModeLinkCard()
                    }
                }
            }
            .padding(20)
        }
        .navigationTitle("Dashboard")
    }
}

struct Card<Content: View>: View {
    var title: String
    var systemImage: String
    @ViewBuilder var content: Content
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label(title, systemImage: systemImage).font(.headline)
            content
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.background.secondary, in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(.separator))
    }
}

struct NowPlayingCard: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let t = model.talker
        HStack(alignment: .center, spacing: 20) {
            ZStack {
                Circle().fill(stateColor.opacity(0.15)).frame(width: 64, height: 64)
                Image(systemName: model.qso == .tx ? "mic.fill" : (model.qso == .rx ? "speaker.wave.2.fill" : "antenna.radiowaves.left.and.right"))
                    .font(.system(size: 26)).foregroundStyle(stateColor)
            }
            VStack(alignment: .leading, spacing: 4) {
                if t.isEmpty {
                    Text(model.linkState == .linked ? "Listening" : "Idle").font(.system(size: 30, weight: .semibold))
                        .foregroundStyle(.secondary)
                } else {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(t.call).font(.system(size: 34, weight: .bold, design: .monospaced))
                        if !t.suffix.isEmpty {
                            Text("/" + t.suffix).font(.system(size: 20, design: .monospaced)).foregroundStyle(.secondary)
                        }
                    }
                    if let n = model.name(for: t.call) { Text(n).foregroundStyle(.secondary) }
                }
                HStack(spacing: 14) {
                    if !t.isEmpty {
                        Label(t.fromRadio ? "Transmitting" : "Receiving", systemImage: t.fromRadio ? "arrow.up" : "arrow.down")
                        if !t.ur.isEmpty && t.fromRadio { Label("UR \(t.ur)", systemImage: "person") }
                    }
                    if model.networkErrors > 0 {
                        Label("\(model.networkErrors) lost frames", systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                    }
                }
                .font(.callout).foregroundStyle(.secondary)
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 6) {
                if !model.message.isEmpty {
                    Label(model.message, systemImage: "text.bubble").font(.callout.monospaced())
                }
                if let p = model.position {
                    Label(String(format: "%.4f, %.4f", p.lat, p.lon), systemImage: "location").font(.callout.monospaced())
                }
            }
            .foregroundStyle(.secondary)
        }
        .padding(20)
        .frame(maxWidth: .infinity)
        .background(.background.secondary, in: RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(stateColor.opacity(model.qso == .listening ? 0.0 : 0.6), lineWidth: 2))
        .animation(.easeOut(duration: 0.15), value: model.qso)
    }

    private var stateColor: Color {
        switch model.qso {
        case .rx: return .green
        case .tx: return .red
        case .listening: return .accentColor
        }
    }
}

struct RadioCard: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        Card(title: "Radio", systemImage: "radio") {
            HStack {
                Picker("Port", selection: $model.radioChoice) {
                    Text("Choose…").tag(RadioChoice?.none)
                    if !model.serialPorts.isEmpty {
                        Section("USB / Serial") {
                            ForEach(model.serialPorts) { p in
                                Text(p.label).tag(RadioChoice?.some(.serial(path: p.path)))
                            }
                        }
                    }
                    if !model.bluetoothDevices.isEmpty {
                        Section("Bluetooth (RFCOMM)") {
                            ForEach(model.bluetoothDevices) { d in
                                Text(d.name).tag(RadioChoice?.some(.bluetooth(address: d.address, name: d.name)))
                            }
                        }
                    }
                }
                .labelsHidden()
                .disabled(model.radioActive)
                Button { model.refreshDevices() } label: { Image(systemName: "arrow.clockwise") }
                    .help("Rescan serial ports and paired Bluetooth devices")
                    .disabled(model.radioActive)
            }
            HStack {
                if model.radioActive {
                    Button("Disconnect") { model.disconnectRadio() }
                } else {
                    Button("Connect") { model.connectRadio() }
                        .buttonStyle(.borderedProminent)
                        .disabled(model.radioChoice == nil)
                }
                Spacer()
                Circle().fill(model.radioConnected ? .green : (model.radioActive ? .orange : .secondary)).frame(width: 8, height: 8)
                Text(model.radioState.label).font(.callout).foregroundStyle(.secondary).lineLimit(2)
            }
            if let v = model.radioVersion {
                Divider()
                Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 6) {
                    GridRow {
                        Text("Modem").foregroundStyle(.secondary)
                        Text(v.description).textSelection(.enabled)
                    }
                    GridRow {
                        Text("Modes").foregroundStyle(.secondary)
                        FlowLayout(spacing: 6) {
                            ForEach(v.effectiveModes.names, id: \.self) { n in
                                Pill(text: n, color: n == model.settings.mode.rawValue ? .accentColor : .secondary, large: true)
                            }
                        }
                    }
                    GridRow {
                        Text("Buffer").foregroundStyle(.secondary)
                        ProgressView(value: Double(min(model.radioSpace, 127)), total: 127)
                            .frame(maxWidth: 140)
                            .help("D-STAR frames of free space the radio reports; frames are held while it is ≤ 32")
                    }
                }
                .font(.callout)
            } else if model.radioConnected {
                Text("Waiting for the modem to answer. On the TH-D74 (OpenD74) set menu 997 to MMDVM Terminal; on the TH-D75 turn on Reflector TERM mode.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}

struct ReflectorCard: View {
    @Environment(AppModel.self) private var model
    @State private var callsignDraft = ""
    private let modules = (65...90).map { String(UnicodeScalar(UInt8($0))) }

    var body: some View {
        @Bindable var model = model
        Card(title: "Reflector", systemImage: "network") {
            if model.settings.callsign.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Label("Enter your callsign to link", systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange).font(.callout.weight(.semibold))
                    TextField("Callsign", text: $callsignDraft)
                        .textFieldStyle(.roundedBorder)
                        .font(.body.monospaced())
                        .onSubmit { model.setCallsign(callsignDraft) }
                    Button("Save callsign") { model.setCallsign(callsignDraft) }
                        .disabled(callsignDraft.trimmingCharacters(in: .whitespaces).count < 3)
                }
                Divider()
            }
            Picker("Type", selection: $model.selectedKind) {
                ForEach(ReflectorKind.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .onChange(of: model.selectedKind) { _, k in
                if !model.selectedName.uppercased().hasPrefix(k.rawValue) {
                    model.selectedName = model.reflectorNames[k]?.first ?? k.rawValue + "001"
                }
            }

            HStack {
                TextField("Reflector", text: $model.selectedName)
                    .textFieldStyle(.roundedBorder)
                    .font(.body.monospaced())
                    .frame(width: 110)
                    .onSubmit { model.normalizeSelection() }
                ReflectorBrowser(kind: model.selectedKind)
                Picker("Module", selection: $model.selectedModule) {
                    ForEach(modules, id: \.self) { Text($0).tag($0) }
                }
                .frame(width: 110)
                Button {
                    model.toggleFavorite(model.selectedFavoriteKey)
                } label: {
                    Image(systemName: model.favorites.contains(model.selectedFavoriteKey) ? "star.fill" : "star")
                }
                .help("Add to favorites")
            }

            HStack {
                Button("Link") { model.linkSelected() }
                    .buttonStyle(.borderedProminent)
                    .disabled(model.settings.callsign.isEmpty)
                    .help(model.settings.callsign.isEmpty ? "Enter your callsign first" : "Link to \(model.selectedName) \(model.selectedModule)")
                Button("Unlink") { model.unlink() }
                    .disabled(model.linkTarget == nil)
                Spacer()
                Circle().fill(model.linkState == .linked ? .green : (model.linkState.isActive ? .orange : .secondary)).frame(width: 8, height: 8)
                Text(model.linkState.label).font(.callout).foregroundStyle(.secondary)
            }
            if let t = model.linkTarget {
                Text("\(t.destination) · \(t.host) · \(t.wire.rawValue) \(t.wire.port)")
                    .font(.caption.monospaced()).foregroundStyle(.secondary).textSelection(.enabled)
            }
            HStack {
                Text(model.hostsUpdated.map { "Lists updated \($0.formatted(.relative(presentation: .named)))" } ?? "No reflector lists yet")
                Spacer()
                if model.refreshingHosts { ProgressView().controlSize(.small) }
                Button("Refresh") { Task { await model.refreshHosts() } }.disabled(model.refreshingHosts)
            }
            .font(.caption).foregroundStyle(.secondary)
        }
    }
}

/// Reflector name menu, grouped by hundreds so the ~900 XLX entries stay usable.
struct ReflectorBrowser: View {
    @Environment(AppModel.self) private var model
    var kind: ReflectorKind

    var body: some View {
        let names = model.reflectorNames[kind] ?? []
        let groups = Dictionary(grouping: names) { n -> String in
            let digits = n.dropFirst(3)
            return kind.rawValue + String(digits.prefix(1)) + "xx"
        }
        Menu {
            if names.count <= 40 {
                ForEach(names, id: \.self) { n in Button(n) { model.selectedName = n } }
            } else {
                ForEach(groups.keys.sorted(), id: \.self) { g in
                    Menu(g) {
                        ForEach(groups[g] ?? [], id: \.self) { n in Button(n) { model.selectedName = n } }
                    }
                }
            }
        } label: {
            Image(systemName: "list.bullet")
        }
        .menuStyle(.borderlessButton)
        .frame(width: 34)
        .disabled(names.isEmpty)
        .help("Browse \(names.count) \(kind.rawValue) reflectors")
    }
}

struct BrandMeisterCard: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        @Bindable var model = model
        let cfg = model.settings.dmr
        Card(title: "BrandMeister", systemImage: "network") {
            if cfg.dmrId == 0 || model.dmrPassword.isEmpty {
                Label("Set your DMR ID and hotspot password in Settings → DMR", systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange).font(.callout.weight(.semibold))
                Button("Open Settings") { openSettings() }
                Divider()
            }
            HStack {
                Picker("Master", selection: Binding(
                    get: { model.bmMasters.first { $0.address == cfg.host } },
                    set: { if let m = $0 { model.selectMaster(m) } })) {
                    Text("Choose a master…").tag(BMMaster?.none)
                    ForEach(model.bmMasters) { m in Text(m.label).tag(BMMaster?.some(m)) }
                }
                .disabled(model.dmrLinkState.isActive)
                Button { Task { await model.refreshMasters() } } label: { Image(systemName: "arrow.clockwise") }
                    .help("Reload the BrandMeister master list")
            }
            HStack {
                if model.dmrLinkState.isActive {
                    Button("Disconnect") { model.disconnectDMR() }
                } else {
                    Button("Connect") { model.connectDMR() }
                        .buttonStyle(.borderedProminent)
                        .disabled(cfg.host.isEmpty || cfg.dmrId == 0 || model.dmrPassword.isEmpty)
                }
                Spacer()
                Circle().fill(model.dmrLinkState == .linked ? .green : (model.dmrLinkState.isActive ? .orange : .secondary)).frame(width: 8, height: 8)
                Text(model.dmrLinkState.label).font(.callout).foregroundStyle(.secondary)
            }
            if let info = model.dmrInfo {
                Text(info).font(.caption.monospaced()).foregroundStyle(.secondary)
            }
            Text(AppModel.dmrHelp)
                .font(.caption).foregroundStyle(.secondary)
        }
    }
}

/// YSF (reflectors or FCS rooms), P25 and NXDN talkgroups: MMDVMHost's control logic + G4KLX gateway protocols.
struct ModeLinkCard: View {
    @Environment(AppModel.self) private var model
    @State private var search = ""
    @State private var customHost = ""
    @State private var customError: String?

    var body: some View {
        @Bindable var model = model
        let network = model.currentModeNetwork ?? .ysf
        let entries = (model.modeEntries[network] ?? []).filter {
            search.isEmpty || $0.id.localizedCaseInsensitiveContains(search) || $0.name.localizedCaseInsensitiveContains(search)
        }
        Card(title: title, systemImage: "network") {
            if model.settings.mode == .ysf {
                Picker("Network", selection: $model.ysfNetwork) {
                    Text("YSF reflectors").tag(ModeNetwork.ysf)
                    Text("FCS rooms").tag(ModeNetwork.fcs)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .disabled(model.modeLinkState.isActive)
            }
            TextField(network == .p25 || network == .nxdn ? "Search talkgroups" : "Search", text: $search)
                .textFieldStyle(.roundedBorder)
            List(entries, selection: Binding(
                get: { model.modeSelection[network.rawValue] },
                set: { model.modeSelection[network.rawValue] = $0 })) { e in
                Text(model.entryLabel(e)).font(.callout.monospaced()).lineLimit(1).tag(e.id)
            }
            .frame(height: 150)
            .listStyle(.bordered)
            if model.canAddCustomHost {
                HStack {
                    TextField(model.customHostPlaceholder, text: $customHost)
                        .textFieldStyle(.roundedBorder)
                        .font(.callout.monospaced())
                        .onSubmit(addCustomHost)
                        .help(AppModel.customHostHelp)
                    Button("Add", action: addCustomHost).disabled(customHost.trimmingCharacters(in: .whitespaces).isEmpty)
                    Button("Remove") { model.removeSelectedCustomHost() }
                        .disabled(model.selectedCustomHost == nil)
                        .help("Remove the selected custom host")
                }
                if let customError {
                    Text(customError).font(.caption).foregroundStyle(.red)
                }
            }
            if network == .m17 {
                Picker("Module", selection: $model.m17Module) {
                    ForEach(Array("ABCDEFGHIJKLMNOPQRSTUVWXYZ").map(String.init), id: \.self) { Text($0).tag($0) }
                }
                .frame(width: 140)
                .disabled(model.modeLinkState.isActive)
            }
            HStack {
                if model.modeLinkState.isActive {
                    Button("Unlink") { model.unlinkMode() }
                } else {
                    Button("Link") { model.linkMode() }
                        .buttonStyle(.borderedProminent)
                        .disabled(model.selectedEntry(network) == nil || model.settings.callsign.isEmpty)
                }
                Spacer()
                Circle().fill(model.modeLinkState == .linked ? .green : (model.modeLinkState.isActive ? .orange : .secondary)).frame(width: 8, height: 8)
                Text(model.modeLinkState.label).font(.callout).foregroundStyle(.secondary)
            }
            if let t = model.modeTarget {
                Text("\(t.network.rawValue) \(t.label) · \(t.host):\(String(t.port))")
                    .font(.caption.monospaced()).foregroundStyle(.secondary).textSelection(.enabled)
            }
            HStack {
                Text("\((model.modeEntries[network] ?? []).count) \(network.rawValue) entries")
                Spacer()
                if model.refreshingModeHosts { ProgressView().controlSize(.small) }
                Button("Refresh") { Task { await model.refreshModeHosts() } }.disabled(model.refreshingModeHosts)
            }
            .font(.caption).foregroundStyle(.secondary)
        }
    }

    private func addCustomHost() {
        customError = model.addCustomHost(customHost)
        if customError == nil { customHost = ""; search = "" }
    }

    private var title: String {
        switch model.settings.mode {
        case .ysf: return "System Fusion"
        case .p25: return "P25"
        case .m17: return "M17"
        default: return "NXDN"
        }
    }
}

// MARK: - Last heard / favorites / log

struct LastHeardView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Table(model.heard) {
            TableColumn("Time") { e in Text(e.date, style: .time).monospacedDigit() }.width(70)
            TableColumn("Call") { e in Text(e.call).font(.body.monospaced().weight(.semibold)) }.width(90)
            TableColumn("Suffix") { e in Text(e.suffix).font(.body.monospaced()) }.width(50)
            TableColumn("Name") { e in Text(model.name(for: e.call) ?? "").foregroundStyle(.secondary) }
            TableColumn("Via") { e in Text(e.via).font(.body.monospaced()) }.width(90)
            TableColumn("") { e in Image(systemName: e.fromRadio ? "arrow.up" : "arrow.down").foregroundStyle(e.fromRadio ? .red : .green) }.width(20)
        }
        .overlay {
            if model.heard.isEmpty { ContentUnavailableView("Nobody heard yet", systemImage: "person.wave.2") }
        }
        .navigationTitle("Last Heard")
    }
}

struct FavoritesView: View {
    @Environment(AppModel.self) private var model
    @State private var newEntry = ""

    var body: some View {
        @Bindable var model = model
        VStack(spacing: 0) {
            List {
                ForEach(model.favorites, id: \.self) { f in
                    HStack {
                        Text(f).font(.body.monospaced())
                        Spacer()
                        let linked = model.linkTarget?.destination == Text.pad(f.dropLast().description, 7) + String(f.last ?? " ")
                        if linked && model.linkState == .linked {
                            Label("Linked", systemImage: "checkmark.circle.fill").foregroundStyle(.green).labelStyle(.titleAndIcon)
                        }
                        Button("Link") { model.link(favorite: f) }
                    }
                }
                .onDelete { model.favorites.remove(atOffsets: $0) }
                .onMove { model.favorites.move(fromOffsets: $0, toOffset: $1) }
            }
            Divider()
            HStack {
                TextField("Add, e.g. XLX007 B or REF001C", text: $newEntry)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit(add)
                Button("Add", action: add).disabled(newEntry.count < 7)
            }
            .padding(10)
        }
        .navigationTitle("Favorites")
    }

    private func add() {
        let t = newEntry.uppercased().replacingOccurrences(of: " ", with: "")
        guard t.count >= 7, let m = t.last else { return }
        let key = Text.pad(String(t.dropLast()), 7) + String(m)
        if !model.favorites.contains(key) { model.favorites.append(key) }
        newEntry = ""
    }
}

struct LogView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        ScrollViewReader { proxy in
            List(model.log) { l in
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Text(l.date, format: .dateTime.hour().minute().second()).foregroundStyle(.secondary)
                    Text(l.text).textSelection(.enabled)
                }
                .font(.caption.monospaced())
                .id(l.id)
            }
            .onChange(of: model.log.count) { _, _ in
                if let last = model.log.last { proxy.scrollTo(last.id, anchor: .bottom) }
            }
        }
        .toolbar {
            Toggle("Packet trace", isOn: $model.settings.trafficLog)
                .help("Log every serial and network packet in hex")
            Button("Copy") {
                let s = model.log.map { "\($0.date.formatted(.iso8601)) \($0.text)" }.joined(separator: "\n")
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(s, forType: .string)
            }
            Button("Clear") { model.clearLog() }
                .help("Clear this view; the log file keeps everything")
            Button("Show Log File") {
                model.logFile.flush()
                let file = model.logFile.currentFile
                if FileManager.default.fileExists(atPath: file.path) {
                    NSWorkspace.shared.activateFileViewerSelecting([file])
                } else {
                    NSWorkspace.shared.open(model.logFile.directory)
                }
            }
            .help("Reveal today's log in Finder (\(model.logFolderText); a file a day, the last \(LogFile.keepDays) days kept)")
        }
        .navigationTitle("Log")
    }
}
