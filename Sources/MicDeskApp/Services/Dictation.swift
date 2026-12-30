import AppKit
import ApplicationServices

enum DictationTarget: String, CaseIterable {
    case inApp, voiceInk, global, system
}

enum DictationFallback: String, CaseIterable {
    case off, system, voiceInk, global

    var route: AppDictation? {
        switch self {
        case .off: nil
        case .system: .system
        case .voiceInk: .voiceInk
        case .global: .external
        }
    }
}

struct DictationChord: Equatable, Codable {
    static let codexID = "com.openai.codex"
    static let codex = Self(code: 2, flags: CGEventFlags([.maskCommand, .maskShift]).rawValue)

    // Don't cache a negative result from before the user granted Accessibility.
    static var allowed: Bool { AXIsProcessTrusted() || CGPreflightPostEventAccess() }
    var isAppShortcut: Bool {
        if Self.modifiers[code] != nil { return flags == 0 }
        return (Self.letters.contains(code) || [49, 116, 121].contains(code)) && flags & 0x1c0000 != 0 &&
            flags & ~UInt64(0x1e0000) == 0
    }
    static func resolve(_ bindings: [String:Self], front: String?) -> Self? {
        guard let front, let chord = bindings[front], chord.isAppShortcut else { return nil }
        return chord
    }
    let code: UInt16
    let flags: UInt64
    static let letters: [UInt16] = [0,11,8,2,14,3,5,4,34,38,40,37,46,45,31,35,12,15,1,17,32,9,13,7,16,6]
    static let alphabet = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZ").map(String.init)
    static let voiceID = "com.prakashjoshipax.VoiceInk"

    static func global(_ letter: String) -> Self? {
        guard let index = alphabet.firstIndex(of: letter) else { return nil }
        return Self(code: letters[index], flags: CGEventFlags([.maskControl, .maskAlternate]).rawValue)
    }

    private struct Key: Decodable {
        let kind: String
        let keyCode: UInt16
        let modifierFlagsRawValue: UInt64
    }

    // VoiceInk can press Return as soon as it pastes, ahead of our review.
    // Never change another app’s modes. Decline this shortcut when any
    // enabled paste mode can auto-send, including the legacy flag.
    static func voiceInkMaySend(_ settings: UserDefaults?) -> Bool {
        guard let data = settings?.data(forKey: "modeConfigurationsV2") else { return false }
        guard let modes = (try? JSONSerialization.jsonObject(with: data)) as? [[String:Any]] else { return true }
        return modes.contains { mode in
            if mode["isEnabled"] as? Bool == false { return false }
            if let output = mode["outputMode"] as? String, output != "paste" { return true }
            if let key = mode["autoSendKey"] as? String { return key != "none" }
            return mode["isAutoSendEnabled"] as? Bool == true
        }
    }

    static func voiceInk(_ settings: UserDefaults?) -> Self? {
        guard let settings, settings.string(forKey: "primaryRecordingShortcut") == "custom",
              ["hybrid", "toggle"].contains(settings.string(forKey: "primaryRecordingShortcutMode")),
              let data = settings.data(forKey: "Shortcut_primaryRecording"),
              let key = try? JSONDecoder().decode(Key.self, from: data), key.kind == "key",
              letters.contains(key.keyCode) || [49,116,121].contains(key.keyCode),
              key.modifierFlagsRawValue & 0x1c0000 != 0,
              key.modifierFlagsRawValue & ~UInt64(0x9e0000) == 0 else { return nil }
        return Self(code: key.keyCode, flags: key.modifierFlagsRawValue)
    }

    var display: String {
        if let modifier = Self.modifiers[code] { return modifier.name }
        let labels = [(18,"⌃"),(19,"⌥"),(17,"⇧"),(20,"⌘")]
        let prefix = labels.filter { flags & (1 << $0.0) != 0 }.map { $0.1 }.joined()
        let key = Self.letters.firstIndex(of: code).map { Self.alphabet[$0] } ??
            (code == 116 ? "Page Up" : code == 121 ? "Page Down" : "Space")
        return prefix + key
    }

    // Only emit a complete shortcut pair. Never type text, Return, or a delayed retry.
    @MainActor func post(to target: NSRunningApplication? = nil) -> Bool {
        if Self.modifiers[code] != nil {
            guard let target, target.isActive, !target.isTerminated, Self.allowed,
                  CGEventSource.flagsState(.hidSystemState).intersection([.maskCommand, .maskControl, .maskAlternate, .maskShift]).isEmpty,
                  let events = keyEvents() else { return false }
            events.down.postToPid(target.processIdentifier)
            events.up.postToPid(target.processIdentifier)
            return true
        }
        guard Self.allowed,
              CGEventSource.flagsState(.hidSystemState).intersection([.maskCommand, .maskControl, .maskAlternate, .maskShift]).isEmpty,
              let down = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: true),
              let up = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: false) else { return false }
        down.flags = CGEventFlags(rawValue: flags)
        up.flags = down.flags
        if let target {
            guard target.isActive, !target.isTerminated else { return false }
            down.postToPid(target.processIdentifier)
            up.postToPid(target.processIdentifier)
        } else {
            down.post(tap: .cghidEventTap)
            up.post(tap: .cghidEventTap)
        }
        return true
    }
}
