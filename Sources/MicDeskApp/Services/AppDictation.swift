import AppKit

enum AppDictation: Codable, Equatable {
    case toggle(DictationChord)
    case hold(DictationChord)
    case voiceInk
    case builtIn, system, external

    var chord: DictationChord? {
        switch self {
        case .toggle(let c), .hold(let c): c
        case .voiceInk, .builtIn, .system, .external: nil
        }
    }

    func valid(for app: String) -> Bool {
        if self == .external { return false }
        if self == .builtIn { return DictationApp(id: app).hasVoiceButton }
        return chord?.isAppShortcut ?? true
    }

    func label(_ zh: Bool) -> String {
        switch self {
        case .voiceInk: "VoiceInk"
        case .system: zh ? "系统听写" : "macOS Dictation"
        case .external: zh ? "自定义快捷键" : "Custom shortcut"
        case .builtIn: zh ? "内置听写" : "Built-in dictation"
        case .hold(let c): (zh ? "按住 " : "Hold ") + c.display
        case .toggle(let c): c.display
        }
    }
}

struct DictationApp: Identifiable, Hashable {
    let id: String
    static let codex = DictationChord.codexID
    static let chat = codex + "#chatgpt"
    static let weChat = "com.tencent.xinWeChat"
    static let bot = "com.anysphere.sand"
    static let build = "com.todesktop.230313mzl4w4u92"
    static let claude = "com.anthropic.claudefordesktop"
    static let gemini = "com.google.GeminiMacOS"
    static let telegram = "ru.keepcoder.Telegram"
    static let known = [codex, chat, weChat, bot, build, claude, gemini, telegram]

    var bundle: String { id == Self.chat ? Self.codex : id }
    @MainActor var url: URL? { NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundle) }
    @MainActor var name: String {
        switch id {
        case Self.codex: return "Codex"
        case Self.chat: return "ChatGPT"
        case Self.telegram: return "Telegram"
        default: return url?.deletingPathExtension().lastPathComponent ?? id
        }
    }

    @MainActor func profileName(separateChat: Bool) -> String {
        id == Self.codex && !separateChat ? "Codex / ChatGPT" : name
    }

    var hasVoiceButton: Bool { id == Self.claude || id == Self.build }
    var recommended: AppDictation? { hasVoiceButton ? .builtIn : preset }

    // Only offer presets. Never broadcast an unconfirmed shortcut to another app.
    var preset: AppDictation? {
        switch id {
        case Self.codex, Self.chat: .toggle(.codex)
        case Self.bot, Self.gemini: .toggle(.init(code: 2, flags: CGEventFlags.maskCommand.rawValue))
        case Self.build: .toggle(.init(code: 49, flags: CGEventFlags([.maskCommand, .maskShift]).rawValue))
        case Self.weChat: .hold(.fn)
        case Self.telegram: .system
        default: nil
        }
    }

    func note(_ zh: Bool) -> String? {
        switch id {
        case Self.weChat:
            zh ? "微信通常使用按住 Fn。请选用你在微信中实际设置的键。若系统拦截了 Fn，可改用 VoiceInk。" :
                "WeChat usually uses Hold Fn. Match your WeChat setting. If macOS intercepts Fn, try VoiceInk."
        case Self.build:
            zh ? "IDE 使用 ⇧⌘空格。Agents 窗口建议选择内置听写。" :
                "Use ⇧⌘Space in the IDE. For the Agents Window, choose Built-in."
        case Self.bot:
            zh ? "在 Grok Bot 的消息输入框中使用 ⌘D。" : "Use ⌘D with the Grok Bot message field focused."
        case Self.chat:
            zh ? "识别到 ChatGPT 模式时使用。Codex 保留自己的设置。" :
                "Applies when ChatGPT mode is detected. Codex keeps its own settings."
        case Self.claude:
            zh ? "Claude 聊天框建议选择内置听写。Quick Write 需另行配置。" :
                "Use Built-in for Claude chats. Quick Write is configured separately."
        case Self.gemini:
            zh ? "在 Gemini 聊天框中用 ⌘D 开始或结束听写。" :
                "Use ⌘D to start or stop dictation in the Gemini message field."
        default: nil
        }
    }
}

enum OpenAIMode {
    case codex, chat, unknown

    static func parse(_ label: String) -> Self {
        switch label {
        case "Switch mode, current mode: Codex", "切换模式，当前模式：Codex": .codex
        case "Switch mode, current mode: ChatGPT", "Switch mode, current mode: Chat",
             "Switch mode, current mode: Work", "切换模式，当前模式：ChatGPT": .chat
        default: .unknown
        }
    }

