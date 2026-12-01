import AppKit
import ApplicationServices
import Foundation

struct AudioSource: Hashable, Identifiable {
    let id: String          // bundle id, or "" for all system audio
    let name: String
    var bundleID: String? { id.isEmpty ? nil : id }
}

struct Line: Identifiable {
    let id = UUID()
    let speaker: String
    let start: Double
    var text: String
}

/// Known meeting apps, listed first when running.
private let meetingApps: [String: String] = [
    "com.microsoft.teams2": "Microsoft Teams",
    "com.microsoft.teams": "Microsoft Teams (classic)",
    "us.zoom.xos": "Zoom",
    "Cisco-Systems.Spark": "Webex",
    "com.tinyspeck.slackmacgap": "Slack",
    "com.apple.FaceTime": "FaceTime",
    "com.google.Chrome": "Google Chrome",
    "company.thebrowser.Browser": "Arc",
    "com.apple.Safari": "Safari",
    "com.microsoft.edgemac": "Microsoft Edge",
    "org.mozilla.firefox": "Firefox",
    "com.hnc.Discord": "Discord",
]

let languages: [(code: String, name: String)] = [
    ("", "Auto-detect"), ("en", "English"), ("de", "Deutsch"), ("fr", "Français"),
    ("es", "Español"), ("it", "Italiano"), ("nl", "Nederlands"), ("pl", "Polski"),
]

@MainActor
final class AppState: ObservableObject {
    @Published var sources: [AudioSource] = []
    @Published var sourceID: String = ""
    @Published var includeMic = UserDefaults.standard.object(forKey: "includeMic") as? Bool ?? true {
        didSet { UserDefaults.standard.set(includeMic, forKey: "includeMic") }
    }
    @Published var language = UserDefaults.standard.string(forKey: "language") ?? "" {
        didSet { UserDefaults.standard.set(language, forKey: "language") }
    }
    @Published var keywords = UserDefaults.standard.string(forKey: "keywords") ?? "" {
        didSet { UserDefaults.standard.set(keywords, forKey: "keywords") }
    }
    @Published var title = ""
    @Published var isRecording = false
    @Published var isStarting = false
    @Published var status = "Idle"
    @Published var lines: [Line] = []
    @Published var partial: [String: String] = [:]
    @Published var transcriptFile: String?
    @Published var startedAt: Date?

    // Diagnostics
    @Published var diag: [String: ChannelStats.Snapshot] = [:]
    @Published var diagPeak: [String: Float] = [:]
    @Published var screenPermission = Permissions.screenRecording
    @Published var micPermission = Permissions.microphone
    @Published var serverStatus = "not checked"

    let server = ServerManager(port: Int(ProcessInfo.processInfo.environment["ODUO_PORT"] ?? ProcessInfo.processInfo.environment["WHISTLE_PORT"] ?? "") ?? defaultPort)
    private var system: SystemAudioCapture?
    private var mic: MicCapture?
    private var channels: [Channel] = []
    private var diagTimer: Timer?
    private var silentSeconds: [String: Int] = [:]

    init() {
        let info = Bundle.main.infoDictionary
        dlog("==== Oduo launched (version \(info?["CFBundleVersion"] ?? "?"), macOS \(ProcessInfo.processInfo.operatingSystemVersionString)) ====")
        dlog("bundle: \(Bundle.main.bundlePath), root: \(server.root), port: \(server.port)")
        refreshSources()
        Task { await launchServer() }
    }

    /// Starts the local server at app launch, off the main thread, so the extension and the
    /// first read-aloud do not wait for it.
    private func launchServer() async {
        await checkHealth()
        guard serverStatus.hasPrefix("not running") else { return }
        serverStatus = "starting\u{2026}"
        do {
            try await server.ensureRunning()
            dlog("server started at launch", "server")
        } catch {
            dlog("server did not start at launch: \(error.localizedDescription)", "server")
        }
        await checkHealth()
    }

    func checkHealth() async {
        screenPermission = Permissions.screenRecording
        micPermission = Permissions.microphone
        switch await server.health() {
        case .whistle: serverStatus = "running on port \(server.port)" + (server.owned ? " (started by app)" : "")
        case .down: serverStatus = "not running"
        case .foreign(let w): serverStatus = "PORT \(server.port) TAKEN by another program: \(w.prefix(50))"
        }
        dlog("check: screen=\(screenPermission) mic=\(micPermission) server=\(serverStatus)")
    }

