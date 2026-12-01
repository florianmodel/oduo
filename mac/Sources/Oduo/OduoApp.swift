import SwiftUI

@main
struct OduoApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate
    @StateObject private var state = AppState.shared

    var body: some Scene {
        MenuBarExtra {
            MenuView().environmentObject(state)
        } label: {
            Image(systemName: state.isRecording ? "waveform.circle.fill" : "waveform")
        }
        .menuBarExtraStyle(.window)

        Window("Live Transcript", id: "transcript") {
            TranscriptView().environmentObject(state)
        }
        .defaultSize(width: 460, height: 620)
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
        GlobalHotkey.register()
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
                    Text(started, style: .timer).monospacedDigit().foregroundStyle(.red)
                }
            }

            Form {
                Picker("Meeting app", selection: $state.sourceID) {
                    ForEach(state.sources) { Text($0.name).tag($0.id) }
                }
                Toggle("Include my microphone (\"Me\")", isOn: $state.includeMic)
                Picker("Language", selection: $state.language) {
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

            Text(state.status).font(.caption).foregroundStyle(.secondary)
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
            .font(.caption)
        }
        .padding(14)
        .frame(width: 340)
        .onAppear { if !state.isRecording { state.refreshSources() } }
    }
}

struct TranscriptView: View {
    @EnvironmentObject var state: AppState

    var body: some View {
        VStack(spacing: 0) {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 12) {
                        if state.lines.isEmpty && state.partial.values.allSatisfy(\.isEmpty) {
                            Text(state.isRecording ? "Listening…" : "Start transcribing from the menu bar.")
                                .foregroundStyle(.secondary).padding(.top, 40)
                                .frame(maxWidth: .infinity)
                        }
                        ForEach(state.lines) { line in
                            LineView(speaker: line.speaker, time: formatTime(line.start), text: line.text)
                        }
                        ForEach(state.partial.sorted(by: { $0.key < $1.key }).filter { !$0.value.isEmpty }, id: \.key) {
                            LineView(speaker: $0.key, time: "…", text: $0.value, pending: true)
                        }
                        Color.clear.frame(height: 1).id("bottom")
                    }
                    .padding(16)
                }
                .onChange(of: state.lines.count) { proxy.scrollTo("bottom") }
                .onChange(of: state.partial) { proxy.scrollTo("bottom") }
            }
            Divider()
            HStack {
                Text(state.status).font(.caption).foregroundStyle(.secondary).lineLimit(1)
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
                Text(speaker).font(.caption.bold())
                    .foregroundStyle(speaker == "Me" ? Color.blue : Color.purple)
                Text(time).font(.caption.monospacedDigit()).foregroundStyle(.tertiary)
            }
            Text(text).textSelection(.enabled)
                .foregroundStyle(pending ? .secondary : .primary)
                .italic(pending)
        }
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
                        .foregroundStyle(d.connected ? Color.secondary : Color.red)
                    if let e = d.lastError { Text("error: \(e)").foregroundStyle(.red) }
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
            .font(.caption)
            .textSelection(.enabled)
            .padding(.top, 4)
        }
        .font(.caption)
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
