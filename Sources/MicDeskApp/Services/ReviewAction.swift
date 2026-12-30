import AppKit
import CoreAudio

enum WeChatSendKey: String, CaseIterable {
    case returnKey, commandReturn

    var flags: CGEventFlags { self == .commandReturn ? .maskCommand : [] }
}

enum ReviewAction: String, Equatable {
    case send, steer, queue

    func title(_ zh: Bool) -> String {
        switch self {
        case .send: zh ? "发送" : "Send"
        case .steer: zh ? "插话" : "Steer"
        case .queue: zh ? "排队" : "Queue"
        }
    }

    // All nonempty accessible names must agree. Never infer an action from
    // position, a tooltip substring, an unlabeled arrow, or a Stop control.
    static func resolve(_ labels: [String], app: String) -> Self? {
        guard DictationApp.known.contains(app) else { return nil }
        // Gemini 1.159 exposes AXDescription=Submit paired with a named
        // Return action. Neither label alone identifies the chat button.
        if app == DictationApp.gemini, Set(labels.filter { !$0.isEmpty }) == ["Submit", "Send (return)"] {
            return .send
        }
        var result: Self?
        for label in labels where !label.isEmpty {
            let action: Self
            switch label {
            case "Send", "Send message", "Send Message", "发送", "发送消息", "傳送", "傳送訊息":
                action = .send
            case "Send prompt", "发送提示":
                guard app == DictationApp.gemini else { return nil }
                action = .send
            case "Steer", "插话", "引导", "引導":
                guard app == DictationApp.codex else { return nil }
                action = .steer
            case "Queue", "Queue message", "排队", "加入队列", "排隊":
                guard app == DictationApp.codex else { return nil }
                action = .queue
            default: return nil
            }
            if let result, result != action { return nil }
            result = action
        }
        return result
    }
}

enum Submission: Equatable {
    case press(ReviewAction)
    case weChat(WeChatSendKey)

    var action: ReviewAction {
        if case .press(let action) = self { return action }
        return .send
    }

    static func resolve(app: String, labels: [String], actions: [String], key: WeChatSendKey) -> Self? {
        guard let action = ReviewAction.resolve(labels, app: app) else { return nil }
        if actions.contains(kAXPressAction) { return .press(action) }
        guard app == DictationApp.weChat, action == .send, actions == [kAXRaiseAction] else { return nil }
        return .weChat(key)
    }
}

// Only sampled during a pending confirmation. A separate client (e.g. Sound
// Settings) must not keep the dictation session in "listening" indefinitely.
struct DictationReader {
    let pid: pid_t
    let bundle: String
    let path: String?
    let allowDeviceSignal: Bool
    let systemDictation: Bool
    private(set) var attributed = false

    @MainActor init(app: NSRunningApplication, route: AppDictation, deviceBusy: Bool, customID: String? = nil) {
        systemDictation = route == .system
        let provider: NSRunningApplication?
        switch route {
        case .voiceInk: provider = NSRunningApplication.runningApplications(withBundleIdentifier: DictationChord.voiceID).first
        case .external: provider = customID.flatMap { NSRunningApplication.runningApplications(withBundleIdentifier: $0).first }
        case .system: provider = nil
        default: provider = app
        }
        pid = provider?.processIdentifier ?? -1
        bundle = provider?.bundleIdentifier ?? ""
        path = provider?.bundleURL?.path
        // Preserve the known Electron device transition when Core Audio omits
        // its helper identity, but never with an already active device.
        allowDeviceSignal = route != .external && bundle == DictationApp.codex && !deviceBusy
    }

    static func matches(_ bundle: String, id: String?, path: String?, executable: String?) -> Bool {
        guard !bundle.isEmpty else { return false }
        if id == bundle || id?.hasPrefix(bundle + ".") == true { return true }
        guard let path, let executable else { return false }
        return executable.hasPrefix(path + "/Contents/")
    }

    // Process objects can disappear between enumeration and the property
    // read. Refresh the list once. A failed read is never evidence of silence.
    static func snapshot(_ read: () throws -> Bool) -> Bool? {
        do { return try read() } catch { return try? read() }
    }

    func active() -> Bool? {
        Self.snapshot {
            for process in try AudioHardwareSystem.shared.processes {
                guard try process.isRunningInput else { continue }
                if systemDictation {
                    if try process.bundleID == "com.apple.CoreSpeech" { return true }
                    continue
                }
                let candidate = try process.pid
                if candidate == pid { return true }
                var buffer = [CChar](repeating: 0, count: 4096)
                let count = proc_pidpath(candidate, &buffer, 4096)
                let executable = count > 0 ? String(decoding: buffer.prefix(Int(count)).map { UInt8(bitPattern: $0) }, as: UTF8.self) : nil
                if Self.matches(bundle, id: try? process.bundleID, path: path, executable: executable) { return true }
            }
            return false
        }
    }

    mutating func sample(deviceBusy: Bool) -> Bool? {
        guard let reading = active() else { return nil }
        return observe(provider: reading, deviceBusy: deviceBusy)
    }

    mutating func observe(provider: Bool, deviceBusy: Bool) -> Bool {
        if provider { attributed = true }
        return provider || (!attributed && allowDeviceSignal && deviceBusy)
    }
}

// Tolerate a brief gap between UI polls, never a gap at a physical press.
// The HUD and gate deadlines keep running while waiting for fresh evidence.
struct AudioSampleGap {
    private var since: Double?

    mutating func reset() { since = nil }
    mutating func canWait(now: Double, press: Double?) -> Bool {
        if since == nil { since = now }
        guard let since, press == nil else { return false }
        return now - since < 0.35
    }
}

// Retain only the destination and tool, never a draft or send authority.
// A global toggle could paste into the wrong app after focus changes.
struct GlobalDictationGuard {
    let target: pid_t
    let route: AppDictation
    let providerID: String

    func blocks(target: pid_t?, route: AppDictation, providerID: String?, active: Bool?) -> Bool {
        active != false && (target != self.target || route != self.route || providerID != self.providerID)
    }
}
