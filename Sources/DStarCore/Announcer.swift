import Foundation

/// Spoken status announcements built from a pre-encoded AMBE voice file.
///
/// The file is ircDDBGateway's en_US.ambe ("AMBE" + 9-byte AMBE frames).
/// Each clip is (start frame, length) with length*2+1 frames played.
public struct Announcer {
    private let ambe: [UInt8]

    public init?(data: Data) {
        guard data.count > 4, data.prefix(4) == Data("AMBE".utf8) else { return nil }
        ambe = [UInt8](data)
    }

    static let clips: [Character: (Int, Int)] = [
        "!": (2637, 14),  // "linked to"
        "#": (2779, 14),  // "linking to"
        "@": (2710, 25),  // "not linked"
        "$": (2872, 30),
        "0": (89, 20), "1": (146, 20), "2": (202, 20), "3": (246, 20), "4": (294, 20),
        "5": (345, 20), "6": (409, 20), "7": (466, 20), "8": (521, 20), "9": (568, 20),
        "A": (833, 15), "B": (870, 17), "C": (938, 17), "D": (1009, 17), "E": (1076, 17), "F": (1148, 17),
        "G": (1221, 17), "H": (1290, 17), "I": (1363, 17), "J": (1432, 17), "K": (1510, 17), "L": (1578, 17),
        "M": (1644, 17), "N": (1715, 17), "O": (1785, 17), "P": (1858, 17), "Q": (1927, 17), "R": (1993, 17),
        "S": (2063, 17), "T": (2139, 18), "U": (2208, 17), "V": (2273, 17), "W": (2344, 17), "X": (2420, 17),
        "Y": (2489, 17), "Z": (2561, 17),
    ]

    /// Builds the 12-byte voice frames for `script` ("!XLX007 B" = "linked to X L X 0 0 7 B"), with sync on every
    /// 21st frame and `text` as the slow-data message.
    public func frames(for script: String, text: String) -> [[UInt8]] {
        var enc = SlowDataTextEncoder(text: text)
        var out: [[UInt8]] = []
        var counter = 0
        for ch in script.uppercased() {
            guard let (start, len) = Announcer.clips[ch] else { continue }
            for k in 0...(len * 2) {
                let off = 4 + (start + k) * 9
                guard off + 9 <= ambe.count else { break }
                var f = Array(ambe[off..<(off + 9)])
                if counter == 0 {
                    f += DStarConst.syncBytes
                    enc.rewind()
                } else {
                    f += enc.next()
                }
                out.append(f)
                counter = (counter + 1) % 21
            }
        }
        return out
    }
}
