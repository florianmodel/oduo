// Offscreen renderer for the teaser: Oduo's real SwiftUI views (compiled from a patched copy of
// mac/Sources/Oduo, see build.sh), driven with scripted state, drawn in light appearance into a
// transparent invisible window and written to PNG. Nothing is recorded from the screen.
import AppKit
import SwiftUI

let out = CommandLine.arguments[1]
let eventsPath = CommandLine.arguments[2]
let app = NSApplication.shared
app.setActivationPolicy(.prohibited)

/// Draws controls in their active (key window) state, as in the real menu, without taking focus.
final class KeyWindow: NSWindow {
    override var isKeyWindow: Bool { true }
    override var isMainWindow: Bool { true }
}

@MainActor
func render<V: View>(_ view: V, width: CGFloat, height: CGFloat? = nil, _ name: String) {
    let root = view.environmentObject(AppState.shared).environment(\.colorScheme, .light)
    let host = NSHostingView(rootView: root)
    host.frame = NSRect(x: 0, y: 0, width: width, height: height ?? 100)
    if height == nil { host.frame.size.height = host.fittingSize.height }
    let win = KeyWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
    win.appearance = NSAppearance(named: .aqua)
    win.isOpaque = false
    win.backgroundColor = .clear
    win.alphaValue = 0            // never visible on screen
    win.ignoresMouseEvents = true
    win.contentView = host
    win.setFrameOrigin(NSPoint(x: 0, y: 0))
    win.orderFrontRegardless()
    RunLoop.main.run(until: Date().addingTimeInterval(0.25))
    host.layoutSubtreeIfNeeded()
    let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds)!
    host.cacheDisplay(in: host.bounds, to: rep)
    try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: "\(out)/\(name).png"))
    print(name, rep.pixelsWide, rep.pixelsHigh, win.backingScaleFactor)
    win.orderOut(nil)
}

@MainActor
func run() {
    let s = AppState.shared
    s.sources = [AudioSource(id: "", name: "All system audio")]
    s.sourceID = ""
    s.includeMic = false
    s.language = "en"
    s.title = "Weekly sync"
    UserDefaults.standard.set("transcribe", forKey: "menuTab")

    // Menu, Transcribe tab, before start
    render(MenuView(), width: 340, height: nil, "menu-idle")
    render(Image(systemName: "waveform").font(.system(size: 15)).foregroundStyle(.black), width: 22, height: 22, "icon-idle")
    render(Image(systemName: "waveform.circle.fill").font(.system(size: 15)).foregroundStyle(.black), width: 22, height: 22, "icon-rec")
    render(Image(systemName: "speaker.wave.2.fill").font(.system(size: 15)).foregroundStyle(.black), width: 22, height: 22, "icon-play")

    // Recording: one menu frame per second of the timer
    s.isRecording = true
    s.status = "Transcribing All system audio"
    for k in 0...12 {
        s.startedAt = Date().addingTimeInterval(-Double(k) - 0.3)
        render(MenuView(), width: 340, height: nil, String(format: "menu-rec-%02d", k))
    }

    // Live Transcript window: real server events through the app's own reducer
    let data = try! Data(contentsOf: URL(fileURLWithPath: eventsPath))
    let events = try! JSONSerialization.jsonObject(with: data) as! [[String: Any]]
    var n = 0
    var log: [[String: Any]] = []
    render(TranscriptView().frame(width: 460, height: 250), width: 460, height: 250, String(format: "transcript-%02d", n)); log.append(["t": 0, "n": n]); n += 1
    var last = ""
    for e in events where (e["type"] as? String) != "ready" {
        s.handle(e)
        let sig = "\(s.lines.map(\.text))|\(s.partial)"
        if sig == last { continue }
        last = sig
        render(TranscriptView().frame(width: 460, height: 250), width: 460, height: 250, String(format: "transcript-%02d", n))
        log.append(["t": e["t"] as? Double ?? 0, "n": n]); n += 1
    }
    try! JSONSerialization.data(withJSONObject: log).write(to: URL(fileURLWithPath: "\(out)/transcript-log.json"))

    // Read aloud tab: the selected transcript sentence, loading then playing
    s.isRecording = false
    s.startedAt = nil
    s.status = "Saved: 2026-12-01 Weekly sync.md"
    render(MenuView(), width: 340, height: nil, "menu-saved")
    UserDefaults.standard.set("read", forKey: "menuTab")
    let sp = Speaker.shared
    sp.sentences = ["Can somebody read the notes back to me later?"]
    sp.index = 0
    sp.notice = "Reading the selected text from TextEdit"
    sp.state = .loading
    render(MenuView(), width: 340, height: nil, "menu-read-loading")
    sp.state = .playing
    render(MenuView(), width: 340, height: nil, "menu-read-playing")
    exit(0)
}

DispatchQueue.main.async { MainActor.assumeIsolated { run() } }
app.run()
