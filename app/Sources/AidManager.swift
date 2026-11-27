import Combine
import CoreBluetooth
import Foundation

enum Side: String { case left, right }

/// One hearing aid's control link: startup replay, mix commands, battery reads.
final class Aid: NSObject, CBPeripheralDelegate {
    let peripheral: CBPeripheral
    let side: Side
    private var chars: [CBUUID: CBCharacteristic] = [:]
    private var seq: UInt8 = 0
    private var rxBuffer: [UInt8] = []
    private var batterySeq: UInt8?
    private(set) var ready = false

    var onReady: (() -> Void)?
    var onBattery: ((Int) -> Void)?
    var onMix: ((Int) -> Void)?

    init(_ p: CBPeripheral, side: Side) {
        peripheral = p
        self.side = side
        super.init()
        p.delegate = self
    }

    func start() { peripheral.discoverServices([Phonak.service]) }

    func setMix(_ step: Int) {
        guard ready, let c = chars[Phonak.cmd] else { return }
        seq &+= 1
        peripheral.writeValue(Phonak.mixCommand(seq: seq, step: step), for: c, type: .withoutResponse)
    }

    func readBattery() {
        guard ready, let c = chars[Phonak.cmd] else { return }
        seq &+= 1
        batterySeq = seq
        peripheral.writeValue(Phonak.readCommand(seq: seq, param: Phonak.batteryParam), for: c, type: .withoutResponse)
    }

    // MARK: setup

    func peripheral(_ p: CBPeripheral, didDiscoverServices error: Error?) {
        guard let s = p.services?.first(where: { $0.uuid == Phonak.service }) else { return }
        p.discoverCharacteristics(nil, for: s)
    }

    func peripheral(_ p: CBPeripheral, didDiscoverCharacteristicsFor s: CBService, error: Error?) {
        for c in s.characteristics ?? [] { chars[c.uuid] = c }
        guard let rx = chars[Phonak.rx], let cmd = chars[Phonak.cmd], let credit = chars[Phonak.credit] else { return }
        p.setNotifyValue(true, for: rx)
        if let rx2 = chars[Phonak.rx2] { p.setNotifyValue(true, for: rx2) }

        // Replay myPhonak's own startup sequence; the aid won't accept settings without it.
        let steps = Phonak.startupWrites(side: side == .right ? "R" : "L")
        for (_, data) in steps {
            let b = [UInt8](data)
            guard let f = Phonak.Frame(b) else { continue }
            for m in f.messages where m.count >= 2 {
                seq = m[1]  // continue the app's sequence numbering
                if m[0] == 0x58, m.count >= 3, m[2] == Phonak.batteryParam { batterySeq = m[1] }
            }
        }
        func next(_ i: Int) {
            guard i < steps.count else {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self] in
                    self?.ready = true
                    self?.onReady?()
                }
                return
            }
            p.writeValue(steps[i].data, for: steps[i].toCredit ? credit : cmd, type: .withoutResponse)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.06) { next(i + 1) }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { next(0) }
    }

    // MARK: incoming

    func peripheral(_ p: CBPeripheral, didUpdateValueFor c: CBCharacteristic, error: Error?) {
        guard c.uuid == Phonak.rx, let v = c.value else { return }
        rxBuffer += [UInt8](v)
        // Frames can arrive split across notifications; the first byte is the remaining length.
        while let first = rxBuffer.first, rxBuffer.count >= Int(first) + 1 {
            let n = Int(first) + 1
            let frame = Array(rxBuffer[0..<n])
            rxBuffer.removeFirst(n)
            if let f = Phonak.Frame(frame) { handle(f) }
        }
        if rxBuffer.count > 1024 { rxBuffer.removeAll() }
    }

    private func handle(_ f: Phonak.Frame) {
        for m in f.messages {
            if f.isEvent {
                // Events list (id, 0x00, value) entries; pick out the mix and battery values.
                for i in 0..<max(0, m.count - 2) where m[i + 1] == 0x00 {
                    if m[i] == Phonak.mixParam, Phonak.mixRange.contains(Int(m[i + 2])) { onMix?(Int(m[i + 2])) }
                }
            } else if m.count >= 4, m[0] == 0x59, m[1] == batterySeq, m[2] == 0x00, m[3] <= 100 {
                onBattery?(Int(m[3]))
            }
        }
    }
}

