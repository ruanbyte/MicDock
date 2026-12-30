import AppKit

/// AppKit's menu can remain stuck on Start during dictation or Stop after
/// silence. Prefer the verified system shortcut when configured. Never
/// issue a second command to compensate for a slow response.
@MainActor final class SystemDictation: NativeVoiceOwner {
    private let app: NSRunningApplication
    private let root: AXUIElement
    private let window: AXUIElement
    private let started: Double
    private let editor: AXUIElement
    private var pending: Task<Void, Never>?
    private let useControl: Bool

    private static var controlConfigured: Bool {
        doubleControl(UserDefaults(suiteName: "com.apple.symbolichotkeys")?.dictionary(forKey: "AppleSymbolicHotKeys"))
    }

    private static func attribute(_ node: AXUIElement, _ name: String) -> CFTypeRef? {
        var result: CFTypeRef?
        guard AXUIElementCopyAttributeValue(node, name as CFString, &result) == .success else { return nil }
        return result
    }
    private static func element(_ node: AXUIElement, _ name: String) -> AXUIElement? {
        guard let raw = attribute(node, name), CFGetTypeID(raw) == AXUIElementGetTypeID() else { return nil }
        return (raw as! AXUIElement)
    }
    private static func children(_ node: AXUIElement) -> [AXUIElement] {
        attribute(node,"AXChildren") as? [AXUIElement] ?? []
    }

    nonisolated static func command(_ id: String?) -> VoiceControl? {
        switch id {
        case "startDictation:": .start
        case "stopDictation:": .stop
        default: nil
        }
    }

    private static func item(_ root: AXUIElement, for action: VoiceControl) -> AXUIElement? {
        guard let menu = element(root,"AXMenuBar") else { return nil }
        // Find the Edit menu by its standard actions, independent of language.
        var candidate: AXUIElement?
        for top in children(menu).prefix(22) {
            guard let sub = children(top).first else { continue }
            for entry in children(sub).prefix(90) {
                guard let current = command(attribute(entry,"AXIdentifier") as? String) else { continue }
                guard candidate == nil, current == action else { return nil }
                candidate = entry
            }
        }
        return candidate
    }

    // Only the exact double-Control configuration verified on macOS.
    // Do not synthesize another user's Fn key or an arbitrary key sequence.
    nonisolated static func doubleControl(_ settings: [String: Any]?) -> Bool {
        guard let entry = settings?["164"] as? [String: Any], entry["enabled"] as? Bool == true,
              let spec = entry["value"] as? [String: Any], spec["type"] as? String == "modifier",
              let parameters = spec["parameters"] as? [Int] else { return false }
        return parameters == [262144, 4294705151]
    }

    private func readyForShortcut(_ action: VoiceControl) -> Bool {
        guard app.isActive, !app.isTerminated, Self.controlConfigured,
              CGEventSource.flagsState(.hidSystemState).intersection(
                [.maskCommand, .maskControl, .maskAlternate, .maskShift, .maskSecondaryFn]).isEmpty,
              let live = Self.element(root, "AXFocusedWindow"), CFEqual(window, live),
              let focused = Self.element(root, "AXFocusedUIElement"), CFEqual(editor, focused),
              DictationReader(app: app, route: .system, deviceBusy: false).active() == (action == .stop),
              app.isActive else { return false }
        return true
    }

    private func shortcut(_ action: VoiceControl) -> Bool {
        guard readyForShortcut(action) else { return false }
        // Posting all four flagsChanged events in one burst is ignored.
        // Always release each key, even when focus changes between taps.
        pending = Task { @MainActor [self] in
            for index in 0..<2 {
                if index == 1 { try? await Task.sleep(for: .milliseconds(45)) }
                guard !Task.isCancelled, readyForShortcut(action),
                      let down = CGEvent(keyboardEventSource: nil, virtualKey: 59, keyDown: true),
                      let up = CGEvent(keyboardEventSource: nil, virtualKey: 59, keyDown: false) else { return }
                down.type = .flagsChanged
                down.flags = .maskControl
                up.type = .flagsChanged
                up.flags = []
                down.post(tap: .cghidEventTap)
                try? await Task.sleep(for: .milliseconds(45))
                up.timestamp = DispatchTime.now().uptimeNanoseconds
                up.post(tap: .cghidEventTap)
            }
        }
        return true
    }

