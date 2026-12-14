import Foundation
import Testing
@testable import DStarCore

/// Compares the Swift DMR port with vectors printed by MMDVMHost's own C++ (Tests/Oracle/dmr_oracle.cpp).
@Suite struct DMRFECTests {
    struct Voice: Decodable { var n: Int; var lcss: UInt8; var burst: String }
    struct LC: Decodable {
        var flco: UInt8, src: UInt32, dst: UInt32, fid: UInt8, opt: UInt8
        var lc: String, hdr1: String, term1: String, hdr2: String, term2: String
        var decoded: String?
        var voice: [Voice]
    }
    struct Vectors: Decodable { var lcs: [LC]; var golay: [UInt32]; var qr: [UInt32]; var idle1: String; var silenceSyncMS: String }

    static let vectors: Vectors = {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures/dmr_vectors.json")
        return try! JSONDecoder().decode(Vectors.self, from: Data(contentsOf: url))
    }()

    static func bytes(_ hex: String) -> [UInt8] {
        var out = [UInt8]()
        var i = hex.startIndex
        while i < hex.endIndex {
            let j = hex.index(i, offsetBy: 2)
            out.append(UInt8(hex[i..<j], radix: 16)!)
            i = j
        }
        return out
    }

    func lc(_ v: LC) -> DMRLC {
        var l = DMRLC(bytes: Self.bytes(v.lc))
        l.options = v.opt
        return l
    }

    @Test func golayAndQRTablesMatch() {
        for v in 0..<256 {
            let e = Golay2087.encode(UInt8(v))
            #expect((UInt32(e[0]) << 16 | UInt32(e[1]) << 8 | UInt32(e[2])) == Self.vectors.golay[v])
            #expect(Golay2087.decode(e) == UInt8(v))
        }
        for v in 0..<128 {
            let e = QR1676.encode(UInt8(v))
            #expect((UInt32(e[0]) << 8 | UInt32(e[1])) == Self.vectors.qr[v])
        }
    }

    @Test func headersAndTerminatorsMatchMMDVMHost() {
        for v in Self.vectors.lcs {
            let l = lc(v)
            #expect(Text.hex(l.bytes) == Text.hex(Self.bytes(v.lc)))
            for (cc, hdr, term) in [(UInt8(1), v.hdr1, v.term1), (UInt8(2), v.hdr2, v.term2)] {
                for (dt, want) in [(DMR.DataType.voiceLCHeader, hdr), (.terminatorWithLC, term)] {
                    var b = [UInt8](repeating: 0, count: 33)
                    DMR.addDataSync(&b, bsSourced: false)
                    FullLC.encode(l, into: &b, type: dt)
                    SlotType(colorCode: cc, dataType: dt.rawValue).write(into: &b)
                    #expect(Text.hex(b) == Text.hex(Self.bytes(want)), "LC \(v.src)→\(v.dst) cc\(cc) dt\(dt)")
                    let st = SlotType(burst: b)
                    #expect(st.colorCode == cc && st.dataType == dt.rawValue)
                    #expect(FullLC.decode(b, type: dt) == l)
                }
            }
        }
    }

    @Test func decodesThroughBitErrors() {
        for v in Self.vectors.lcs {
            var b = Self.bytes(v.hdr1)
            b[0] ^= 0x80; b[5] ^= 0x04; b[30] ^= 0x10
            let d = FullLC.decode(b, type: .voiceLCHeader)
            #expect(d.map { Text.hex($0.bytes) } == v.decoded.map { Text.hex(Self.bytes($0)) })
        }
    }

    @Test func embeddedLCMatchesAndRoundTrips() {
        for v in Self.vectors.lcs {
            let l = lc(v)
            let emb = EmbeddedLC(lc: l)
            var rx = EmbeddedLC()
            var assembled = false
            for vf in v.voice {
                var b = DMR.silenceBurst
                let lcss = emb.write(into: &b, n: vf.n)
                EMB(colorCode: 1, lcss: lcss).write(into: &b)
                #expect(lcss == vf.lcss)
                #expect(Text.hex(b) == Text.hex(Self.bytes(vf.burst)), "voice n=\(vf.n)")
                let e = EMB(burst: b)
                #expect(e.colorCode == 1 && e.lcss == lcss)
                if rx.add(b, lcss: e.lcss) { assembled = true }
            }
            #expect(assembled)
            #expect(rx.rawLC == l.bytes)
        }
    }

    @Test func idleAndSyncMatch() {
        #expect(Text.hex(DMR.idle(colorCode: 1)) == Text.hex(Self.bytes(Self.vectors.idle1)))
        var s = DMR.silenceBurst
        DMR.addAudioSync(&s, bsSourced: false)
        #expect(Text.hex(s) == Text.hex(Self.bytes(Self.vectors.silenceSyncMS)))
    }
}
