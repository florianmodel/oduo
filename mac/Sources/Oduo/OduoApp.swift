import ApplicationServices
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

        Window("Oduo Settings", id: "settings") {
            SettingsView().environmentObject(state)
        }
        .windowResizability(.contentSize)

        Window("Oduo Diagnostics", id: "diagnostics") {
            DiagnosticsView().environmentObject(state)
        }
        .windowResizability(.contentSize)

        Window("Welcome to Oduo", id: "setup") {
            SetupGuideView().environmentObject(state)
        }
        .windowResizability(.contentSize)
    }
}

/// Menu bar icon. State is shown by glyph and also named for assistive technology and the tooltip.
struct MenuBarLabel: View {
    @ObservedObject var state: AppState
    @ObservedObject var speaker: Speaker
    @Environment(\.openWindow) private var openWindow
    @AppStorage("setupDone") private var setupDone = false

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
            .task {
                guard !setupDone else { return }
                openWindow(id: "setup")
                NSApp.activate(ignoringOtherApps: true)
            }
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
        MainActor.assumeIsolated {
            Speaker.shared.applyHotkey()
            MicWatcher.shared.start()
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        MainActor.assumeIsolated { AppState.shared.shutdown() }
    }
}

/// Opens one of the app's windows and brings it to the front (Oduo has no Dock icon).
struct WindowOpener {
    let openWindow: OpenWindowAction
    func callAsFunction(_ id: String) {
        openWindow(id: id)
        NSApp.activate(ignoringOtherApps: true)
    }
}

enum MenuTab: String { case read, transcribe }

struct MenuView: View {
    @EnvironmentObject var state: AppState
    @Environment(\.openWindow) private var openWindow
    @AppStorage("menuTab") private var tab: MenuTab = .read

    var body: some View {
        let open = WindowOpener(openWindow: openWindow)
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 6) {
                Image(systemName: "waveform").foregroundStyle(.tint).accessibilityHidden(true)
                Text("Oduo").font(.headline)
                Spacer()
                if let started = state.startedAt {
                    Image(systemName: "record.circle.fill").foregroundStyle(.red).accessibilityHidden(true)
                    Text(started, style: .timer).monospacedDigit().font(.callout)
                        .accessibilityLabel("Recording time")
                }
                Button { open("settings") } label: {
                    Label("Settings", systemImage: "gearshape").labelStyle(.iconOnly)
                }
                .buttonStyle(.borderless)
                .help("Settings")
                .keyboardShortcut(",", modifiers: .command)
            }

            Picker("Mode", selection: $tab) {
                Text("Read aloud").tag(MenuTab.read)
                Text(state.isRecording ? "Transcribe \u{25CF}" : "Transcribe").tag(MenuTab.transcribe)
                    .accessibilityLabel(state.isRecording ? "Transcribe, recording" : "Transcribe")
            }
            .pickerStyle(.segmented)
            .labelsHidden()

            switch tab {
            case .read: ReadAloudTab()
            case .transcribe: TranscribeTab(open: open)
            }

            Divider()
            HStack {
                Button("Diagnostics") { open("diagnostics") }
                Spacer()
                Button("Quit Oduo") { NSApp.terminate(nil) }
            }
            .buttonStyle(.borderless)
            .font(.callout)
        }
        .padding(14)
        .frame(width: 340)
        .background(MenuPanelAnchor())
        .onAppear { if !state.isRecording { state.refreshSources() } }
    }
}

/// Keeps the menu bar panel attached under the menu bar when its content changes height.
/// AppKit resizes a window around its bottom edge, so without this, switching from the taller
/// Transcribe tab to Read aloud leaves the panel floating far below the menu bar.
struct MenuPanelAnchor: NSViewRepresentable {
    final class AnchorView: NSView {
        private var top: CGFloat?
        private var observers: [NSObjectProtocol] = []

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            observers.forEach(NotificationCenter.default.removeObserver)
            observers = []
            guard let window else { return }
            top = window.frame.maxY
            let nc = NotificationCenter.default
            observers.append(nc.addObserver(forName: NSWindow.didMoveNotification, object: window, queue: .main) { [weak self] _ in
                self?.top = self?.window?.frame.maxY
            })
            observers.append(nc.addObserver(forName: NSWindow.didResizeNotification, object: window, queue: .main) { [weak self] _ in
                guard let self, let window = self.window, let top = self.top, window.frame.maxY != top else { return }
                window.setFrameOrigin(NSPoint(x: window.frame.minX, y: top - window.frame.height))
            })
        }

