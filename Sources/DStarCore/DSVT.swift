import Foundation

/// "DSVT" frames shared by DExtra (bare) and D-Plus (2-byte length/flag prefix).
///
///     0..3  "DSVT"
///     4     0x10 header / 0x20 voice
///     5..7  00 00 00
///     8..11 20 00 02 01   (D-Plus end frame uses 20 00 01 02)
///     12..13 stream id (LE)
///     14    0x80 for header, else seq (0..20) | 0x40 on the last frame
///     15..  41-byte header, or 12-byte voice frame
public enum DSVT {
    static let magic: [UInt8] = [0x44, 0x53, 0x56, 0x54]

    public static func header(streamID: UInt16, header: DStarHeader) -> [UInt8] {
        var h = header.bodyBytes
        let crc = CRC16.dstar(h)
        h += [UInt8(crc & 0xFF), UInt8(crc >> 8)]
        return magic + [0x10, 0, 0, 0, 0x20, 0x00, 0x02, 0x01, UInt8(streamID & 0xFF), UInt8(streamID >> 8), 0x80] + h
    }

    public static func voice(streamID: UInt16, seq: UInt8, frame: [UInt8]) -> [UInt8] {
        magic + [0x20, 0, 0, 0, 0x20, 0x00, 0x02, 0x01, UInt8(streamID & 0xFF), UInt8(streamID >> 8), seq] + frame
    }

    public struct Parsed {
        public var isHeader: Bool
        public var streamID: UInt16
        public var seqByte: UInt8
        public var payload: [UInt8]
    }

    /// Parse a bare DSVT frame (DExtra) or the part of a D-Plus frame after its 2-byte prefix.
    public static func parse<C: Collection>(_ c: C) -> Parsed? where C.Element == UInt8, C.Index == Int {
        let b = Array(c)
        guard b.count >= 27, Array(b[0..<4]) == magic else { return nil }
        let sid = UInt16(b[12]) | (UInt16(b[13]) << 8)
        if b[4] == 0x10, b.count >= 56 {
            return Parsed(isHeader: true, streamID: sid, seqByte: b[14], payload: Array(b[15..<56]))
        }
        return Parsed(isHeader: false, streamID: sid, seqByte: b[14], payload: Array(b[15..<min(b.count, 27)]))
    }
}

/// Common timer/stream bookkeeping for the three clients.
public class ReflectorClientBase {
    let queue: DispatchQueue
    public var onEvent: ((ReflectorEvent) -> Void)?
    public internal(set) var target: ReflectorTarget
    let callsign: String
    let gatewayModule: Character

    var udp: UDPLink?
    private var pingTimer: DispatchSourceTimer?
    var state: LinkState = .unlinked {
        didSet { if state != oldValue { onEvent?(.state(state)) } }
    }

    var txStreamID: UInt16 = 0
    var txSeq: UInt8 = 0

    init(target: ReflectorTarget, callsign: String, gatewayModule: Character, queue: DispatchQueue) {
        self.target = target
        self.callsign = callsign.uppercased()
        self.gatewayModule = gatewayModule
        self.queue = queue
    }

    func openSocket() {
        let u = UDPLink(host: target.host, port: target.wire.port, queue: queue)
        u.onReceive = { [weak self] b in
            guard let self else { return }
            self.onEvent?(.packet(sent: false, bytes: b))
            self.received(b)
        }
        u.onError = { [weak self] e in
            guard let self, self.state.isActive else { return }
            self.onEvent?(.log("\(self.target.wire.rawValue) \(self.target.host): \(e)"))
            if e.contains("resolved") { self.state = .failed(e) }
        }
        udp = u
        u.start()
    }

    func send(_ b: [UInt8]) {
        udp?.send(b)
        onEvent?(.packet(sent: true, bytes: b))
    }

    /// Periodic tick: first after 100 ms, then every 5 s.
    func startTimer() {
        let t = DispatchSource.makeTimerSource(queue: queue)
        t.schedule(deadline: .now() + .milliseconds(100), repeating: .seconds(5))
        t.setEventHandler { [weak self] in self?.tick() }
        t.resume()
        pingTimer = t
    }

    func stopSocket() {
        pingTimer?.cancel()
        pingTimer = nil
        let u = udp
        udp = nil
        // Let the unlink datagram leave before tearing the connection down.
        queue.asyncAfter(deadline: .now() + .milliseconds(300)) { u?.cancel() }
    }

    func newStreamID() -> UInt16 { UInt16.random(in: 1...UInt16.max) }

    // Overridden.
    func tick() {}
    func received(_ b: [UInt8]) {}
}
