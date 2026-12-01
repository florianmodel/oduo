import AppKit
import ApplicationServices
import AVFoundation
import Carbon.HIToolbox
import NaturalLanguage

// Read-aloud (text to speech). Talks to ws://127.0.0.1:<port>/speak on the local Oduo server,
// plays the returned WAV files with AVAudioPlayer. No microphone or screen permission is involved.

enum SpeakState: Equatable {
    case idle, loading, playing, paused, error
}

let speakVoices: [(id: String, name: String)] = (1...5).map { ("F\($0)", "Female \($0)") }
    + (1...5).map { ("M\($0)", "Male \($0)") }
let speakSpeeds: [Double] = [0.75, 1.0, 1.25, 1.5, 1.75, 2.0]
private let speakLanguages: Set<String> = ["ar", "bg", "cs", "da", "de", "el", "en", "es", "et", "fi", "fr", "hi",
    "hr", "hu", "id", "it", "ja", "ko", "lt", "lv", "nl", "pl", "pt", "ro", "ru", "sk", "sl", "sv", "tr", "uk", "vi"]

// MARK: - Text helpers

/// Spoken by VoiceOver. Medium for routine status, high only for errors.
func oduoAnnounce(_ text: String, priority: NSAccessibilityPriorityLevel = .medium) {
    NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested,
                         userInfo: [.announcement: text, .priority: priority.rawValue])
}

enum SpeakText {
    /// Contract language code for the text, or "na" when unknown.
    static func detectLanguage(_ text: String) -> String {
        let r = NLLanguageRecognizer()
        r.processString(String(text.prefix(2000)))
        guard let (lang, conf) = r.languageHypotheses(withMaximum: 1).first, conf >= 0.5,
              speakLanguages.contains(lang.rawValue) else { return "na" }
        return lang.rawValue
    }

    /// Sentences via NLTokenizer; fragments under 20 characters are merged into the next one.
    static func sentences(_ text: String, minLength: Int = 20, maxLength: Int = 1500) -> [String] {
        let tok = NLTokenizer(unit: .sentence)
        tok.string = text
        var raw: [String] = []
        tok.enumerateTokens(in: text.startIndex..<text.endIndex) { range, _ in
            let s = text[range].trimmingCharacters(in: .whitespacesAndNewlines)
            if s.contains(where: { $0.isLetter || $0.isNumber }) { raw.append(s) }
            return true
        }
        var merged: [String] = []
        var buf = ""
        for s in raw {
            buf = buf.isEmpty ? s : buf + " " + s
            if buf.count >= minLength { merged.append(buf); buf = "" }
        }
        if !buf.isEmpty {
            if merged.isEmpty { merged.append(buf) } else { merged[merged.count - 1] += " " + buf }
        }
        // The server rejects more than 2000 characters per request.
        return merged.flatMap { s -> [String] in
            guard s.count > maxLength else { return [s] }
            var out: [String] = [], cur = ""
            for w in s.split(separator: " ", omittingEmptySubsequences: true) {
                if cur.count + w.count + 1 > maxLength, !cur.isEmpty { out.append(cur); cur = "" }
                cur += (cur.isEmpty ? "" : " ") + w
            }
            if !cur.isEmpty { out.append(cur) }
            return out
        }
    }
}

// MARK: - Speaker

@MainActor
final class Speaker: ObservableObject {
    static let shared = Speaker()

    @Published private(set) var state: SpeakState = .idle
    @Published private(set) var sentences: [String] = []
    @Published private(set) var index = 0
    @Published private(set) var errorMessage: String?
    /// Informational line (what is being read, or why the clipboard was used).
    @Published private(set) var notice: String?
    @Published private(set) var needsAccessibility = false
    /// nil until registration was attempted; false when ⌥Esc could not be registered.
    @Published private(set) var hotkeyRegistered: Bool?

    func setHotkeyRegistered(_ ok: Bool) {
        hotkeyRegistered = ok
        if !ok { announce("The Option-Escape shortcut is not available. Use the buttons in the Oduo menu instead.") }
    }

    @Published var speed: Double = {
        let v = UserDefaults.standard.double(forKey: "speakSpeed")
        return v == 0 ? 1.0 : min(2.0, max(0.75, v))
    }() {
        didSet {
            UserDefaults.standard.set(speed, forKey: "speakSpeed")
            if speed != oldValue { settingsChanged() }
        }
    }
    @Published var voice: String = {
        let v = UserDefaults.standard.string(forKey: "speakVoice") ?? "F1"
        return speakVoices.contains { $0.id == v } ? v : "F1"
    }() {
        didSet {
            UserDefaults.standard.set(voice, forKey: "speakVoice")
            if voice != oldValue { settingsChanged() }
        }
    }

