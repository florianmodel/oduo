import AppKit
import CoreAudio
import UserNotifications

/// Notices when another app starts using the microphone (a call starting) and offers to transcribe.
/// Reads only CoreAudio "is running" flags; no audio is captured until the user accepts.
@MainActor
final class MicWatcher: NSObject, UNUserNotificationCenterDelegate {
    static let shared = MicWatcher()

    nonisolated private static let category = "oduo.micStarted"
    nonisolated private static let startAction = "oduo.start"
    private static let defaultsKey = "askOnMicStart"

    static var enabled: Bool {
        get { UserDefaults.standard.object(forKey: defaultsKey) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: defaultsKey) }
    }

    private var timer: Timer?
    private var activeSince: Date?
    private var prompted = false
    private var pendingBundleID: String?

    func start() {
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        let action = UNNotificationAction(identifier: Self.startAction, title: "Start transcribing", options: [])
        center.setNotificationCategories([
            UNNotificationCategory(identifier: Self.category, actions: [action], intentIdentifiers: [], options: []),
        ])
        if Self.enabled { requestAuthorization() }
        timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
    }

    func requestAuthorization() {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { ok, _ in
            dlog("notification permission: \(ok ? "granted" : "not granted")", "mic-watch")
        }
    }

    private func tick() {
        let state = AppState.shared
        guard Self.enabled, !state.isRecording, !state.isStarting else {
            activeSince = nil
            return
        }
        guard let users = MicUsage.otherAppsUsingInput() else {
            activeSince = nil; prompted = false
            return
        }
        // Wait a few seconds so dictation or a quick voice memo does not trigger it.
        if activeSince == nil { activeSince = Date() }
        guard !prompted, Date().timeIntervalSince(activeSince!) >= 4 else { return }
        prompted = true
        prompt(bundleID: users.first)
    }

    /// The running app a process belongs to; helpers such as com.microsoft.teams2.helper map to their app.
    private func owningApp(_ bundleID: String?) -> NSRunningApplication? {
        guard let id = bundleID else { return nil }
        let apps = NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular }
        return apps.first { $0.bundleIdentifier == id }
            ?? apps.filter { id.hasPrefix(($0.bundleIdentifier ?? "\u{0}") + ".") }
                .max { ($0.bundleIdentifier?.count ?? 0) < ($1.bundleIdentifier?.count ?? 0) }
    }

    private func prompt(bundleID: String?) {
        let app = owningApp(bundleID)
        pendingBundleID = app?.bundleIdentifier
        let appName = app?.localizedName
        let content = UNMutableNotificationContent()
        content.title = "Transcribe this call?"
        content.body = appName.map { "\($0) started using the microphone." } ?? "An app started using the microphone."
        content.categoryIdentifier = Self.category
        let request = UNNotificationRequest(identifier: "oduo.micStarted", content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request) { error in
            if let error { dlog("notification failed: \(error.localizedDescription)", "mic-watch") }
        }
        dlog("microphone in use by \(bundleID ?? "unknown app"), offered to transcribe", "mic-watch")
    }

    private func startTranscribing() {
        let state = AppState.shared
        guard !state.isRecording, !state.isStarting else { return }
        state.refreshSources()
        if let id = pendingBundleID, state.sources.contains(where: { $0.id == id }) { state.sourceID = id }
        Task { await state.start() }
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                            didReceive response: UNNotificationResponse,
                                            withCompletionHandler completionHandler: @escaping () -> Void) {
        let accepted = response.notification.request.content.categoryIdentifier == Self.category
            && (response.actionIdentifier == Self.startAction
                || response.actionIdentifier == UNNotificationDefaultActionIdentifier)
        if accepted { Task { @MainActor in self.startTranscribing() } }
        completionHandler()
    }

    /// Show the banner even though Oduo, a menu bar app, may count as frontmost.
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                            willPresent notification: UNNotification,
                                            withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .sound])
    }
}

/// Which processes are recording from an input device, via the CoreAudio process objects.
enum MicUsage {
    /// Bundle IDs of other apps using an input device (may be empty if unnamed), or nil if none is.
    static func otherAppsUsingInput() -> [String]? {
        let own = ProcessInfo.processInfo.processIdentifier
        var found = false
        var ids: [String] = []
        for obj in objects(kAudioHardwarePropertyProcessObjectList) {
            guard uint32(obj, kAudioProcessPropertyIsRunningInput) == 1 else { continue }
            if let pid = int32(obj, kAudioProcessPropertyPID), pid == own { continue }
            found = true
            if let id = string(obj, kAudioProcessPropertyBundleID), !id.isEmpty { ids.append(id) }
        }
        return found ? ids : nil
    }

    private static func address(_ selector: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal,
                                   mElement: kAudioObjectPropertyElementMain)
    }

    private static func objects(_ selector: AudioObjectPropertySelector) -> [AudioObjectID] {
        var addr = address(selector)
        var size: UInt32 = 0
        let system = AudioObjectID(kAudioObjectSystemObject)
        guard AudioObjectGetPropertyDataSize(system, &addr, 0, nil, &size) == noErr, size > 0 else { return [] }
        var list = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(system, &addr, 0, nil, &size, &list) == noErr else { return [] }
        return list
    }

    private static func uint32(_ obj: AudioObjectID, _ selector: AudioObjectPropertySelector) -> UInt32? {
        var addr = address(selector)
        var value: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        return AudioObjectGetPropertyData(obj, &addr, 0, nil, &size, &value) == noErr ? value : nil
    }

    private static func int32(_ obj: AudioObjectID, _ selector: AudioObjectPropertySelector) -> Int32? {
        var addr = address(selector)
        var value: pid_t = 0
        var size = UInt32(MemoryLayout<pid_t>.size)
        return AudioObjectGetPropertyData(obj, &addr, 0, nil, &size, &value) == noErr ? value : nil
    }

    private static func string(_ obj: AudioObjectID, _ selector: AudioObjectPropertySelector) -> String? {
        var addr = address(selector)
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(obj, &addr, 0, nil, &size, &value) == noErr else { return nil }
        return value?.takeRetainedValue() as String?
    }
}