/// Finds and keeps both aids connected while the user wants that; publishes state for the UI.
final class AidManager: NSObject, ObservableObject, CBCentralManagerDelegate {
    @Published private(set) var wantConnected: Bool
    @Published private(set) var connected: Set<Side> = []
    @Published private(set) var battery: [Side: Int] = [:]
    @Published private(set) var status = ""
    @Published var mix: Int

    private var central: CBCentralManager!
    private var bridge: Bridge?
    private var aids: [Side: Aid] = [:]
    private var userSetMix = false
    private var searchStarted: Date?
    private var timer: Timer?

    override init() {
        let d = UserDefaults.standard
        wantConnected = d.object(forKey: "wantConnected") as? Bool ?? true
        mix = d.object(forKey: "mix") as? Int ?? 5
        super.init()
        bridge = Bridge(self)
        central = CBCentralManager(delegate: self, queue: .main)
        timer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in self?.tick() }
    }

    // MARK: user actions

    func connect() {
        wantConnected = true
        UserDefaults.standard.set(true, forKey: "wantConnected")
        startScanIfNeeded()
    }

    func disconnect() {
        wantConnected = false
        UserDefaults.standard.set(false, forKey: "wantConnected")
        central.stopScan()
        aids.values.forEach { central.cancelPeripheralConnection($0.peripheral) }
        aids.removeAll()
        connected.removeAll()
        status = ""
    }

    func setMix(_ step: Int) {
        let s = Phonak.mixRange.clamped(step)
        guard s != mix || !userSetMix else { return }
        mix = s
        userSetMix = true
        UserDefaults.standard.set(s, forKey: "mix")
        aids.values.forEach { $0.setMix(s) }
    }

    // MARK: scanning / connection

    private func startScanIfNeeded() {
        guard wantConnected, central.state == .poweredOn else { return }
        if aids.count < 2 {
            if !central.isScanning {
                central.scanForPeripherals(withServices: nil, options: [CBCentralManagerScanOptionAllowDuplicatesKey: false])
            }
            if searchStarted == nil { searchStarted = Date() }
            if connected.isEmpty { status = "Searching…" }
        }
    }

    private func tick() {
        guard wantConnected else { return }
        startScanIfNeeded()
        if connected.isEmpty, let t = searchStarted, Date().timeIntervalSince(t) > 20 {
            status = "Aids not found. Is your phone's Bluetooth on?"
        }
        // Refresh battery every ~5 minutes.
        if Int(Date().timeIntervalSince1970) % 300 < 5 { aids.values.forEach { $0.readBattery() } }
    }

    func centralManagerDidUpdateState(_ c: CBCentralManager) {
        switch c.state {
        case .poweredOn: startScanIfNeeded()
        case .unauthorized: status = "Allow Bluetooth in System Settings → Privacy & Security."
        case .poweredOff: status = "Bluetooth is off."
        default: break
        }
    }

    func centralManager(_ c: CBCentralManager, didDiscover p: CBPeripheral, advertisementData adv: [String: Any], rssi: NSNumber) {
        let name = (adv[CBAdvertisementDataLocalNameKey] as? String) ?? p.name ?? ""
        let side: Side
        if name.hasPrefix("LE_H-Phonak") { side = .right } else if name.hasPrefix("LE_V-Phonak") { side = .left } else { return }
        guard wantConnected, aids[side] == nil else { return }
        let aid = Aid(p, side: side)
        aids[side] = aid
        aid.onReady = { [weak self, weak aid] in
            guard let self, let aid else { return }
            self.connected.insert(aid.side)
            self.status = ""
            self.searchStarted = nil
            if self.userSetMix { aid.setMix(self.mix) }  // keep both ears in step
        }
        aid.onBattery = { [weak self] pct in self?.battery[side] = pct }
        aid.onMix = { [weak self] step in
            guard let self, !self.userSetMix || step == self.mix else { return }
            self.mix = step
        }
        c.connect(p)
        if aids.count == 2 { c.stopScan() }
    }

    func centralManager(_ c: CBCentralManager, didConnect p: CBPeripheral) {
        aids.values.first { $0.peripheral == p }?.start()
    }

    func centralManager(_ c: CBCentralManager, didFailToConnect p: CBPeripheral, error: Error?) {
        drop(p)
    }

    func centralManager(_ c: CBCentralManager, didDisconnectPeripheral p: CBPeripheral, error: Error?) {
        drop(p)
    }

    private func drop(_ p: CBPeripheral) {
        guard let (side, _) = aids.first(where: { $0.value.peripheral == p }) else { return }
        aids[side] = nil
        connected.remove(side)
        startScanIfNeeded()
    }
}
