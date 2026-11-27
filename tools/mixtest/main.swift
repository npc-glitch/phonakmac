// mixtest: set the ambient/stream mix on both Phonak aids, hold, then restore 50/50.
// Usage: mixtest [step 0..10] [holdSeconds]
// Mirrors exactly what myPhonak sends (see PROTOCOL.md). Restores step 5 at the end.

import CoreBluetooth
import Foundation

let serviceUUID = CBUUID(string: "D099CD20-B2EA-11E5-BF01-0002A5D5C51B")
let rxUUID = CBUUID(string: "388706A0-B2EB-11E5-A790-0002A5D5C51B")    // notify: framed replies
let rx2UUID = CBUUID(string: "43802B40-B2EB-11E5-B6C5-0002A5D5C51B")   // notify: 2-byte values
let creditUUID = CBUUID(string: "2C1B1820-B2EB-11E5-8F66-0002A5D5C51B") // write `ff ff` at start
let cmdUUID = CBUUID(string: "2016EC20-B2EB-11E5-A307-0002A5D5C51B")    // framed commands

let args = CommandLine.arguments
let step = UInt8(max(0, min(10, Int(args.count > 1 ? args[1] : "2") ?? 2)))
let hold = Double(args.count > 2 ? args[2] : "8") ?? 8

func hex(_ d: Data) -> String { d.map { String(format: "%02x", $0) }.joined(separator: " ") }

func crc32Words(_ input: [UInt8]) -> UInt32 {
    var data = input
    while data.count % 4 != 0 { data.append(0) }
    var c: UInt32 = 0xFFFF_FFFF
    for i in stride(from: 0, to: data.count, by: 4) {
        c ^= UInt32(data[i]) | UInt32(data[i + 1]) << 8 | UInt32(data[i + 2]) << 16 | UInt32(data[i + 3]) << 24
        for _ in 0..<32 { c = (c & 0x8000_0000) != 0 ? (c << 1) ^ 0x04C1_1DB7 : c << 1 }
    }
    return c ^ 0xFFFF_FFFF
}

func frame(_ payload: [UInt8]) -> Data {
    let body: [UInt8] = [0x0A, 0x00, 0x09, 0x00, UInt8(payload.count)] + payload
    let crc = crc32Words(Array(body[2...]))
    let pkt = body + [UInt8(crc & 0xFF), UInt8(crc >> 8 & 0xFF), UInt8(crc >> 16 & 0xFF), UInt8(crc >> 24)]
    return Data([UInt8(pkt.count)] + pkt)
}

final class Aid: NSObject, CBPeripheralDelegate {
    let p: CBPeripheral
    let label: String
    var chars: [CBUUID: CBCharacteristic] = [:]
    var seq: UInt8 = 0x20
    var ready = false
    var onReady: (() -> Void)?

    init(_ p: CBPeripheral, label: String) {
        self.p = p; self.label = label
        super.init()
        p.delegate = self
    }

    func log(_ s: String) { print("[\(label)] \(s)") }

    func peripheral(_ p: CBPeripheral, didDiscoverServices error: Error?) {
        guard let s = p.services?.first(where: { $0.uuid == serviceUUID }) else { log("control service missing"); return }
        p.discoverCharacteristics(nil, for: s)
    }

    func peripheral(_ p: CBPeripheral, didDiscoverCharacteristicsFor s: CBService, error: Error?) {
        for c in s.characteristics ?? [] { chars[c.uuid] = c }
        guard let rx = chars[rxUUID], let cmd = chars[cmdUUID], let credit = chars[creditUUID] else {
            log("expected characteristics missing"); return
        }
        p.setNotifyValue(true, for: rx)
        if let rx2 = chars[rx2UUID] { p.setNotifyValue(true, for: rx2) }
        // Replay the app's own startup writes for this aid (captured from myPhonak), if available.
        let side = label == "right" ? "R" : "L"
        let path = ProcessInfo.processInfo.environment["INIT_DIR", default: "../../app/Resources"] + "/init-\(side).txt"
        var steps: [(CBCharacteristic, Data)] = []
        if let text = try? String(contentsOfFile: path, encoding: .utf8) {
            for line in text.split(separator: "\n") {
                let parts = line.split(separator: " ", maxSplits: 1)
                guard parts.count == 2 else { continue }
                let bytes = parts[1].split(separator: " ").compactMap { UInt8($0, radix: 16) }
                steps.append((parts[0] == "credit" ? credit : cmd, Data(bytes)))
                if bytes.count > 7, bytes[1] == 0x0A { seq = bytes[7] }  // continue the app's sequence
            }
            log("replaying \(steps.count) startup writes from \(path)")
        } else {
            log("no \(path); sending minimal hello")
            steps = [(cmd, Data([0x00, 0x00, 0x03, 0x04, 0x01, 0x00])), (credit, Data([0xFF, 0xFF]))]
        }
        quiet = true
        func next(_ i: Int) {
            guard i < steps.count else {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
                    self.quiet = false
                    self.log("startup replay done: \(self.replies) replies, \(self.errors) non-ok")
                    self.ready = true
                    self.onReady?()
                }
                return
            }
            if ProcessInfo.processInfo.environment["VERBOSE"] != nil { log("~> \(hex(steps[i].1))") }
            p.writeValue(steps[i].1, for: steps[i].0, type: .withoutResponse)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.06) { next(i + 1) }
        }
        // Wait until the link can carry the longest startup packet (MTU exchange can lag after connect).
        let longest = steps.map { $0.1.count }.max() ?? 0
        func waitForMTU(_ tries: Int) {
            let maxLen = p.maximumWriteValueLength(for: .withoutResponse)
            if maxLen >= longest || tries == 0 {
                log("max write length \(maxLen), longest startup packet \(longest)\(maxLen < longest ? " (TOO SMALL)" : "")")
                next(0)
            } else {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { waitForMTU(tries - 1) }
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { waitForMTU(25) }
    }
    var quiet = false
    var replies = 0
    var errors = 0

    func write(_ d: Data, to c: CBCharacteristic, note: String) {
        log("-> \(note): \(hex(d))")
        p.writeValue(d, for: c, type: .withoutResponse)
    }

    func setMix(_ step: UInt8) {
        guard let cmd = chars[cmdUUID] else { return }
        seq &+= 1
        write(frame([0x4E, seq, 0xB5, 0x00, 0x01, step, 0x01]), to: cmd, note: "mix \(step)")
    }

    func peripheral(_ p: CBPeripheral, didUpdateNotificationStateFor c: CBCharacteristic, error: Error?) {
        if let error { log("notify error \(c.uuid): \(error.localizedDescription)") }
    }

    func peripheral(_ p: CBPeripheral, didUpdateValueFor c: CBCharacteristic, error: Error?) {
        guard let v = c.value else { return }
        var note = ""
        let b = [UInt8](v)
        if quiet && ProcessInfo.processInfo.environment["VERBOSE"] != nil { log("<~ \(hex(v))") }
        if quiet {
            if c.uuid == rxUUID, b.count > 8, b[1] == 0x0A, b[4] == 0x00 {
                replies += 1
                if b[8] != 0 { errors += 1; log("   startup reply op \(String(format: "%02x", b[6])) status \(b[8])") }
            }
            return
        }
        if b.count >= 9, b[6] == 0x4F { note = b[8] == 0 ? "  <- ACK ok" : "  <- ACK status \(b[8])" }
        if b.count >= 12, b[6] == 0x01, b[7] == 0x3D { note = "  <- mix is now \(b[9])" }
        log("<- \(c.uuid == rxUUID ? "rx" : "rx2"): \(hex(v))\(note)")
    }
}

