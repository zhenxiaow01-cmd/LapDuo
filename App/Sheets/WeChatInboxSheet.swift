import LapDuoCore
import SwiftUI
import UIKit

/// Dedicated WeChat-Only Notification Settings & Recent Message Inbox (`LapDuo 3.1`):
/// - Lets the user toggle WeChat-only notifications, grant iOS Notification permission,
///   review recent PC WeChat messages (with crisp preview thumbnails), and jump straight into PC WeChat.
struct WeChatInboxSheet: View {
    @ObservedObject var manager: WeChatNotificationManager
    @ObservedObject var settings: LapDuoSettingsStore
    var onJumpToWeChat: () -> Void

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ZStack {
                LapDuoTheme.canvasBg.ignoresSafeArea()

                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        // 1. Toggle Card
                        VStack(alignment: .leading, spacing: 10) {
                            Toggle(isOn: $settings.wechatNotificationsEnabled) {
                                VStack(alignment: .leading, spacing: 3) {
                                    HStack(spacing: 6) {
                                        Image(systemName: "message.badge.filled.fill")
                                            .foregroundStyle(LapDuoTheme.emerald)
                                        Text("仅通知电脑微信消息")
                                            .font(.system(size: 14.5, weight: .bold))
                                            .foregroundStyle(LapDuoTheme.textPrimary)
                                    }
                                    Text("只监听 Weixin.exe / WeChat.exe 的新消息，绝不推送其他软件弹窗")
                                        .font(.system(size: 11.5))
                                        .foregroundStyle(LapDuoTheme.textSecondary)
                                }
                            }
                            .tint(LapDuoTheme.emerald)

                            HStack(spacing: 8) {
                                Circle()
                                    .fill(manager.isListeningBackgroundChannel ? LapDuoTheme.emerald : LapDuoTheme.textMuted)
                                    .frame(width: 7, height: 7)
                                Text(manager.isListeningBackgroundChannel ? "加密推送通道在线 · 主页与远控均可实时接收" : "开启后自动监听已绑定的主力电脑微信")
                                    .font(.system(size: 11, design: .monospaced))
                                    .foregroundStyle(LapDuoTheme.textSecondary)
                            }

                            if manager.authorizationStatus != .authorized {
                                Button {
                                    manager.requestAuthorization()
                                } label: {
                                    HStack(spacing: 6) {
                                        Image(systemName: "bell.badge.fill")
                                        Text("开启 iOS 系统通知权限（锁屏/后台可弹窗）")
                                            .font(.system(size: 12.5, weight: .semibold))
                                    }
                                    .foregroundStyle(Color.black)
                                    .frame(maxWidth: .infinity)
                                    .frame(height: 36)
                                    .background(
                                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                                            .fill(LapDuoTheme.emerald)
                                    )
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(14)
                        .background(
                            RoundedRectangle(cornerRadius: 14, style: .continuous)
                                .fill(LapDuoTheme.surface)
                        )

                        // 2. Recent WeChat Messages List
                        HStack {
                            Text("最近收到的微信消息 (\(manager.recentMessages.count))")
                                .font(.system(size: 12, weight: .bold))
                                .foregroundStyle(LapDuoTheme.textSecondary)
                            Spacer()
                            if !manager.recentMessages.isEmpty {
                                Button("清空记录") {
                                    manager.clearHistory()
                                }
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(LapDuoTheme.textMuted)
                            }
                        }

                        if manager.recentMessages.isEmpty {
                            VStack(spacing: 8) {
                                Image(systemName: "message")
                                    .font(.system(size: 26, weight: .light))
                                    .foregroundStyle(LapDuoTheme.textMuted)
                                Text("暂无新的电脑微信消息")
                                    .font(.system(size: 13.5, weight: .semibold))
                                    .foregroundStyle(LapDuoTheme.textSecondary)
                                Text("电脑微信保持打开（可在其他窗口后面）或开启新消息弹窗时，收到新消息会第一时间推送到这里。")
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(LapDuoTheme.textMuted)
                                    .multilineTextAlignment(.center)
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 32)
                            .padding(.horizontal, 16)
                            .background(
                                RoundedRectangle(cornerRadius: 14, style: .continuous)
                                    .fill(LapDuoTheme.surface.opacity(0.65))
                            )
                        } else {
                            ForEach(manager.recentMessages) { item in
                                Button {
                                    TapticEngineManager.shared.mechKeyPress(isModifier: true)
                                    dismiss()
                                    onJumpToWeChat()
                                } label: {
                                    VStack(alignment: .leading, spacing: 8) {
                                        HStack(spacing: 8) {
                                            ZStack {
                                                Circle()
                                                    .fill(LapDuoTheme.emerald.opacity(0.18))
                                                    .frame(width: 28, height: 28)
                                                Image(systemName: "message.fill")
                                                    .font(.system(size: 12, weight: .semibold))
                                                    .foregroundStyle(LapDuoTheme.emerald)
                                            }
                                            VStack(alignment: .leading, spacing: 2) {
                                                Text(item.sender)
                                                    .font(.system(size: 14, weight: .bold))
                                                    .foregroundStyle(LapDuoTheme.textPrimary)
                                                    .lineLimit(1)
                                                Text(item.preview)
                                                    .font(.system(size: 12.5))
                                                    .foregroundStyle(LapDuoTheme.textSecondary)
                                                    .lineLimit(2)
                                                    .multilineTextAlignment(.leading)
                                            }
                                            Spacer()
                                            VStack(alignment: .trailing, spacing: 3) {
                                                Text(Self.formatTime(item.timestamp))
                                                    .font(.system(size: 10.5, design: .monospaced))
                                                    .foregroundStyle(LapDuoTheme.textMuted)
                                                Text("去回复 ›")
                                                    .font(.system(size: 11, weight: .semibold))
                                                    .foregroundStyle(LapDuoTheme.emerald)
                                            }
                                        }

                                        if let b64 = item.thumbnailBase64,
                                           let data = Data(base64Encoded: b64),
                                           let uiImg = UIImage(data: data) {
                                            Image(uiImage: uiImg)
                                                .resizable()
                                                .aspectRatio(contentMode: .fit)
                                                .frame(maxHeight: 58, alignment: .leading)
                                                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                                        }
                                    }
                                    .padding(12)
                                    .background(
                                        RoundedRectangle(cornerRadius: 13, style: .continuous)
                                            .fill(LapDuoTheme.surface)
                                            .overlay(
                                                RoundedRectangle(cornerRadius: 13, style: .continuous)
                                                    .strokeBorder(LapDuoTheme.emerald.opacity(0.24), lineWidth: 0.8)
                                            )
                                    )
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                    .padding(16)
                }
            }
            .navigationTitle("电脑微信消息通知")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") { dismiss() }
                        .foregroundStyle(LapDuoTheme.emerald)
                }
            }
        }
        .preferredColorScheme(.dark)
        .onAppear {
            manager.markAllRead()
            manager.refreshAuthorizationStatus()
        }
    }

    private static func formatTime(_ epoch: Int64) -> String {
        let d = Date(timeIntervalSince1970: TimeInterval(epoch))
        let f = DateFormatter()
        f.dateFormat = "HH:mm"
        return f.string(from: d)
    }
}
