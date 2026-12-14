import Foundation
import Testing
@testable import DStarCore

@Suite struct CRCTests {
    @Test func x25CheckValue() {
        #expect(CRC16.dstar(Array("123456789".utf8)) == 0x906E)
    }

    @Test func headerCRCResidue() {
        let h = DStarHeader(rpt2: "XLX007 B", rpt1: "N0CALL D", ur: "CQCQCQ", my: "N0CALL", suffix: "D74")
        let b = h.bytes
        #expect(b.count == 41)
        // CRC over data + its own CRC (LE) gives the X-25 good-frame residue.
        #expect(CRC16.dstar(b) == 0x0F47)
    }
}

@Suite struct MMDVMTests {
    @Test func dstarConfigFrameIsByteExact() {
        let expected: [UInt8] = [0xE0, 21, 2, 0x82, 1, 10, 1, 0x80, 0x80, 1, 0, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 4, 0x80]
        #expect(MMDVM.setConfigDStar == expected)
    }

    @Test func setFreqFrameIsByteExact() {
        // 430 000 000 = 0x19A14780
        #expect(MMDVM.setFreq(430_000_000) == [0xE0, 12, 4, 0, 0x80, 0x47, 0xA1, 0x19, 0x80, 0x47, 0xA1, 0x19])
    }

    @Test func parsesOpenD74VersionAndStatusAcrossChunks() {
        var p = MMDVM.Parser()
        let desc = Array("OpenD74 TH-D74 MMDVM D-Star terminal".utf8)
        let version = MMDVM.frame(0x00, [1] + desc)
        let status: [UInt8] = [0xE0, 10, 0x01, 0x01, 0x01, 0x00, 0x7F, 0, 0, 0]
        let stream = [0x13, 0x37] + version + status  // junk first
        var msgs: [MMDVM.Message] = []
        for chunk in stride(from: 0, to: stream.count, by: 5) {
            msgs += p.feed(stream[chunk..<min(chunk + 5, stream.count)])
        }
        #expect(msgs.count == 2)
        guard case .version(let v) = msgs[0] else { Issue.record("no version"); return }
        #expect(v.description == "OpenD74 TH-D74 MMDVM D-Star terminal")
        #expect(v.effectiveModes == [.dstar])
        guard case .status(let s) = msgs[1] else { Issue.record("no status"); return }
        #expect(s.dstarSpace == 127)
        #expect(s.enabledModes == [.dstar])
    }

    @Test func roundTripsHeaderAndData() {
        let h = DStarHeader(rpt2: "DIRECT", rpt1: "DIRECT", ur: "XLX007BL", my: "N0CALL", suffix: "D74")
        var p = MMDVM.Parser()
        let m = p.feed(MMDVM.dstarHeader(h) + MMDVM.dstarData(DStarConst.nullFrameSync) + MMDVM.dstarEOT)
        #expect(m == [.dstarHeader(h.withPaddedFields), .dstarData(DStarConst.nullFrameSync), .dstarEOT])
    }

    @Test func handlesLongFrames() {
        var p = MMDVM.Parser()
        let payload = [UInt8](repeating: 0xAB, count: 300)
        let f = MMDVM.frame(0x31, payload)
        #expect(f[1] == 0)
        #expect(p.feed(f) == [.other(command: 0x31, payload: payload)])
    }

    @Test func v2VersionCarriesCapabilities() {
        var p = MMDVM.Parser()
        let payload: [UInt8] = [2, 0x1F, 0x01, 0x02] + [UInt8](repeating: 0, count: 16) + Array("MMDVM_HS".utf8)
        guard case .version(let v)? = p.feed(MMDVM.frame(0x00, payload)).first else { Issue.record("no version"); return }
        #expect(v.capabilities == [.dstar, .dmr, .ysf, .p25, .nxdn])
        #expect(v.description == "MMDVM_HS")
    }
}

