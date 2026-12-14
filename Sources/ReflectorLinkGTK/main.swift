import AppCore
import CGtk
import Foundation

// ReflectorLink for Linux: the shared AppModel behind a GTK 4 window.
//
// Swift concurrency's main actor runs on the main dispatch queue, which GLib's loop does not service: a 10 ms GLib
// timeout runs the Foundation run loop for one pass, which drains it (model updates, async tasks).

@MainActor
final class Application {
    private let app = rl_application_new("io.github.cspencer49519.ReflectorLink")!
    private var main: MainWindow?

    func run() -> Int32 {
        Gtk.on(UnsafeMutableRawPointer(app), "activate") { [self] in
            if main == nil { main = MainWindow(app: app, model: AppModel(bluetooth: SocketBluetooth())) }
            main?.present()
        }
        Gtk.every(ms: 10) {
            _ = RunLoop.main.run(mode: .default, before: Date())
        }
        return rl_application_run(app)
    }
}

let status = MainActor.assumeIsolated { Application().run() }
exit(status)