    var isActive: Bool { !sentences.isEmpty }
    var currentSentence: String { sentences.indices.contains(index) ? sentences[index] : "" }

    private var language = "na"
    private var epoch = 0                       // bumped on every new read / flush; stale replies are ignored
    private var cache: [Int: Data] = [:]
    private var requested: Set<Int> = []
    private var player: AVAudioPlayer?
    private let playerDelegate = PlayerDelegate()
    private var socket: URLSessionWebSocketTask?
    private var gotReady = false
    private var expectBinary = false
    private var expectedKey: (epoch: Int, idx: Int)?
    private let prefetch = 2

    private init() {
        playerDelegate.onFinish = { [weak self] p in
            Task { @MainActor in
                guard let self, self.player === p else { return }
                self.advance()
            }
        }
    }

    // MARK: Entry points

    /// `lead` is spoken first when this is a fallback from reading the selection.
    func readClipboard(notice: String? = nil, lead: String? = nil) {
        guard let text = NSPasteboard.general.string(forType: .string),
              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            fail(lead == nil
                 ? "The clipboard has no text. Copy some text first, then try again."
                 : "Nothing is selected and the clipboard has no text. Select or copy some text, then try again.")
            return
        }
        read(text, notice: notice ?? "Reading the clipboard", lead: lead)
    }

    func readSelectionOrClipboard() {
        switch SelectionReader.selectedText() {
        case .text(let t):
            needsAccessibility = false
            read(t, notice: "Reading the selected text")
        case .notTrusted:
            needsAccessibility = true
            let msg = "Oduo can't see selected text yet. Allow it under Accessibility in System Settings. Reading the clipboard instead."
            readClipboard(notice: msg, lead: msg)
        case .none:
            needsAccessibility = false
            readClipboard(notice: "Nothing selected \u{2014} reading the clipboard", lead: "Nothing selected. Reading the clipboard.")
        }
    }

    /// Global hotkey: pause when playing or loading; otherwise read the selection (or resume if it is the same text).
    func hotkeyPressed() {
        switch state {
        case .playing, .loading: pause()
        case .paused:
            if case .text(let t) = SelectionReader.selectedText(), t != sentences.joined(separator: " ") {
                readSelectionOrClipboard()
            } else { play() }
        default: readSelectionOrClipboard()
        }
    }

    func read(_ text: String, notice: String? = nil, lead: String? = nil) {
        stopInternal()
        let parts = SpeakText.sentences(text)
        guard !parts.isEmpty else { fail("There is no readable text in that selection."); return }
        sentences = parts
        index = 0
        language = SpeakText.detectLanguage(text)
        self.notice = notice
        errorMessage = nil
        state = .loading
        epoch += 1
        let e = epoch
        dlog("read: \(parts.count) sentences, lang=\(language), voice=\(voice), speed=\(speed)", "speak")
        let count = "Reading \(parts.count) \(parts.count == 1 ? "sentence" : "sentences")"
        announce(lead.map { "\($0) \(count)" } ?? count)
        Task { await connectAndRequest(epoch: e) }
    }

    // MARK: Controls

    func play() {
        switch state {
        case .paused:
            if let p = player { p.play(); state = .playing } else { state = .loading; startCurrent(); ensure() }
        case .error where isActive:
            errorMessage = nil
            state = .loading
            epoch += 1
            let e = epoch
            cache.removeAll(); requested.removeAll()
            Task { await connectAndRequest(epoch: e) }
        default: break
        }
    }

    func pause() {
        switch state {
        case .playing: player?.pause(); state = .paused
        case .loading: state = .paused
        default: break
        }
    }

    func togglePlayPause() {
        if state == .playing || state == .loading { pause() } else { play() }
    }

    func next() { jump(to: index + 1) }
    func previous() { jump(to: index - 1) }

    func stop() {
        guard isActive || state != .idle else { return }
        stopInternal()
        announce("Stopped reading")
    }

    private func stopInternal() {
        epoch += 1
        player?.stop(); player = nil
        sendJSON(["type": "cancel"])
        cache.removeAll(); requested.removeAll()
        sentences = []; index = 0
        errorMessage = nil; notice = nil
        state = .idle
    }

    private func jump(to i: Int) {
        guard isActive, sentences.indices.contains(i) else { return }
        player?.stop(); player = nil
        index = i
        errorMessage = nil
        if state == .error { state = .loading }
        prune()
        startCurrent()
        ensure()
    }

    private func settingsChanged() {
        guard isActive, state != .error else { return }
        // Apply from the next requested sentence: drop everything prefetched with the old settings.
        epoch += 1
        sendJSON(["type": "cancel"])
        cache.removeAll(); requested.removeAll()
        ensure()
    }

    // MARK: Playback

    private func advance() {
        player = nil
        if index + 1 < sentences.count {
            index += 1
            prune()
            startCurrent()
            ensure()
        } else {
            stopInternal()
            announce("Finished reading")
        }
    }

    private func startCurrent() {
        player = nil
        if state == .paused { return }
        guard let data = cache[index] else { state = .loading; return }
        do {
            let p = try AVAudioPlayer(data: data)
            p.delegate = playerDelegate
            p.prepareToPlay()
            p.play()
            player = p
            state = .playing
        } catch {
            fail("Couldn't play the audio: \(error.localizedDescription)")
        }
    }

    // MARK: Requests

    private func ensure() {
        guard isActive else { return }
        for i in index...min(sentences.count - 1, index + prefetch) where !requested.contains(i) {
            if i == index, player != nil { continue }   // already playing the flushed sentence
            requested.insert(i)
            sendJSON(["type": "synth", "id": "\(epoch)-\(i)", "text": sentences[i],
                      "lang": language, "voice": voice, "speed": speed])
        }
    }

    private func prune() {
        for k in Array(cache.keys) where k < index - 1 || k > index + prefetch + 1 { cache[k] = nil }
        requested = requested.filter { $0 >= index - 1 && $0 <= index + prefetch + 1 }
    }

    private func connectAndRequest(epoch e: Int) async {
        let server = AppState.shared.server
        let prior = notice
        if await server.health() != .whistle, e == epoch { notice = "Starting the read-aloud engine\u{2026}" }
        do {
            try await server.ensureRunning()
        } catch {
            if e == epoch { fail(error.localizedDescription) }
            return
        }
        guard e == epoch else { return }
        if notice == "Starting the read-aloud engine\u{2026}" { notice = prior }
        if socket == nil { connect() }
        if state != .paused { state = cache[index] == nil ? .loading : state }
        ensure()
    }

    private func connect() {
        let port = AppState.shared.server.port
        let t = URLSession.shared.webSocketTask(with: URL(string: "ws://127.0.0.1:\(port)/speak")!)
        t.maximumMessageSize = 1 << 26
        socket = t
        gotReady = false; expectBinary = false; expectedKey = nil
        t.resume()
        dlog("connecting ws /speak on \(port)", "speak")
        Task { await receiveLoop(t) }
    }

    private func sendJSON(_ obj: [String: Any]) {
        guard let t = socket, let data = try? JSONSerialization.data(withJSONObject: obj),
              let s = String(data: data, encoding: .utf8) else { return }
        t.send(.string(s)) { [weak self] error in
            guard let error else { return }
            Task { @MainActor in self?.connectionLost(t, error) }
        }
    }

    private func receiveLoop(_ t: URLSessionWebSocketTask) async {
        while true {
            do {
                let msg = try await t.receive()
                guard socket === t else { return }
                handle(msg)
            } catch {
                connectionLost(t, error)
                return
            }
        }
    }

    private func handle(_ msg: URLSessionWebSocketTask.Message) {
        switch msg {
        case .string(let s):
            guard let d = try? JSONSerialization.jsonObject(with: Data(s.utf8)) as? [String: Any] else { return }
            switch d["type"] as? String {
            case "ready": gotReady = true
            case "audio":
                expectBinary = true
                expectedKey = Self.parseID(d["id"] as? String)
            case "error":
                let m = d["message"] as? String ?? "unknown error"
                dlog("server error: \(m)", "speak")
                if let key = Self.parseID(d["id"] as? String), key.epoch != epoch { return }
                if isActive { fail("The read-aloud engine reported a problem: \(m)") }
            default: break
            }
        case .data(let data):
            let key = expectedKey
            let wanted = expectBinary
            expectBinary = false; expectedKey = nil
            guard wanted, let key, key.epoch == epoch, requested.contains(key.idx) else { return }
            cache[key.idx] = data
            if key.idx == index, player == nil, state == .loading { startCurrent() }
        @unknown default: break
        }
    }

    private static func parseID(_ id: String?) -> (epoch: Int, idx: Int)? {
        guard let id else { return nil }
        let p = id.split(separator: "-")
        guard p.count == 2, let e = Int(p[0]), let i = Int(p[1]) else { return nil }
        return (e, i)
    }

    private func connectionLost(_ t: URLSessionWebSocketTask, _ error: Error) {
        guard socket === t else { return }
        socket = nil
        dlog("connection lost: \(error.localizedDescription) (ready=\(gotReady))", "speak")
        requested.removeAll()
        guard isActive, state != .error else { return }
        let port = AppState.shared.server.port
        fail(gotReady
             ? "The connection to the read-aloud engine was lost. Press play to try again."
             : "Couldn't reach the read-aloud engine on port \(port). If the Oduo server was started earlier (login item or run_server.sh), restart it so it includes read-aloud, then press play.")
    }

    private func fail(_ message: String) {
        player?.stop(); player = nil
        errorMessage = message
        state = .error
        announce("Read aloud problem. \(message)", priority: .high)
    }

    func announce(_ text: String, priority: NSAccessibilityPriorityLevel = .medium) {
        oduoAnnounce(text, priority: priority)
    }

    func openAccessibilitySettings() {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!)
    }
}

