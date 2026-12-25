import LapDuoCore
import SwiftUI

/// Lets users add, reorder, delete, or factory-reset AI Shortcut Macro buttons along the lower-display top rail.
struct AIMacroEditorSheet: View {
    @ObservedObject var settings: LapDuoSettingsStore
    @Environment(\.dismiss) private var dismiss

    @State private var newTitle = ""
    @State private var newKind: AIMacroActionKind = .sendPrompt
    @State private var newPayload = ""
    @State private var newWindowQuery = "Antigravity"
    @State private var newKey = "enter"
    @State private var newUseCtrl = false
    @State private var newAutoEnter = true

    var body: some View {
        NavigationStack {
            List {
                Section("新增自定义 AI 快捷宏") {
                    TextField("按键名称（如：继续修复 / 编译打包）", text: $newTitle)

                    Picker("动作类型", selection: $newKind) {
                        ForEach(AIMacroActionKind.allCases, id: \.self) { kind in
                            Text(kind.title).tag(kind)
                        }
                    }

                    switch newKind {
                    case .sendPrompt, .terminalCommand:
                        TextField(newKind == .sendPrompt ? "发往电脑的完整中文/英文指令" : "PowerShell 命令（如 git pull）", text: $newPayload)
                        Toggle("发送后自动敲回车 (Enter)", isOn: $newAutoEnter)
                    case .focusWindow:
                        TextField("窗口标题关键词（如 Antigravity / Chrome）", text: $newWindowQuery)
                        TextField("置顶后顺便输入的指令（可选）", text: $newPayload)
                    case .hotkey:
                        TextField("按键名（如 s / c / v / f5 / enter / esc）", text: $newKey)
                            .textInputAutocapitalization(.never)
                        Toggle("组合 Ctrl 键", isOn: $newUseCtrl)
                    }

                    Button {
                        addMacro()
                    } label: {
                        Label("添加到下半屏顶部宏按键栏", systemImage: "plus.circle.fill")
                            .font(.system(size: 14, weight: .bold))
                            .foregroundStyle(LapDuoTheme.amber)
                    }
                    .disabled(newTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }

                Section("当前宏按键排序（长按拖动或左滑删除）") {
                    ForEach(settings.aiMacros) { macro in
                        HStack(spacing: 10) {
                            Image(systemName: macro.sfSymbol)
                                .foregroundStyle(LapDuoTheme.color(fromHex: macro.accentHex))
                            VStack(alignment: .leading, spacing: 2) {
                                Text(macro.title)
                                    .font(.system(size: 14, weight: .bold))
                                Text(macroSummary(macro))
                                    .font(.system(size: 11.5, design: .monospaced))
                                    .foregroundStyle(LapDuoTheme.textSecondary)
                            }
                        }
                    }
                    .onDelete { offsets in
                        settings.aiMacros.remove(atOffsets: offsets)
                    }
                    .onMove { from, to in
                        settings.aiMacros.move(fromOffsets: from, toOffset: to)
                    }
                }

                Section {
                    Button(role: .destructive) {
                        settings.resetMacrosToDefault()
                    } label: {
                        Text("恢复出厂默认 AI 宏按键组")
                    }
                }
            }
            .navigationTitle("AI 快捷宏编组")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    EditButton()
                        .foregroundStyle(LapDuoTheme.cyan)
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") { dismiss() }
                        .foregroundStyle(LapDuoTheme.amber)
                }
            }
        }
        .preferredColorScheme(.dark)
    }

    private func addMacro() {
        let title = newTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { return }

        let icon: String
        let hex: String
        switch newKind {
        case .sendPrompt:
            icon = "sparkles"
            hex = "FF8A00"
        case .focusWindow:
            icon = "macwindow"
            hex = "38BDF8"
        case .hotkey:
            icon = "command"
            hex = "A78BFA"
        case .terminalCommand:
            icon = "terminal.fill"
            hex = "22C55E"
        }

        let macro = AIMacroButton(
            title: title,
            sfSymbol: icon,
            accentHex: hex,
            kind: newKind,
            textPayload: newPayload.trimmingCharacters(in: .whitespacesAndNewlines),
            submitEnter: newAutoEnter,
            key: newKey.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
            modifiers: newUseCtrl ? [.ctrl] : [],
            windowQuery: newWindowQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        )
        settings.aiMacros.insert(macro, at: 0)
        TapticEngineManager.shared.aiMacroFire()
        newTitle = ""
        newPayload = ""
    }

    private func macroSummary(_ m: AIMacroButton) -> String {
        switch m.kind {
        case .sendPrompt:
            return "直输: \(m.textPayload)\(m.submitEnter ? " ⏎" : "")"
        case .focusWindow:
            return "置顶窗口: \(m.windowQuery)"
        case .hotkey:
            let mods = m.modifiers.map { $0.rawValue.uppercased() }.joined(separator: "+")
            return mods.isEmpty ? m.key.uppercased() : "\(mods)+\(m.key.uppercased())"
        case .terminalCommand:
            return "PS> \(m.textPayload)"
        }
    }
}
