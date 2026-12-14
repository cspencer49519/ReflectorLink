import Foundation
import Testing
@testable import AppCore
@testable import DStarCore

/// The pieces that replace Apple frameworks on Linux and Windows; they run on every OS.
@Suite struct PortabilityTests {
    private func hex(_ b: [UInt8]) -> String { b.map { String(format: "%02x", $0) }.joined() }

    @Test func sha256Vectors() {
        #expect(hex(SHA256.hash([])) == "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855")
        #expect(hex(SHA256.hash(Array("abc".utf8))) == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
        // Two blocks (56 bytes forces the length into a second block).
        #expect(hex(SHA256.hash(Array("abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq".utf8)))
                == "248d6a61d20638b8e5c026930c3e6039a33ce45964ff2167f6ecedd419db06c1")
        #expect(hex(SHA256.hash([UInt8](repeating: 0x61, count: 1000)))
                == "41edece42d63e8d9bf515a9ba6932e1c20cbc9f5a5d134645adb5db1b9737ea3")
    }

    /// SocketUDPLink (the Linux / Windows reflector socket) against a PortableSocket echo server.
    @Test func socketUDPLinkRoundTrip() async throws {
        let server = try #require(PortableSocket())
        #expect(server.bind(PortableSocket.loopback(port: 40_311)))
        let stop = Locked(false)
        let serverThread = Thread {
            while !stop.value {
                if case .data(let p, let from) = server.receive(timeoutMs: 50) { server.send(p.reversed(), to: from) }
            }
        }
        serverThread.start()
        defer { stop.value = true; server.close() }

        let queue = DispatchQueue(label: "test.udp")
        let got = Locked<[[UInt8]]>([])
        let link = SocketUDPLink(host: "localhost", port: 40_311, queue: queue)
        link.onReceive = { b in got.value.append(b) }
        link.start()
        link.send([1, 2, 3])  // sent before the socket is up: queued, then flushed
        link.send([4, 5])
        let end = Date().addingTimeInterval(3)
        while got.value.count < 2, Date() < end { try await Task.sleep(nanoseconds: 20_000_000) }
        link.cancel()
        #expect(got.value == [[3, 2, 1], [5, 4]])
    }

    @Test func unresolvableHostReportsError() async throws {
        let queue = DispatchQueue(label: "test.udp2")
        let err = Locked<String?>(nil)
        let link = SocketUDPLink(host: "no-such-host.invalid", port: 1, queue: queue)
        link.onError = { e in err.value = e }
        link.start()
        let end = Date().addingTimeInterval(10)
        while err.value == nil, Date() < end { try await Task.sleep(nanoseconds: 20_000_000) }
        #expect(err.value == "host cannot be resolved")
    }

    @Test func transportStateLabels() {
        #expect(TransportState.idle.label == "Not connected")
        #expect(TransportState.disconnected("port closed").label == "Disconnected: port closed")
    }
}

/// A lock-protected value for test threads.
final class Locked<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var v: T
    init(_ v: T) { self.v = v }
    var value: T {
        get { lock.withLock { v } }
        set { lock.withLock { v = newValue } }
    }
}