extension DStarHeader {
    /// Fields as they come back from the wire (space-padded to their widths).
    var withPaddedFields: DStarHeader {
        DStarHeader(flags: flags, rpt2: Text.pad(rpt2, 8), rpt1: Text.pad(rpt1, 8), ur: Text.pad(ur, 8),
                    my: Text.pad(my, 8), suffix: Text.pad(suffix, 4))
    }
}

@Suite struct NetworkFrameTests {
    @Test func dsvtHeaderLayout() {
        let h = DStarHeader(rpt2: "REF001 C", rpt1: "N0CALL D", ur: "CQCQCQ", my: "N0CALL", suffix: "D74")
        let f = [58, 0x80] + DSVT.header(streamID: 0x1234, header: h)
        #expect(f.count == 58)
        #expect(Array(f[0..<16]) == [58, 0x80, 0x44, 0x53, 0x56, 0x54, 0x10, 0, 0, 0, 0x20, 0, 2, 1, 0x34, 0x12])
        #expect(f[16] == 0x80)
        #expect(Text.string(f[20..<28]) == "REF001 C")
        #expect(Text.string(f[28..<36]) == "N0CALL D")
        // CRC over bytes 17..55, little-endian at 56..57.
        let crc = CRC16.dstar(f[17..<56])
        #expect(f[56] == UInt8(crc & 0xFF) && f[57] == UInt8(crc >> 8))
        let parsed = DSVT.parse(f[2...])
        #expect(parsed?.isHeader == true && parsed?.streamID == 0x1234)
    }

    @Test func dsvtVoice() {
        let f = [29, 0x80] + DSVT.voice(streamID: 7, seq: 5, frame: DStarConst.nullFrame)
        #expect(f.count == 29)
        #expect(f[16] == 5)
        #expect(Array(f[17...]) == DStarConst.nullFrame)
    }

    @Test func dcsLoginIs519Bytes() {
        let t = ReflectorTarget(name: "XLX007", module: "B", host: "h", kind: .xlx, wire: .dcs)
        let c = DCSClient(target: t, callsign: "N0CALL", gatewayModule: "D", queue: .main)
        let b = c.loginBytes
        #expect(b.count == 519)
        #expect(Text.string(b[0..<19]) == "N0CALL  DB XLX007  ")
    }

    @Test func passcode() {
        #expect(APRSClient.passcode("N0CALL") == 13023)
        #expect(APRSClient.passcode("n0call-9") == 13023)
    }
}

@Suite struct SequenceTests {
    @Test func fillsSmallGapsWithSyncAtSlotZero() {
        var s = SequenceTracker()
        let v: [UInt8] = Array(repeating: 1, count: 12)
        #expect(s.process(seq: 18, frame: v, fill: true) == [v])
        // 19, 20, 0 missing → two nulls and a sync null, then the frame.
        let out = s.process(seq: 1, frame: v, fill: true)
        #expect(out == [DStarConst.nullFrame, DStarConst.nullFrame, DStarConst.nullFrameSync, v])
        #expect(s.errors == 3)
    }

    @Test func passesThroughLargeGaps() {
        var s = SequenceTracker()
        let v: [UInt8] = Array(repeating: 1, count: 12)
        _ = s.process(seq: 0, frame: v, fill: true)
        #expect(s.process(seq: 15, frame: v, fill: true) == [v])
    }
}

@Suite struct SlowDataTests {
    @Test func textRoundTrip() {
        var enc = SlowDataTextEncoder(text: "Linked to XLX007 B")
        var dec = SlowDataDecoder()
        var events: [SlowDataDecoder.Event] = []
        events += dec.feed(DStarConst.syncBytes)
        for _ in 0..<20 { events += dec.feed(enc.next()) }
        #expect(events == [.message("Linked to XLX007 B  ")])
    }

