import Foundation
#if os(Windows)
import WinSDK
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#elseif canImport(Darwin)
import Darwin
#endif

#if os(Windows)
typealias SockLen = Int32
#else
typealias SockLen = socklen_t
#endif

/// A resolved socket address (IPv4 or IPv6).
struct SocketAddress: @unchecked Sendable {
    var storage = sockaddr_storage()
    var length: SockLen = 0

    var family: Int32 { Int32(storage.ss_family) }
}

/// A small blocking BSD-sockets / Winsock wrapper with poll-based receive timeouts. It carries the reflector links on
/// Linux and Windows (macOS uses Network.framework) and the fake servers in the loopback tests on every OS.
final class PortableSocket: @unchecked Sendable {
    #if os(Windows)
    typealias Handle = SOCKET
    static let invalid: Handle = INVALID_SOCKET
    #else
    typealias Handle = Int32
    static let invalid: Handle = -1
    #endif

    enum Received {
        case data([UInt8], SocketAddress)
        case timeout
        /// The peer closed a stream, or the socket failed.
        case closed
    }

    private let lock = NSLock()
    private var handle: Handle

    private static var socketDgram: Int32 {
        #if canImport(Glibc) || canImport(Musl)
        Int32(SOCK_DGRAM.rawValue)
        #else
        SOCK_DGRAM
        #endif
    }

    private static var socketStream: Int32 {
        #if canImport(Glibc) || canImport(Musl)
        Int32(SOCK_STREAM.rawValue)
        #else
        SOCK_STREAM
        #endif
    }

    private static let started: Bool = {
        #if os(Windows)
        var data = WSADATA()
        _ = WSAStartup(0x0202, &data)
        #endif
        return true
    }()

    init?(family: Int32 = AF_INET, stream: Bool = false) {
        _ = PortableSocket.started
        let h = socket(family, stream ? PortableSocket.socketStream : PortableSocket.socketDgram, 0)
        guard h != PortableSocket.invalid else { return nil }
        handle = h
        #if !os(Windows) && !os(Linux)
        var one: Int32 = 1
        setsockopt(h, SOL_SOCKET, SO_NOSIGPIPE, &one, SockLen(MemoryLayout<Int32>.size))
        #endif
    }

    deinit { close() }

    /// Resolves `host`, preferring IPv4 (reflector networks are IPv4 first).
    static func resolve(_ host: String, port: UInt16, stream: Bool = false) -> SocketAddress? {
        _ = started
        #if os(Windows)
        var hints = ADDRINFOA()
        var result: UnsafeMutablePointer<ADDRINFOA>?
        #else
        var hints = addrinfo()
        var result: UnsafeMutablePointer<addrinfo>?
        #endif
        hints.ai_family = AF_UNSPEC
        hints.ai_socktype = stream ? socketStream : socketDgram
        guard getaddrinfo(host, String(port), &hints, &result) == 0, let first = result else { return nil }
        defer { freeaddrinfo(first) }
        var best: SocketAddress?
        var p: UnsafeMutablePointer<_>? = first
        while let ai = p {
            if let sa = ai.pointee.ai_addr {
                var a = SocketAddress()
                a.length = SockLen(ai.pointee.ai_addrlen)
                withUnsafeMutableBytes(of: &a.storage) { dst in
                    dst.copyMemory(from: UnsafeRawBufferPointer(start: sa, count: min(Int(a.length), dst.count)))
                }
                if ai.pointee.ai_family == AF_INET { return a }
                if best == nil { best = a }
            }
            p = ai.pointee.ai_next
        }
        return best
    }

    /// 127.0.0.1:port, for the tests' fake servers.
    static func loopback(port: UInt16) -> SocketAddress {
        var a = SocketAddress()
        var sin = sockaddr_in()
        sin.sin_family = numericCast(AF_INET)
        sin.sin_port = port.bigEndian
        #if os(Windows)
        sin.sin_addr.S_un.S_addr = UInt32(0x7F00_0001).bigEndian
        #else
        sin.sin_addr.s_addr = UInt32(0x7F00_0001).bigEndian
        #endif
        withUnsafeBytes(of: &sin) { src in
            withUnsafeMutableBytes(of: &a.storage) { $0.copyMemory(from: src) }
        }
        a.length = SockLen(MemoryLayout<sockaddr_in>.size)
        return a
    }

