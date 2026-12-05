import ApplicationServices
import AVFoundation
import SwiftUI

private let sampleText = "Hello! This is Oduo. Select text in any app and I will read it aloud."

// MARK: - Settings

struct SettingsView: View {
    @EnvironmentObject var state: AppState
    @ObservedObject private var speaker = Speaker.shared
    @Environment(\.openWindow) private var openWindow
    @AppStorage("askOnMicStart") private var askOnMicStart = true

    var body: some View {
        Form {
            Section {
                Picker("Shortcut", selection: $speaker.hotkey) {
                    ForEach(ReadHotkey.allCases) { Text($0.label).tag($0) }
                }
                if speaker.hotkeyRegistered == false {
                    Label("\(speaker.hotkey.spoken) is used by another app or by macOS. Choose a different shortcut.",
                          systemImage: "exclamationmark.triangle.fill")
                        .font(.callout)
                }
                Picker("Voice", selection: $speaker.voice) {
                    ForEach(speakVoices, id: \.id) { Text($0.name).tag($0.id) }
                }
                Picker("Speed", selection: $speaker.speed) {
                    ForEach(speakSpeeds, id: \.self) { Text(SpeedLabel.text($0)).tag($0) }
                }
                LabeledContent("Preview") {
                    Button("Play a sample") { speaker.read(sampleText) }
                }
            } header: {
                Text("Read aloud")
            } footer: {
                Text("The shortcut reads the text you selected, and pauses or resumes while reading. You can also right-click selected text and choose Services \u{2192} Read Aloud with Oduo.")
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

            Section {
                TextField("Keywords", text: $state.keywords, prompt: Text("Acme, Kubernetes, Dana"))
                Toggle("Offer to transcribe when a call starts", isOn: $askOnMicStart)
                    .onChange(of: askOnMicStart) { if askOnMicStart { MicWatcher.shared.requestAuthorization() } }
                LabeledContent("Transcripts") {
                    Button("Show in Finder") { state.openTranscriptFolder() }
                }
            } header: {
                Text("Transcription")
            } footer: {
                Text("Keywords are names and jargon that should be spelled exactly this way, separated by commas. When another app starts using the microphone, Oduo shows a notification with Start transcribing; nothing is recorded unless you choose it.")
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

            Section("Setup") {
                LabeledContent("Permissions and extension") {
                    Button("Open setup guide") {
                        openWindow(id: "setup")
                        NSApp.activate(ignoringOtherApps: true)
                    }
                }
            }
        }
        .formStyle(.grouped)
        .frame(width: 460)
        .fixedSize(horizontal: false, vertical: true)
    }
}

// MARK: - First-run setup guide

struct SetupGuideView: View {
    @EnvironmentObject var state: AppState
    @ObservedObject private var speaker = Speaker.shared
    @Environment(\.dismiss) private var dismiss
    @AppStorage("setupDone") private var setupDone = false

    @State private var accessibility = AXIsProcessTrusted()
    @State private var screen = Permissions.screenRecording
    @State private var mic = Permissions.microphone
    @State private var askedScreen = false
    private let tick = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 12) {
                Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 64, height: 64)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Welcome to Oduo").font(.title2.bold()).accessibilityAddTraits(.isHeader)
                    Text("Oduo reads text aloud and transcribes meetings, entirely on this Mac. Set up what you need now; the rest can wait.")
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            StepGroup(number: 1, title: "Read aloud") {
                StepRow(title: "Allow Accessibility",
                        detail: "Lets Oduo see the text you select in other apps.",
                        done: accessibility) {
                    Button("Allow\u{2026}") { speaker.requestAccessibility() }
                }
                StepRow(title: "Try it",
                        detail: speaker.hotkey == .off
                            ? "Select text in any app, then choose Read selected text in the Oduo menu."
                            : "Select text in any app, then press \(speaker.hotkey.symbols) (\(speaker.hotkey.spoken)).",
                        done: nil) {
                    Button("Play a sample") { speaker.read(sampleText) }
                }
            }

            StepGroup(number: 2, title: "Transcribe meetings", optional: true) {
                StepRow(title: "Allow Screen & System Audio Recording",
                        detail: askedScreen && !screen
                            ? "After allowing it in System Settings, quit and reopen Oduo."
                            : "Lets Oduo hear the call. Only audio is used, never the screen.",
                        done: screen) {
                    Button("Allow\u{2026}") {
                        askedScreen = true
                        if !CGRequestScreenCaptureAccess() {
                            NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")!)
                        }
                    }
                }
                StepRow(title: "Allow Microphone",
                        detail: "Your own voice, labelled \u{201C}Me\u{201D} in the transcript.",
                        done: mic == "granted") {
                    Button("Allow\u{2026}") {
                        if mic == "not asked yet" {
                            Task { _ = await MicCapture.requestAccess(); mic = Permissions.microphone }
                        } else {
                            NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone")!)
                        }
                    }
                }
            }

            StepGroup(number: 3, title: "Browser extension", optional: true) {
                StepRow(title: "Read articles in Chrome, Edge or Firefox",
                        detail: "Chrome: open chrome://extensions, turn on Developer mode, click Load unpacked and choose the extension folder.",
                        done: nil) {
                    Button("Show folder") {
                        NSWorkspace.shared.activateFileViewerSelecting(
                            [URL(fileURLWithPath: state.server.root).appendingPathComponent("extension")])
                    }
                }
            }

            HStack {
                Text("You can open this guide again from Settings.").font(.callout).foregroundStyle(.secondary)
                Spacer()
                Button("Done") {
                    setupDone = true
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(22)
        .frame(width: 520)
        .onReceive(tick) { _ in
            accessibility = AXIsProcessTrusted()
            screen = Permissions.screenRecording
            mic = Permissions.microphone
            if accessibility { speaker.refreshAccessibility() }
        }
    }
}

private struct StepGroup<Content: View>: View {
    let number: Int
    let title: String
    var optional = false
    @ViewBuilder var content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Text("\(number). \(title)").font(.headline)
                if optional { Text("optional").font(.callout).foregroundStyle(.secondary) }
            }
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)
            VStack(spacing: 0) { content() }
                .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
        }
    }
}

private struct StepRow<Action: View>: View {
    let title: String
    let detail: String
    /// nil: no status (an action you can take any time).
    let done: Bool?
    @ViewBuilder var action: () -> Action

    var body: some View {
        HStack(alignment: .center, spacing: 10) {
            Group {
                switch done {
                case true?: Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                case false?: Image(systemName: "circle").foregroundStyle(.secondary)
                case nil: Image(systemName: "arrow.right.circle").foregroundStyle(.secondary)
                }
            }
            .font(.title3)
            .accessibilityLabel(done == true ? "Done" : done == false ? "Not done yet" : "")
            .accessibilityHidden(done == nil)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.body.weight(.medium))
                Text(detail).font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            Spacer(minLength: 8)
            if done != true { action() }
        }
        .padding(10)
        .accessibilityElement(children: .contain)
    }
}
