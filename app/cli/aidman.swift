// aidman: terminal remote for the Phonak Mix menu bar app, navigated with vim keys.
// Talks to the app over distributed notifications (see app/Sources/Bridge.swift).

import AppKit
import Foundation

let commandName = Notification.Name("local.phonakmac.command")
let stateName = Notification.Name("local.phonakmac.state")
let appBundleID = "local.phonakmac.PhonakMix"
let center = DistributedNotificationCenter.default()

struct State {
    var wantConnected = false
    var connected: [String] = []
    var battery: [String: Int] = [:]
    var mix = 5
    var status = ""
}

var state = State()
var haveState = false
var focus = 0  // 0 = mix slider, 1 = connect button
var launchNote = ""

// MARK: terminal

var original = termios()
tcgetattr(STDIN_FILENO, &original)

func enterRaw() {
    var raw = original
    raw.c_lflag &= ~tcflag_t(ECHO | ICANON | ISIG | IEXTEN)
    raw.c_iflag &= ~tcflag_t(IXON | ICRNL)
    tcsetattr(STDIN_FILENO, TCSAFLUSH, &raw)
    print("\u{1B}[?1049h\u{1B}[?25l", terminator: "")  // alternate screen, hide cursor
    fflush(stdout)
}

func leave(_ code: Int32 = 0) -> Never {
    print("\u{1B}[?25h\u{1B}[?1049l", terminator: "")
    fflush(stdout)
    tcsetattr(STDIN_FILENO, TCSAFLUSH, &original)
    exit(code)
}

let dim = "\u{1B}[2m", bold = "\u{1B}[1m", rev = "\u{1B}[7m", reset = "\u{1B}[0m", cyan = "\u{1B}[36m"

// MARK: samurai

struct Frame { let ms: Int; let lines: [String] }

let frames: [Frame] = {
    var out: [Frame] = []
    var ms = 0, lines: [String] = []
    for line in samuraiSource.split(separator: "\n", omittingEmptySubsequences: false) {
        if line.hasPrefix("@") {
            if !lines.isEmpty { out.append(Frame(ms: ms, lines: lines)) }
            ms = Int(line.split(separator: " ").dropFirst().first ?? "0") ?? 0
            lines = []
        } else if !line.isEmpty || !lines.isEmpty {
            lines.append(String(line))
        }
    }
    while lines.last?.isEmpty == true { lines.removeLast() }
    if !lines.isEmpty { out.append(Frame(ms: ms, lines: lines)) }
    return out
}()
let artHeight = frames.map(\.lines.count).max() ?? 0
var frameIndex = frames.count - 1  // resting pose until the animation runs
var animating = false

let yellow = "\u{1B}[33m", white = "\u{1B}[97m"

/// Colors the slash effects: trail marks and the cut line in cyan, sound effects in yellow.
func colorize(_ line: String) -> String {
    var out = "", i = line.startIndex
    while i < line.endIndex {
        if line[i...].hasPrefix("*click*") {
            out += "\(yellow)\(bold)*click*\(reset)"; i = line.index(i, offsetBy: 7); continue
        }
        let c = line[i]
        if c == "_" {
            var j = i; while j < line.endIndex && line[j] == "_" { j = line.index(after: j) }
            let run = String(line[i..<j])
            out += run.count >= 4 ? "\(cyan)\(bold)\(run)\(reset)" : run
            i = j; continue
        }
        switch c {
        case "`", ".", ">": out += "\(cyan)\(c)\(reset)"
        case "\"": out += "\(white)\(c)\(reset)"
        default: out.append(c)
        }
        i = line.index(after: i)
    }
    return out
}

func playSamurai() {
    guard !animating, !frames.isEmpty else { return }
    animating = true
    func step(_ i: Int) {
        frameIndex = i
        render()
        guard i < frames.count - 1 else { animating = false; return }
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(frames[i].ms)) { step(i + 1) }
    }
    step(0)
}

