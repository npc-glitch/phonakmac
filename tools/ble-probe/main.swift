// ble-probe: read-only Bluetooth LE scanner for finding the hearing aids'
// control channel. It scans, lists everything nearby, then connects to likely
// hearing-aid candidates and dumps their GATT services/characteristics,
// reading any readable values. It never writes or subscribes to anything.
//
// Usage: ble-probe [scanSeconds] [--connect <uuid-prefix>]

import CoreBluetooth
import Foundation

let sonovaCompanyID: UInt16 = 0x0282  // matches the Vendor ID macOS shows for the aids
let nameHints = ["phonak", "hörapparat", "horapparat", "sonova", "audeo", "audéo", "lumity", "sphere", "infinio"]

var scanSeconds: Double = 20
var forcedPrefix: String?
do {
    var args = Array(CommandLine.arguments.dropFirst())
    while !args.isEmpty {
        let a = args.removeFirst()
        if a == "--connect", !args.isEmpty { forcedPrefix = args.removeFirst().lowercased() }
        else if let s = Double(a) { scanSeconds = s }
    }
}

func hex(_ d: Data) -> String { d.map { String(format: "%02x", $0) }.joined(separator: " ") }
func ascii(_ d: Data) -> String {
    String(d.map { (0x20...0x7e).contains($0) ? Character(UnicodeScalar($0)) : "." })
}
func props(_ p: CBCharacteristicProperties) -> String {
    var out: [String] = []
    if p.contains(.read) { out.append("read") }
    if p.contains(.write) { out.append("write") }
    if p.contains(.writeWithoutResponse) { out.append("writeNoResp") }
    if p.contains(.notify) { out.append("notify") }
    if p.contains(.indicate) { out.append("indicate") }
    if p.contains(.authenticatedSignedWrites) { out.append("signedWrite") }
    if p.contains(.extendedProperties) { out.append("ext") }
    return out.joined(separator: ",")
}

struct Seen {
    var name: String
    var rssi: Int
    var adv: [String: Any]
    var candidate: Bool
    var why: String
}

final class Probe: NSObject, CBCentralManagerDelegate, CBPeripheralDelegate {
    var central: CBCentralManager!
    var seen: [UUID: Seen] = [:]
    var peripherals: [UUID: CBPeripheral] = [:]
    var queue: [CBPeripheral] = []
    var current: CBPeripheral?
    var servicesLeft = 0
    var readsLeft = 0
    var values: [CBUUID: Data] = [:]
    var readErrors: [CBUUID: String] = [:]
    var connectTimer: Timer?
    var scanning = false

    override init() {
        super.init()
        central = CBCentralManager(delegate: self, queue: .main)
        Timer.scheduledTimer(withTimeInterval: 60, repeats: false) { [weak self] _ in
            guard let self, !self.scanning, self.central.state != .poweredOn else { return }
            print("Bluetooth never became ready (state \(self.central.state.rawValue)). Exiting.")
            exit(1)
        }
    }

    // MARK: scanning

    func centralManagerDidUpdateState(_ c: CBCentralManager) {
        switch c.state {
        case .poweredOn:
            guard !scanning else { return }
            scanning = true
            print("Bluetooth ready. Scanning for \(Int(scanSeconds))s…\n")
            addAlreadyConnected()
            c.scanForPeripherals(withServices: nil, options: [CBCentralManagerScanOptionAllowDuplicatesKey: false])
            Timer.scheduledTimer(withTimeInterval: scanSeconds, repeats: false) { [weak self] _ in self?.finishScan() }
        case .unauthorized:
            print("Bluetooth permission denied. Allow your terminal app in System Settings → Privacy & Security → Bluetooth, then rerun.")
            exit(2)
        case .poweredOff:
            print("Bluetooth is off."); exit(2)
        case .unsupported:
            print("Bluetooth LE unsupported."); exit(2)
        default:
            print("Waiting for Bluetooth (state \(c.state.rawValue))… approve the permission prompt if one appeared.")
        }
    }

    /// Peripherals already connected at the system level don't advertise, so ask for them explicitly.
    func addAlreadyConnected() {
        let common = ["1800", "1801", "180A", "180F", "1850", "1854", "184E", "1843"].map { CBUUID(string: $0) }
        for p in central.retrieveConnectedPeripherals(withServices: common) {
            peripherals[p.identifier] = p
            let name = p.name ?? "(no name)"
            let hint = isNameHit(name)
            seen[p.identifier] = Seen(name: name, rssi: 0, adv: [:], candidate: true,
                                      why: hint ? "already connected, name match" : "already connected to this Mac")
        }
    }

    func isNameHit(_ name: String) -> Bool {
        let n = name.lowercased()
        return nameHints.contains { n.contains($0) }
    }

