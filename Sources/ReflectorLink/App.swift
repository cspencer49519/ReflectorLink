import AppKit
import DStarCore
import SwiftUI

@main
struct ReflectorLinkApp: App {
    @State private var model = AppModel()

    var body: some Scene {
        WindowGroup("ReflectorLink", id: "main") {
            ContentView()
                .environment(model)
                .frame(minWidth: 820, minHeight: 560)
        }
        .commands {
            CommandGroup(after: .newItem) {
                Button("Refresh Reflector Lists") { Task { await model.refreshHosts() } }
                    .keyboardShortcut("r", modifiers: [.command, .shift])
            }
        }

        Settings {
            SettingsView()
                .environment(model)
        }

        MenuBarExtra {
            MenuBarContent()
                .environment(model)
        } label: {
            Image(systemName: model.qso == .rx ? "waveform" : (model.qso == .tx ? "mic.fill" : "antenna.radiowaves.left.and.right"))
        }
    }
}

struct MenuBarContent: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        if !model.talker.isEmpty {
            Text("\(model.talker.fromRadio ? "TX" : "RX"): \(model.talker.call)\(model.talker.suffix.isEmpty ? "" : " /\(model.talker.suffix)")")
        }
        if let t = model.modeTarget, model.settings.mode != .dstar, model.settings.mode != .dmr {
            Text("\(t.network.rawValue) \(t.label) — \(model.modeLinkState.label)")
        } else if model.settings.mode == .dmr {
            Text("\(model.settings.dmr.masterName.isEmpty ? "BrandMeister" : model.settings.dmr.masterName) — \(model.dmrLinkState.label)")
        } else {
            Text(model.linkTarget.map { "\($0.destination) — \(model.linkState.label)" } ?? "Not linked")
        }
        Text("Radio: \(model.radioState.label)")
        Divider()
        Menu("Link to") {
            ForEach(model.favorites, id: \.self) { f in
                Button(f) { model.link(favorite: f) }
            }
        }
        Button("Unlink") { model.unlink() }
            .disabled(model.linkTarget == nil)
        Divider()
        Button("Open ReflectorLink") {
            openWindow(id: "main")
            NSApp.activate(ignoringOtherApps: true)
        }
        Button("Quit") { NSApp.terminate(nil) }
            .keyboardShortcut("q")
    }
}

extension TransportState {
    var label: String {
        switch self {
        case .idle: return "Not connected"
        case .connecting: return "Connecting…"
        case .connected: return "Connected"
        case .disconnected(let why): return why.map { "Disconnected: \($0)" } ?? "Disconnected"
        }
    }
}
