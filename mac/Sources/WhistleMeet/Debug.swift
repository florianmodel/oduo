import AVFoundation
import CoreGraphics
import Foundation
import os

/// Timestamped log to ~/Library/Logs/WhistleMeet.log (and the unified log, subsystem local.whistlemeet).
final class DebugLog {
    static let shared = DebugLog()
    static let url = URL(fileURLWithPath: NSHomeDirectory() + "/Library/Logs/WhistleMeet.log")
    static let serverURL = URL(fileURLWithPath: NSHomeDirectory() + "/Library/Logs/WhistleMeet-server.log")

    private let logger = Logger(subsystem: "local.whistlemeet", category: "app")
    private let queue = DispatchQueue(label: "whistle.log")
    private var handle: FileHandle?
    private let fmt: DateFormatter = {
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd HH:mm:ss.SSS"; return f
    }()

    private init() {
        let fm = FileManager.default
        try? fm.createDirectory(at: Self.url.deletingLastPathComponent(), withIntermediateDirectories: true)
        // Keep the log small: rotate at 5 MB.
        if let size = (try? fm.attributesOfItem(atPath: Self.url.path))?[.size] as? Int, size > 5_000_000 {
            try? fm.removeItem(at: Self.url.appendingPathExtension("old"))
            try? fm.moveItem(at: Self.url, to: Self.url.appendingPathExtension("old"))
        }
        if !fm.fileExists(atPath: Self.url.path) { fm.createFile(atPath: Self.url.path, contents: nil) }
        handle = try? FileHandle(forWritingTo: Self.url)
        handle?.seekToEndOfFile()
    }

    func log(_ message: String, _ category: String = "app") {
        let line = "\(fmt.string(from: Date())) [\(category)] \(message)\n"
        logger.log("[\(category, privacy: .public)] \(message, privacy: .public)")
        queue.async { [weak self] in self?.handle?.write(Data(line.utf8)) }
    }
}

func dlog(_ message: String, _ category: String = "app") { DebugLog.shared.log(message, category) }

/// Counters a channel updates from audio / network threads; read by the UI once a second.
final class ChannelStats {
    struct Snapshot {
        var buffers = 0            // capture callbacks received
        var samples = 0            // 16 kHz samples produced
        var peak: Float = 0        // max |sample| since last snapshot
        var bytesSent = 0
        var sendErrors = 0
        var messages = 0           // JSON messages from server
        var finals = 0
        var dropped = 0            // low-confidence lines the server discarded
        var connected = false
        var lastError: String?
        var inputFormat: String?
    }
    private var s = Snapshot()
    private let lock = NSLock()

    func update(_ f: (inout Snapshot) -> Void) { lock.lock(); f(&s); lock.unlock() }

    /// Returns current values and resets the peak meter.
    func take() -> Snapshot {
        lock.lock(); defer { lock.unlock() }
        let out = s; s.peak = 0; return out
    }
}

enum Permissions {
    static var screenRecording: Bool { CGPreflightScreenCaptureAccess() }
    static var microphone: String {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: return "granted"
        case .denied: return "denied"
        case .restricted: return "restricted"
        case .notDetermined: return "not asked yet"
        @unknown default: return "unknown"
        }
    }
}

func dbfs(_ peak: Float) -> String {
    guard peak > 0 else { return "silent" }
    return String(format: "%.0f dB", 20 * log10(peak))
}
