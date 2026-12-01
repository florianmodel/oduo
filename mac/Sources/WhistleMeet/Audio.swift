import AVFoundation
import CoreMedia
import ScreenCaptureKit

/// 16 kHz mono float32: what Whistle expects.
let whistleFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false)!

/// Converts any PCM buffer to 16 kHz mono float32 (stateful, one per source).
final class Resampler {
    private var converter: AVAudioConverter?
    private var inputFormat: AVAudioFormat?
    private var loggedError = false

    func convert(_ buffer: AVAudioPCMBuffer) -> [Float] {
        if inputFormat != buffer.format {
            inputFormat = buffer.format
            converter = AVAudioConverter(from: buffer.format, to: whistleFormat)
            converter?.downmix = true
            if converter == nil { dlog("cannot create converter from \(buffer.format)", "audio") }
        }
        guard let converter, buffer.frameLength > 0 else { return [] }
        let ratio = whistleFormat.sampleRate / buffer.format.sampleRate
        let capacity = AVAudioFrameCount(Double(buffer.frameLength) * ratio) + 64
        guard let out = AVAudioPCMBuffer(pcmFormat: whistleFormat, frameCapacity: capacity) else { return [] }
        var fed = false
        var error: NSError?
        converter.convert(to: out, error: &error) { _, status in
            if fed {
                status.pointee = .noDataNow
                return nil
            }
            fed = true
            status.pointee = .haveData
            return buffer
        }
        if let error, !loggedError {
            loggedError = true
            dlog("resample error from \(buffer.format): \(error)", "audio")
        }
        guard error == nil, let ch = out.floatChannelData else { return [] }
        return Array(UnsafeBufferPointer(start: ch[0], count: Int(out.frameLength)))
    }
}

/// Microphone -> "Me" channel.
final class MicCapture {
    private let engine = AVAudioEngine()
    private let resampler = Resampler()
    var onSamples: (([Float]) -> Void)?
    var stats: ChannelStats?

    static func requestAccess() async -> Bool {
        let ok = await AVCaptureDevice.requestAccess(for: .audio)
        dlog("microphone access: \(ok ? "granted" : "DENIED")", "mic")
        return ok
    }

    func start() throws {
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        let device = AVCaptureDevice.default(for: .audio)?.localizedName ?? "?"
        dlog("mic device: \(device), format: \(format.sampleRate) Hz × \(format.channelCount) ch", "mic")
        stats?.update { $0.inputFormat = "\(Int(format.sampleRate)) Hz × \(format.channelCount) ch" }
        if format.sampleRate == 0 || format.channelCount == 0 {
            throw NSError(domain: "Whistle", code: 10, userInfo: [NSLocalizedDescriptionKey:
                "No usable microphone input (format \(format)). Check System Settings → Sound → Input."])
        }
        input.installTap(onBus: 0, bufferSize: 4096, format: format) { [weak self] buffer, _ in
            guard let self else { return }
            let s = self.resampler.convert(buffer)
            self.stats?.update { st in
                st.buffers += 1; st.samples += s.count
                st.peak = max(st.peak, s.lazy.map(abs).max() ?? 0)
            }
            if !s.isEmpty { self.onSamples?(s) }
        }
        engine.prepare()
        try engine.start()
        dlog("mic engine started", "mic")
    }

    func stop() {
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
    }
}

/// Audio of one app (e.g. Microsoft Teams) or of the whole system -> "Others" channel.
/// Uses ScreenCaptureKit, so it needs the Screen & System Audio Recording permission.
final class SystemAudioCapture: NSObject, SCStreamOutput, SCStreamDelegate {
    private var stream: SCStream?
    private let resampler = Resampler()
    private let queue = DispatchQueue(label: "whistle.system-audio")
    var onSamples: (([Float]) -> Void)?
    var onError: ((Error) -> Void)?
    var stats: ChannelStats?
    private var loggedFormat = false