final class Runner: NSObject, CBCentralManagerDelegate {
    var central: CBCentralManager!
    var aids: [UUID: Aid] = [:]
    var started = false

    override init() {
        super.init()
        central = CBCentralManager(delegate: self, queue: .main)
        Timer.scheduledTimer(withTimeInterval: hold + 60, repeats: false) { _ in
            print("Overall timeout. Exiting."); exit(1)
        }
    }

    func centralManagerDidUpdateState(_ c: CBCentralManager) {
        guard c.state == .poweredOn else { print("Bluetooth state \(c.state.rawValue)"); return }
        print("Scanning for LE_H-/LE_V-Phonak…")
        c.scanForPeripherals(withServices: nil)
        Timer.scheduledTimer(withTimeInterval: 15, repeats: false) { [weak self] _ in
            guard let self, self.aids.isEmpty else { return }
            print("No aids found. Is the phone's Bluetooth off?"); exit(1)
        }
    }

    func centralManager(_ c: CBCentralManager, didDiscover p: CBPeripheral, advertisementData adv: [String: Any], rssi: NSNumber) {
        let name = (adv[CBAdvertisementDataLocalNameKey] as? String) ?? p.name ?? ""
        guard name.hasPrefix("LE_H-Phonak") || name.hasPrefix("LE_V-Phonak"), aids[p.identifier] == nil else { return }
        if let only = ProcessInfo.processInfo.environment["ONLY"], !(only == "left" ? name.hasPrefix("LE_V") : name.hasPrefix("LE_H")) { return }
        let aid = Aid(p, label: name.hasPrefix("LE_H") ? "right" : "left")
        aids[p.identifier] = aid
        aid.onReady = { [weak self] in self?.maybeStart() }
        aid.log("found, connecting")
        c.connect(p)
        // Give the second aid a moment to show up, then go with what we have.
        Timer.scheduledTimer(withTimeInterval: 12, repeats: false) { [weak self] _ in
            self?.central.stopScan(); self?.maybeStart(force: true)
        }
    }

    func centralManager(_ c: CBCentralManager, didConnect p: CBPeripheral) {
        aids[p.identifier]?.log("connected")
        p.discoverServices([serviceUUID])
    }

    func centralManager(_ c: CBCentralManager, didFailToConnect p: CBPeripheral, error: Error?) {
        aids[p.identifier]?.log("connect failed: \(error?.localizedDescription ?? "?")")
    }

    func centralManager(_ c: CBCentralManager, didDisconnectPeripheral p: CBPeripheral, error: Error?) {
        aids[p.identifier]?.log("disconnected \(error?.localizedDescription ?? "")")
    }

    var scanDone = false
    func maybeStart(force: Bool = false) {
        if force { scanDone = true }
        guard !started else { return }
        let ready = aids.values.filter { $0.ready }
        guard !ready.isEmpty, ready.count == aids.count, aids.count == 2 || scanDone else { return }
        started = true
        central.stopScan()
        print("\n=== Setting mix to \(step) on \(ready.map(\.label).joined(separator: " + ")) for \(Int(hold))s ===")
        ready.forEach { $0.setMix(step) }
        DispatchQueue.main.asyncAfter(deadline: .now() + hold) {
            print("\n=== Restoring mix to 5 (50/50) ===")
            ready.forEach { $0.setMix(5) }
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                ready.forEach { self.central.cancelPeripheralConnection($0.p) }
                print("Done."); exit(0)
            }
        }
    }
}

let runner = Runner()
RunLoop.main.run()
