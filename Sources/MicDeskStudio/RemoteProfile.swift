import Foundation
import MicDeskCore

extension MicTwoKey {
    func controlName(_ zh: Bool) -> String {
        switch self {
        case .link: zh ? "配对键" : "Link"
        case .power: zh ? "电源键" : "Power"
        case .record: zh ? "录音键" : "Record"
        }
    }
}

enum RemoteAction: String, Codable, CaseIterable {
    case off, dictate, send, undo, custom

    func label(_ zh: Bool) -> String {
        switch self {
        case .off: zh ? "关闭" : "Off"
        case .dictate: zh ? "切换听写" : "Toggle dictation"
        case .send: zh ? "发送" : "Send"
        case .undo: zh ? "撤销" : "Undo"
        case .custom: zh ? "自定义" : "Custom"
        }
    }
}

enum Press: String, Codable, CaseIterable {
    case single, double, triple
    func label(_ zh: Bool) -> String {
        switch self {
        case .single: zh ? "单击" : "Single"
        case .double: zh ? "双击" : "Double"
        case .triple: zh ? "三击" : "Triple"
        }
    }
}

struct RemoteShortcut: Codable, Equatable {
    // Explicit key choices. This view has no keyboard monitor or event sender.
    static let modifiers = ["⌃", "⌥", "⇧", "⌘"]
    static let keys = ["Space", "↩", "Fn", "⎋", "⇥"] + "ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789".map(String.init)
    let action: RemoteAction
    var modifiers: Set<String>
    var key: String

    init(_ action: RemoteAction) {
        self.action = action
        switch action {
        case .dictate: modifiers = ["⌥", "⇧"]; key = "Space"
        case .send: modifiers = ["⌘"]; key = "↩"
        case .undo: modifiers = ["⌘"]; key = "Z"
        case .custom: modifiers = ["⌃", "⌥"]; key = "D"
        case .off: modifiers = []; key = "Space"
        }
    }

    func display(_ zh: Bool) -> String {
        if action == .off { return action.label(zh) }
        let prefix = Self.modifiers.filter(modifiers.contains).joined()
        return prefix + (key == "Space" && zh ? "空格" : key)
    }
}

struct RemoteProfile: Codable {
    static let intervalRange = 180...650
    var interval = 330
    private var mappings: [String: RemoteShortcut] = [:]

    static func storage(_ model: MicModel) -> String { "micdesk.preview.v1." + model.rawValue }

    subscript(button: MicTwoKey, press: Press) -> RemoteShortcut {
        get {
            if let stored = mappings[button.rawValue + press.rawValue] { return stored }
            let first = button == .link
            return RemoteShortcut(first && press == .single ? .dictate : .off)
        }
        set { mappings[button.rawValue + press.rawValue] = newValue }
    }

    static func restore(_ data: Data) -> Self {
        guard let profile = try? JSONDecoder().decode(Self.self, from: data),
              intervalRange.contains(profile.interval),
              profile.mappings.values.allSatisfy({
                  RemoteShortcut.keys.contains($0.key) && $0.modifiers.isSubset(of: RemoteShortcut.modifiers)
              }) else { return Self() }
        return profile
    }

    static func calibrated(_ elapsed: Int) -> Int? {
        guard (80...650).contains(elapsed) else { return nil }
        return min(650, max(180, elapsed + 60))
    }
}

/// Single, double and triple taps are exclusive. A preview can only produce a label.
/// When a delayed callback is superseded it cannot consume a newer gesture.
struct Rehearsal {
    private var pending: (button: MicTwoKey, time: Int, window: Int, press: Press)?
    private(set) var revision: UInt = 0

    mutating func cancel() {
        revision &+= 1
        pending = nil
    }

    mutating func tap(_ button: MicTwoKey, at ms: Int, interval: Int, triple: Bool = false) -> Press? {
        if let previous = pending, previous.button == button {
            let delta = ms - previous.time
            if delta >= 0 && delta < 60 { return nil }
            if delta >= 60 && delta <= previous.window {
                cancel()
                if previous.press == .double { return .triple }
                if !triple { return .double }
                pending = (button, ms, interval, .double)
                return nil
            }
        }
        cancel()
        if interval == 0 { return .single }
        pending = (button, ms, interval, .single)
        return nil
    }

    mutating func expire(_ token: UInt, at ms: Int) -> Press? {
        guard let previous = pending, token == revision, ms - previous.time >= previous.window else { return nil }
        cancel()
        return previous.press
    }
}
