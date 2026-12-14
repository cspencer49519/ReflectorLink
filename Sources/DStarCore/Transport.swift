import Foundation
import PlatformIO
#if os(macOS)
import IOKit
import IOKit.serial
import IOKit.usb
#endif
#if canImport(Glibc)
import Glibc
#elseif canImport(Darwin)
import Darwin
#endif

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

#if !os(Windows)
/// libc calls that clash with method names.
private enum Sys {
    #if canImport(Glibc)
    static func open(_ p: String, _ f: Int32) -> Int32 { Glibc.open(p, f) }
    static func close(_ f: Int32) -> Int32 { Glibc.close(f) }
    static func read(_ f: Int32, _ b: UnsafeMutableRawPointer?, _ n: Int) -> Int { Glibc.read(f, b, n) }
    static func write(_ f: Int32, _ b: UnsafeRawPointer?, _ n: Int) -> Int { Glibc.write(f, b, n) }
    #else
    static func open(_ p: String, _ f: Int32) -> Int32 { Darwin.open(p, f) }
    static func close(_ f: Int32) -> Int32 { Darwin.close(f) }
    static func read(_ f: Int32, _ b: UnsafeMutableRawPointer?, _ n: Int) -> Int { Darwin.read(f, b, n) }
    static func write(_ f: Int32, _ b: UnsafeRawPointer?, _ n: Int) -> Int { Darwin.write(f, b, n) }
    #endif
}

/// POSIX serial port (macOS, Linux) at 115200 8N1. By default DTR and RTS are raised, as pyserial / DroidStar do (the paths OpenD74
/// was tested with); `assertDTR: false` lowers both, as some Android USB-serial drivers do.
public final class SerialPortTransport: RadioTransport {
    public let path: String
    public let assertDTR: Bool
    public var displayName: String { (path as NSString).lastPathComponent }
    public let isBluetooth: Bool
    public var onData: (([UInt8]) -> Void)?
    public var onState: ((TransportState) -> Void)?

    private var fd: Int32 = -1
    private var source: DispatchSourceRead?
    private let ioQueue = DispatchQueue(label: "serial.io", qos: .userInteractive)

    /// `bluetooth`: whether the port is an RFCOMM link (frames arrive in bursts); guessed from the path when nil.
    public init(path: String, assertDTR: Bool = true, bluetooth: Bool? = nil) {
        self.path = path
        self.assertDTR = assertDTR
        #if os(macOS)
        isBluetooth = bluetooth ?? (!path.contains("usbmodem") && !path.contains("usbserial"))
        #else
        isBluetooth = bluetooth ?? path.contains("rfcomm")
        #endif
    }

    public func open() {
        ioQueue.async { [self] in
            onState?(.connecting)
            let f = Sys.open(path, O_RDWR | O_NOCTTY | O_NONBLOCK)
            guard f >= 0 else {
                onState?(.disconnected("open \(path): \(String(cString: strerror(errno)))"))
                return
            }
            SerialPortTransport.configure(f, raise: assertDTR)
            fd = f
            let s = DispatchSource.makeReadSource(fileDescriptor: f, queue: ioQueue)
            s.setEventHandler { [weak self] in self?.readAvailable() }
            s.setCancelHandler { _ = Sys.close(f) }
            source = s
            s.resume()
            onState?(.connected)
        }
    }

    /// Raw 115200 8N1, no flow control, non-blocking reads; DTR/RTS raised or lowered.
    private static func configure(_ f: Int32, raise: Bool) {
        _ = ioctl(f, UInt(TIOCEXCL))
        var t = termios()
        tcgetattr(f, &t)
        cfmakeraw(&t)
        cfsetspeed(&t, speed_t(B115200))
        let on: tcflag_t = tcflag_t(CLOCAL) | tcflag_t(CREAD) | tcflag_t(CS8)
        let off: tcflag_t = tcflag_t(PARENB) | tcflag_t(CSTOPB) | tcflag_t(CRTSCTS)
        let swFlow: tcflag_t = tcflag_t(IXON) | tcflag_t(IXOFF) | tcflag_t(IXANY)
        t.c_cflag |= on
        t.c_cflag &= ~off
        t.c_iflag &= ~swFlow
        withUnsafeMutablePointer(to: &t.c_cc) {
            $0.withMemoryRebound(to: cc_t.self, capacity: Int(NCCS)) { cc in
                cc[Int(VMIN)] = 0
                cc[Int(VTIME)] = 0
            }
        }
        tcsetattr(f, TCSANOW, &t)
        var bits = Int32(TIOCM_DTR) | Int32(TIOCM_RTS)
        _ = ioctl(f, UInt(raise ? TIOCMBIS : TIOCMBIC), &bits)
        tcflush(f, TCIOFLUSH)
    }

