import LapDuoCore
import SwiftUI

/// Custom Quick Phrases & Combo Hotkey Drawer (`LapDuo 3.1`):
/// - Tab 1: 1-tap text injection for high-frequency Chinese/English replies, addresses, signatures, or prompts.
/// - Tab 2: 1-tap Windows combo hotkeys (`Win+Shift+S`, `Ctrl+C/V/Z/A`, `Alt+Tab`, `Ctrl+W`, `Win+D`) + custom creator.
struct PhraseDeckSheet: View {
    @ObservedObject var session: RemoteSessionClient
    @ObservedObject var settings: LapDuoSettingsStore
    @Environment(\.dismiss) private var dismiss

    @State private var selectedTab: Int = 0
    @State private var showAddPhrase = false
    @State private var showAddHotkey = false

    // New phrase form
    @State private var newPhraseTitle = ""
    @State private var newPhraseContent = ""
    @State private var newPhraseAutoEnter = false

    // New hotkey form
    @State private var newHotkeyTitle = ""
    @State private var newHotkeyKey = "s"
    @State private var newHotkeyMods: Set<RemoteKeyModifier> = [.ctrl]

    private let commonKeys = ["c", "v", "x", "z", "a", "s", "w", "t", "f", "d", "l", "tab", "esc", "enter", "f5"]

