import SwiftUI

@main
struct OduoApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate
    @StateObject private var state = AppState.shared

    var body: some Scene {
        MenuBarExtra {
            MenuView().environmentObject(state)
        } label: {
            MenuBarLabel(state: state, speaker: Speaker.shared)
        }
        .menuBarExtraStyle(.window)

        Window("Live Transcript", id: "transcript") {
            TranscriptView().environmentObject(state)
        }
        .defaultSize(width: 460, height: 620)
    }
}

/// Menu bar icon. State is shown by glyph and also named for assistive technology and the tooltip.
struct MenuBarLabel: View {
    @ObservedObject var state: AppState
    @ObservedObject var speaker: Speaker

    private var parts: [String] {
        var p: [String] = []
        if state.isRecording { p.append("recording") }
        switch speaker.state {
        case .loading: p.append("loading the voice")
        case .playing: p.append("reading aloud")
        case .paused: p.append("reading paused")
        case .error: p.append("read aloud problem")
        case .idle: break
        }
        return p
    }

    private var symbol: String {
        switch speaker.state {
        case .error: return "exclamationmark.triangle.fill"
        case .loading: return "ellipsis.circle"
        case .playing: return "speaker.wave.2.fill"
        case .paused: return "pause.circle.fill"
        case .idle: return state.isRecording ? "waveform.circle.fill" : "waveform"
        }
    }

    var body: some View {
        let name = parts.isEmpty ? "Oduo" : "Oduo \u{2014} " + parts.joined(separator: ", ")
        Image(systemName: symbol)
            .accessibilityLabel(name)
            .help(name)
    }
}

extension AppState {
    static let shared = AppState()
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    private let services = ServicesProvider()

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.servicesProvider = services
        NSUpdateDynamicServices()
        SelectionReader.startTracking()
        let ok = GlobalHotkey.register()
        MainActor.assumeIsolated { Speaker.shared.setHotkeyRegistered(ok) }
    }

    func applicationWillTerminate(_ notification: Notification) {
        MainActor.assumeIsolated { AppState.shared.shutdown() }
    }
}

struct MenuView: View {
    @EnvironmentObject var state: AppState
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Image(systemName: "waveform").foregroundStyle(.tint)
                Text("Oduo").font(.headline)
                Spacer()
                if let started = state.startedAt {
                    Image(systemName: "record.circle.fill").foregroundStyle(.red).accessibilityHidden(true)
                    Text(started, style: .timer).monospacedDigit()
                        .accessibilityLabel("Recording time")
                }
            }

            Text("Transcribe").font(.headline).accessibilityAddTraits(.isHeader)

            Form {
                Picker("Meeting app", selection: $state.sourceID) {
                    ForEach(state.sources) { Text($0.name).tag($0.id) }
                }
                Toggle("Include my microphone (\"Me\")", isOn: $state.includeMic)
                Picker("Transcription language", selection: $state.language) {
                    ForEach(languages, id: \.code) { Text($0.name).tag($0.code) }
                }
                TextField("Title", text: $state.title, prompt: Text("e.g. Weekly sync"))
                TextField("Keywords", text: $state.keywords, prompt: Text("names, jargon, comma-separated"))
            }
            .disabled(state.isRecording || state.isStarting)
            .formStyle(.columns)

            Button {
                state.toggle()
                if !state.isRecording { openWindow(id: "transcript") }
            } label: {
                HStack {
                    if state.isStarting { ProgressView().controlSize(.small) }
                    Text(state.isRecording ? "Stop transcribing" : "Start transcribing")
                        .frame(maxWidth: .infinity)
                }
            }
            .controlSize(.large)
            .buttonStyle(.borderedProminent)
            .tint(state.isRecording ? .red : .accentColor)
            .keyboardShortcut(.defaultAction)
            .disabled(state.isStarting)

            Text(state.status).font(.callout)
                .fixedSize(horizontal: false, vertical: true)

            Divider()
            SpeakerSection()

            Divider()
            DiagnosticsView()

            Divider()
            HStack {
                Button("Live transcript") { openWindow(id: "transcript"); NSApp.activate(ignoringOtherApps: true) }
                Button("Transcripts folder") { state.openTranscriptFolder() }
                Spacer()
                Button("Quit") { NSApp.terminate(nil) }
            }
            .buttonStyle(.link)
            .font(.callout)
        }
        .padding(14)
        .frame(width: 360)
        .onAppear { if !state.isRecording { state.refreshSources() } }
    }
}

private struct BottomOffsetKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = nextValue() }
}

struct TranscriptView: View {
    @EnvironmentObject var state: AppState
    @State private var atBottom = true

