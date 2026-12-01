import Foundation

let defaultPort = 47865

/// One audio channel (Me / Others) streamed to the local Oduo server.
final class Channel {
    let speaker: String
    let stats = ChannelStats()
    private var task: URLSessionWebSocketTask?
    private var pending = [Float]()
    private let lock = NSLock()
    private var flushTimer: DispatchSourceTimer?
    private var loggedSendError = false
    var onEvent: (([String: Any]) -> Void)?

    init(speaker: String) { self.speaker = speaker }

    func connect(port: Int, meeting: String, title: String, language: String, keywords: String) {
        var c = URLComponents()
        c.scheme = "ws"; c.host = "127.0.0.1"; c.port = port; c.path = "/stream"
        c.queryItems = [
            .init(name: "meeting", value: meeting), .init(name: "speaker", value: speaker),
            .init(name: "title", value: title), .init(name: "lang", value: language),
            .init(name: "keywords", value: keywords),
        ]
        dlog("connecting \(c.url!.absoluteString)", speaker)
        let t = URLSession.shared.webSocketTask(with: c.url!)
        t.maximumMessageSize = 1 << 22
        task = t
        t.resume()
        receive()
        // Send ~4 times per second.
        let timer = DispatchSource.makeTimerSource(queue: .global(qos: .userInitiated))
        timer.schedule(deadline: .now() + 0.25, repeating: 0.25)
        timer.setEventHandler { [weak self] in self?.flush() }
        timer.resume()
        flushTimer = timer
    }

    func append(_ samples: [Float]) {
        lock.lock(); pending.append(contentsOf: samples); lock.unlock()
    }

    private func flush() {
        lock.lock(); let s = pending; pending.removeAll(keepingCapacity: true); lock.unlock()
        guard !s.isEmpty, let task else { return }
        let data = s.withUnsafeBufferPointer { Data(buffer: $0) }  // little-endian float32
        task.send(.data(data)) { [weak self] error in
            guard let self else { return }
            if let error {
                self.stats.update { $0.sendErrors += 1; $0.lastError = "send: \(error.localizedDescription)" }
                if !self.loggedSendError {
                    self.loggedSendError = true
                    dlog("send FAILED: \(error)", self.speaker)
                }
            } else {
                self.stats.update { $0.bytesSent += data.count }
            }
        }
    }

    func stop() {
        dlog("stopping (stats: \(stats.take()))", speaker)
        flushTimer?.cancel(); flushTimer = nil
        flush()
        task?.send(.string("stop")) { _ in }
        // Keep receiving so the final tail arrives; the server closes when done.
        let t = task
        DispatchQueue.global().asyncAfter(deadline: .now() + 20) { t?.cancel(with: .normalClosure, reason: nil) }
    }

    private func receive() {
        // Strong capture on purpose: the channel must outlive stop() until the server
        // has sent the last words and closed the socket (or the 20 s timeout cancels it).
        task?.receive { result in
            switch result {
            case .success(.string(let text)):
                guard let d = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any] else {
                    dlog("non-JSON message from server: \(text.prefix(200))", self.speaker)
                    self.receive()
                    return
                }
                let type = d["type"] as? String ?? "?"
                self.stats.update { st in
                    st.messages += 1
                    st.connected = true
                    if type == "final" { st.finals += 1 }
                    if type == "dropped" { st.dropped += 1 }
                    if type == "error" { st.lastError = d["message"] as? String }
                }
                if type == "ready" || type == "error" { dlog("server: \(text)", self.speaker) }
                if type == "final" { dlog("final: \(d["text"] as? String ?? "")", self.speaker) }
                if type == "dropped" { dlog("dropped (low confidence): \(d["text"] as? String ?? "")", self.speaker) }
                self.onEvent?(d)
                self.receive()
            case .success:
                self.receive()
            case .failure(let error):
                let wasConnected = self.stats.take().connected
                dlog("websocket closed/failed (was connected: \(wasConnected)): \(error)", self.speaker)
                self.stats.update { $0.connected = false; if !wasConnected { $0.lastError = error.localizedDescription } }
                self.onEvent?(["type": "closed", "speaker": self.speaker, "message": error.localizedDescription])
            }
        }
    }
}