    var body: some View {
        NavigationStack {
            ZStack {
                LapDuoTheme.canvasBg.ignoresSafeArea()

                VStack(spacing: 12) {
                    Picker("抽屉类型", selection: $selectedTab) {
                        Text("常用话术 (\(settings.quickPhrases.count))").tag(0)
                        Text("组合热键 (\(settings.customHotkeys.count))").tag(1)
                    }
                    .pickerStyle(.segmented)
                    .padding(.horizontal, 16)
                    .padding(.top, 8)

                    ScrollView {
                        if selectedTab == 0 {
                            phrasesSection
                        } else {
                            hotkeysSection
                        }
                    }
                }
            }
            .navigationTitle("常用话术与组合热键")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        if selectedTab == 0 {
                            showAddPhrase = true
                        } else {
                            showAddHotkey = true
                        }
                    } label: {
                        Label("新增", systemImage: "plus")
                            .foregroundStyle(LapDuoTheme.emerald)
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") { dismiss() }
                        .foregroundStyle(LapDuoTheme.emerald)
                }
            }
            .sheet(isPresented: $showAddPhrase) {
                addPhraseSheet
                    .presentationDetents([.medium])
            }
            .sheet(isPresented: $showAddHotkey) {
                addHotkeySheet
                    .presentationDetents([.medium])
            }
        }
        .preferredColorScheme(.dark)
    }

    // MARK: - Tab 1: Quick Phrases

    private var phrasesSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("点一下直接无损输入到电脑当前光标处")
                .font(.system(size: 11.5))
                .foregroundStyle(LapDuoTheme.textSecondary)

            ForEach(settings.quickPhrases) { item in
                HStack(spacing: 10) {
                    Button {
                        TapticEngineManager.shared.aiMacroFire()
                        session.injectPromptText(item.content, submitEnter: item.submitEnter)
                        dismiss()
                    } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            HStack(spacing: 6) {
                                Text(item.title)
                                    .font(.system(size: 14, weight: .bold))
                                    .foregroundStyle(LapDuoTheme.textPrimary)
                                Text(item.submitEnter ? "发送并回车 ⏎" : "仅填入光标")
                                    .font(.system(size: 10, weight: .semibold))
                                    .foregroundStyle(item.submitEnter ? LapDuoTheme.emerald : LapDuoTheme.textSecondary)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(
                                        Capsule().fill(item.submitEnter ? LapDuoTheme.emerald.opacity(0.16) : Color.white.opacity(0.08))
                                    )
                            }
                            Text(item.content)
                                .font(.system(size: 12))
                                .foregroundStyle(LapDuoTheme.textSecondary)
                                .lineLimit(2)
                                .multilineTextAlignment(.leading)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)

                    Button {
                        settings.removePhrase(id: item.id)
                    } label: {
                        Image(systemName: "trash")
                            .font(.system(size: 12.5))
                            .foregroundStyle(LapDuoTheme.textMuted)
                            .frame(width: 30, height: 30)
                    }
                    .buttonStyle(.plain)
                }
                .padding(12)
                .background(
                    RoundedRectangle(cornerRadius: 13, style: .continuous)
                        .fill(LapDuoTheme.surface)
                        .overlay(
                            RoundedRectangle(cornerRadius: 13, style: .continuous)
                                .strokeBorder(LapDuoTheme.borderSubtle, lineWidth: 0.8)
                        )
                )
            }
        }
        .padding(.horizontal, 16)
        .padding(.bottom, 20)
    }

    // MARK: - Tab 2: Combo Hotkeys

    private var hotkeysSection: some View {
        let cols = [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)]
        return VStack(alignment: .leading, spacing: 10) {
            Text("点一下直接触发 Windows 组合快捷键")
                .font(.system(size: 11.5))
                .foregroundStyle(LapDuoTheme.textSecondary)

            LazyVGrid(columns: cols, spacing: 10) {
                ForEach(settings.customHotkeys) { hk in
                    ZStack(alignment: .topTrailing) {
                        Button {
                            TapticEngineManager.shared.mechKeyPress(isModifier: true)
                            session.sendKey(key: hk.key, modifiers: hk.modifiers)
                            dismiss()
                        } label: {
                            VStack(alignment: .leading, spacing: 6) {
                                Image(systemName: hk.sfSymbol)
                                    .font(.system(size: 15, weight: .semibold))
                                    .foregroundStyle(LapDuoTheme.emerald)
                                Text(hk.title)
                                    .font(.system(size: 13.5, weight: .bold))
                                    .foregroundStyle(LapDuoTheme.textPrimary)
                                    .lineLimit(1)
                                Text(hk.shortcutLabel)
                                    .font(.system(size: 11, weight: .semibold, design: .monospaced))
                                    .foregroundStyle(LapDuoTheme.textSecondary)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(12)
                            .background(
                                RoundedRectangle(cornerRadius: 13, style: .continuous)
                                    .fill(LapDuoTheme.surface)
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 13, style: .continuous)
                                            .strokeBorder(LapDuoTheme.borderSubtle, lineWidth: 0.8)
                                    )
                            )
                        }
                        .buttonStyle(.plain)

                        Button {
                            settings.removeHotkey(id: hk.id)
                        } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 9.5, weight: .bold))
                                .foregroundStyle(LapDuoTheme.textMuted)
                                .frame(width: 24, height: 24)
                        }
                        .buttonStyle(.plain)
                        .padding(4)
                    }
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.bottom, 20)
    }

    // MARK: - Add Phrase / Hotkey Modals

    private var addPhraseSheet: some View {
        NavigationStack {
            Form {
                Section("短语标题（显示在按钮上）") {
                    TextField("例如：报关资料地址 / 英文跟进", text: $newPhraseTitle)
                }
                Section("要注入到电脑的完整内容") {
                    TextEditor(text: $newPhraseContent)
                        .frame(minHeight: 96)
                }
                Section {
                    Toggle("发送后自动按回车 (Enter)", isOn: $newPhraseAutoEnter)
                        .tint(LapDuoTheme.emerald)
                }
            }
            .navigationTitle("新增常用话术")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("取消") { showAddPhrase = false }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("保存") {
                        let t = newPhraseTitle.trimmingCharacters(in: .whitespacesAndNewlines)
                        let c = newPhraseContent.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !t.isEmpty, !c.isEmpty else { return }
                        settings.addPhrase(QuickPhraseItem(title: t, content: c, submitEnter: newPhraseAutoEnter))
                        newPhraseTitle = ""
                        newPhraseContent = ""
                        newPhraseAutoEnter = false
                        showAddPhrase = false
                    }
                    .fontWeight(.bold)
                    .foregroundStyle(LapDuoTheme.emerald)
                }
            }
        }
        .preferredColorScheme(.dark)
    }

    private var addHotkeySheet: some View {
        NavigationStack {
            Form {
                Section("名称") {
                    TextField("例如：打开资源管理器 / 刷新页面", text: $newHotkeyTitle)
                }
                Section("修饰键（可多选）") {
                    HStack(spacing: 8) {
                        ForEach(RemoteKeyModifier.allCases, id: \.self) { mod in
                            let on = newHotkeyMods.contains(mod)
                            Button {
                                if on { newHotkeyMods.remove(mod) } else { newHotkeyMods.insert(mod) }
                            } label: {
                                Text(mod.rawValue.capitalized)
                                    .font(.system(size: 12.5, weight: .bold, design: .monospaced))
                                    .foregroundStyle(on ? Color.black : LapDuoTheme.textPrimary)
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 7)
                                    .background(
                                        Capsule().fill(on ? LapDuoTheme.emerald : LapDuoTheme.surfaceElevated)
                                    )
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                Section("主键") {
                    Picker("主键", selection: $newHotkeyKey) {
                        ForEach(commonKeys, id: \.self) { k in
                            Text(k.uppercased()).tag(k)
                        }
                    }
                }
            }
            .navigationTitle("新增组合热键")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("取消") { showAddHotkey = false }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("保存") {
                        let t = newHotkeyTitle.trimmingCharacters(in: .whitespacesAndNewlines)
                        let orderedMods = RemoteKeyModifier.allCases.filter { newHotkeyMods.contains($0) }
                        guard !t.isEmpty else { return }
                        settings.addHotkey(CustomHotkeyItem(title: t, key: newHotkeyKey, modifiers: orderedMods))
                        newHotkeyTitle = ""
                        showAddHotkey = false
                    }
                    .fontWeight(.bold)
                    .foregroundStyle(LapDuoTheme.emerald)
                }
            }
        }
        .preferredColorScheme(.dark)
    }
}