    private func invoke(_ action: VoiceControl, startingIn field: AXUIElement? = nil) -> Bool {
        if useControl { return shortcut(action) }
        guard !app.isTerminated, let item = Self.item(root, for: action),
              let live = Self.element(root, "AXFocusedWindow"), CFEqual(window,live),
              Self.attribute(item,"AXRole") as? String == "AXMenuItem",
              Self.attribute(item,"AXEnabled") as? Bool == true else { return false }
        var actions: CFArray?
        guard AXUIElementCopyActionNames(item, &actions) == .success,
              (actions as? [String])?.contains(kAXPressAction) == true,
              Self.command(Self.attribute(item,"AXIdentifier") as? String) == action,
              app.isActive else { return false }
        if let field {
            guard let focused = Self.element(root,"AXFocusedUIElement"), CFEqual(focused, field), app.isActive else { return false }
        }
        return AXUIElementPerformAction(item, kAXPressAction as CFString) == .success
    }

    init?(app: NSRunningApplication) {
        guard app.isActive, AXIsProcessTrusted() else { return nil }
        let root = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(root,0.12)
        guard let window = Self.element(root,"AXFocusedWindow"),
              let field = Self.element(root,"AXFocusedUIElement"),
              let role = Self.attribute(field,"AXRole") as? String, ["AXTextField","AXTextArea","AXComboBox"].contains(role),
              Self.attribute(field,"AXSubrole") as? String != "AXSecureTextField",
              Self.attribute(field,"AXEnabled") as? Bool != false else { return nil }
        self.useControl = Self.controlConfigured
        self.editor = field
        self.app = app
        self.root = root
        self.window = window
        self.started = ProcessInfo.processInfo.systemUptime
        guard invoke(.start, startingIn: field) else { return nil }
    }

    var voiceHasEnded: Bool {
        app.isTerminated || (ProcessInfo.processInfo.systemUptime - started > 1.2 &&
            DictationReader(app: app, route: .system, deviceBusy: false).active() == false)
    }

    func stopVoice(restoreFocus: Bool) -> Bool {
        pending?.cancel()
        return invoke(.stop)
    }
}

/// VoiceInk's recording HUD exposes a dedicated Stop command. A toggle can
/// restart recording if the user already stopped it from another device.
@MainActor enum VoiceInkStop {
    nonisolated static func matches(_ name: String?) -> Bool {
        name == "Stop recording" || name == "停止录音" || name == "停止錄音"
    }

    // nil means this version did not expose the HUD. Never retry after a press.
    static func press(reader: DictationReader, target: ChatComposer) -> Bool? {
        guard reader.bundle == DictationChord.voiceID, reader.pid > 0,
              NSRunningApplication(processIdentifier: reader.pid)?.bundleIdentifier == reader.bundle else { return false }
        let root = AXUIElementCreateApplication(reader.pid)
        AXUIElementSetMessagingTimeout(root, 0.12)
        func value(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
            var raw: CFTypeRef?
            guard AXUIElementCopyAttributeValue(element, name as CFString, &raw) == .success else { return nil }
            return raw
        }
        func children(_ node: AXUIElement) -> [AXUIElement] {
            value(node, "AXChildren") as? [AXUIElement] ?? []
        }
        let windows = value(root, "AXWindows") as? [AXUIElement] ?? []
        let buttons = windows.filter { value($0, "AXSubrole") as? String == "AXSystemDialog" }
            .flatMap(children).filter { value($0, "AXSubrole") as? String == "AXHostingView" }
            .flatMap(children).filter {
                value($0, "AXRole") as? String == "AXButton" && matches(value($0, "AXDescription") as? String)
            }
        guard let button = buttons.first else { return nil }
        guard buttons.count == 1, value(button, "AXEnabled") as? Bool == true,
              reader.active() == true, target.trackingVoice(),
              matches(value(button, "AXDescription") as? String) else { return false }
        return AXUIElementPerformAction(button, kAXPressAction as CFString) == .success
    }
}