    @Test func dprsGPS() {
        let pkt = "N0CALL-7>API74,DSTAR*:!5212.34N/00512.34E>test"
        let crc = String(format: "%04X", CRC16.dstar(Array(pkt.utf8)))
        let line = "$$CRC\(crc),\(pkt)\r"
        // Encode as GPS blocks: 0x35 + 5 bytes each, scrambled, split across frame pairs.
        var triplets: [[UInt8]] = []
        var bytes = Array(line.utf8)
        while !bytes.isEmpty {
            let chunk = Array(bytes.prefix(5)); bytes.removeFirst(chunk.count)
            var blk = [0x30 | UInt8(chunk.count)] + chunk
            while blk.count < 6 { blk.append(0x66) }
            let s = zip(blk, DStarConst.scrambler + DStarConst.scrambler).map { $0 ^ $1 }
            triplets.append(Array(s[0..<3])); triplets.append(Array(s[3..<6]))
        }
        var dec = SlowDataDecoder()
        var events: [SlowDataDecoder.Event] = []
        var i = 0
        for t in triplets {
            if i % 20 == 0 { events += dec.feed(DStarConst.syncBytes) }
            events += dec.feed(t)
            i += 1
        }
        #expect(events == [.gps(line: "$$CRC\(crc),\(pkt)", dprs: true)])
        #expect(SlowDataDecoder.dprsPacket("$$CRC\(crc),\(pkt)") == pkt)
        let pos = SlowDataDecoder.position(fromAPRS: pkt)
        #expect(pos != nil)
        #expect(abs((pos?.lat ?? 0) - 52.2057) < 0.001)
        #expect(abs((pos?.lon ?? 0) - 5.2057) < 0.001)
    }
}

@Suite struct HostListTests {
    @Test func parsesLiveFormats() {
        let plain = "# comment\nREF001\tref001.dstargateway.org\nXRF429  xlx429.duckdns.org\n"
        let m = HostList.parsePlain(plain)
        #expect(m["REF001"] == "ref001.dstargateway.org")
        #expect(m["XRF429"] == "xlx429.duckdns.org")
        let x = HostList.parseXLX("XLX000@168.110.61.35@http://x/@123\nXLX007@44.137.42.27@http://y@123\n")
        #expect(x["XLX007"] == "44.137.42.27")

        let hl = HostList(cacheURL: nil)
        hl.set(.xlx, x)
        hl.set(.ref, m)
        #expect(hl.host(for: "xlx007")?.kind == .xlx)
        #expect(hl.host(for: "REF001")?.host == "ref001.dstargateway.org")
        #expect(hl.host(for: "DCS999") == nil)
    }
}

@Suite struct AnnouncerTests {
    @Test func buildsFramesFromBundledFile() throws {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Resources/en_us.ambe")
        guard let data = try? Data(contentsOf: url) else { return }  // file is optional
        let a = try #require(Announcer(data: data))
        let f = a.frames(for: "!XLX007 B", text: "Linked to XLX007 B")
        // "!"=14, X=17, L=17, X=17, 0=20, 0=20, 7=20, B=17 → Σ(2n+1)
        #expect(f.count == [14, 17, 17, 17, 20, 20, 20, 17].reduce(0) { $0 + 2 * $1 + 1 })
        #expect(f.allSatisfy { $0.count == 12 })
        #expect(Array(f[0][9..<12]) == DStarConst.syncBytes)
        #expect(Array(f[21][9..<12]) == DStarConst.syncBytes)
    }
}