private final class PlayerDelegate: NSObject, AVAudioPlayerDelegate {
    var onFinish: ((AVAudioPlayer) -> Void)?
    func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) { onFinish?(player) }
}

// MARK: - Selected text (Accessibility API)

enum SelectionReader {
    enum Result { case text(String), notTrusted, none }

    private static var lastOtherApp: NSRunningApplication?

    static func startTracking() {
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { n in
            if let app = n.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
               app.processIdentifier != getpid() { lastOtherApp = app }
        }
    }

    /// Reads AXSelectedText of the focused element. Never simulates keypresses.
    static func selectedText() -> Result {
        guard AXIsProcessTrusted() else { return .notTrusted }
        var candidates: [AXUIElement] = []
        func focused(of el: AXUIElement) -> AXUIElement? {
            var v: CFTypeRef?
            guard AXUIElementCopyAttributeValue(el, kAXFocusedUIElementAttribute as CFString, &v) == .success,
                  let v else { return nil }
            return (v as! AXUIElement)
        }
        if let f = focused(of: AXUIElementCreateSystemWide()) { candidates.append(f) }
        let other = NSWorkspace.shared.frontmostApplication.flatMap { $0.processIdentifier != getpid() ? $0 : nil }
            ?? lastOtherApp
        if let other, let f = focused(of: AXUIElementCreateApplication(other.processIdentifier)) { candidates.append(f) }
        for el in candidates {
            var pid: pid_t = 0
            AXUIElementGetPid(el, &pid)
            if pid == getpid() { continue }
            var v: CFTypeRef?
            if AXUIElementCopyAttributeValue(el, kAXSelectedTextAttribute as CFString, &v) == .success,
               let s = v as? String, !s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return .text(s)
            }
        }
        return .none
    }
}

