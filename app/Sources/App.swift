import AppKit
import ServiceManagement
import SwiftUI

@main
struct PhonakMixApp: App {
    @StateObject private var aids = AidManager()

    init() {
        // Open at login by default. Only set this up once, so turning it off in
        // System Settings → General → Login Items stays off.
        let key = "loginItemConfigured"
        if !UserDefaults.standard.bool(forKey: key) {
            do {
                try SMAppService.mainApp.register()
                UserDefaults.standard.set(true, forKey: key)
            } catch {
                NSLog("PhonakMix: login item registration failed: \(error)")
            }
        }
    }

    var body: some Scene {
        MenuBarExtra {
            PopupView().environmentObject(aids)
        } label: {
            Image(systemName: NSImage(systemSymbolName: "hearingdevice.ear", accessibilityDescription: nil) != nil
                  ? "hearingdevice.ear" : "ear")
        }
        .menuBarExtraStyle(.window)
    }
}

struct PopupView: View {
    @EnvironmentObject var aids: AidManager

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(spacing: 4) {
                Slider(value: Binding(get: { Double(aids.mix) }, set: { aids.setMix(Int($0.rounded())) }),
                       in: 0...10, step: 1)
                    .disabled(aids.connected.isEmpty)
                HStack {
                    Text("Surroundings")
                    Spacer()
                    Text(aids.mix == 5 ? "50/50" : "")
                    Spacer()
                    Text("Media")
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }

            HStack {
                BatteryLabel(name: "Left", percent: aids.connected.contains(.left) ? aids.battery[.left] : nil)
                Spacer()
                BatteryLabel(name: "Right", percent: aids.connected.contains(.right) ? aids.battery[.right] : nil)
            }

            HStack {
                Button(aids.wantConnected ? "Disconnect" : "Connect") {
                    aids.wantConnected ? aids.disconnect() : aids.connect()
                }
                if !aids.status.isEmpty {
                    Text(aids.status).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                }
                Spacer()
                Button("Quit") { NSApp.terminate(nil) }
                    .buttonStyle(.borderless)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(14)
        .frame(width: 280)
    }
}

struct BatteryLabel: View {
    let name: String
    let percent: Int?

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: symbol)
            Text("\(name) \(percent.map { "\($0)%" } ?? "–")")
        }
        .foregroundStyle(percent == nil ? .secondary : .primary)
    }

    private var symbol: String {
        guard let p = percent else { return "battery.0" }
        switch p {
        case 88...: return "battery.100"
        case 63..<88: return "battery.75"
        case 38..<63: return "battery.50"
        case 13..<38: return "battery.25"
        default: return "battery.0"
        }
    }
}