    private func readAvailable() {
        var buf = [UInt8](repeating: 0, count: 1024)
        let n = buf.withUnsafeMutableBytes { Sys.read(fd, $0.baseAddress, 1024) }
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
                let n = bytes[off...].withUnsafeBytes { Sys.write(fd, $0.baseAddress, $0.count) }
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
#endif

/// A transport whose reads are blocking calls with a timeout, run on a thread of their own: Win32 serial ports and
/// Bluetooth SPP sockets on Linux and Windows. The handle is closed by the reader thread, under the lock, so a write
/// never touches a closed handle.
public class ThreadedTransport: RadioTransport, @unchecked Sendable {
    public let displayName: String
    public let isBluetooth: Bool
    public var onData: (([UInt8]) -> Void)?
    public var onState: ((TransportState) -> Void)?

    private let openHandle: () -> Result<Int, TransportError>
    private let readHandle: (Int, UnsafeMutablePointer<UInt8>, Int32) -> Int32
    private let writeHandle: (Int, UnsafePointer<UInt8>, Int32) -> Int32
    private let closeHandle: (Int) -> Void
    private let ioQueue = DispatchQueue(label: "transport.io", qos: .userInteractive)
    private let lock = NSLock()
    private var handle: Int?
    private var stopping = false
    private var finished: DispatchSemaphore?

    public struct TransportError: Error { public var message: String }

    init(displayName: String, isBluetooth: Bool,
         open: @escaping () -> Result<Int, TransportError>,
         read: @escaping (Int, UnsafeMutablePointer<UInt8>, Int32) -> Int32,
         write: @escaping (Int, UnsafePointer<UInt8>, Int32) -> Int32,
         close: @escaping (Int) -> Void) {
        self.displayName = displayName
        self.isBluetooth = isBluetooth
        openHandle = open
        readHandle = read
        writeHandle = write
        closeHandle = close
    }

    public func open() {
        ioQueue.async { [self] in
            onState?(.connecting)
            switch openHandle() {
            case .failure(let e):
                onState?(.disconnected(e.message))
            case .success(let h):
                let done = DispatchSemaphore(value: 0)
                lock.withLock {
                    handle = h
                    stopping = false
                    finished = done
                }
                let t = Thread { [self] in readLoop(h, done) }
                t.name = "transport.read"
                t.qualityOfService = .userInteractive
                t.start()
                onState?(.connected)
            }
        }
    }

    private func readLoop(_ h: Int, _ done: DispatchSemaphore) {
        var buf = [UInt8](repeating: 0, count: 1024)
        var lost = false
        while !lock.withLock({ stopping }) {
            let n = buf.withUnsafeMutableBufferPointer { readHandle(h, $0.baseAddress!, 1024) }
            if n > 0 {
                onData?(Array(buf[0..<Int(n)]))
            } else if n < 0 {
                lost = true
                break
            }
        }
        let report: Bool = lock.withLock {
            closeHandle(h)
            handle = nil
            let wasStopping = stopping
            stopping = true
            return !wasStopping && lost
        }
        done.signal()
        if report { onState?(.disconnected(isBluetooth ? "Bluetooth link closed" : "port closed")) }
    }

    public func write(_ bytes: [UInt8]) {
        ioQueue.async { [self] in
            lock.withLock {
                guard let h = handle, !stopping else { return }
                var off = 0
                while off < bytes.count {
                    let n = bytes[off...].withUnsafeBufferPointer { writeHandle(h, $0.baseAddress!, Int32($0.count)) }
                    if n <= 0 { return }
                    off += Int(n)
                }
            }
        }
    }

    public func close() {
        ioQueue.async { [self] in
            let done: DispatchSemaphore? = lock.withLock {
                guard handle != nil, !stopping else { return nil }
                stopping = true
                return finished
            }
            _ = done?.wait(timeout: .now() + 2)
            onState?(.idle)
        }
    }
}

#if os(Windows)
/// Win32 serial port at 115200 8N1 (PlatformIO's overlapped I/O), DTR and RTS raised unless `assertDTR` is false.
public final class SerialPortTransport: ThreadedTransport, @unchecked Sendable {
    public let path: String

    public init(path: String, assertDTR: Bool = true, bluetooth: Bool? = nil) {
        self.path = path
        super.init(
            displayName: path, isBluetooth: bluetooth ?? false,
            open: {
                var err = [CChar](repeating: 0, count: 256)
                let h = rl_serial_open(path, assertDTR ? 1 : 0, &err, 256)
                return h < 0 ? .failure(TransportError(message: String(cString: err))) : .success(h)
            },
            read: { h, b, n in rl_serial_read(h, b, n, 100) },
            write: { h, b, n in rl_serial_write(h, b, n) },
            close: { rl_serial_close($0) })
    }
}
#endif

#if !os(macOS)
/// Bluetooth Serial Port Profile on a socket: BlueZ RFCOMM (after an SDP lookup of the channel) on Linux, AF_BTH on
/// Windows. The macOS app uses IOBluetooth instead.
public final class BluetoothSocketTransport: ThreadedTransport, @unchecked Sendable {
    public let address: String

    public init(address: String, name: String) {
        self.address = address
        super.init(
            displayName: name, isBluetooth: true,
            open: {
                var err = [CChar](repeating: 0, count: 256)
                let h = rl_bt_connect(address, &err, 256)
                return h < 0 ? .failure(TransportError(message: String(cString: err))) : .success(h)
            },
            read: { h, b, n in rl_bt_read(h, b, n, 200) },
            write: { h, b, n in rl_bt_write(h, b, n) },
            close: { rl_bt_close($0) })
    }
}
#endif

/// A paired Bluetooth Classic device.
public struct BluetoothDeviceInfo: Identifiable, Hashable, Sendable {
    public var address: String
    public var name: String
    public var id: String { address }
    public var isKenwood: Bool { name.uppercased().hasPrefix("TH-D7") }

    public init(address: String, name: String) {
        self.address = address
        self.name = name
    }
}

#if !os(macOS)
public enum BluetoothDevices {
    /// Paired devices, Kenwood radios first.
    public static func paired() -> [BluetoothDeviceInfo] {
        var buf = [rl_bt_device](repeating: rl_bt_device(), count: 64)
        let n = Int(rl_bt_list_paired(&buf, 64))
        return buf[0..<max(0, n)].map { d in
            BluetoothDeviceInfo(address: PlatformText.string(d.address), name: PlatformText.string(d.name))
        }
        .sorted { ($0.isKenwood ? 0 : 1, $0.name) < ($1.isKenwood ? 0 : 1, $1.name) }
    }
}
#endif

/// Fixed-size C char arrays (imported as tuples) → String.
enum PlatformText {
    static func string<T>(_ tuple: T) -> String {
        withUnsafeBytes(of: tuple) { raw in
            let bytes = raw.prefix { $0 != 0 }
            return String(decoding: bytes, as: UTF8.self)
        }
    }
}

/// A serial port as listed for the picker.
public struct SerialPortInfo: Identifiable, Hashable, Sendable {
    public var path: String
    public var label: String
    public var isKenwood: Bool
    /// An RFCOMM tty or Bluetooth SPP COM port.
    public var isBluetooth: Bool
    public var id: String { path }

    public init(path: String, label: String, isKenwood: Bool, isBluetooth: Bool = false) {
        self.path = path
        self.label = label
        self.isKenwood = isKenwood
        self.isBluetooth = isBluetooth
    }
}

public enum SerialPorts {
    public static let kenwoodVendorID = 0x2166  // JVC KENWOOD (8550 decimal)

    #if os(macOS)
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
    #else
    /// Serial ports from PlatformIO (sysfs on Linux, SetupAPI on Windows); Kenwood radios first.
    public static func list() -> [SerialPortInfo] {
        var buf = [rl_port_info](repeating: rl_port_info(), count: 64)
        let n = Int(rl_list_serial_ports(&buf, 64))
        return buf[0..<max(0, n)].map { p in
            SerialPortInfo(path: PlatformText.string(p.path), label: PlatformText.string(p.label),
                           isKenwood: p.isKenwood != 0, isBluetooth: p.isBluetooth != 0)
        }
        .sorted { ($0.isKenwood ? 0 : 1, $0.path) < ($1.isKenwood ? 0 : 1, $1.path) }
    }
    #endif
}