        deinit { observers.forEach(NotificationCenter.default.removeObserver) }
    }

    func makeNSView(context: Context) -> AnchorView { AnchorView() }
    func updateNSView(_ nsView: AnchorView, context: Context) {}
}

struct TranscribeTab: View {
    @EnvironmentObject var state: AppState
    let open: WindowOpener

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 10, verticalSpacing: 8) {
                GridRow {
                    Text("Meeting app")
                    Picker("Meeting app", selection: $state.sourceID) {
                        ForEach(state.sources) { Text($0.name).tag($0.id) }
                    }
                    .labelsHidden()
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                GridRow {
                    Text("Language")
                    Picker("Language", selection: $state.language) {
                        ForEach(languages, id: \.code) { Text($0.name).tag($0.code) }
                    }
                    .labelsHidden()
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                GridRow {
                    Text("Title")
                    TextField("Title", text: $state.title, prompt: Text("Optional"))
                        .labelsHidden()
                }
                GridRow {
                    Color.clear.gridCellUnsizedAxes([.horizontal, .vertical])
                    Toggle("Include my microphone (\u{201C}Me\u{201D})", isOn: $state.includeMic)
                        .fixedSize()
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .disabled(state.isRecording || state.isStarting)

            Button {
                state.toggle()
                if !state.isRecording { open("transcript") }
            } label: {
                HStack {
                    if state.isStarting { ProgressView().controlSize(.small) }
                    Text(state.isRecording ? "Stop transcribing" : "Start transcribing")
                }
                .frame(maxWidth: .infinity)
            }
            .controlSize(.large)
            .buttonStyle(.borderedProminent)
            .tint(state.isRecording ? .red : .accentColor)
            .keyboardShortcut(.defaultAction)
            .disabled(state.isStarting)

            if state.status != "Idle" {
                Text(state.status).font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack(spacing: 16) {
                Button("Live transcript") { open("transcript") }
                Button("Transcripts folder") { state.openTranscriptFolder() }
            }
            .buttonStyle(.link)
            .font(.callout)
        }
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

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            row("Accessibility (read selected text)", AXIsProcessTrusted() ? "granted" : "NOT granted", ok: AXIsProcessTrusted(),
                fix: ("Open Accessibility settings", { openPrivacy("Privacy_Accessibility") }))
            row("Screen & audio recording", state.screenPermission ? "granted" : "NOT granted", ok: state.screenPermission,
                fix: ("Open Screen Recording settings", { openPrivacy("Privacy_ScreenCapture") }))
            row("Microphone", state.micPermission, ok: state.micPermission == "granted",
                fix: state.micPermission == "not asked yet"
                    ? ("Allow microphone\u{2026}", { Task { _ = await MicCapture.requestAccess(); await state.checkHealth() } })
                    : ("Open Microphone settings", { openPrivacy("Privacy_Microphone") }))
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
        }
        .font(.callout)
        .textSelection(.enabled)
        .padding(16)
        .frame(width: 440, alignment: .leading)
        .task { await state.checkHealth() }
        // Pick up permissions granted in System Settings when the user comes back.
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            Task { await state.checkHealth() }
        }
    }

    private func openPrivacy(_ pane: String) {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)")!)
    }

    /// A status line; when not OK and a fix is given, a link right under it opens the matching settings.
    private func row(_ label: String, _ value: String, ok: Bool, fix: (String, () -> Void)? = nil) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .top) {
                Image(systemName: ok ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                    .foregroundStyle(ok ? .green : .orange)
                    .accessibilityLabel(ok ? "OK" : "Warning")
                Text(label)
                Spacer()
                Text(value).foregroundStyle(.secondary).multilineTextAlignment(.trailing)
            }
            if !ok, let fix {
                Button(fix.0, action: fix.1)
                    .buttonStyle(.link)
                    .padding(.leading, 24)
            }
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
