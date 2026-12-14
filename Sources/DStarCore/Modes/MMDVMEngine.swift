import Foundation
import MMDVMCore

/// Swift face of one vendored MMDVMHost mode (YSF, P25 or NXDN): its control class + network class.
/// Not thread-safe: use from the gateway queue only.
final class MMDVMEngine {
    enum Kind: Int32 {
        case ysf = 3, p25 = 4, nxdn = 5, m17 = 7
    }

    /// MMDVM command → MMDVMHost queue tag for frames coming from the modem.
    static func tag(forModemCommand cmd: UInt8) -> UInt8? {
        switch cmd {
        case 0x20, 0x31, 0x40, 0x46: return 0x01  // YSF_DATA, P25_LDU, NXDN_DATA, M17_STREAM → TAG_DATA
        case 0x30, 0x45: return 0x00              // P25_HDR, M17_LINK_SETUP → TAG_HEADER
        case 0x21, 0x32, 0x41, 0x48: return 0x02  // *_LOST → TAG_LOST
        case 0x49: return 0x03                    // M17_EOT → TAG_EOT
        default: return nil
        }
    }

    let kind: Kind
    let channel: UInt16
    private let handle: OpaquePointer

    /// Status JSON from the control classes (MMDVMHost's dashboard events), flattened to key → value.
    var onJSON: ((String, [String: String]) -> Void)?
    var onLog: ((String) -> Void)?

    // The C callbacks carry no context: they fire synchronously inside an engine call, so route them to the engine
    // making that call. One lock serialises every call into the vendored code (its globals aren't thread-safe).
    private static let lock = NSRecursiveLock()
    private static var active: MMDVMEngine?
    private static let installCallbacks: Void = {
        mmdvm_set_callbacks({ _, msg in
            guard let msg else { return }
            MMDVMEngine.active?.onLog?(String(cString: msg))
        }, { topic, kv in
            guard let topic, let kv else { return }
            var d: [String: String] = [:]
            for line in String(cString: kv).split(separator: "\n") {
                if let eq = line.firstIndex(of: "=") { d[String(line[..<eq])] = String(line[line.index(after: eq)...]) }
            }
            MMDVMEngine.active?.onJSON?(String(cString: topic), d)
        })
    }()

    private func call<T>(_ body: () -> T) -> T {
        MMDVMEngine.lock.lock()
        let previous = MMDVMEngine.active
        MMDVMEngine.active = self
        defer {
            MMDVMEngine.active = previous
            MMDVMEngine.lock.unlock()
        }
        return body()
    }

    private static var nextChannel: UInt16 = 100

    init?(kind: Kind, callsign: String, id: UInt32, nacOrRan: UInt32) {
        _ = MMDVMEngine.installCallbacks
        MMDVMEngine.lock.lock()
        // Each engine gets its own socket-bridge channel (the vendored socket's "local port").
        let channel = MMDVMEngine.nextChannel
        MMDVMEngine.nextChannel = channel == 60000 ? 100 : channel + 1
        mmdvm_net_clear(channel)
        let created = callsign.uppercased().withCString { mmdvm_engine_create(kind.rawValue, $0, id, nacOrRan, channel) }
        MMDVMEngine.lock.unlock()
        guard let h = created else { return nil }
        handle = h
        self.kind = kind
        self.channel = channel
    }

    deinit {
        MMDVMEngine.lock.lock()
        mmdvm_engine_destroy(handle)
        mmdvm_net_clear(channel)
        MMDVMEngine.lock.unlock()
    }

    /// `frame` = [TAG] + MMDVM payload.
    @discardableResult
    func writeModem(_ frame: [UInt8]) -> Bool {
        call { frame.withUnsafeBufferPointer { mmdvm_engine_write_modem(handle, $0.baseAddress, UInt32($0.count)) } }
    }

    /// Next frame for the modem as [TAG] + payload, or nil.
    func readModem() -> [UInt8]? {
        var buf = [UInt8](repeating: 0, count: 300)
        let n = call { buf.withUnsafeMutableBufferPointer { mmdvm_engine_read_modem(handle, $0.baseAddress) } }
        return n > 0 ? Array(buf[0..<Int(n)]) : nil
    }

    /// Converts an engine frame to the MMDVM serial frame (CModem::writeYSFData / writeP25Data / writeNXDNData /
    /// writeM17Data).
    func modemFrame(_ f: [UInt8]) -> [UInt8]? {
        guard let tag = f.first else { return nil }
        let payload = Array(f.dropFirst())
        switch kind {
        case .ysf: return (tag == 0x01 || tag == 0x03) ? MMDVM.frame(0x20, payload) : nil
        case .nxdn: return (tag == 0x01 || tag == 0x03) ? MMDVM.frame(0x40, payload) : nil
        case .m17:
            switch tag {
            case 0x00: return MMDVM.frame(0x45, payload)
            case 0x01: return MMDVM.frame(0x46, payload)
            case 0x03: return MMDVM.frame(0x49, payload)
            default: return nil
            }
        case .p25:
            guard tag == 0x00 || tag == 0x01 || tag == 0x03 else { return nil }
            return MMDVM.frame(tag == 0x00 ? 0x30 : 0x31, payload)
        }
    }

    func clock(ms: UInt32) { call { mmdvm_engine_clock(handle, ms) } }

    /// Packets the vendored network class sent (to forward to the reflector).
    func popNetwork() -> [[UInt8]] {
        var out: [[UInt8]] = []
        var buf = [UInt8](repeating: 0, count: 512)
        while true {
            let n = buf.withUnsafeMutableBufferPointer { mmdvm_net_pop(channel, $0.baseAddress, 512) }
            if n == 0 { break }
            out.append(Array(buf[0..<Int(n)]))
        }
        return out
    }

    /// A packet for the vendored network class (as if from MMDVMHost's gateway).
    func pushNetwork(_ p: [UInt8]) {
        p.withUnsafeBufferPointer { mmdvm_net_push(channel, $0.baseAddress, UInt32($0.count)) }
    }
}
