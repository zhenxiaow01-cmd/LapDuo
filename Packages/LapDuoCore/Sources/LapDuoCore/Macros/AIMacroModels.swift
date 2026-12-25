import Foundation

/// Action type executed when tapping an AI Macro capsule on the top strip of the lower display.
public enum AIMacroActionKind: String, Codable, CaseIterable, Equatable, Sendable {
    /// Injects full UTF-8 Chinese/English prompt into the active PC window input (optional auto-Enter).
    case sendPrompt = "send_prompt"
    /// Brings a matching PC window (e.g. "Antigravity", "Code", "Chrome") to the foreground, optionally sending text.
    case focusWindow = "focus_window"
    /// Triggers a keyboard shortcut combination (e.g. Ctrl+C, Ctrl+V, Alt+Tab, Win+D, Enter, Esc).
    case hotkey = "hotkey"
    /// Executes a shell command directly in the Remote PowerShell Terminal session.
    case terminalCommand = "terminal_command"

    public var title: String {
        switch self {
        case .sendPrompt: return "发送指令到焦点窗口"
        case .focusWindow: return "激活指定电脑窗口"
        case .hotkey: return "发送键盘快捷键"
        case .terminalCommand: return "远程终端执行命令"
        }
    }
}

/// Customizable AI Shortcut Macro button displayed along the top edge of the lower foldable screen.
public struct AIMacroButton: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var title: String
    public var subtitle: String
    public var sfSymbol: String
    public var accentHex: String
    public var kind: AIMacroActionKind
    public var textPayload: String
    public var submitEnter: Bool
    public var key: String
    public var modifiers: [RemoteKeyModifier]
    public var windowQuery: String

    public init(
        id: String = UUID().uuidString,
        title: String,
        subtitle: String = "",
        sfSymbol: String,
        accentHex: String = "FF8A00",
        kind: AIMacroActionKind,
        textPayload: String = "",
        submitEnter: Bool = true,
        key: String = "",
        modifiers: [RemoteKeyModifier] = [],
        windowQuery: String = ""
    ) {
        self.id = id
        self.title = title
        self.subtitle = subtitle
        self.sfSymbol = sfSymbol
        self.accentHex = accentHex
        self.kind = kind
        self.textPayload = textPayload
        self.submitEnter = submitEnter
        self.key = key
        self.modifiers = modifiers
        self.windowQuery = windowQuery
    }

    // Backward-compatible decoding so future schema additions never wipe user macros on update.
    enum CodingKeys: String, CodingKey {
        case id, title, subtitle, sfSymbol, accentHex, kind, textPayload, submitEnter, key, modifiers, windowQuery
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try c.decodeIfPresent(String.self, forKey: .id) ?? UUID().uuidString
        self.title = try c.decode(String.self, forKey: .title)
        self.subtitle = try c.decodeIfPresent(String.self, forKey: .subtitle) ?? ""
        self.sfSymbol = try c.decodeIfPresent(String.self, forKey: .sfSymbol) ?? "bolt.fill"
        self.accentHex = try c.decodeIfPresent(String.self, forKey: .accentHex) ?? "FF8A00"
        self.kind = try c.decodeIfPresent(AIMacroActionKind.self, forKey: .kind) ?? .sendPrompt
        self.textPayload = try c.decodeIfPresent(String.self, forKey: .textPayload) ?? ""
        self.submitEnter = try c.decodeIfPresent(Bool.self, forKey: .submitEnter) ?? true
        self.key = try c.decodeIfPresent(String.self, forKey: .key) ?? ""
        self.modifiers = try c.decodeIfPresent([RemoteKeyModifier].self, forKey: .modifiers) ?? []
        self.windowQuery = try c.decodeIfPresent(String.self, forKey: .windowQuery) ?? ""
    }

    /// Converts this macro button into one or more protocol envelopes ready to send over WebSocket.
    public func buildEnvelopes() -> [LapDuoClientEnvelope] {
        switch kind {
        case .sendPrompt:
            guard !textPayload.isEmpty else { return [] }
            return [.injectText(textPayload, submitEnter: submitEnter)]
        case .focusWindow:
            var list: [LapDuoClientEnvelope] = [.focusWindow(titleQuery: windowQuery)]
            if !textPayload.isEmpty {
                list.append(.injectText(textPayload, submitEnter: submitEnter))
            }
            return list
        case .hotkey:
            guard !key.isEmpty else { return [] }
            return [.keyEvent(key: key, modifiers: modifiers, action: .tap)]
        case .terminalCommand:
            guard !textPayload.isEmpty else { return [] }
            let cmd = submitEnter ? (textPayload.hasSuffix("\n") ? textPayload : textPayload + "\r\n") : textPayload
            return [.terminalInput(cmd)]
        }
    }

    /// Built-in factory presets tailored for AI Vibe Coding (Antigravity / Claude / Cursor) & remote PC ops.
    public static let defaultPresets: [AIMacroButton] = [
        AIMacroButton(
            id: "macro-continue",
            title: "继续 ⏎",
            subtitle: "一键推进 Agent",
            sfSymbol: "play.fill",
            accentHex: "FF8A00",
            kind: .sendPrompt,
            textPayload: "继续",
            submitEnter: true
        ),
        AIMacroButton(
            id: "macro-approve",
            title: "确认执行",
            subtitle: "同意方案并开干",
            sfSymbol: "checkmark.seal.fill",
            accentHex: "22C55E",
            kind: .sendPrompt,
            textPayload: "确认，直接执行并在完成后自检汇报",
            submitEnter: true
        ),
        AIMacroButton(
            id: "macro-focus-agy",
            title: "切反重力",
            subtitle: "置顶 Antigravity",
            sfSymbol: "sparkles.rectangle.stack.fill",
            accentHex: "38BDF8",
            kind: .focusWindow,
            windowQuery: "Antigravity"
        ),
        AIMacroButton(
            id: "macro-enter",
            title: "回车 ⏎",
            subtitle: "Enter",
            sfSymbol: "return",
            accentHex: "E2E8F0",
            kind: .hotkey,
            key: "enter"
        ),
        AIMacroButton(
            id: "macro-esc",
            title: "中断 Esc",
            subtitle: "取消/退出弹窗",
            sfSymbol: "escape",
            accentHex: "F43F5E",
            kind: .hotkey,
            key: "esc"
        ),
        AIMacroButton(
            id: "macro-paste",
            title: "粘贴 ^V",
            subtitle: "Ctrl + V",
            sfSymbol: "doc.on.clipboard.fill",
            accentHex: "A78BFA",
            kind: .hotkey,
            key: "v",
            modifiers: [.ctrl]
        ),
        AIMacroButton(
            id: "macro-ctrl-c",
            title: "终止 ^C",
            subtitle: "Ctrl + C",
            sfSymbol: "stop.circle.fill",
            accentHex: "FB7185",
            kind: .hotkey,
            key: "c",
            modifiers: [.ctrl]
        ),
        AIMacroButton(
            id: "macro-qa",
            title: "回归自检",
            subtitle: "要求实测无误再交",
            sfSymbol: "checkmark.shield.fill",
            accentHex: "14B8A6",
            kind: .sendPrompt,
            textPayload: "请完整跑一遍回归自检，确认无报错后再把结果发我",
            submitEnter: true
        ),
        AIMacroButton(
            id: "macro-git-status",
            title: "Git 状态",
            subtitle: "终端查改动",
            sfSymbol: "point.3.connected.trianglepath.dotted",
            accentHex: "F59E0B",
            kind: .terminalCommand,
            textPayload: "git status -sb",
            submitEnter: true
        )
    ]
}