/// Starts the Python server if nothing answers on the port.
final class ServerManager {
    enum Health: Equatable {
        case whistle          // our server answers
        case down             // nothing listening
        case foreign(String)  // some other program owns the port
    }

    let port: Int
    private var process: Process?
    var lastExitStatus: Int32?

    init(port: Int) { self.port = port }

    /// Repo root that contains server/oduo_server.py and .venv (baked in at build time).
    var root: String {
        if let env = ProcessInfo.processInfo.environment["ODUO_ROOT"] ?? ProcessInfo.processInfo.environment["WHISTLE_ROOT"] { return env }
        if let r = Bundle.main.object(forInfoDictionaryKey: "OduoRoot") as? String { return r }
        return FileManager.default.currentDirectoryPath
    }

    var owned: Bool { process?.isRunning == true }

    func health() async -> Health {
        var req = URLRequest(url: URL(string: "http://127.0.0.1:\(port)/health")!)
        req.timeoutInterval = 1.5
        guard let (data, resp) = try? await URLSession.shared.data(for: req) else { return .down }
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        if code == 200,
           let d = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           d["engine"] as? String == "cactus-whistle" {
            return .whistle
        }
        let snippet = String(decoding: data.prefix(80), as: UTF8.self)
            .replacingOccurrences(of: "\n", with: " ")
        return .foreign("HTTP \(code): \(snippet)")
    }

    private let launchLock = NSLock()

    /// Serialised so a launch-time start and a read/Start arriving together spawn one process.
    private func launchIfNeeded() throws {
        launchLock.lock()
        defer { launchLock.unlock() }
        if process?.isRunning != true {
            let python = "\(root)/.venv/bin/python"
            let script = "\(root)/server/oduo_server.py"
            dlog("launching server: \(python) \(script) --port \(port)", "server")
            guard FileManager.default.isExecutableFile(atPath: python) else {
                throw NSError(domain: "Oduo", code: 3, userInfo: [
                    NSLocalizedDescriptionKey: "Python env not found at \(python). Run setup.sh first."])
            }
            let p = Process()
            p.executableURL = URL(fileURLWithPath: python)
            p.arguments = [script, "--port", String(port)]
            p.currentDirectoryURL = URL(fileURLWithPath: root)
            let logURL = DebugLog.serverURL
            if !FileManager.default.fileExists(atPath: logURL.path) {
                FileManager.default.createFile(atPath: logURL.path, contents: nil)
            }
            if let h = try? FileHandle(forWritingTo: logURL) {
                h.seekToEndOfFile()
                h.write(Data("\n==== server start \(Date()) ====\n".utf8))
                p.standardOutput = h; p.standardError = h
            }
            p.terminationHandler = { [weak self] proc in
                self?.lastExitStatus = proc.terminationStatus
                dlog("server process exited with status \(proc.terminationStatus)", "server")
            }
            try p.run()
            dlog("server pid \(p.processIdentifier)", "server")
            process = p
        }
    }

    func ensureRunning() async throws {
        let h = await health()
        dlog("server health on port \(port): \(h)", "server")
        switch h {
        case .whistle: return
        case .foreign(let what):
            throw NSError(domain: "Oduo", code: 5, userInfo: [NSLocalizedDescriptionKey:
                "Port \(port) is used by another program (\(what.prefix(40))…). Quit it or set ODUO_PORT."])
        case .down: break
        }
        try launchIfNeeded()
        for i in 0..<240 {  // first launch downloads the 17 MB model
            if case .whistle = await health() {
                dlog("server ready after \(Double(i) * 0.5) s", "server")
                return
            }
            if process?.isRunning != true {
                throw NSError(domain: "Oduo", code: 6, userInfo: [NSLocalizedDescriptionKey:
                    "Server crashed on start (exit \(lastExitStatus ?? -1)). See Diagnostics → Server log."])
            }
            try await Task.sleep(nanoseconds: 500_000_000)
        }
        throw NSError(domain: "Oduo", code: 4, userInfo: [
            NSLocalizedDescriptionKey: "Server did not start in 2 min. See Diagnostics → Server log."])
    }

    func stopIfOwned() {
        guard let p = process else { return }
        dlog("stopping server pid \(p.processIdentifier)", "server")
        p.terminate()
        p.waitUntilExit()
        process = nil
    }
}