    var body: some View {
        VStack(spacing: 0) {
            GeometryReader { outer in
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 12) {
                        if state.lines.isEmpty && state.partial.values.allSatisfy(\.isEmpty) {
                            Text(state.isRecording ? "Listening…" : "Start transcribing from the menu bar.")
                                .padding(.top, 40)
                                .frame(maxWidth: .infinity)
                        }
                        ForEach(state.lines) { line in
                            LineView(speaker: line.speaker, time: formatTime(line.start), text: line.text)
                        }
                        ForEach(state.partial.sorted(by: { $0.key < $1.key }).filter { !$0.value.isEmpty }, id: \.key) {
                            LineView(speaker: $0.key, time: "…", text: $0.value, pending: true)
                        }
                        Color.clear.frame(height: 1).id("bottom")
                            .background(GeometryReader { g in
                                Color.clear.preference(key: BottomOffsetKey.self,
                                                       value: g.frame(in: .named("transcriptScroll")).maxY)
                            })
                    }
                    .padding(16)
                }
                .coordinateSpace(name: "transcriptScroll")
                .onPreferenceChange(BottomOffsetKey.self) { atBottom = $0 <= outer.size.height + 40 }
                // Follow new text only when the reader is already at the bottom.
                .onChange(of: state.lines.count) { if atBottom { proxy.scrollTo("bottom") } }
                .onChange(of: state.partial) { if atBottom { proxy.scrollTo("bottom") } }
                .overlay(alignment: .bottom) {
                    if !atBottom {
                        Button("Jump to latest") { proxy.scrollTo("bottom"); atBottom = true }
                            .buttonStyle(.borderedProminent).padding(8)
                    }
                }
            }
            }
            Divider()
            HStack {
                Text(state.status).font(.callout).fixedSize(horizontal: false, vertical: true)
                Spacer()
                Button("Copy") { state.copyTranscript() }.disabled(state.lines.isEmpty)
                Button("Show file") { state.openTranscriptFolder() }
                Button(state.isRecording ? "Stop" : "Start") { state.toggle() }
                    .buttonStyle(.borderedProminent).tint(state.isRecording ? .red : .accentColor)
            }
            .padding(10)
        }
    }
}

struct LineView: View {
    let speaker: String
    let time: String
    let text: String
    var pending = false

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                // Identity is carried by the text label; keep it at full-contrast label color.
                Text(speaker).font(.callout.bold())
                Text(time).font(.callout.monospacedDigit()).foregroundStyle(.secondary)
            }
            Text(text).textSelection(.enabled)
                .foregroundStyle(pending ? .secondary : .primary)
                .italic(pending)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(speaker), \(time == "…" ? "in progress" : time): \(text)")
    }
}

struct DiagnosticsView: View {
    @EnvironmentObject var state: AppState
    @AppStorage("showDiagnostics") private var expanded = false

    var body: some View {
        DisclosureGroup("Diagnostics", isExpanded: $expanded) {
            VStack(alignment: .leading, spacing: 4) {
                row("Screen & audio recording", state.screenPermission ? "granted" : "NOT granted", ok: state.screenPermission)
                row("Microphone", state.micPermission, ok: state.micPermission == "granted")
                row("Server", state.serverStatus, ok: state.serverStatus.hasPrefix("running"))
                ForEach(state.diag.sorted(by: { $0.key < $1.key }), id: \.key) { speaker, d in
                    Divider()
                    let level = state.diagPeak[speaker] ?? 0
                    HStack {
                        Text(speaker).bold()
                        LevelBar(peak: level)
                        Text(dbfs(level)).monospacedDigit().frame(width: 52, alignment: .trailing)
                    }
                    Text("in: \(d.inputFormat ?? "no audio yet") · \(d.buffers) buffers · \(d.samples / 16000) s")
                    Text("sent: \(d.bytesSent / 1024) KB · server msgs: \(d.messages) · lines: \(d.finals) · filtered: \(d.dropped) · \(d.connected ? "connected" : "NOT connected")")
                    if let e = d.lastError { Label("error: \(e)", systemImage: "exclamationmark.triangle.fill") }
                }
                HStack {
                    Button("Re-check") { Task { await state.checkHealth() } }
                    Button("App log") { NSWorkspace.shared.open(DebugLog.url) }
                    Button("Server log") { NSWorkspace.shared.open(DebugLog.serverURL) }
                    Button("Copy") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(state.diagnosticsText(), forType: .string)
                    }
                }
                .buttonStyle(.link)
                .padding(.top, 4)
                if !state.screenPermission {
                    Button("Open Screen Recording settings") {
                        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")!)
                    }.buttonStyle(.link)
                }
            }
            .font(.footnote)
            .textSelection(.enabled)
            .padding(.top, 4)
        }
        .font(.callout)
        .onChange(of: expanded) { if expanded { Task { await state.checkHealth() } } }
    }

    private func row(_ label: String, _ value: String, ok: Bool) -> some View {
        HStack(alignment: .top) {
            Image(systemName: ok ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                .foregroundStyle(ok ? .green : .orange)
                .accessibilityLabel(ok ? "OK" : "Warning")
            Text(label)
            Spacer()
            Text(value).foregroundStyle(.secondary).multilineTextAlignment(.trailing)
        }
    }
}

struct LevelBar: View {
    let peak: Float
    var body: some View {
        // -60 dB .. 0 dB
        let db = peak > 0 ? max(-60, 20 * log10(Double(peak))) : -60
        let frac = (db + 60) / 60
        GeometryReader { g in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.secondary.opacity(0.2))
                Capsule().fill(frac > 0.9 ? Color.red : Color.green).frame(width: g.size.width * frac)
            }
        }
        .frame(height: 6)
        .accessibilityElement()
        .accessibilityLabel("Audio level")
        .accessibilityValue(dbfs(peak))
    }
}