    /// bundleID nil = all system audio (except this app).
    func start(bundleID: String?) async throws {
        dlog("screen recording permission (preflight): \(Permissions.screenRecording)", "system")
        let content: SCShareableContent
        do {
            content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
        } catch {
            dlog("SCShareableContent FAILED: \(error) — usually missing Screen & System Audio Recording permission", "system")
            throw error
        }
        dlog("SCShareableContent: \(content.displays.count) displays, \(content.applications.count) apps", "system")
        let related = content.applications.filter {
            let id = $0.bundleIdentifier.lowercased()
            return id.contains("teams") || id.contains("zoom") || id.contains("chrome") || id.contains("webkit")
                || (bundleID.map { id.hasPrefix($0.lowercased()) } ?? false)
        }
        for app in related {
            dlog("  app: \(app.applicationName) [\(app.bundleIdentifier)] pid \(app.processID)", "system")
        }
        guard let display = content.displays.first else {
            throw NSError(domain: "Whistle", code: 1, userInfo: [NSLocalizedDescriptionKey: "No display found"])
        }
        let filter: SCContentFilter
        if let bundleID {
            // Include helper processes (e.g. "com.microsoft.teams2.helper") — they often play the audio.
            let apps = content.applications.filter { $0.bundleIdentifier == bundleID || $0.bundleIdentifier.hasPrefix(bundleID + ".") }
            dlog("capturing \(apps.count) process(es) for \(bundleID): \(apps.map { "\($0.bundleIdentifier)#\($0.processID)" })", "system")
            guard !apps.isEmpty else {
                throw NSError(domain: "Whistle", code: 2, userInfo: [NSLocalizedDescriptionKey: "\(bundleID) is not running"])
            }
            filter = SCContentFilter(display: display, including: apps, exceptingWindows: [])
        } else {
            let me = content.applications.filter { $0.bundleIdentifier == Bundle.main.bundleIdentifier }
            filter = SCContentFilter(display: display, excludingApplications: me, exceptingWindows: [])
            dlog("capturing all system audio (excluding this app)", "system")
        }

        let config = SCStreamConfiguration()
        config.capturesAudio = true
        config.excludesCurrentProcessAudio = true
        config.sampleRate = 48_000
        config.channelCount = 1
        // We only want audio; keep the (mandatory) video stream as cheap as possible.
        config.width = 2
        config.height = 2
        config.minimumFrameInterval = CMTime(value: 1, timescale: 1)
        config.queueDepth = 3

        let stream = SCStream(filter: filter, configuration: config, delegate: self)
        try stream.addStreamOutput(self, type: .audio, sampleHandlerQueue: queue)
        try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)
        do {
            try await stream.startCapture()
        } catch {
            dlog("startCapture FAILED: \(error)", "system")
            throw error
        }
        dlog("SCStream capture started", "system")
        self.stream = stream
    }

    func stop() async {
        try? await stream?.stopCapture()
        stream = nil
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sb: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .audio, sb.isValid else { return }
        guard let buffer = sb.pcmBuffer() else {
            stats?.update { $0.lastError = "could not read audio buffer" }
            return
        }
        if !loggedFormat {
            loggedFormat = true
            let f = buffer.format
            dlog("first system audio buffer: \(f.sampleRate) Hz × \(f.channelCount) ch, interleaved=\(f.isInterleaved), \(buffer.frameLength) frames", "system")
            stats?.update { $0.inputFormat = "\(Int(f.sampleRate)) Hz × \(f.channelCount) ch" }
        }
        let s = resampler.convert(buffer)
        stats?.update { st in
            st.buffers += 1; st.samples += s.count
            st.peak = max(st.peak, s.lazy.map(abs).max() ?? 0)
            if s.isEmpty { st.lastError = "resampler produced no samples" }
        }
        if !s.isEmpty { onSamples?(s) }
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        dlog("SCStream stopped with error: \(error)", "system")
        onError?(error)
    }
}

extension CMSampleBuffer {
    func pcmBuffer() -> AVAudioPCMBuffer? {
        guard let desc = formatDescription,
              let asbd = desc.audioStreamBasicDescription else { return nil }
        var asbdCopy = asbd
        guard let format = AVAudioFormat(streamDescription: &asbdCopy) else { return nil }
        let frames = AVAudioFrameCount(numSamples)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames) else { return nil }
        buffer.frameLength = frames
        let status = CMSampleBufferCopyPCMDataIntoAudioBufferList(
            self, at: 0, frameCount: Int32(frames), into: buffer.mutableAudioBufferList)
        return status == noErr ? buffer : nil
    }
}
