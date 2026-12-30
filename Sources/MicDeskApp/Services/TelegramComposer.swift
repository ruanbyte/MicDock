import AppKit

/// Telegram for macOS exposes the composer as a direct window child through
/// AXParent, but enumerates it under an anonymous wrapper. Do not walk chats,
/// lists or the window's unrelated buttons looking for a possible Send action.
@MainActor
struct TelegramComposer {
    private let window: AXUIElement
    private let editor: AXUIElement
    private let wrapper: AXUIElement
    private let header: AXUIElement
    private let heading: [String]
    private let conversation: AXUIElement

    private static func value(_ node: AXUIElement, _ name: String) -> CFTypeRef? {
        var result: CFTypeRef?
        guard AXUIElementCopyAttributeValue(node, name as CFString, &result) == .success else { return nil }
        return result
    }
    private static func role(_ node: AXUIElement) -> String { value(node, "AXRole") as? String ?? "" }
    private static func children(_ node: AXUIElement) -> [AXUIElement] {
        value(node, "AXChildren") as? [AXUIElement] ?? []
    }

    nonisolated static func isMessageField(_ placeholder: String) -> Bool {
        ["Write a message...", "Write a message…", "输入消息...", "输入消息…", "输入消息",
         "輸入訊息...", "輸入訊息…", "輸入訊息"].contains(placeholder)
    }

    init?(window: AXUIElement, editor: AXUIElement) {
        guard Self.role(window) == "AXWindow", Self.value(window,"AXSubrole") as? String == "AXStandardWindow",
              Self.role(editor) == "AXTextArea",
              ["AXPlaceholderValue", "AXDescription", "AXTitle", "AXHelp"].contains(where: {
                  Self.isMessageField(Self.value(editor, $0) as? String ?? "")
              }) else { return nil }
        let top = Self.children(window)
        guard (8...32).contains(top.count) else { return nil }
        let roles = top.map { Self.role($0) }
        guard roles.filter({ $0 == "AXList" }).count == 1, let listIndex = roles.firstIndex(of: "AXList"),
              roles.filter({ $0 == "AXScrollArea" }).count == 1,
              !roles.contains("AXSheet"), !roles.contains("AXTextArea"),
              !roles.contains("") else { return nil }
        let groups = top.filter { Self.role($0) == "AXUnknown" }
        let inputs = groups.filter {
            let nodes = Self.children($0)
            return nodes.count == 1 && CFEqual(nodes[0], editor)
        }
        let headers = groups.filter {
            let nodes = Self.children($0)
            return (2...12).contains(nodes.count) && nodes.allSatisfy { Self.role($0) == "AXButton" }
        }
        guard headers.count == 1, let header = headers.first,
              inputs.count == 1, let wrapper = inputs.first else { return nil }
        // Include the accessible title of the chat. Two chats may share a
        // name, so keep both AX objects as well. No values are persisted.
        let heading = Self.children(header).map { Self.value($0, "AXDescription") as? String ?? "" }
        guard heading.contains(where: { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) else { return nil }
        self.window = window
        self.editor = editor
        self.wrapper = wrapper
        self.header = header
        self.heading = heading
        self.conversation = top[listIndex]
    }

    // A temporary failure to enumerate the input wrapper can be retried.
    // A changed recipient or an overlay cannot. This never authorizes a send.
    func anchorsIntact() -> Bool {
        let top = Self.children(window)
        let lists = top.filter { Self.role($0) == "AXList" }
        guard lists.count == 1, CFEqual(lists[0], conversation),
              top.contains(where: { CFEqual(header, $0) }),
              !top.contains(where: { ["AXSheet", "AXTextArea", "AXDialog"].contains(Self.role($0)) })
        else { return false }
        let buttons = Self.children(header)
        guard buttons.count == heading.count, buttons.allSatisfy({ Self.role($0) == "AXButton" }) else { return false }
        return buttons.map { Self.value($0, "AXDescription") as? String ?? "" } == heading
    }

    func current() -> Bool {
        guard let other = Self(window: window, editor: editor) else { return false }
        // The voice and send buttons replace each other and Telegram rebuilds
        // the outer wrapper. The actual editor, chat list and header stay put.
        return CFEqual(conversation, other.conversation) && CFEqual(header, other.header) &&
            heading == other.heading
    }

    func candidate() -> BoundSubmission? {
        guard let live = Self(window: window, editor: editor), CFEqual(conversation, live.conversation),
              CFEqual(header, live.header), heading == live.heading else { return nil }
        let top = Self.children(window)
        guard let index = top.firstIndex(where: { CFEqual($0, live.wrapper) }), index > 0 else { return nil }
        let button = top[index - 1]
        guard Self.role(button) == "AXButton", Self.value(button,"AXEnabled") as? Bool == true else { return nil }
        func names(_ node: AXUIElement) -> [String] {
            ["AXDescription","AXTitle","AXHelp"].compactMap { Self.value(node, $0) as? String }
        }
        guard !top.contains(where: {
            !CFEqual($0, button) && Self.role($0) == "AXButton" &&
                ReviewAction.resolve(names($0), app: DictationApp.telegram) == .send
        }) else { return nil }
        let labels = names(button)
        var attributes: CFArray?
        guard AXUIElementCopyActionNames(button, &attributes) == .success,
              let actions = attributes as? [String],
              let submission = Submission.resolve(app: DictationApp.telegram, labels: labels,
                                                  actions: actions, key: .returnKey),
              submission == .press(.send) else { return nil }
        return BoundSubmission(button: button, submission: submission)
    }
}