    // Inspect only the mode picker. Skip lists, chat text, and input values.
    @MainActor static func read(_ app: NSRunningApplication) -> Self {
        guard app.isActive, app.bundleIdentifier == DictationApp.codex, AXIsProcessTrusted() else { return .unknown }
        let root = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(root, 0.08)
        func attr(_ node: AXUIElement, _ key: String) -> CFTypeRef? {
            var value: CFTypeRef?
            guard AXUIElementCopyAttributeValue(node, key as CFString, &value) == .success else { return nil }
            return value
        }
        guard let w = attr(root, "AXFocusedWindow"), CFGetTypeID(w) == AXUIElementGetTypeID() else { return .unknown }
        var budget = 150
        let until = ProcessInfo.processInfo.systemUptime + 0.10
        func visit(_ node: AXUIElement, _ depth: Int) -> OpenAIMode {
            guard depth < 24, budget > 0, ProcessInfo.processInfo.systemUptime < until else { return .unknown }
            budget -= 1
            guard let role = attr(node, "AXRole") as? String else { return .unknown }
            if role == "AXPopUpButton" { return parse(attr(node, "AXTitle") as? String ?? "") }
            guard ["AXWindow", "AXGroup", "AXScrollArea", "AXWebArea", "AXSplitGroup", "AXToolbar"].contains(role),
                  let children = attr(node, "AXChildren") as? [AXUIElement] else { return .unknown }
            for child in children.prefix(32) {
                let mode = visit(child, depth + 1)
                if mode != .unknown { return mode }
            }
            return .unknown
        }
        return visit(w as! AXUIElement, 0)
    }

    static func key(bundle: String, mode: Self, separateChat: Bool) -> String? {
        guard bundle == DictationApp.codex, separateChat else { return bundle }
        switch mode {
        case .codex: return bundle
        case .chat: return DictationApp.chat
        case .unknown: return nil
        }
    }
}

extension DictationChord {
    static let fn = Self(code: 63, flags: 0)
    static let rightShift = Self(code: 60, flags: 0)

    // Key code, generic modifier and device-side flags from IOLLEvent.h.
    static let modifiers: [UInt16: (name: String, mask: UInt64, side: UInt64)] = [
        63: ("Fn", 0x800000, 0),
        56: ("Left Shift", 0x20000, 2), 60: ("Right Shift", 0x20000, 4),
        59: ("Left Control", 0x40000, 1), 62: ("Right Control", 0x40000, 0x2000),
        58: ("Left Option", 0x80000, 0x20), 61: ("Right Option", 0x80000, 0x40),
        55: ("Left Command", 0x100000, 8), 54: ("Right Command", 0x100000, 16)
    ]

    func keyEvents() -> (down: CGEvent, up: CGEvent)? {
        guard isAppShortcut,
              let down = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: true),
              let up = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: false) else { return nil }
        if let m = Self.modifiers[code] {
            down.type = .flagsChanged
            up.type = .flagsChanged
            down.flags = CGEventFlags(rawValue: m.mask | m.side)
            up.flags = []
        } else {
            down.flags = CGEventFlags(rawValue: flags)
            up.flags = []
        }
        return (down, up)
    }
}

struct ChordInput {
    enum Result: Equatable { case pending, cancel, unsupported, captured(DictationChord) }
    private var pending: UInt16?

    mutating func record(type: NSEvent.EventType, code: UInt16, flags: UInt64) -> Result {
        let mods = flags & 0x1e0000
        if type == .flagsChanged {
            guard let m = DictationChord.modifiers[code] else {
                pending = nil
                return .unsupported
            }
            let held = flags & 0x9e0000
            if held == 0 && pending == code {
                pending = nil
                return .captured(.init(code: code, flags: 0))
            }
            let sides = flags & 0x207f
            pending = held == m.mask && (sides == 0 || sides == m.side) ? code : nil
            return .pending
        }
        pending = nil
        if code == 53 { return .cancel }
        let chord = DictationChord(code: code, flags: mods)
        guard DictationChord.modifiers[code] == nil, chord.isAppShortcut else { return .unsupported }
        return .captured(chord)
    }
}

// Always pair the release with the original process. Never hold a global key.
@MainActor final class HeldDictation {
    private var release: (() -> Void)?
    private var observer: NSObjectProtocol?
    private var timeout: Task<Void, Never>?
    var active: Bool { release != nil }

    func start(_ chord: DictationChord, app: NSRunningApplication) -> Bool {
        guard !active, app.isActive, !app.isTerminated, DictationChord.allowed,
              CGEventSource.flagsState(.hidSystemState).intersection([.maskCommand, .maskControl, .maskAlternate, .maskShift]).isEmpty,
              let events = chord.keyEvents() else { return false }
        let pid = app.processIdentifier
        arm(pid: pid) {
            if !app.isTerminated { events.up.postToPid(pid) }
        }
        guard app.isActive else { stop(); return false }
        events.down.postToPid(pid)
        return true
    }

    func arm(pid: pid_t, release: @escaping () -> Void) {
        stop()
        self.release = release
        observer = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didDeactivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] note in
            guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                  app.processIdentifier == pid else { return }
            MainActor.assumeIsolated { self?.stop() }
        }
        timeout = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(120)) } catch { return }
            self?.stop()
        }
    }

    func stop() {
        let end = release
        release = nil
        timeout?.cancel()
        timeout = nil
        if let observer { NSWorkspace.shared.notificationCenter.removeObserver(observer) }
        observer = nil
        end?()
    }
}