func render() {
    var out = "\r\n  \(bold)aidman\(reset) \(dim)· hearing aid mix\(reset)\r\n"
    if !frames.isEmpty {
        let f = frames[frameIndex].lines
        for row in 0..<artHeight { out += "  " + colorize(row < f.count ? f[row] : "") + "\r\n" }
    }
    out += "\r\n"

    if !haveState {
        out += "  \(dim)\(launchNote.isEmpty ? "Contacting Phonak Mix…" : launchNote)\(reset)\r\n"
    } else {
        let live = !state.connected.isEmpty
        var track = ""
        for i in 0...10 {
            track += i == state.mix ? "\(cyan)●\(reset)" : (i < state.mix ? "━" : "\(dim)─\(reset)")
            if i < 10 { track += i < state.mix ? "━" : "\(dim)─\(reset)" }
        }
        let label = state.mix == 5 ? "50/50" : (state.mix < 5 ? "more surroundings" : "more media")
        let cursor0 = focus == 0 ? "\(cyan)›\(reset)" : " "
        out += "  \(cursor0) \(focus == 0 ? bold : "")Mix\(reset)      \(dim)Surroundings\(reset) \(live ? track : dim + String(repeating: "─", count: 21) + reset) \(dim)Media\(reset)\r\n"
        out += "             \(dim)\(state.mix)/10 · \(label)\(reset)\r\n\r\n"

        func batt(_ side: String, _ name: String) -> String {
            guard let p = state.battery[side] else { return "\(dim)\(name) –\(reset)" }
            let bars = max(0, min(5, (p + 10) / 20))
            return "\(name) \(p)% \(dim)[\(reset)\(String(repeating: "▮", count: bars))\(dim)\(String(repeating: "▯", count: 5 - bars))]\(reset)"
        }
        out += "    Battery  \(batt("left", "L"))   \(batt("right", "R"))\r\n\r\n"

        let cursor1 = focus == 1 ? "\(cyan)›\(reset)" : " "
        let button = state.wantConnected ? "Disconnect" : "Connect"
        out += "  \(cursor1) \(focus == 1 ? rev : "") \(button) \(reset)"
        if !state.status.isEmpty { out += "   \(dim)\(state.status)\(reset)" }
        out += "\r\n"
    }
    out += "\r\n  \(dim)h/l adjust · 0/$ ends · M 50/50 · j/k move · enter toggle · s slash · q quit\(reset)\r\n"
    // Redraw in place (no full clear) so the animation doesn't flicker.
    out = "\u{1B}[H" + out.replacingOccurrences(of: "\r\n", with: "\u{1B}[K\r\n") + "\u{1B}[J"
    print(out, terminator: "")
    fflush(stdout)
}

// MARK: app link

func send(_ cmd: String, _ value: Int? = nil) {
    var info: [String: Any] = ["cmd": cmd]
    if let value { info["value"] = value }
    center.postNotificationName(commandName, object: nil, userInfo: info, deliverImmediately: true)
}

center.addObserver(forName: stateName, object: nil, queue: .main) { note in
    let i = note.userInfo ?? [:]
    state.wantConnected = i["wantConnected"] as? Bool ?? false
    state.connected = i["connected"] as? [String] ?? []
    state.battery = i["battery"] as? [String: Int] ?? [:]
    state.mix = i["mix"] as? Int ?? 5
    state.status = i["status"] as? String ?? ""
    haveState = true
    render()
}

func setMix(_ v: Int) {
    guard haveState, !state.connected.isEmpty else { return }
    let s = min(10, max(0, v))
    guard s != state.mix else { return }
    state.mix = s  // optimistic; the app's state reply confirms
    send("setMix", s)
    render()
}

// MARK: keys

func handleKey(_ c: UInt8) {
    switch c {
    case UInt8(ascii: "q"), 3, 4: leave()  // q, ctrl-c, ctrl-d
    case UInt8(ascii: "j"): focus = min(1, focus + 1)
    case UInt8(ascii: "k"): focus = max(0, focus - 1)
    case UInt8(ascii: "h"): if focus == 0 { setMix(state.mix - 1) }
    case UInt8(ascii: "l"): if focus == 0 { setMix(state.mix + 1) }
    case UInt8(ascii: "0"): setMix(0)
    case UInt8(ascii: "$"): setMix(10)
    case UInt8(ascii: "M"): setMix(5)
    case UInt8(ascii: "s"): playSamurai()
    case 13, 10, UInt8(ascii: " "):
        if focus == 1, haveState { send(state.wantConnected ? "disconnect" : "connect") }
    default: break
    }
    render()
}

guard isatty(STDIN_FILENO) != 0 else {
    FileHandle.standardError.write("aidman needs an interactive terminal\n".data(using: .utf8)!)
    exit(1)
}

enterRaw()
signal(SIGTERM) { _ in leave() }
signal(SIGWINCH) { _ in DispatchQueue.main.async { render() } }

let input = DispatchSource.makeReadSource(fileDescriptor: STDIN_FILENO, queue: .main)
input.setEventHandler {
    var buf = [UInt8](repeating: 0, count: 64)
    let n = read(STDIN_FILENO, &buf, buf.count)
    guard n > 0 else { return }
    // Ignore escape sequences (arrow keys etc.) except a lone Esc.
    if buf[0] == 0x1B { return }
    for c in buf[0..<n] { handleKey(c) }
}
input.resume()

// Ask for state; if the app doesn't answer, launch it and keep asking.
var asked = 0
Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { t in
    if haveState { t.invalidate(); return }
    send("getState")
    asked += 1
    if asked == 3 {
        launchNote = "Phonak Mix isn't running. Starting it…"
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: appBundleID) {
            NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
        } else {
            launchNote = "Phonak Mix app not found. Run app/build.sh install."
        }
        render()
    }
}
send("getState")
render()
playSamurai()
RunLoop.main.run()