    func centralManager(_ c: CBCentralManager, didDiscover p: CBPeripheral,
                        advertisementData adv: [String: Any], rssi RSSI: NSNumber) {
        let name = (adv[CBAdvertisementDataLocalNameKey] as? String) ?? p.name ?? "(no name)"
        var why: [String] = []
        if isNameHit(name) { why.append("name match") }
        if let m = adv[CBAdvertisementDataManufacturerDataKey] as? Data, m.count >= 2,
           UInt16(m[m.startIndex]) | UInt16(m[m.startIndex + 1]) << 8 == sonovaCompanyID {
            why.append("Sonova manufacturer ID")
        }
        if let f = forcedPrefix, p.identifier.uuidString.lowercased().hasPrefix(f) { why.append("--connect") }
        let prev = seen[p.identifier]
        peripherals[p.identifier] = p
        seen[p.identifier] = Seen(name: name, rssi: RSSI.intValue, adv: adv,
                                  candidate: !why.isEmpty || (prev?.candidate ?? false),
                                  why: why.isEmpty ? (prev?.why ?? "") : why.joined(separator: ", "))
    }

    func finishScan() {
        central.stopScan()
        let sorted = seen.sorted { $0.value.rssi > $1.value.rssi }
        print("=== \(sorted.count) devices seen (strongest first; * = candidate) ===")
        for (id, s) in sorted {
            var line = "\(s.candidate ? "*" : " ") \(String(format: "%4d", s.rssi)) dBm  \(s.name)  [\(id.uuidString)]"
            if let m = s.adv[CBAdvertisementDataManufacturerDataKey] as? Data { line += "\n         mfr: \(hex(m))" }
            if let u = s.adv[CBAdvertisementDataServiceUUIDsKey] as? [CBUUID], !u.isEmpty {
                line += "\n         services: \(u.map { $0.uuidString }.joined(separator: ", "))"
            }
            if let sd = s.adv[CBAdvertisementDataServiceDataKey] as? [CBUUID: Data] {
                for (k, v) in sd { line += "\n         svcdata \(k.uuidString): \(hex(v))" }
            }
            if !s.why.isEmpty { line += "\n         candidate because: \(s.why)" }
            print(line)
        }
        queue = sorted.filter { $0.value.candidate }.compactMap { peripherals[$0.key] }
        print("\n=== Connecting to \(queue.count) candidate(s) (read-only) ===")
        connectNext()
    }

    // MARK: GATT dump

    func connectNext() {
        guard !queue.isEmpty else {
            print("\nDone.")
            exit(0)
        }
        let p = queue.removeFirst()
        current = p
        values = [:]; readErrors = [:]; servicesLeft = 0; readsLeft = 0
        p.delegate = self
        print("\n--- \(seen[p.identifier]?.name ?? "?") [\(p.identifier.uuidString)] ---")
        central.connect(p)
        connectTimer?.invalidate()
        connectTimer = Timer.scheduledTimer(withTimeInterval: 20, repeats: false) { [weak self] _ in
            guard let self, let p = self.current else { return }
            print("  timed out (partial results below if any)")
            self.report(p)
            self.central.cancelPeripheralConnection(p)
            self.connectNext()
        }
    }

    func centralManager(_ c: CBCentralManager, didConnect p: CBPeripheral) {
        print("  connected")
        p.discoverServices(nil)
    }

    func centralManager(_ c: CBCentralManager, didFailToConnect p: CBPeripheral, error: Error?) {
        print("  failed to connect: \(error?.localizedDescription ?? "unknown")")
        connectTimer?.invalidate()
        connectNext()
    }

    func peripheral(_ p: CBPeripheral, didDiscoverServices error: Error?) {
        if let error { print("  service discovery error: \(error.localizedDescription)") }
        let services = p.services ?? []
        servicesLeft = services.count
        if services.isEmpty { finishPeripheral(p); return }
        for s in services { p.discoverCharacteristics(nil, for: s) }
    }

    func peripheral(_ p: CBPeripheral, didDiscoverCharacteristicsFor s: CBService, error: Error?) {
        if let error { print("  characteristic discovery error on \(s.uuid): \(error.localizedDescription)") }
        for ch in s.characteristics ?? [] where ch.properties.contains(.read) {
            readsLeft += 1
            p.readValue(for: ch)
        }
        servicesLeft -= 1
        checkDone(p)
    }

    func peripheral(_ p: CBPeripheral, didUpdateValueFor ch: CBCharacteristic, error: Error?) {
        if let error { readErrors[ch.uuid] = error.localizedDescription }
        else if let v = ch.value { values[ch.uuid] = v }
        readsLeft -= 1
        checkDone(p)
    }

    func checkDone(_ p: CBPeripheral) {
        if servicesLeft <= 0 && readsLeft <= 0 { finishPeripheral(p) }
    }

    func finishPeripheral(_ p: CBPeripheral) {
        guard current?.identifier == p.identifier else { return }
        connectTimer?.invalidate()
        current = nil
        report(p)
        central.cancelPeripheralConnection(p)
        connectNext()
    }

    func report(_ p: CBPeripheral) {
        for s in p.services ?? [] {
            print("  service \(s.uuid.uuidString)  (\(s.uuid))\(s.isPrimary ? "" : " secondary")")
            for ch in s.characteristics ?? [] {
                var line = "    char \(ch.uuid.uuidString)  (\(ch.uuid))  [\(props(ch.properties))]"
                if let v = values[ch.uuid] { line += "\n         = \(hex(v))   \"\(ascii(v))\"" }
                if let e = readErrors[ch.uuid] { line += "\n         read error: \(e)" }
                print(line)
            }
        }
    }
}

let probe = Probe()
RunLoop.main.run()
