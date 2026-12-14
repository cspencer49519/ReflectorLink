import Foundation
import IOKit
import IOKit.serial
import IOKit.usb

public enum TransportState: Equatable, Sendable {
    case idle
    case connecting
    case connected
    case disconnected(String?)
}

/// A byte pipe to the radio. Callbacks may arrive on any thread.
public protocol RadioTransport: AnyObject {
    var displayName: String { get }
    /// Bluetooth links deliver radio frames in bursts; 500 ms of DCS TX audio is prebuffered for them.
    var isBluetooth: Bool { get }
    var onData: (([UInt8]) -> Void)? { get set }
    var onState: ((TransportState) -> Void)? { get set }
    func open()
    func close()
    func write(_ bytes: [UInt8])
}

/// POSIX serial port at 115200 8N1. By default DTR and RTS are raised, as pyserial / DroidStar do (the paths OpenD74
/// was tested with); `assertDTR: false` lowers both, as some Android USB-serial drivers do.
public final class SerialPortTransport: RadioTransport {
    public let path: String
    public let assertDTR: Bool
    public var displayName: String { (path as NSString).lastPathComponent }
    public var isBluetooth: Bool { !path.contains("usbmodem") && !path.contains("usbserial") }
    public var onData: (([UInt8]) -> Void)?
    public var onState: ((TransportState) -> Void)?

    private var fd: Int32 = -1
    private var source: DispatchSourceRead?
    private let ioQueue = DispatchQueue(label: "serial.io", qos: .userInteractive)

    public init(path: String, assertDTR: Bool = true) {
        self.path = path
        self.assertDTR = assertDTR
    }

    public func open() {
        ioQueue.async { [self] in
            onState?(.connecting)
            let f = Darwin.open(path, O_RDWR | O_NOCTTY | O_NONBLOCK)
            guard f >= 0 else {
                onState?(.disconnected("open \(path): \(String(cString: strerror(errno)))"))
                return
            }
            _ = ioctl(f, TIOCEXCL)
            var t = termios()
            tcgetattr(f, &t)
            cfmakeraw(&t)
            cfsetspeed(&t, speed_t(B115200))
            t.c_cflag |= tcflag_t(CLOCAL | CREAD | CS8)
            t.c_cflag &= ~tcflag_t(PARENB | CSTOPB | CRTSCTS)
            t.c_iflag &= ~tcflag_t(IXON | IXOFF | IXANY)
            withUnsafeMutablePointer(to: &t.c_cc) {
                $0.withMemoryRebound(to: cc_t.self, capacity: Int(NCCS)) { cc in
                    cc[Int(VMIN)] = 0
                    cc[Int(VTIME)] = 0
                }
            }
            tcsetattr(f, TCSANOW, &t)
            var bits: Int32 = TIOCM_DTR | TIOCM_RTS
            _ = ioctl(f, assertDTR ? TIOCMBIS : TIOCMBIC, &bits)
            tcflush(f, TCIOFLUSH)
            fd = f
            let s = DispatchSource.makeReadSource(fileDescriptor: f, queue: ioQueue)
            s.setEventHandler { [weak self] in self?.readAvailable() }
            s.setCancelHandler { Darwin.close(f) }
            source = s
            s.resume()
            onState?(.connected)
        }
    }

    private func readAvailable() {
        var buf = [UInt8](repeating: 0, count: 1024)
        let n = buf.withUnsafeMutableBytes { Darwin.read(fd, $0.baseAddress, 1024) }
        if n > 0 {
            onData?(Array(buf[0..<n]))
        } else if n == 0 || (errno != EAGAIN && errno != EINTR) {
            // EOF / device gone (USB unplugged, radio switched off).
            teardown()
            onState?(.disconnected("port closed"))
        }
    }

    public func write(_ bytes: [UInt8]) {
        ioQueue.async { [self] in
            guard fd >= 0 else { return }
            var off = 0
            var spins = 0
            while off < bytes.count {
                let n = bytes[off...].withUnsafeBytes { Darwin.write(fd, $0.baseAddress, $0.count) }
                if n > 0 {
                    off += n
                } else if errno == EAGAIN && spins < 50 {
                    spins += 1
                    usleep(1000)
                } else {
                    return
                }
            }
        }
    }

    private func teardown() {
        source?.cancel()
        source = nil
        fd = -1
    }

    public func close() {
        ioQueue.async { [self] in
            if fd >= 0 { teardown() }
            onState?(.idle)
        }
    }
}

/// A serial port as listed for the picker.
public struct SerialPortInfo: Identifiable, Hashable, Sendable {
    public var path: String
    public var label: String
    public var isKenwood: Bool
    public var id: String { path }
}

public enum SerialPorts {
    public static let kenwoodVendorID = 0x2166  // JVC KENWOOD (8550 decimal)

    /// Callout ports (/dev/cu.*) with USB product names where known; Kenwood radios first.
    public static func list() -> [SerialPortInfo] {
        var out: [SerialPortInfo] = []
        var iter: io_iterator_t = 0
        guard let match = IOServiceMatching(kIOSerialBSDServiceValue),
              IOServiceGetMatchingServices(kIOMainPortDefault, match, &iter) == KERN_SUCCESS else { return [] }
        defer { IOObjectRelease(iter) }
        while case let svc = IOIteratorNext(iter), svc != 0 {
            defer { IOObjectRelease(svc) }
            guard let path = IORegistryEntryCreateCFProperty(svc, kIOCalloutDeviceKey as CFString, kCFAllocatorDefault, 0)?
                .takeRetainedValue() as? String else { continue }
            if path.hasSuffix("Bluetooth-Incoming-Port") || path.hasSuffix("debug-console") { continue }
            let opts = IOOptionBits(kIORegistryIterateRecursively | kIORegistryIterateParents)
            let vid = IORegistryEntrySearchCFProperty(svc, kIOServicePlane, "idVendor" as CFString, kCFAllocatorDefault, opts) as? Int
            let product = IORegistryEntrySearchCFProperty(svc, kIOServicePlane, "USB Product Name" as CFString, kCFAllocatorDefault, opts) as? String
            let isKenwood = vid == kenwoodVendorID || path.uppercased().contains("TH-D7")
            var label = (path as NSString).lastPathComponent
            if let product { label = "\(product) — \(label)" } else if isKenwood { label = "Kenwood — \(label)" }
            out.append(SerialPortInfo(path: path, label: label, isKenwood: isKenwood))
        }
        return out.sorted { ($0.isKenwood ? 0 : 1, $0.path) < ($1.isKenwood ? 0 : 1, $1.path) }
    }
}
