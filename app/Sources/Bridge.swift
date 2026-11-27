import Combine
import Foundation

/// Lets the `aidman` terminal tool drive the app over distributed notifications.
/// Commands in:  local.phonakmac.command  {cmd: getState|setMix|connect|disconnect, value?: Int}
/// State out:    local.phonakmac.state    {wantConnected, connected, battery, mix, status}
final class Bridge {
    static let commandName = Notification.Name("local.phonakmac.command")
    static let stateName = Notification.Name("local.phonakmac.state")

    private weak var manager: AidManager?
    private var sub: AnyCancellable?
    private let center = DistributedNotificationCenter.default()

    init(_ manager: AidManager) {
        self.manager = manager
        center.addObserver(forName: Self.commandName, object: nil, queue: .main) { [weak self] note in
            self?.handle(note.userInfo ?? [:])
        }
        // objectWillChange fires before the change lands; publish on the next turn of the run loop.
        sub = manager.objectWillChange
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.publish() }
    }

    private func handle(_ info: [AnyHashable: Any]) {
        guard let m = manager else { return }
        switch info["cmd"] as? String {
        case "setMix": if let v = info["value"] as? Int { m.setMix(v) }
        case "connect": m.connect()
        case "disconnect": m.disconnect()
        default: break
        }
        publish()
    }

    func publish() {
        guard let m = manager else { return }
        var battery: [String: Int] = [:]
        for (side, pct) in m.battery where m.connected.contains(side) { battery[side.rawValue] = pct }
        let info: [String: Any] = [
            "wantConnected": m.wantConnected,
            "connected": m.connected.map(\.rawValue).sorted(),
            "battery": battery,
            "mix": m.mix,
            "status": m.status,
        ]
        center.postNotificationName(Self.stateName, object: nil, userInfo: info, deliverImmediately: true)
    }
}