@Suite struct ModeHostListTests {
    @Test func parsesPiStarFormats() {
        let ysf = ModeHostList.parseSemicolon("# Format: designator;name;description;host;port;000;\n00006;GR-HELLAS Zone A;(YCS202);46.59.68.211;42000;000;\n", network: .ysf)
        #expect(ysf == [ModeHostEntry(id: "00006", name: "GR-HELLAS Zone A", host: "46.59.68.211", port: 42000)])
        let fcs = ModeHostList.parseSemicolon("# FCS\nFCS00100;Repeater;FCS001 - Repeater;;;\nFCS00290;Test;x;;;\n", network: .fcs)
        #expect(fcs.map(\.id) == ["FCS00100", "FCS00290"])
        #expect(fcs[1].target(.fcs) == ModeTarget(network: .fcs, name: "FCS00290", host: "fcs002.xreflector.net", port: 62500))
        let p25 = ModeHostList.parseTabbed("# Format: designator<TAB>host<TAB>port\n13\tp25-digilaplata.ddns.net\t41000\n10200\tp25.example.org\t41000\n")
        #expect(p25.map(\.id) == ["13", "10200"])
        #expect(p25[1].target(.p25).tg == 10200)
    }
}

@Suite struct M17Tests {
    @Test func configAndStatusBytes() {
        let cfg = MMDVM.setConfig(modes: .m17, simplex: true, colorCode: 1)
        #expect(cfg.count == 26)
        #expect(cfg[3] == 0x80)   // simplex
        #expect(cfg[4] == 0x40)   // M17 enable bit in SET_CONFIG (CAP1_M17 0x20 is the capability bit)
        #expect(cfg[24] == 128)   // M17 TX level 50 %
        #expect(cfg[25] == 5)     // M17 TX hang
        var p = MMDVM.Parser()
        let v1: [UInt8] = [0xE0, 14, 0x01, 0x40, 0, 0, 10, 10, 10, 10, 10, 10, 3, 9]
        guard case .status(let s)? = p.feed(v1).first else { Issue.record("no status"); return }
        #expect(s.m17Space == 9)
    }

    @Test func callsignCoding() {
        for c in ["N0CALL", "M17-USA C", "UNLINK", "AB1CD/P"] {
            #expect(M17Callsign.decode(M17Callsign.encode(c)[...]) == c)
        }
        #expect(M17Callsign.encode("ALL") == [UInt8](repeating: 0xFF, count: 6))
        // M17 spec example: "AB1CD" = 0x0000009FDD51.
        #expect(M17Callsign.encode("AB1CD") == [0x00, 0x00, 0x00, 0x9F, 0xDD, 0x51])
    }

    @Test func gatewayRewritesTowardRadio() {
        let link = M17Link(target: ModeTarget(network: .m17, name: "M17-TST", host: "127.0.0.1", port: 1, module: "B"),
                           callsign: "N0CALL", queue: DispatchQueue(label: "t"))
        link.state = .linked
        var out: [[UInt8]] = []
        link.toEngine = { out.append($0) }
        for fn in 0..<45 {
            var p = Array("M17 ".utf8) + [0x12, 0x34]
            p += M17Callsign.encode("M17-TST B") + M17Callsign.encode("W1AW") + [0x00, 0x05] + [UInt8](repeating: 0, count: 14)
            p += [UInt8(fn >> 8), UInt8(fn & 0xFF)] + [UInt8](repeating: 0x55, count: 16) + [0, 0]
            link.received(p)
        }
        #expect(out.count == 45)
        #expect(out.allSatisfy { M17Callsign.decode($0[6..<12]) == "ALL" })
        #expect(out[40][20..<26].allSatisfy { $0 == 0 })            // frames 0…40 untouched
        let meta = out[41]                                          // from the 42nd frame: callsign data
        #expect(meta[19] & 0x78 == 0x40)                            // encryption none, subtype 2
        #expect(M17Callsign.decode(meta[20..<26]) == "W1AW")
        #expect(M17Callsign.decode(meta[26..<32]) == "M17-TST B")
    }

    @Test func parsesM17Hosts() {
        let l = ModeHostList.parseTabbed("# Format: reflector<TAB>host<TAB>port\nM17-010\tm17.goip.de\t17002\nM17-003\t192.227.141.209\t17000\n", numeric: false)
        #expect(l.map(\.id) == ["M17-003", "M17-010"])
        #expect(l[1].target(.m17).port == 17002)
    }
}