    private func withAddress<R>(_ a: SocketAddress, _ body: (UnsafePointer<sockaddr>, SockLen) -> R) -> R {
        var storage = a.storage
        return withUnsafePointer(to: &storage) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { body($0, a.length) } }
    }

    func bind(_ a: SocketAddress, reuse: Bool = true) -> Bool {
        let h = lock.withLock { handle }
        if reuse {
            var one: Int32 = 1
            #if os(Windows)
            _ = withUnsafePointer(to: &one) {
                $0.withMemoryRebound(to: CChar.self, capacity: 4) { setsockopt(h, SOL_SOCKET, SO_REUSEADDR, $0, 4) }
            }
            #else
            setsockopt(h, SOL_SOCKET, SO_REUSEADDR, &one, SockLen(MemoryLayout<Int32>.size))
            #endif
        }
        return withAddress(a) { WinSDKOrPOSIX.bind(h, $0, $1) } == 0
    }

    /// Blocking connect (TCP) or default-peer set (UDP).
    func connect(_ a: SocketAddress) -> Bool {
        let h = lock.withLock { handle }
        return withAddress(a) { WinSDKOrPOSIX.connect(h, $0, $1) } == 0
    }

    @discardableResult
    func send(_ bytes: [UInt8]) -> Int {
        let h = lock.withLock { handle }
        guard h != PortableSocket.invalid else { return -1 }
        return bytes.withUnsafeBytes { WinSDKOrPOSIX.send(h, $0) }
    }

    @discardableResult
    func send(_ bytes: [UInt8], to a: SocketAddress) -> Int {
        let h = lock.withLock { handle }
        guard h != PortableSocket.invalid else { return -1 }
        return bytes.withUnsafeBytes { buf in withAddress(a) { WinSDKOrPOSIX.sendto(h, buf, $0, $1) } }
    }

    /// Waits up to `timeoutMs` for one datagram (or stream chunk).
    func receive(timeoutMs: Int32, capacity: Int = 4096) -> Received {
        let h = lock.withLock { handle }
        guard h != PortableSocket.invalid else { return .closed }
        switch WinSDKOrPOSIX.poll(h, timeoutMs) {
        case 0: return .timeout
        case let r where r < 0: return lock.withLock { handle } == PortableSocket.invalid ? .closed : .timeout
        default: break
        }
        var buf = [UInt8](repeating: 0, count: capacity)
        var from = SocketAddress()
        from.length = SockLen(MemoryLayout<sockaddr_storage>.size)
        var fromLength = from.length
        let n = buf.withUnsafeMutableBytes { b in
            withUnsafeMutablePointer(to: &from.storage) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { WinSDKOrPOSIX.recvfrom(h, b, $0, &fromLength) }
            }
        }
        from.length = fromLength
        if n > 0 { return .data(Array(buf[0..<n]), from) }
        // A UDP socket reports ICMP "port unreachable" from an earlier send as an error here: not fatal.
        if n < 0, lock.withLock({ handle }) != PortableSocket.invalid, !stream { return .timeout }
        return .closed
    }

    private var stream: Bool {
        let h = lock.withLock { handle }
        var type: Int32 = 0
        var len = SockLen(MemoryLayout<Int32>.size)
        #if os(Windows)
        _ = withUnsafeMutablePointer(to: &type) {
            $0.withMemoryRebound(to: CChar.self, capacity: 4) { getsockopt(h, SOL_SOCKET, SO_TYPE, $0, &len) }
        }
        #else
        getsockopt(h, SOL_SOCKET, SO_TYPE, &type, &len)
        #endif
        return type == PortableSocket.socketStream
    }

    func close() {
        let h: Handle = lock.withLock {
            let h = handle
            handle = PortableSocket.invalid
            return h
        }
        guard h != PortableSocket.invalid else { return }
        WinSDKOrPOSIX.close(h)
    }
}

