import LapDuoCore
import SwiftUI
import UIKit

/// Dedicated WeChat-Only Notification Settings, Apple APNs (Bark) Lock-Screen Push Setup & Inbox (`LapDuo 3.2`):
/// - Step 1: Install free open-source Bark from App Store -> paste its push URL -> 24/7 Apple APNs lock-screen cards
///   (even when iPhone is locked or LapDuo is swiped closed!), showing the LapDuo icon and jumping directly to PC WeChat.
/// - Step 2: Review recent PC WeChat messages & jump straight into PC WeChat with 1 tap.
struct WeChatInboxSheet: View {
    @ObservedObject var session: RemoteSessionClient
    @ObservedObject var manager: WeChatNotificationManager
    @ObservedObject var settings: LapDuoSettingsStore
    let activeHost: HostPairingPayload?
    var onJumpToWeChat: () -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @State private var barkInput: String = ""

    private var hasConfiguredBark: Bool {
        !settings.barkPushURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        NavigationStack {
            ZStack {
                LapDuoTheme.canvasBg.ignoresSafeArea()

                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        // 1. Apple APNs Lock-Screen Push (Bark) — 24/7 even when locked or app killed!
                        barkAPNsCard

                        // 2. WeChat-Only Filter Toggle Card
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
                                    .fill(hasConfiguredBark ? LapDuoTheme.emerald : (manager.isListeningBackgroundChannel ? LapDuoTheme.cyan : LapDuoTheme.textMuted))
                                    .frame(width: 7, height: 7)
                                Text(hasConfiguredBark
                                     ? "苹果官方 APNs 锁屏推送已绑定（杀后台照样秒弹）"
                                     : (manager.isListeningBackgroundChannel ? "App 内实时监听在线（绑定上方 Bark 后支持锁屏杀后台推送）" : "请先绑定主力电脑并配置 Bark 链接"))
                                    .font(.system(size: 11, design: .monospaced))
                                    .foregroundStyle(LapDuoTheme.textSecondary)
                            }
                        }
                        .padding(14)
                        .background(
                            RoundedRectangle(cornerRadius: 14, style: .continuous)
                                .fill(LapDuoTheme.surface)
                        )

                        // 3. Recent WeChat Messages List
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
                                Text("电脑微信保持打开（叠在其他窗口后面也行），收到新消息将立刻推送到你的锁屏，点通知直接跳回折本切到微信。")
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(LapDuoTheme.textMuted)
                                    .multilineTextAlignment(.center)
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 28)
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
            .navigationTitle("微信锁屏通知")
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
            barkInput = settings.barkPushURL
            manager.markAllRead()
            manager.refreshAuthorizationStatus()
        }
    }

    // MARK: - Apple APNs Lock-Screen Push Setup Card (Bark)

    private var barkAPNsCard: some View {
        VStack(alignment: .leading, spacing: 11) {
            HStack(spacing: 8) {
                ZStack {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(LapDuoTheme.emerald.opacity(0.18))
                        .frame(width: 30, height: 30)
                    Image(systemName: "bell.badge.fill")
                        .font(.system(size: 14, weight: .bold))
                        .foregroundStyle(LapDuoTheme.emerald)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text("iPhone 锁屏官方推送（Bark · 杀后台也秒弹）")
                        .font(.system(size: 13.5, weight: .bold))
                        .foregroundStyle(LapDuoTheme.textPrimary)
                    Text("通过苹果官方 APNs 推送 · 点击锁屏通知直接打开折本切到微信")
                        .font(.system(size: 11))
                        .foregroundStyle(LapDuoTheme.textSecondary)
                }
            }

            HStack(spacing: 8) {
                Button {
                    if let url = URL(string: "https://apps.apple.com/app/id1403753865") {
                        openURL(url)
                    }
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "arrow.down.app.fill")
                            .font(.system(size: 11.5, weight: .semibold))
                        Text("1. 去 App Store 装 Bark")
                            .font(.system(size: 11.5, weight: .semibold))
                    }
                    .foregroundStyle(LapDuoTheme.textPrimary)
                    .padding(.horizontal, 10)
                    .frame(height: 32)
                    .background(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(LapDuoTheme.surfaceElevated)
                            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(LapDuoTheme.borderSubtle, lineWidth: 0.8))
                    )
                }
                .buttonStyle(.plain)

                Button {
                    if let clip = UIPasteboard.general.string?.trimmingCharacters(in: .whitespacesAndNewlines), !clip.isEmpty {
                        barkInput = clip
                        TapticEngineManager.shared.mechKeyPress(isModifier: false)
                    }
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "doc.on.clipboard.fill")
                            .font(.system(size: 11.5, weight: .semibold))
                        Text("2. 粘贴 Bark 链接")
                            .font(.system(size: 11.5, weight: .semibold))
                    }
                    .foregroundStyle(LapDuoTheme.emerald)
                    .padding(.horizontal, 10)
                    .frame(height: 32)
                    .background(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(LapDuoTheme.emerald.opacity(0.16))
                    )
                }
                .buttonStyle(.plain)
            }

            TextField("粘贴 Bark 里的推送链接（如 https://api.day.app/你的Key）", text: $barkInput)
                .font(.system(size: 12.5, design: .monospaced))
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .padding(.horizontal, 10)
                .frame(height: 38)
                .background(
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .fill(Color.black.opacity(0.45))
                        .overlay(
                            RoundedRectangle(cornerRadius: 9, style: .continuous)
                                .strokeBorder(LapDuoTheme.emerald.opacity(0.32), lineWidth: 0.8)
                        )
                )

            HStack(spacing: 8) {
                Button {
                    TapticEngineManager.shared.aiMacroFire()
                    let cleaned = barkInput.trimmingCharacters(in: .whitespacesAndNewlines)
                    settings.barkPushURL = cleaned
                    session.syncBarkConfig(barkUrl: cleaned, for: activeHost, testPush: !cleaned.isEmpty)
                } label: {
                    HStack(spacing: 6) {
                        if session.isSyncingBark {
                            ProgressView()
                                .scaleEffect(0.75)
                                .tint(Color.black)
                        } else {
                            Image(systemName: "paperplane.fill")
                                .font(.system(size: 12, weight: .bold))
                        }
                        Text(barkInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "清除绑定" : "3. 保存并发送锁屏测试通知")
                            .font(.system(size: 12.5, weight: .bold))
                    }
                    .foregroundStyle(Color.black)
                    .frame(maxWidth: .infinity)
                    .frame(height: 38)
                    .background(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(LapDuoTheme.emerald)
                    )
                }
                .buttonStyle(.plain)
                .disabled(session.isSyncingBark)
            }

            if let msg = session.barkSyncMessage {
                Text(msg)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(LapDuoTheme.emerald)
            }
        }
        .padding(14)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(LapDuoTheme.surface)
                .overlay(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .strokeBorder(LapDuoTheme.emerald.opacity(0.35), lineWidth: 1)
                )
        )
    }

    private static func formatTime(_ epoch: Int64) -> String {
        let d = Date(timeIntervalSince1970: TimeInterval(epoch))
        let f = DateFormatter()
        f.dateFormat = "HH:mm"
        return f.string(from: d)
    }
}
