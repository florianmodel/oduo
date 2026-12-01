import SwiftUI

/// "Read aloud" tab of the menu bar window. Voice, speed and the shortcut live in Settings.
struct ReadAloudTab: View {
    @ObservedObject var speaker = Speaker.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if speaker.needsAccessibility {
                Callout(systemImage: "lock.fill",
                        text: "Allow Oduo under Accessibility so it can see the text you select.") {
                    Button("Allow\u{2026}") { speaker.requestAccessibility() }
                }
            }

            HStack(spacing: 8) {
                Button { speaker.readSelection() } label: {
                    Text("Read selected text").frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .accessibilityHint("Reads the text selected in the app you were using")
                Button { speaker.readClipboard() } label: {
                    Text("Read clipboard").frame(maxWidth: .infinity)
                }
                .accessibilityHint("Reads the text on the clipboard")
            }
            .controlSize(.large)

            if speaker.isActive { player }

            if let msg = speaker.errorMessage {
                Label(msg, systemImage: "exclamationmark.triangle.fill")
                    .font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityLabel("Error: \(msg)")
            } else if let n = speaker.notice, speaker.isActive {
                Text(n).font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .onAppear { speaker.refreshAccessibility() }
    }

    private var player: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(speaker.currentSentence)
                .font(.callout).lineLimit(4)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .textSelection(.enabled)
                .accessibilityLabel("Current sentence: \(speaker.currentSentence)")
            HStack(spacing: 6) {
                let playing = speaker.state == .playing || speaker.state == .loading
                iconButton("Previous sentence", "backward.fill", enabled: speaker.index > 0) { speaker.previous() }
                iconButton(playing ? "Pause" : "Play", playing ? "pause.fill" : "play.fill", enabled: true) {
                    speaker.togglePlayPause()
                }
                iconButton("Next sentence", "forward.fill", enabled: speaker.index + 1 < speaker.sentences.count) { speaker.next() }
                iconButton("Stop reading", "stop.fill", enabled: true) { speaker.stop() }
                Spacer(minLength: 4)
                if speaker.state == .loading {
                    if !reduceMotion { ProgressView().controlSize(.small).accessibilityHidden(true) }
                    Text("Loading\u{2026}").font(.callout).foregroundStyle(.secondary)
                } else {
                    Text("\(speaker.index + 1) / \(speaker.sentences.count)")
                        .font(.callout.monospacedDigit()).foregroundStyle(.secondary)
                        .accessibilityLabel("Sentence \(speaker.index + 1) of \(speaker.sentences.count)")
                }
                Menu(SpeedLabel.text(speaker.speed)) {
                    Picker("Speed", selection: $speaker.speed) {
                        ForEach(speakSpeeds, id: \.self) { Text(SpeedLabel.text($0)).tag($0) }
                    }
                    .pickerStyle(.inline)
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .accessibilityLabel("Speed, \(SpeedLabel.text(speaker.speed))")
            }
        }
        .padding(10)
        .background(Color.secondary.opacity(0.1), in: RoundedRectangle(cornerRadius: 8))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Player")
    }

    private func iconButton(_ label: String, _ symbol: String, enabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(label, systemImage: symbol).labelStyle(.iconOnly).frame(minWidth: 24, minHeight: 24)
        }
        .buttonStyle(.borderless)
        .help(label)
        .accessibilityLabel(label)
        .disabled(!enabled)
    }
}

enum SpeedLabel {
    static func text(_ s: Double) -> String {
        s == s.rounded() ? String(format: "%.0f×", s) : String(format: "%g×", s)
    }
}

/// A tinted box with an icon, a sentence and one action.
struct Callout<Action: View>: View {
    let systemImage: String
    let text: String
    @ViewBuilder var action: () -> Action

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: systemImage).foregroundStyle(.orange).accessibilityHidden(true)
            Text(text).font(.callout).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
            action()
        }
        .padding(10)
        .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
        .accessibilityElement(children: .combine)
    }
}
