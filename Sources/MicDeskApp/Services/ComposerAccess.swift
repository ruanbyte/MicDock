import AppKit

/// The renderer may take a couple of seconds to publish its accessibility tree.
/// Ask once per configured process at capture time, never on the audio thread.
/// No window, editor or draft is read as part of this preparation.
@MainActor
final class ComposerAccess {
    private struct Request {
        let app: NSRunningApplication
        let root: AXUIElement
        let started: Double
    }

    private static let attribute = "AXManualAccessibility" as CFString
    private var requests: [pid_t: Request] = [:]
    private var enabled: Set<String> = []

    nonisolated static func required(for profiles: [String: AppDictation], review: Bool) -> Set<String> {
        Set([DictationApp.claude, DictationApp.build, DictationApp.bot].filter {
            guard let route = profiles[$0] else { return false }
            return review || route == .builtIn
        })
    }

    func configure(_ ids: Set<String>) {
        guard ids != enabled else { return }
        enabled = ids
        for (pid, request) in requests where !ids.contains(request.app.bundleIdentifier ?? "") || request.app.isTerminated {
            release(pid)
        }
        for id in ids {
            for app in NSRunningApplication.runningApplications(withBundleIdentifier: id) {
                prepare(app)
            }
        }
    }

    func prepare(_ app: NSRunningApplication) {
        guard let id = app.bundleIdentifier, enabled.contains(id), !app.isTerminated,
              AXIsProcessTrusted() else { return }
        let pid = app.processIdentifier
        if let existing = requests[pid] {
            if existing.app == app && !existing.app.isTerminated { return }
            release(pid)
        }
        let root = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(root, 0.12)
        var old: CFTypeRef?
        // Preserve an existing accessibility request from another client.
        guard AXUIElementCopyAttributeValue(root, Self.attribute, &old) == .success, old as? Bool == false,
              AXUIElementSetAttributeValue(root, Self.attribute, kCFBooleanTrue) == .success else { return }
        requests[pid] = Request(app: app, root: root, started: ProcessInfo.processInfo.systemUptime)
    }

    func warming(_ app: NSRunningApplication) -> Bool {
        guard let request = requests[app.processIdentifier], request.app == app else { return false }
        return ProcessInfo.processInfo.systemUptime - request.started < 2.6
    }

    func terminated(_ app: NSRunningApplication) {
        if requests[app.processIdentifier]?.app == app { requests.removeValue(forKey: app.processIdentifier) }
    }

    private func release(_ pid: pid_t) {
        guard let request = requests.removeValue(forKey: pid), !request.app.isTerminated else { return }
        AXUIElementSetAttributeValue(request.root, Self.attribute, kCFBooleanFalse)
    }
}

enum ReviewStart: Equatable {
    case prepare, stopOnly, busy, uncertain

    static func evaluate(input: Bool?, route: AppDictation) -> Self {
        guard let input else { return .uncertain }
        guard input else { return .prepare }
        // If the first press had no usable composer, there is no SendSession.
        // Its second toggle is still a normal stop. Never arm that old draft.
        switch route {
        case .toggle, .voiceInk, .external: return .stopOnly
        case .hold, .builtIn, .system: return .busy
        }
    }
}

enum VoiceControl {
    case start, stop

    func matchesCurrent(_ names: [String], app: String, enabled: Bool) -> Bool {
        enabled && Self.match(names, app: app) == self
    }

    static func match(_ names: [String], app: String) -> Self? {
        let unique = Set(names.filter { !$0.isEmpty })
        guard unique.count == 1, let name = unique.first else { return nil }
        switch (app, name) {
        case (DictationApp.claude, "Dictate"), (DictationApp.claude, "听写"),
             (DictationApp.build, "Start voice input"), (DictationApp.build, "开始语音输入"):
            return .start
        case (DictationApp.claude, "Stop dictation"), (DictationApp.claude, "停止听写"),
             (DictationApp.build, "Stop recording"), (DictationApp.build, "停止录音"):
            return .stop
        default: return nil
        }
    }
}

/// A failed stop should keep a handle to that exact voice control, without
/// keeping the draft, HUD or any authority to submit the message.
@MainActor protocol NativeVoiceOwner: AnyObject {
    var voiceHasEnded: Bool { get }
    func stopVoice(restoreFocus: Bool) -> Bool
}

@MainActor struct NativeVoiceSession {
    private var owner: (any NativeVoiceOwner)?
    private(set) var needsManualStop = false
    var active: Bool { owner != nil }

    mutating func begin(_ target: any NativeVoiceOwner) {
        guard !active else { return }
        owner = target
        needsManualStop = false
    }

    mutating func discardIfEnded() {
        if owner?.voiceHasEnded == true { self = Self() }
    }

    mutating func stop(userPressed: Bool) -> Bool {
        guard let owner else { return true }
        guard userPressed || !needsManualStop else { return false }
        guard owner.voiceHasEnded || owner.stopVoice(restoreFocus: userPressed) else {
            needsManualStop = true
            return false
        }
        self = Self()
        return true
    }
}
