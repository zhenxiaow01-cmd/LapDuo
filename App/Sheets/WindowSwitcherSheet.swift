import LapDuoCore
import SwiftUI

/// Lists open desktop windows on the remote Windows PC so users can jump straight to Antigravity, IDE, Browser, or Terminal.
struct WindowSwitcherSheet: View {
    @ObservedObject var session: RemoteSessionClient
    @ObservedObject var settings: LapDuoSettingsStore
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ZStack {
                LapDuoTheme.canvasBg.ignoresSafeArea()

                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        if !session.monitors.isEmpty {
                            Text("显示器切换")
                                .font(.system(size: 12, weight: .bold))
                                .foregroundStyle(LapDuoTheme.textSecondary)

                            ScrollView(.horizontal, showsIndicators: false) {
                                HStack(spacing: 8) {
                                    ForEach(session.monitors) { mon in
                                        let selected = session.activeMonitorId == mon.id
                                        Button {
                                            TapticEngineManager.shared.mechKeyPress(isModifier: true)
                                            session.selectMonitor(mon.id, fps: settings.streamFPS, quality: settings.streamQuality)
                                        } label: {
                                            VStack(alignment: .leading, spacing: 2) {
                                                Text(mon.name)
                                                    .font(.system(size: 12.5, weight: .bold))
                                                Text("\(mon.width)×\(mon.height)")
                                                    .font(.system(size: 11, design: .monospaced))
                                            }
                                            .foregroundStyle(selected ? Color.black : LapDuoTheme.textPrimary)
                                            .padding(.horizontal, 12)
                                            .padding(.vertical, 8)
                                            .background(
                                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                                    .fill(selected ? LapDuoTheme.amber : LapDuoTheme.surface)
                                            )
                                        }
                                        .buttonStyle(.plain)
                                    }
                                }
                            }
                        }

                        HStack {
                            Text("电脑活跃窗口 (\(session.remoteWindows.count))")
                                .font(.system(size: 12, weight: .bold))
                                .foregroundStyle(LapDuoTheme.textSecondary)
                            Spacer()
                            Button {
                                session.refreshWindows()
                            } label: {
                                Label("刷新", systemImage: "arrow.clockwise")
                                    .font(.system(size: 12, weight: .semibold))
                                    .foregroundStyle(LapDuoTheme.amber)
                            }
                        }

                        if session.remoteWindows.isEmpty {
                            Text("暂未读取到窗口列表，点击右上角刷新或直接使用『切反重力』宏。")
                                .font(.system(size: 13))
                                .foregroundStyle(LapDuoTheme.textMuted)
                                .padding(.vertical, 24)
                        } else {
                            ForEach(session.remoteWindows) { win in
                                let pinQuery = win.processName.replacingOccurrences(of: ".exe", with: "")
                                let isPinned = settings.isAppPinned(query: pinQuery)
                                HStack(spacing: 8) {
                                    Button {
                                        session.focusRemoteWindow(win)
                                        dismiss()
                                    } label: {
                                        HStack(spacing: 10) {
                                            Circle()
                                                .fill(win.isForeground ? LapDuoTheme.emerald : LapDuoTheme.textMuted)
                                                .frame(width: 8, height: 8)
                                            VStack(alignment: .leading, spacing: 3) {
                                                Text(win.title)
                                                    .font(.system(size: 13.5, weight: .semibold))
                                                    .foregroundStyle(LapDuoTheme.textPrimary)
                                                    .lineLimit(1)
                                                Text(win.processName)
                                                    .font(.system(size: 11, design: .monospaced))
                                                    .foregroundStyle(LapDuoTheme.textSecondary)
                                            }
                                            Spacer()
                                            Text(win.isForeground ? "当前前台" : "置顶")
                                                .font(.system(size: 11.5, weight: .bold))
                                                .foregroundStyle(win.isForeground ? LapDuoTheme.emerald : LapDuoTheme.amber)
                                        }
                                        .contentShape(Rectangle())
                                    }
                                    .buttonStyle(.plain)

                                    Button {
                                        TapticEngineManager.shared.mechKeyPress(isModifier: false)
                                        settings.togglePinnedApp(title: pinQuery, query: pinQuery)
                                    } label: {
                                        Image(systemName: isPinned ? "star.fill" : "star")
                                            .font(.system(size: 13, weight: .semibold))
                                            .foregroundStyle(isPinned ? LapDuoTheme.emerald : LapDuoTheme.textMuted)
                                            .frame(width: 30, height: 30)
                                            .background(Circle().fill(Color.white.opacity(0.06)))
                                    }
                                    .buttonStyle(.plain)
                                    .accessibilityLabel(isPinned ? "取消固定到应用直达栏" : "固定到应用直达栏")
                                }
                                .padding(12)
                                .background(
                                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                                        .fill(LapDuoTheme.surface)
                                        .overlay(
                                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                                .strokeBorder(win.isForeground ? LapDuoTheme.emerald.opacity(0.45) : LapDuoTheme.borderSubtle, lineWidth: 1)
                                        )
                                )
                            }
                        }
                    }
                    .padding(16)
                }
            }
            .navigationTitle("远程窗口与显示器")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") { dismiss() }
                        .foregroundStyle(LapDuoTheme.amber)
                }
            }
        }
        .preferredColorScheme(.dark)
    }
}
