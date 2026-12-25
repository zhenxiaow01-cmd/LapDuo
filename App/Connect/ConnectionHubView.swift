import LapDuoCore
import SwiftUI

/// Sunlogin-inspired dark hardware connection hub before entering the full-bleed half-fold session.
struct ConnectionHubView: View {
    @ObservedObject var session: RemoteSessionClient
    @ObservedObject var settings: LapDuoSettingsStore
    let posture: DuoLaptopPosture
    let hingeDegrees: Double?

    @State private var hostInput: String = ""
    @State private var portInput: String = "9480"
    @State private var pinInput: String = ""
    @State private var hostAliasInput: String = "我的 Windows 工作站"
    @State private var showQRScanner = false
    @State private var useTailscaleRoute = false

    var body: some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(alignment: .leading, spacing: 16) {
                heroHeader

                if case .failed(let message) = session.state {
                    HStack(spacing: 8) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(LapDuoTheme.crimson)
                        Text(message)
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundStyle(LapDuoTheme.textPrimary)
                    }
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(LapDuoTheme.crimson.opacity(0.16))
                            .overlay(
                                RoundedRectangle(cornerRadius: 12, style: .continuous)
                                    .strokeBorder(LapDuoTheme.crimson.opacity(0.45), lineWidth: 1)
                            )
                    )
                }

                // 1. Primary QR Scan & Manual Pair Card
                quickPairCard

                // 2. Saved PCs List
                if !settings.savedHosts.isEmpty {
                    savedHostsCard
                }

                // 3. Instant Offline Half-Fold Experience Sandbox
                sandboxPreviewCard

                // 4. Tactile & Foldable Preferences
                tactilePreferencesCard
            }
            .padding(.horizontal, 18)
            .padding(.top, 16)
            .padding(.bottom, 32)
        }
        .background(LapDuoTheme.canvasBg.ignoresSafeArea())
        .sheet(isPresented: $showQRScanner) {
            QRScannerSheet { payload in
                hostAliasInput = payload.hostName
                hostInput = payload.host
                portInput = String(payload.port)
                pinInput = payload.pin
                settings.upsertHost(payload)
                session.connect(payload: payload, preferTailscale: false, fps: settings.streamFPS, quality: settings.streamQuality)
            }
        }
    }

    private var heroHeader: some View {
        HStack(alignment: .center, spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: [LapDuoTheme.surfaceElevated, LapDuoTheme.surface],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
                    .frame(width: 52, height: 52)
                    .overlay(
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .strokeBorder(LapDuoTheme.amber.opacity(0.55), lineWidth: 1.2)
                    )

                Image(systemName: "laptopcomputer.and.iphone")
                    .font(.system(size: 23, weight: .semibold))
                    .foregroundStyle(LapDuoTheme.amber)
            }

            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    Text("折本 LapDuo")
                        .font(.system(size: 21, weight: .bold))
                        .foregroundStyle(LapDuoTheme.textPrimary)

                    Text(postureBadgeTitle)
                        .font(.system(size: 11, weight: .bold, design: .monospaced))
                        .foregroundStyle(Color.black)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 2.5)
                        .background(Capsule().fill(LapDuoTheme.amber))
                }

                Text("iPhone Duo 半折叠远程掌上笔记本 · 上屏 100% 零遮挡画面 · 下屏 Taptic 机械触控座 + AI 宏")
                    .font(.system(size: 12))
                    .foregroundStyle(LapDuoTheme.textSecondary)
            }
        }
    }

    private var quickPairCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("连接 Windows 被控端", systemImage: "bolt.horizontal.circle.fill")
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(LapDuoTheme.textPrimary)
                Spacer()
                Button {
                    TapticEngineManager.shared.mechKeyPress(isModifier: true)
                    showQRScanner = true
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "qrcode.viewfinder")
                        Text("扫码秒连")
                    }
                    .font(.system(size: 12.5, weight: .bold))
                    .foregroundStyle(Color.black)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(Capsule().fill(LapDuoTheme.amber))
                }
                .buttonStyle(.plain)
            }

            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("电脑 IP / Tailscale / 隧道域名")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(LapDuoTheme.textSecondary)
                    TextField("如 192.168.1.88 或 100.x.y.z", text: $hostInput)
                        .font(.system(size: 13.5, design: .monospaced))
                        .foregroundStyle(LapDuoTheme.textPrimary)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .padding(.horizontal, 10)
                        .frame(height: 38)
                        .background(
                            RoundedRectangle(cornerRadius: 9, style: .continuous)
                                .fill(LapDuoTheme.canvasBg)
                        )
                }

                VStack(alignment: .leading, spacing: 4) {
                    Text("端口")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(LapDuoTheme.textSecondary)
                    TextField("9480", text: $portInput)
                        .font(.system(size: 13.5, design: .monospaced))
                        .foregroundStyle(LapDuoTheme.textPrimary)
                        .keyboardType(.numberPad)
                        .padding(.horizontal, 10)
                        .frame(width: 76, height: 38)
                        .background(
                            RoundedRectangle(cornerRadius: 9, style: .continuous)
                                .fill(LapDuoTheme.canvasBg)
                        )
                }
            }

            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("6 位连接验证码 (PIN)")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(LapDuoTheme.textSecondary)
                    TextField("电脑端窗口显示的 PIN", text: $pinInput)
                        .font(.system(size: 13.5, design: .monospaced))
                        .foregroundStyle(LapDuoTheme.textPrimary)
                        .keyboardType(.asciiCapable)
                        .padding(.horizontal, 10)
                        .frame(height: 38)
                        .background(
                            RoundedRectangle(cornerRadius: 9, style: .continuous)
                                .fill(LapDuoTheme.canvasBg)
                        )
                }

                VStack(alignment: .leading, spacing: 4) {
                    Text("主机备注")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(LapDuoTheme.textSecondary)
                    TextField("办公电脑", text: $hostAliasInput)
                        .font(.system(size: 13))
                        .foregroundStyle(LapDuoTheme.textPrimary)
                        .padding(.horizontal, 10)
                        .frame(width: 124, height: 38)
                        .background(
                            RoundedRectangle(cornerRadius: 9, style: .continuous)
                                .fill(LapDuoTheme.canvasBg)
                        )
                }
            }

            Button {
                connectManualHost()
            } label: {
                HStack(spacing: 6) {
                    if case .connecting(let target) = session.state {
                        ProgressView()
                            .tint(Color.black)
                        Text("正在连接 \(target)...")
                    } else {
                        Image(systemName: "play.laptopcomputer")
                        Text("进入折本双屏远程桌面")
                    }
                }
                .font(.system(size: 14, weight: .bold))
                .foregroundStyle(Color.black)
                .frame(maxWidth: .infinity)
                .frame(height: 42)
                .background(
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .fill(hostInput.trimmingCharacters(in: .whitespaces).isEmpty ? LapDuoTheme.textMuted : LapDuoTheme.amber)
                )
            }
            .buttonStyle(.plain)
            .disabled(hostInput.trimmingCharacters(in: .whitespaces).isEmpty)
        }
        .padding(15)
        .background(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(LapDuoTheme.surface)
                .overlay(
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .strokeBorder(LapDuoTheme.borderSubtle, lineWidth: 1)
                )
        )
    }

    private var savedHostsCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("已保存的电脑主机")
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(LapDuoTheme.textSecondary)
                Spacer()
                Toggle("优先走 Tailscale 异地直连", isOn: $useTailscaleRoute)
                    .labelsHidden()
                    .tint(LapDuoTheme.cyan)
                Text("Tailscale")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(useTailscaleRoute ? LapDuoTheme.cyan : LapDuoTheme.textMuted)
            }

            ForEach(settings.savedHosts) { item in
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(item.hostName)
                            .font(.system(size: 14, weight: .bold))
                            .foregroundStyle(LapDuoTheme.textPrimary)
                        Text("\(item.host):\(item.port)" + (item.tailscaleHost.map { " · TS \($0)" } ?? ""))
                            .font(.system(size: 11.5, design: .monospaced))
                            .foregroundStyle(LapDuoTheme.textSecondary)
                    }
                    Spacer()
                    Button {
                        TapticEngineManager.shared.aiMacroFire()
                        session.connect(
                            payload: item,
                            preferTailscale: useTailscaleRoute,
                            fps: settings.streamFPS,
                            quality: settings.streamQuality
                        )
                    } label: {
                        Text("秒连")
                            .font(.system(size: 12.5, weight: .bold))
                            .foregroundStyle(Color.black)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 7)
                            .background(Capsule().fill(LapDuoTheme.emerald))
                    }
                    .buttonStyle(.plain)

                    Button {
                        settings.removeHost(item)
                    } label: {
                        Image(systemName: "trash")
                            .font(.system(size: 12.5))
                            .foregroundStyle(LapDuoTheme.textMuted)
                            .padding(6)
                    }
                    .buttonStyle(.plain)
                }
                .padding(12)
                .background(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(LapDuoTheme.surface)
                        .overlay(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .strokeBorder(LapDuoTheme.borderSubtle, lineWidth: 1)
                        )
                )
            }
        }
    }

    private var sandboxPreviewCard: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text("免配对 · 立即体验半折叠笔记本形态")
                    .font(.system(size: 13.5, weight: .bold))
                    .foregroundStyle(LapDuoTheme.textPrimary)
                Text("电脑暂不在身边？一键开启内置交互沙盒，实测上屏 100% 纯净桌面/终端 + 下屏 Taptic 微动触控板、机械键盘与 AI 快捷宏。")
                    .font(.system(size: 11.5))
                    .foregroundStyle(LapDuoTheme.textSecondary)
            }
            Spacer()
            Button {
                TapticEngineManager.shared.aiMacroFire()
                session.startInteractiveSandbox()
            } label: {
                Text("开启沙盒")
                    .font(.system(size: 12.5, weight: .bold))
                    .foregroundStyle(Color.black)
                    .padding(.horizontal, 13)
                    .padding(.vertical, 9)
                    .background(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(LapDuoTheme.cyan)
                    )
            }
            .buttonStyle(.plain)
        }
        .padding(14)
        .background(
            RoundedRectangle(cornerRadius: 15, style: .continuous)
                .fill(LapDuoTheme.surface)
                .overlay(
                    RoundedRectangle(cornerRadius: 15, style: .continuous)
                        .strokeBorder(LapDuoTheme.cyan.opacity(0.35), lineWidth: 1)
                )
        )
    }

    private var tactilePreferencesCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("机械震感与折叠屏调校")
                .font(.system(size: 13, weight: .bold))
                .foregroundStyle(LapDuoTheme.textSecondary)

            HStack {
                Text("Taptic 轴体手感")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(LapDuoTheme.textPrimary)
                Spacer()
                ForEach(HapticIntensityProfile.allCases, id: \.self) { p in
                    let active = settings.hapticProfile == p
                    Button {
                        settings.hapticProfile = p
                        TapticEngineManager.shared.trackpadPressDown()
                    } label: {
                        Text(p.title)
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(active ? Color.black : LapDuoTheme.textSecondary)
                            .padding(.horizontal, 9)
                            .padding(.vertical, 5)
                            .background(
                                Capsule().fill(active ? LapDuoTheme.amber : LapDuoTheme.canvasBg)
                            )
                    }
                    .buttonStyle(.plain)
                }
            }

            HStack {
                Text(String(format: "触控板指针速度 %.2fx", settings.trackpadSensitivity))
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(LapDuoTheme.textPrimary)
                Slider(value: $settings.trackpadSensitivity, in: 0.5...2.4, step: 0.05)
                    .tint(LapDuoTheme.amber)
            }

            Toggle(isOn: $settings.forceLaptopSplit) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("平铺 180° 时依然保持『上屏画面 + 下屏操控座』")
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(LapDuoTheme.textPrimary)
                    Text("开启后无论半折立在桌面还是完全展平，上屏均保持 100% 无遮挡纯净画面")
                        .font(.system(size: 11))
                        .foregroundStyle(LapDuoTheme.textSecondary)
                }
            }
            .tint(LapDuoTheme.amber)
        }
        .padding(15)
        .background(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(LapDuoTheme.surface)
                .overlay(
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .strokeBorder(LapDuoTheme.borderSubtle, lineWidth: 1)
                )
        )
    }

    private var postureBadgeTitle: String {
        if let deg = hingeDegrees {
            return "\(postureLabel) \(Int(deg.rounded()))°"
        }
        return postureLabel
    }

    private var postureLabel: String {
        switch posture {
        case .laptopHalfFold: return "半折叠本态"
        case .bookDualPane: return "书本双屏态"
        case .expandedFlat: return "展开全屏态"
        case .coverCompact: return "外屏快控态"
        }
    }

    private func connectManualHost() {
        let host = hostInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !host.isEmpty else { return }
        let port = Int(portInput) ?? 9480
        let payload = HostPairingPayload(
            hostName: hostAliasInput.isEmpty ? host : hostAliasInput,
            host: host,
            port: port,
            pin: pinInput.trimmingCharacters(in: .whitespacesAndNewlines)
        )
        TapticEngineManager.shared.aiMacroFire()
        settings.upsertHost(payload)
        session.connect(payload: payload, preferTailscale: false, fps: settings.streamFPS, quality: settings.streamQuality)
    }
}
