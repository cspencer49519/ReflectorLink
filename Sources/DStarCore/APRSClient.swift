import Foundation
#if canImport(Network)
import Network
#endif

/// APRS-IS uplink for D-PRS positions heard from the radio. Reconnects every 20 s.
public final class APRSClient {
    private let host: String
    private let port: UInt16
    private let callsign: String
    private let queue: DispatchQueue
    #if canImport(Network)
    private var conn: NWConnection?
    #else
    private var sock: PortableSocket?
    #endif
    private var stopped = false
    private(set) var connected = false
    public var onLog: ((String) -> Void)?

    public init(host: String, port: UInt16, callsign: String, queue: DispatchQueue) {
        self.host = host
        self.port = port
        self.callsign = callsign.uppercased().trimmingCharacters(in: .whitespaces)
        self.queue = queue
    }

    /// Standard APRS-IS passcode.
    public static func passcode(_ call: String) -> Int {
        var c = call.uppercased()
        if let dash = c.firstIndex(of: "-") { c = String(c[..<dash]) }
        let u = Array(c.utf8)
        var hash = 0x73E2
        var i = 0
        while i < u.count {
            hash ^= Int(u[i]) << 8
            if i + 1 < u.count { hash ^= Int(u[i + 1]) }
            i += 2
        }
        return hash & 0x7FFF
    }

#if canImport(Network)
    public func connect() {
        guard !stopped else { return }
        let c = NWConnection(host: NWEndpoint.Host(host), port: NWEndpoint.Port(rawValue: port)!, using: .tcp)
        conn = c
        c.stateUpdateHandler = { [weak self] st in
            guard let self else { return }
            switch st {
            case .ready:
                self.connected = true
                self.onLog?("APRS-IS connected to \(self.host)")
                let login = "user \(self.callsign) pass \(APRSClient.passcode(self.callsign)) vers ReflectorLink 1.0\r\n"
                c.send(content: login.data(using: .ascii), completion: .idempotent)
                self.readLoop(c)
            case .failed, .cancelled:
                self.connected = false
                self.retry()
            case .waiting(let e):
                self.onLog?("APRS-IS: \(e.localizedDescription)")
            default:
                break
            }
        }
        c.start(queue: queue)
    }

    private func readLoop(_ c: NWConnection) {
        c.receive(minimumIncompleteLength: 1, maximumLength: 4096) { [weak self] _, _, done, err in
            if done || err != nil { c.cancel(); return }
            self?.readLoop(c)
        }
    }

#else
    public func connect() {
        guard !stopped else { return }
        let t = Thread { [self] in run() }
        t.name = "aprs-is"
        t.start()
    }

    /// Linux and Windows: a blocking TCP socket on its own thread.
    private func run() {
        guard let addr = PortableSocket.resolve(host, port: port, stream: true),
              let s = PortableSocket(family: addr.family, stream: true), s.connect(addr) else {
            queue.async { [self] in
                onLog?("APRS-IS: cannot connect to \(host):\(port)")
                retry()
            }
            return
        }
        let ok: Bool = queue.sync {
            guard !stopped else { return false }
            sock = s
            connected = true
            onLog?("APRS-IS connected to \(host)")
            s.send(Array("user \(callsign) pass \(APRSClient.passcode(callsign)) vers ReflectorLink 1.0\r\n".utf8))
            return true
        }
        guard ok else { s.close(); return }
        while true {
            if case .closed = s.receive(timeoutMs: 1000) { break }
            if queue.sync(execute: { stopped }) { break }
        }
        s.close()
        queue.async { [self] in
            connected = false
            sock = nil
            retry()
        }
    }

#endif
    private func retry() {
        guard !stopped else { return }
        #if canImport(Network)
        conn = nil
        #else
        sock = nil
        #endif
        queue.asyncAfter(deadline: .now() + 20) { [weak self] in self?.connect() }
    }

#if canImport(Network)
    public func send(packet: String) {
        guard connected, let c = conn else { return }
        c.send(content: (packet + "\r\n").data(using: .utf8), completion: .idempotent)
        onLog?("APRS-IS ← \(packet)")
    }

    public func disconnect() {
        stopped = true
        conn?.cancel()
        conn = nil
    }
#else
    public func send(packet: String) {
        guard connected, let s = sock else { return }
        s.send(Array((packet + "\r\n").utf8))
        onLog?("APRS-IS ← \(packet)")
    }

    public func disconnect() {
        stopped = true
        sock?.close()
        sock = nil
    }
#endif
}
