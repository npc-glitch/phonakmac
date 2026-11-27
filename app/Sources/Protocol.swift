import CoreBluetooth
import Foundation

/// Phonak LE control protocol, as decoded from myPhonak traffic. See PROTOCOL.md.
enum Phonak {
    static let service = CBUUID(string: "D099CD20-B2EA-11E5-BF01-0002A5D5C51B")
    static let rx = CBUUID(string: "388706A0-B2EB-11E5-A790-0002A5D5C51B")      // notify: framed replies/events
    static let rx2 = CBUUID(string: "43802B40-B2EB-11E5-B6C5-0002A5D5C51B")     // notify: 2-byte values
    static let credit = CBUUID(string: "2C1B1820-B2EB-11E5-8F66-0002A5D5C51B")  // write `ff ff` at start
    static let cmd = CBUUID(string: "2016EC20-B2EB-11E5-A307-0002A5D5C51B")     // framed commands

    static let mixParam: UInt8 = 0x3D      // event id carrying the current mix step
    static let batteryParam: UInt8 = 0xAE  // readable parameter: battery percent
    static let mixRange = 0...10           // 0 = all surroundings, 5 = 50/50, 10 = all media

    static func crc32Words(_ input: [UInt8]) -> UInt32 {
        var data = input
        while data.count % 4 != 0 { data.append(0) }
        var c: UInt32 = 0xFFFF_FFFF
        for i in stride(from: 0, to: data.count, by: 4) {
            c ^= UInt32(data[i]) | UInt32(data[i + 1]) << 8 | UInt32(data[i + 2]) << 16 | UInt32(data[i + 3]) << 24
            for _ in 0..<32 { c = (c & 0x8000_0000) != 0 ? (c << 1) ^ 0x04C1_1DB7 : c << 1 }
        }
        return c ^ 0xFFFF_FFFF
    }

    static func frame(_ payload: [UInt8]) -> Data {
        let body: [UInt8] = [0x0A, 0x00, 0x09, 0x00, UInt8(payload.count)] + payload
        let crc = crc32Words(Array(body[2...]))
        let pkt = body + [UInt8(crc & 0xFF), UInt8(crc >> 8 & 0xFF), UInt8(crc >> 16 & 0xFF), UInt8(crc >> 24)]
        return Data([UInt8(pkt.count)] + pkt)
    }

    static func mixCommand(seq: UInt8, step: Int) -> Data {
        frame([0x4E, seq, 0xB5, 0x00, 0x01, UInt8(mixRange.clamped(step)), 0x01])
    }

    static func readCommand(seq: UInt8, param: UInt8) -> Data {
        frame([0x58, seq, param, 0x00])
    }

    /// A complete frame from the aid: validates the CRC and splits it into sub-messages.
    struct Frame {
        let isEvent: Bool
        let messages: [[UInt8]]

        init?(_ b: [UInt8]) {
            guard b.count >= 10, Int(b[0]) == b.count - 1, b[1] == 0x0A, b[2] == 0x00 else { return nil }
            let crc = UInt32(b[b.count - 4]) | UInt32(b[b.count - 3]) << 8 | UInt32(b[b.count - 2]) << 16 | UInt32(b[b.count - 1]) << 24
            guard Phonak.crc32Words(Array(b[3..<(b.count - 4)])) == crc else { return nil }
            isEvent = b[4] == 0x08
            var msgs: [[UInt8]] = []
            var i = 5
            while i < b.count - 4 {
                let n = Int(b[i])
                guard n > 0, i + 1 + n <= b.count - 4 else { break }
                msgs.append(Array(b[(i + 1)..<(i + 1 + n)]))
                i += 1 + n
            }
            messages = msgs
        }
    }

    /// Startup writes captured from myPhonak for one side ("R" or "L"), bundled as resources.
    static func startupWrites(side: String) -> [(toCredit: Bool, data: Data)] {
        guard let url = Bundle.main.url(forResource: "init-\(side)", withExtension: "txt"),
              let text = try? String(contentsOf: url, encoding: .utf8) else { return [] }
        return text.split(separator: "\n").compactMap { line in
            let parts = line.split(separator: " ", maxSplits: 1)
            guard parts.count == 2 else { return nil }
            let bytes = parts[1].split(separator: " ").compactMap { UInt8($0, radix: 16) }
            return (parts[0] == "credit", Data(bytes))
        }
    }
}

extension ClosedRange where Bound == Int {
    func clamped(_ v: Int) -> Int { Swift.min(Swift.max(v, lowerBound), upperBound) }
}