/// The few calls whose signatures differ between Winsock and POSIX.
private enum WinSDKOrPOSIX {
    #if os(Windows)
    static func bind(_ h: SOCKET, _ a: UnsafePointer<sockaddr>, _ l: SockLen) -> Int32 { WinSDK.bind(h, a, l) }
    static func connect(_ h: SOCKET, _ a: UnsafePointer<sockaddr>, _ l: SockLen) -> Int32 { WinSDK.connect(h, a, l) }
    static func send(_ h: SOCKET, _ b: UnsafeRawBufferPointer) -> Int {
        Int(WinSDK.send(h, b.baseAddress?.assumingMemoryBound(to: CChar.self), Int32(b.count), 0))
    }
    static func sendto(_ h: SOCKET, _ b: UnsafeRawBufferPointer, _ a: UnsafePointer<sockaddr>, _ l: SockLen) -> Int {
        Int(WinSDK.sendto(h, b.baseAddress?.assumingMemoryBound(to: CChar.self), Int32(b.count), 0, a, l))
    }
    static func recvfrom(_ h: SOCKET, _ b: UnsafeMutableRawBufferPointer, _ a: UnsafeMutablePointer<sockaddr>, _ l: inout SockLen) -> Int {
        Int(WinSDK.recvfrom(h, b.baseAddress?.assumingMemoryBound(to: CChar.self), Int32(b.count), 0, a, &l))
    }
    static func poll(_ h: SOCKET, _ timeoutMs: Int32) -> Int32 {
        var p = WSAPOLLFD(fd: h, events: Int16(POLLRDNORM), revents: 0)
        return WSAPoll(&p, 1, timeoutMs)
    }
    static func close(_ h: SOCKET) {
        _ = shutdown(h, Int32(SD_BOTH))
        _ = closesocket(h)
    }
    #else
    static func bind(_ h: Int32, _ a: UnsafePointer<sockaddr>, _ l: SockLen) -> Int32 {
        #if canImport(Glibc)
        Glibc.bind(h, a, l)
        #elseif canImport(Musl)
        Musl.bind(h, a, l)
        #else
        Darwin.bind(h, a, l)
        #endif
    }
    static func connect(_ h: Int32, _ a: UnsafePointer<sockaddr>, _ l: SockLen) -> Int32 {
        #if canImport(Glibc)
        Glibc.connect(h, a, l)
        #elseif canImport(Musl)
        Musl.connect(h, a, l)
        #else
        Darwin.connect(h, a, l)
        #endif
    }
    static func send(_ h: Int32, _ b: UnsafeRawBufferPointer) -> Int {
        #if os(Linux)
        Glibc.send(h, b.baseAddress, b.count, Int32(MSG_NOSIGNAL))
        #else
        Darwin.send(h, b.baseAddress, b.count, 0)
        #endif
    }
    static func sendto(_ h: Int32, _ b: UnsafeRawBufferPointer, _ a: UnsafePointer<sockaddr>, _ l: SockLen) -> Int {
        #if os(Linux)
        Glibc.sendto(h, b.baseAddress, b.count, Int32(MSG_NOSIGNAL), a, l)
        #else
        Darwin.sendto(h, b.baseAddress, b.count, 0, a, l)
        #endif
    }
    static func recvfrom(_ h: Int32, _ b: UnsafeMutableRawBufferPointer, _ a: UnsafeMutablePointer<sockaddr>, _ l: inout SockLen) -> Int {
        #if os(Linux)
        Glibc.recvfrom(h, b.baseAddress, b.count, 0, a, &l)
        #else
        Darwin.recvfrom(h, b.baseAddress, b.count, 0, a, &l)
        #endif
    }
    static func poll(_ h: Int32, _ timeoutMs: Int32) -> Int32 {
        var p = pollfd(fd: h, events: Int16(POLLIN), revents: 0)
        #if os(Linux)
        return Glibc.poll(&p, 1, timeoutMs)
        #else
        return Darwin.poll(&p, 1, timeoutMs)
        #endif
    }
    static func close(_ h: Int32) {
        #if os(Linux)
        _ = Glibc.shutdown(h, Int32(SHUT_RDWR))
        _ = Glibc.close(h)
        #else
        _ = Darwin.shutdown(h, SHUT_RDWR)
        _ = Darwin.close(h)
        #endif
    }
    #endif
}

/// A UDP "connection" to one host:port on a PortableSocket, with a receive thread; callbacks on `queue`.
final class SocketUDPLink: @unchecked Sendable {
    private let host: String
    private let port: UInt16
    private let queue: DispatchQueue
    private var socket: PortableSocket?
    private let lock = NSLock()
    private var cancelled = false
    /// Packets sent while the host was still resolving (Network.framework queues these too).
    private var pending: [[UInt8]] = []
    var onReceive: (([UInt8]) -> Void)?
    var onError: ((String) -> Void)?

    init(host: String, port: UInt16, queue: DispatchQueue) {
        self.host = host
        self.port = port
        self.queue = queue
    }

    func start() {
        let t = Thread { [self] in run() }
        t.name = "udp \(host):\(port)"
        t.start()
    }

    private func run() {
        guard let addr = PortableSocket.resolve(host, port: port) else {
            queue.async { [self] in if !isCancelled { onError?("host cannot be resolved") } }
            return
        }
        guard let s = PortableSocket(family: addr.family), s.connect(addr) else {
            queue.async { [self] in if !isCancelled { onError?("cannot open a UDP socket") } }
            return
        }
        let flush: [[UInt8]]? = lock.withLock {
            if cancelled { return nil }
            socket = s
            defer { pending = [] }
            return pending
        }
        guard let flush else { s.close(); return }
        for p in flush { s.send(p) }
        while !isCancelled {
            switch s.receive(timeoutMs: 250) {
            case .data(let b, _):
                queue.async { [self] in if !isCancelled { onReceive?(b) } }
            case .timeout:
                continue
            case .closed:
                return
            }
        }
    }

    private var isCancelled: Bool { lock.withLock { cancelled } }

    func send(_ bytes: [UInt8]) {
        let s: PortableSocket? = lock.withLock {
            if socket == nil, !cancelled, pending.count < 64 { pending.append(bytes) }
            return socket
        }
        s?.send(bytes)
    }

    func cancel() {
        let s: PortableSocket? = lock.withLock {
            cancelled = true
            defer { socket = nil }
            return socket
        }
        s?.close()
    }
}
