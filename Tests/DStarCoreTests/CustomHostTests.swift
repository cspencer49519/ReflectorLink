import Foundation
import Testing
@testable import DStarCore

@Suite struct CustomHostTests {
    @Test func parsesHostFileLines() throws {
        let tab = try ModeHostList.parseCustom("10\t192.168.0.117\t42011", network: .p25)
        #expect(tab == ModeHostEntry(id: "10", name: "10", host: "192.168.0.117", port: 42011))
        #expect(tab.target(.p25) == ModeTarget(network: .p25, name: "10", host: "192.168.0.117", port: 42011, tg: 10))

        let named = try ModeHostList.parseCustom("  010   parrot.local  42021  Local parrot ", network: .nxdn)
        #expect(named.id == "10")
        #expect(named.name == "Local parrot")
        #expect(named.label == "10 — Local parrot")

        let m17 = try ModeHostList.parseCustom("m17-abc 10.0.0.2 17000", network: .m17)
        #expect(m17.id == "M17-ABC")

        let ysf = try ModeHostList.parseCustom("12345;Home;My room;ysf.example.org;42000", network: .ysf)
        #expect(ysf == ModeHostEntry(id: "12345", name: "Home", host: "ysf.example.org", port: 42000))
    }

    @Test func rejectsBadInput() {
        #expect(throws: ModeHostList.CustomHostError.self) { try ModeHostList.parseCustom("", network: .p25) }
        #expect(throws: ModeHostList.CustomHostError.self) { try ModeHostList.parseCustom("10 host", network: .p25) }
        #expect(throws: ModeHostList.CustomHostError.self) { try ModeHostList.parseCustom("ten host 42011", network: .p25) }
        #expect(throws: ModeHostList.CustomHostError.self) { try ModeHostList.parseCustom("70000 host 42011", network: .nxdn) }
        #expect(throws: ModeHostList.CustomHostError.self) { try ModeHostList.parseCustom("10 host 0", network: .p25) }
        #expect(throws: ModeHostList.CustomHostError.self) { try ModeHostList.parseCustom("10 host 99999", network: .p25) }
        #expect(throws: ModeHostList.CustomHostError.self) { try ModeHostList.parseCustom("FCS00100 host 62500", network: .fcs) }
    }

    @Test func customHostsComeFirstAndSurviveReload() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("rl-custom-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let cache = dir.appendingPathComponent("mode_hosts.json")
        let customURL = dir.appendingPathComponent("custom_hosts.json")
        // A downloaded list with TG 10 and TG 13.
        let snapshot = ["P25": ModeHostList.parseTabbed("10\tp25.example.org\t41000\n13\tother.example.org\t41000\n")]
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try JSONEncoder().encode(snapshot).write(to: cache)

        let list = ModeHostList(cacheURL: cache, customURL: customURL)
        let parrot = try ModeHostList.parseCustom("10 192.168.0.117 42011 Parrot", network: .p25)
        list.addCustom(parrot, .p25)
        list.addCustom(try ModeHostList.parseCustom("99 10.0.0.9 41000", network: .p25), .p25)
        #expect(list.entries(.p25).map(\.id) == ["10", "99", "13"])
        #expect(list.entries(.p25)[0].host == "192.168.0.117")
        #expect(list.isCustom(id: "10", .p25))
        #expect(!list.isCustom(id: "13", .p25))
        #expect(!list.isCustom(id: "10", .nxdn))

        // Re-adding an ID replaces it.
        list.addCustom(ModeHostEntry(id: "99", name: "99", host: "10.0.0.10", port: 41001), .p25)
        #expect(list.customEntries(.p25).map(\.host) == ["192.168.0.117", "10.0.0.10"])

        let reloaded = ModeHostList(cacheURL: cache, customURL: customURL)
        #expect(reloaded.customEntries(.p25) == list.customEntries(.p25))
        reloaded.removeCustom(id: "10", .p25)
        // The downloaded TG 10 comes back once the custom one is removed.
        #expect(reloaded.entries(.p25).map(\.id) == ["99", "10", "13"])
        #expect(reloaded.entries(.p25)[1].host == "p25.example.org")
        #expect(ModeHostList(cacheURL: cache, customURL: customURL).customEntries(.p25).map(\.id) == ["99"])
    }

    @Test func customHostsDontCountAsADownloadedList() {
        let list = ModeHostList(cacheURL: nil)
        list.addCustom(ModeHostEntry(id: "10", name: "10", host: "h", port: 1), .p25)
        #expect(list.isEmpty)
        #expect(list.entries(.p25).count == 1)
    }
}
