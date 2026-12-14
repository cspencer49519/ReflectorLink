import Foundation
#if canImport(Network)
import Network
#endif

public enum ReflectorKind: String, CaseIterable, Codable, Sendable, Identifiable {
    case xlx = "XLX"
    case ref = "REF"
    case xrf = "XRF"
    case dcs = "DCS"
    public var id: String { rawValue }

    public static func from(name: String) -> ReflectorKind? {
        ReflectorKind(rawValue: String(name.uppercased().prefix(3)))
    }
}

/// Which wire protocol a link uses: DCS for XLX/DCS, D-Plus for REF, DExtra (or D-Plus) for XRF.
public enum WireProtocol: String, Codable, Sendable {
    case dplus = "D-Plus"
    case dextra = "DExtra"
    case dcs = "DCS"

    public var port: UInt16 {
        switch self {
        case .dplus: return 20001
        case .dextra: return 30001
        case .dcs: return 30051
        }
    }
}

public struct ReflectorTarget: Equatable, Sendable, Codable, Hashable {
    /// "XLX007", "REF001", …
    public var name: String
    public var module: Character
    public var host: String
    public var kind: ReflectorKind
    public var wire: WireProtocol

    public init(name: String, module: Character, host: String, kind: ReflectorKind, wire: WireProtocol) {
        self.name = name.uppercased()
        self.module = Character(module.uppercased())
        self.host = host
        self.kind = kind
        self.wire = wire
    }

    /// 8-char RPT2/destination form: "XLX007 B".
    public var destination: String { Text.pad(name, 7) + String(module) }

    enum CodingKeys: String, CodingKey { case name, module, host, kind, wire }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = try c.decode(String.self, forKey: .name)
        module = Character(try c.decode(String.self, forKey: .module))
        host = try c.decode(String.self, forKey: .host)
        kind = try c.decode(ReflectorKind.self, forKey: .kind)
        wire = try c.decode(WireProtocol.self, forKey: .wire)
    }
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(name, forKey: .name)
        try c.encode(String(module), forKey: .module)
        try c.encode(host, forKey: .host)
        try c.encode(kind, forKey: .kind)
        try c.encode(wire, forKey: .wire)
    }
}

public enum LinkState: Equatable, Sendable {
    case unlinked
    case linking
    case authorizing
    case linked
    case refused(String)
    case failed(String)

    public var isActive: Bool {
        switch self {
        case .linking, .authorizing, .linked: return true
        default: return false
        }
    }

    public var label: String {
        switch self {
        case .unlinked: return "Not linked"
        case .linking: return "Linking…"
        case .authorizing: return "Logging in…"
        case .linked: return "Linked"
        case .refused(let r): return "Refused: \(r)"
        case .failed(let r): return "Error: \(r)"
        }
    }
}

/// Events a reflector client reports. Always delivered on the gateway queue.
public enum ReflectorEvent: Sendable {
    case state(LinkState)
    /// A new incoming stream; `header` is the network header (flags + callsigns).
    case streamStart(header: DStarHeader, streamID: UInt16)
    /// seq 0…20, 12 bytes (9 AMBE + 3 slow data).
    case voice(seq: Int, frame: [UInt8])
    case streamEnd
    case log(String)
    case packet(sent: Bool, bytes: [UInt8])
}

public protocol ReflectorClient: AnyObject {
    var target: ReflectorTarget { get }
    var onEvent: ((ReflectorEvent) -> Void)? { get set }
    func link()
    /// Sends the unlink request and stops.
    func unlink()
    /// Start an outgoing stream. `header` already carries RPT2 = destination, RPT1 = gateway, UR, MY, suffix.
    func beginTX(header: DStarHeader)
    func sendVoice(_ frame12: [UInt8])
    func endTX()
}

#if canImport(Network)
/// UDP "connection" to one reflector host:port on Network.framework, callbacks on `queue`.
final class UDPLink {
    private let connection: NWConnection
    private let queue: DispatchQueue
    var onReceive: (([UInt8]) -> Void)?
    var onError: ((String) -> Void)?
    private var cancelled = false

    init(host: String, port: UInt16, queue: DispatchQueue) {
        self.queue = queue
        let params = NWParameters.udp
        connection = NWConnection(host: NWEndpoint.Host(host), port: NWEndpoint.Port(rawValue: port)!, using: params)
    }

    func start() {
        connection.stateUpdateHandler = { [weak self] st in
            guard let self, !self.cancelled else { return }
            switch st {
            case .failed(let e):
                self.onError?(UDPLink.describe(e))
            case .waiting(let e):
                self.onError?(UDPLink.describe(e))
            default:
                break
            }
        }
        connection.start(queue: queue)
        receive()
    }

    private static func describe(_ e: NWError) -> String {
        if case .dns = e { return "host cannot be resolved" }
        return e.localizedDescription
    }

    private func receive() {
        connection.receiveMessage { [weak self] data, _, _, error in
            guard let self, !self.cancelled else { return }
            if let data, !data.isEmpty { self.onReceive?([UInt8](data)) }
            if error == nil { self.receive() }
        }
    }

    func send(_ bytes: [UInt8]) {
        guard !cancelled else { return }
        connection.send(content: Data(bytes), completion: .idempotent)
    }

    func cancel() {
        cancelled = true
        connection.cancel()
    }
}
#else
/// Linux and Windows: the same interface on a PortableSocket.
typealias UDPLink = SocketUDPLink
#endif

/// Network → radio sequence checking with lost-frame fill (DCSConnection/DPLUSconnection.processNumber +
/// handleMissingNumbers). Gaps under 10 frames are filled with null AMBE, with sync on slot 0.
public struct SequenceTracker {
    private var last: Int?
    public private(set) var errors = 0

    public init() {}

    public mutating func reset() {
        last = nil
        errors = 0
    }

    /// Returns the frames to send to the radio for this received frame.
    public mutating func process(seq: Int, frame: [UInt8], fill: Bool) -> [[UInt8]] {
        defer { last = seq }
        guard let last else { return [frame] }
        let expected = (last + 1) % 21
        if seq == expected { return [frame] }
        let missing = seq < expected ? (21 - expected) + seq : seq - expected
        guard missing < 10 else { return [frame] }  // can't recover: pass the frame through
        errors += missing
        var out: [[UInt8]] = []
        if fill {
            for i in 0..<missing {
                out.append((expected + i) % 21 == 0 ? DStarConst.nullFrameSync : DStarConst.nullFrame)
            }
        }
        out.append(frame)
        return out
    }
}
