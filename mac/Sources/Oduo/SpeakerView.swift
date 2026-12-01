import SwiftUI

/// Read-aloud section of the menu bar window.
struct SpeakerSection: View {
    @ObservedObject var speaker = Speaker.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Read aloud").font(.headline).accessibilityAddTraits(.isHeader)

            HStack {
                Button("Read clipboard") { speaker.readClipboard() }
                    .accessibilityHint("Reads the text on the clipboard aloud")
                Button("Read selected text") { speaker.readSelectionOrClipboard() }
                    .accessibilityHint("Reads the text selected in another app. If nothing is selected, reads the clipboard and says so.")
            }
            .fixedSize(horizontal: false, vertical: true)
            if speaker.hotkeyRegistered == true {
                Text("Shortcut: Option-Escape (\u{2325}\u{238B}) reads the selection, or pauses. Also in any app's Services menu.")
                    .font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
            } else if speaker.hotkeyRegistered == false {
                Label("The Option-Escape shortcut is not available, possibly because macOS Spoken Content uses it. Use the buttons above, or the Services menu in any app.",
                      systemImage: "exclamationmark.triangle.fill")
                    .font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if speaker.needsAccessibility {
                VStack(alignment: .leading, spacing: 4) {
                    Text("To read selected text, allow Oduo under Privacy & Security → Accessibility. Until then Oduo reads the clipboard.")
                        .font(.callout).fixedSize(horizontal: false, vertical: true)
                    Button("Open Accessibility settings") { speaker.openAccessibilitySettings() }
                        .buttonStyle(.link).font(.callout)
                }
            }

            if speaker.isActive || speaker.state == .error { player }

            if let msg = speaker.errorMessage {
                Label(msg, systemImage: "exclamationmark.triangle.fill")
                    .font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityLabel("Error: \(msg)")
            } else if let n = speaker.notice, speaker.isActive {
                Text(n).font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack {
                Picker("Voice", selection: $speaker.voice) {
                    ForEach(speakVoices, id: \.id) { Text($0.name).tag($0.id) }
                }
                Picker("Speed", selection: $speaker.speed) {
                    ForEach(speakSpeeds, id: \.self) { Text(Self.speedLabel($0)).tag($0) }
                }
            }
            .font(.callout)
        }
    }

    private var player: some View {
        VStack(alignment: .leading, spacing: 6) {
            if speaker.isActive {
                Text(speaker.currentSentence)
                    .font(.callout).lineLimit(5)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                    .accessibilityLabel("Current sentence: \(speaker.currentSentence)")
            }
            HStack(spacing: 10) {
                iconButton("Previous sentence", "backward.fill", enabled: speaker.index > 0) { speaker.previous() }
                iconButton(speaker.state == .playing || speaker.state == .loading ? "Pause" : "Play",
                           speaker.state == .playing || speaker.state == .loading ? "pause.fill" : "play.fill",
                           enabled: true) { speaker.togglePlayPause() }
                iconButton("Next sentence", "forward.fill", enabled: speaker.index + 1 < speaker.sentences.count) { speaker.next() }
                iconButton("Stop reading", "stop.fill", enabled: true) { speaker.stop() }
                Spacer()
                if speaker.state == .loading {
                    if !reduceMotion { ProgressView().controlSize(.small).accessibilityHidden(true) }
                    Text("Loading the voice\u{2026}").font(.callout)
                }
                if speaker.isActive {
                    Text("\(speaker.index + 1) of \(speaker.sentences.count)")
                        .font(.callout.monospacedDigit())
                        .accessibilityLabel("Sentence \(speaker.index + 1) of \(speaker.sentences.count)")
                }
            }
        }
        .padding(8)
        .background(Color.secondary.opacity(0.1), in: RoundedRectangle(cornerRadius: 8))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Player")
    }

    private func iconButton(_ label: String, _ symbol: String, enabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(label, systemImage: symbol).labelStyle(.iconOnly).frame(minWidth: 22, minHeight: 22)
        }
        .help(label)
        .accessibilityLabel(label)
        .disabled(!enabled)
    }

    static func speedLabel(_ s: Double) -> String {
        s == s.rounded() ? String(format: "%.0f×", s) : String(format: "%g×", s)
    }
}
