import AppCore
import CWin32
import Foundation

// ReflectorLink for Windows: the shared AppModel behind a Win32 window (common controls v6).

let status: Int32 = MainActor.assumeIsolated {
    Win.start()
    let window = MainWindow(model: AppModel(bluetooth: SocketBluetooth()))
    window.present()
    return withExtendedLifetime(window) { rl_win_run() }
}
exit(status)