    private func startDiagnostics() {
        diagTimer?.invalidate()
        silentSeconds = [:]
        diagTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tickDiagnostics() }
        }
    }

    private func tickDiagnostics() {
        var tick = 0
        for ch in channels {
            let snap = ch.stats.take()
            let prev = diag[ch.speaker]
            diag[ch.speaker] = snap
            diagPeak[ch.speaker] = snap.peak
            tick = Int(Date().timeIntervalSince1970)
            // Warn once in the log if a channel is getting no audio / silence.
            let newSamples = snap.samples - (prev?.samples ?? 0)
            if newSamples == 0 || snap.peak < 0.0005 {
                silentSeconds[ch.speaker, default: 0] += 1
                if silentSeconds[ch.speaker] == 10 {
                    dlog(newSamples == 0 ? "WARNING: no audio buffers for 10 s" : "WARNING: only silence for 10 s", ch.speaker)
                }
            } else {
                silentSeconds[ch.speaker] = 0
            }
        }
        if tick % 10 == 0 {
            for (k, v) in diag {
                dlog("stats: buffers=\(v.buffers) samples=\(v.samples) peak=\(dbfs(diagPeak[k] ?? 0)) sent=\(v.bytesSent)B msgs=\(v.messages) finals=\(v.finals) connected=\(v.connected) err=\(v.lastError ?? "-")", k)
            }
        }
    }

    func diagnosticsText() -> String {
        var out = ["Oduo diagnostics \(Date())",
                   "Accessibility: \(AXIsProcessTrusted() ? "granted" : "NOT granted")",
                   "Screen & System Audio Recording: \(screenPermission ? "granted" : "NOT granted")",
                   "Microphone: \(micPermission)",
                   "Server: \(serverStatus)",
                   "Source: \(sourceName) [\(sourceID.isEmpty ? "all" : sourceID)]",
                   "Status: \(status)"]
        for (k, v) in diag.sorted(by: { $0.key < $1.key }) {
            out.append("\(k): format=\(v.inputFormat ?? "-") buffers=\(v.buffers) samples=\(v.samples) level=\(dbfs(diagPeak[k] ?? 0)) sent=\(v.bytesSent)B sendErrors=\(v.sendErrors) msgs=\(v.messages) finals=\(v.finals) connected=\(v.connected) lastError=\(v.lastError ?? "-")")
        }
        return out.joined(separator: "\n")
    }

    func refreshSources() {
        var found: [AudioSource] = [AudioSource(id: "", name: "All system audio")]
        var others: [AudioSource] = []
        for app in NSWorkspace.shared.runningApplications where app.activationPolicy == .regular {
            guard let id = app.bundleIdentifier, id != Bundle.main.bundleIdentifier else { continue }
            if let name = meetingApps[id] {
                found.append(AudioSource(id: id, name: name))
            } else {
                others.append(AudioSource(id: id, name: app.localizedName ?? id))
            }
        }
        sources = found + others.sorted { $0.name < $1.name }
        if !sources.contains(where: { $0.id == sourceID }) {
            // Prefer Teams if it is running.
            sourceID = sources.first(where: { $0.id.hasPrefix("com.microsoft.teams") })?.id ?? ""
        }
    }

    var sourceName: String { sources.first { $0.id == sourceID }?.name ?? "System audio" }

    func toggle() {
        if isRecording { stop() } else { Task { await start() } }
    }

    func start() async {
        guard !isRecording, !isStarting else { return }
        isStarting = true
        defer { isStarting = false }
        status = "Starting transcription engine…"
        dlog("START: source=\(sourceName) [\(sourceID)] mic=\(includeMic) lang=\(language.isEmpty ? "auto" : language)")
        do {
            try await server.ensureRunning()
        } catch {
            dlog("server not available: \(error.localizedDescription)")
            status = error.localizedDescription
            oduoAnnounce("Transcription could not start. \(error.localizedDescription)", priority: .high)
            await checkHealth()
            return
        }
        await checkHealth()

        let meeting = UUID().uuidString
        let name = title.trimmingCharacters(in: .whitespaces).isEmpty
            ? (sourceID.isEmpty ? "Meeting" : "\(sourceName) call") : title
        lines = []; partial = [:]; transcriptFile = nil

        func makeChannel(_ speaker: String) -> Channel {
            let ch = Channel(speaker: speaker)
            ch.onEvent = { [weak self] d in Task { @MainActor in self?.handle(d) } }
            ch.connect(port: server.port, meeting: meeting, title: name, language: language, keywords: keywords)
            return ch
        }

        // Others: meeting app / system audio.
        let othersCh = makeChannel("Others")
        let sys = SystemAudioCapture()
        sys.stats = othersCh.stats
        sys.onSamples = { othersCh.append($0) }
        sys.onError = { [weak self] e in Task { @MainActor in
            let msg = "Audio capture stopped: \(e.localizedDescription)"
            self?.stop()
            self?.status = msg
            oduoAnnounce(msg, priority: .high) } }
        do {
            try await sys.start(bundleID: sourceID.isEmpty ? nil : sourceID)
        } catch {
            dlog("system audio capture failed: \(error)")
            othersCh.stop()
            status = "Can't capture \(sourceName): \(error.localizedDescription)\n"
                + "Allow Oduo in System Settings → Privacy & Security → Screen & System Audio Recording."
            oduoAnnounce("Transcription could not start. \(status)", priority: .high)
            return
        }
        system = sys
        channels = [othersCh]

        // Me: microphone.
        if includeMic {
            if await MicCapture.requestAccess() {
                let meCh = makeChannel("Me")
                let m = MicCapture()
                m.stats = meCh.stats
                m.onSamples = { meCh.append($0) }
                do {
                    try m.start(); mic = m; channels.append(meCh)
                } catch {
                    dlog("mic start failed: \(error)")
                    meCh.stop()
                    status = "Microphone failed: \(error.localizedDescription)"
                    oduoAnnounce(status, priority: .high)
                }
            } else {
                status = "Microphone access denied, only transcribing \(sourceName)"
                oduoAnnounce(status, priority: .high)
            }
            micPermission = Permissions.microphone
        }

        isRecording = true
        startedAt = Date()
        diag = [:]; diagPeak = [:]
        startDiagnostics()
        dlog("recording with channels: \(channels.map(\.speaker))")
        if status.hasPrefix("Starting") { status = "Transcribing \(sourceName)\(mic != nil ? " + mic" : "")" }
        oduoAnnounce("Transcription started. \(status)")
    }

    func stop() {
        guard isRecording else { return }
        dlog("STOP\n" + diagnosticsText())
        diagTimer?.invalidate(); diagTimer = nil
        isRecording = false
        startedAt = nil
        mic?.stop(); mic = nil
        let sys = system; system = nil
        Task { await sys?.stop() }
        channels.forEach { $0.stop() }
        channels = []
        status = transcriptFile.map { "Saved: \(($0 as NSString).lastPathComponent)" } ?? "Stopped"
        oduoAnnounce("Transcription stopped. \(status)")
    }

    private func handle(_ d: [String: Any]) {
        let speaker = d["speaker"] as? String ?? ""
        switch d["type"] as? String {
        case "ready":
            transcriptFile = d["file"] as? String
        case "final":
            let text = d["text"] as? String ?? ""
            let start = d["start"] as? Double ?? 0
            // The server decides paragraphs with the same rule as the saved file
            // (speaker change, pause over 2 s, long paragraph).
            let newLine = d["new_line"] as? Bool ?? true
            if !newLine, let i = lines.indices.last, lines[i].speaker == speaker {
                lines[i].text += " " + text
            } else {
                lines.append(Line(speaker: speaker, start: start, text: text))
            }
        case "partial":
            partial[speaker] = d["pending"] as? String ?? ""
        case "error":
            status = "Engine error: \(d["message"] as? String ?? "")"
            oduoAnnounce(status, priority: .high)
        case "dropped":
            partial[speaker] = ""
        case "closed":
            partial[speaker] = nil
            if isRecording {
                status = "\(speaker) connection closed: \(d["message"] as? String ?? "")"
                oduoAnnounce(status, priority: .high)
            }
        default: break
        }
    }

    func openTranscriptFolder() {
        let dir = transcriptFile.map { URL(fileURLWithPath: $0).deletingLastPathComponent() }
            ?? URL(fileURLWithPath: NSHomeDirectory() + "/Documents/Oduo Transcripts")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        if let f = transcriptFile { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: f)]) }
        else { NSWorkspace.shared.open(dir) }
    }

    func copyTranscript() {
        let text = lines.map { "[\(formatTime($0.start))] \($0.speaker): \($0.text)" }.joined(separator: "\n\n")
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    func shutdown() {
        stop()
        server.stopIfOwned()
    }
}

func formatTime(_ s: Double) -> String {
    let t = max(0, Int(s))
    return t >= 3600 ? String(format: "%d:%02d:%02d", t / 3600, t / 60 % 60, t % 60)
                     : String(format: "%02d:%02d", t / 60, t % 60)
}