// MARK: - macOS Services ("Read Aloud with Oduo") and global hotkey (Option-Escape)

final class ServicesProvider: NSObject {
    /// NSMessage "readAloud" in the Info.plist NSServices entry.
    @objc func readAloud(_ pboard: NSPasteboard, userData: String,
                         error: AutoreleasingUnsafeMutablePointer<NSString>) {
        guard let text = pboard.string(forType: .string),
              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            error.pointee = "No text was selected." as NSString
            return
        }
        DispatchQueue.main.async { MainActor.assumeIsolated { Speaker.shared.read(text, notice: "Reading the selected text") } }
    }
}

enum GlobalHotkey {
    private static var ref: EventHotKeyRef?

    @discardableResult
    static func register() -> Bool {
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, _, _ in
            DispatchQueue.main.async { MainActor.assumeIsolated { Speaker.shared.hotkeyPressed() } }
            return noErr
        }, 1, &spec, nil, nil)
        let id = EventHotKeyID(signature: OSType(0x4F445552), id: 1)   // 'ODUR'
        let status = RegisterEventHotKey(UInt32(kVK_Escape), UInt32(optionKey), id,
                                         GetApplicationEventTarget(), 0, &ref)
        dlog(status == noErr ? "hotkey Option-Escape registered" : "hotkey Option-Escape registration failed: \(status)", "speak")
        return status == noErr
    }
}
