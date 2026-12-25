import LapDuoCore
import SwiftUI

/// Sunlogin-inspired 9-Digit Device ID (`本机识别码`) & Zero-Code Unattended Connection Hub:
/// - Enter a 9-digit `识别码` (`XXX XXX XXX`) + optional permanent password (`可为空 / 绑定后永久免输`) to connect from anywhere on 5G or Wi-Fi.
/// - One-tap saved device cards (like Sunlogin's saved device tiles) reconnect instantly using the persistent `trustedDeviceToken` without ever prompting for a verification code again.
struct ConnectionHubView: View {
    @ObservedObject var session: RemoteSessionClient
    @ObservedObject var settings: LapDuoSettingsStore
    let posture: DuoLaptopPosture
    let hingeDegrees: Double?

    @State private var deviceIDInput: String = ""
    @State private var permanentPasswordInput: String = ""
    @State private var showQRScanner = false
    @State private var showAdvancedDirectIP = false

    @State private var directHostInput: String = ""
    @State private var directPortInput: String = "9480"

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

                // 1. Saved Bound Devices (1-Tap Zero-Code Anytime/Anywhere Access!)
                if !settings.savedHosts.isEmpty {
                    savedDevicesGridCard
                }

                // 2. Primary Sunlogin-Style 9-Digit Device ID Bar (`识别码 + 长期密码（可为空）`)
                nineDigitConnectCard

                // 3. Offline Half-Fold Sandbox Card
                sandboxPreviewCard

                // 4. Tactile & Foldable Preferences + Optional Direct IP Disclosure
                tactileAndAdvancedCard
            }
            .padding(.horizontal, 18)
            .padding(.top, 16)
            .padding(.bottom, 32)
        }
        .background(LapDuoTheme.canvasBg.ignoresSafeArea())
        .sheet(isPresented: $showQRScanner) {
            QRScannerSheet { payload in
                if payload.hasNineDigitID {
                    deviceIDInput = payload.formattedDeviceCode
                }
                permanentPasswordInput = payload.pin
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

                Text("9 位识别码随时随地无人值守远控 · 绑定一次永久免验证码 · 上屏零遮挡 + 下屏机械触控座")
                    .font(.system(size: 12))
                    .foregroundStyle(LapDuoTheme.textSecondary)
            }
        }
    }

    // MARK: - Sunlogin-Style Saved Device Tiles (1-Tap Zero-Code Connect)

    private var savedDevicesGridCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("我的常驻电脑（点卡片一键免密远控）", systemImage: "desktopcomputer")
                    .font(.system(size: 13.5, weight: .bold))
                    .foregroundStyle(LapDuoTheme.textPrimary)
                Spacer()
                Text("5G / Wi-Fi 自动穿透")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(LapDuoTheme.emerald)
            }

            ForEach(settings.savedHosts) { item in
                HStack(spacing: 12) {
                    Button {
                        TapticEngineManager.shared.aiMacroFire()
                        session.connect(
                            payload: item,
                            preferTailscale: false,
                            fps: settings.streamFPS,
                            quality: settings.streamQuality
                        )
                    } label: {
                        HStack(spacing: 12) {
                            ZStack {
                                RoundedRectangle(cornerRadius: 11, style: .continuous)
                                    .fill(
                                        LinearGradient(
                                            colors: [
                                                Color(red: 0.24, green: 0.29, blue: 0.85),
                                                Color(red: 0.42, green: 0.24, blue: 0.78)
                                            ],
                                            startPoint: .topLeading,
                                            endPoint: .bottomTrailing
                                        )
                                    )
                                    .frame(width: 46, height: 46)

                                Image(systemName: "bolt.laptopcomputer")
                                    .font(.system(size: 19, weight: .semibold))
                                    .foregroundStyle(Color.white)
                            }

                            VStack(alignment: .leading, spacing: 4) {
                                HStack(spacing: 6) {
                                    Text(item.formattedDeviceCode)
                                        .font(.system(size: 17, weight: .bold, design: .monospaced))
                                        .foregroundStyle(LapDuoTheme.textPrimary)

                                    Text(item.isTrustedBound ? "永久免密" : "无人值守")
                                        .font(.system(size: 10, weight: .bold))
                                        .foregroundStyle(Color.black)
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 2)
                                        .background(Capsule().fill(item.isTrustedBound ? LapDuoTheme.emerald : LapDuoTheme.amber))
                                }

                                Text(item.hostName)
                                    .font(.system(size: 12))
                                    .foregroundStyle(LapDuoTheme.textSecondary)
                                    .lineLimit(1)
                            }

                            Spacer()

                            HStack(spacing: 4) {
                                Text("远控")
                                    .font(.system(size: 13, weight: .bold))
                                Image(systemName: "chevron.right")
                                    .font(.system(size: 11, weight: .bold))
                            }
                            .foregroundStyle(Color.black)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 8)
                            .background(Capsule().fill(LapDuoTheme.amber))
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)

                    Button {
                        settings.removeHost(item)
                    } label: {
                        Image(systemName: "trash")
                            .font(.system(size: 13))
                            .foregroundStyle(LapDuoTheme.textMuted)
                            .padding(8)
                    }
                    .buttonStyle(.plain)
                }
                .padding(12)
                .background(
                    RoundedRectangle(cornerRadius: 15, style: .continuous)
                        .fill(LapDuoTheme.surface)
                        .overlay(
                            RoundedRectangle(cornerRadius: 15, style: .continuous)
                                .strokeBorder(LapDuoTheme.amber.opacity(0.28), lineWidth: 1)
                        )
                )
            }
        }
    }

    // MARK: - Sunlogin-Style 9-Digit Device ID Bar

    private var nineDigitConnectCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("远程控制电脑（输 9 位识别码随时随地连）", systemImage: "number.square.fill")
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(LapDuoTheme.textPrimary)
                Spacer()
                Button {
                    TapticEngineManager.shared.mechKeyPress(isModifier: true)
                    showQRScanner = true
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "qrcode.viewfinder")
                        Text("扫码秒绑")
                    }
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(Color.black)
                    .padding(.horizontal, 11)
                    .padding(.vertical, 6)
                    .background(Capsule().fill(LapDuoTheme.amber))
                }
                .buttonStyle(.plain)
            }

            // Sunlogin unified dual-slot bar: [ 请输入伙伴 9 位识别码 | 长期密码（可为空） ]
            VStack(spacing: 8) {
                HStack(spacing: 8) {
                    HStack(spacing: 6) {
                        Image(systemName: "display")
                            .font(.system(size: 13))
                            .foregroundStyle(LapDuoTheme.amber)
                        TextField("输入 9 位识别码（如 518 392 746）", text: $deviceIDInput)
                            .font(.system(size: 16, weight: .bold, design: .monospaced))
                            .foregroundStyle(LapDuoTheme.textPrimary)
                            .keyboardType(.numberPad)
                            .onChange(of: deviceIDInput) { _, newValue in
                                let formatted = DeviceIDHelper.formatDisplay(newValue)
                                if formatted != newValue {
                                    deviceIDInput = formatted
                                }
                            }
                    }
                    .padding(.horizontal, 12)
                    .frame(height: 44)
                    .background(
                        RoundedRectangle(cornerRadius: 11, style: .continuous)
                            .fill(LapDuoTheme.canvasBg)
                            .overlay(
                                RoundedRectangle(cornerRadius: 11, style: .continuous)
                                    .strokeBorder(
                                        DeviceIDHelper.isValidNineDigitID(deviceIDInput) ? LapDuoTheme.amber.opacity(0.75) : LapDuoTheme.borderSubtle,
                                        lineWidth: 1
                                    )
                            )
                    )
                }

                HStack(spacing: 8) {
                    TextField("访问密码（可为空 · 绑定后永久免输）", text: $permanentPasswordInput)
                        .font(.system(size: 13.5, design: .monospaced))
                        .foregroundStyle(LapDuoTheme.textPrimary)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .padding(.horizontal, 12)
                        .frame(height: 40)
                        .background(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .fill(LapDuoTheme.canvasBg)
                        )

                    Button {
                        connectByNineDigitCode()
                    } label: {
                        HStack(spacing: 5) {
                            if case .connecting = session.state {
                                ProgressView()
                                    .tint(Color.black)
                            } else {
                                Image(systemName: "arrow.right.circle.fill")
                            }
                            Text("连接")
                                .font(.system(size: 14.5, weight: .bold))
                        }
                        .foregroundStyle(Color.black)
                        .padding(.horizontal, 20)
                        .frame(height: 40)
                        .background(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .fill(DeviceIDHelper.isValidNineDigitID(deviceIDInput) ? LapDuoTheme.amber : LapDuoTheme.textMuted)
                        )
                    }
                    .buttonStyle(.plain)
                    .disabled(!DeviceIDHelper.isValidNineDigitID(deviceIDInput))
                }
            }

            if case .connecting(let stepInfo) = session.state {
                HStack(spacing: 6) {
                    ProgressView()
                        .scaleEffect(0.8)
                        .tint(LapDuoTheme.amber)
                    Text(stepInfo)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(LapDuoTheme.amber)
                }
            } else {
                Text("提示：电脑端识别码永久固定不变；首次连接成功后自动保存为上方「常驻电脑」，以后在外用 5G 点一下卡片即可免验证码直连。")
                    .font(.system(size: 11.5))
                    .foregroundStyle(LapDuoTheme.textSecondary)
            }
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

    private var sandboxPreviewCard: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text("免配对 · 立即体验半折叠笔记本形态")
                    .font(.system(size: 13.5, weight: .bold))
                    .foregroundStyle(LapDuoTheme.textPrimary)
                Text("一键开启本地交互沙盒，体验上屏 100% 零遮挡画面 + 下屏 Taptic 触控板、键盘与 AI 快捷宏。")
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

    private var tactileAndAdvancedCard: some View {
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

            Divider().overlay(LapDuoTheme.borderSubtle)

            DisclosureGroup("高级：通过 IP / 域名手动直连", isExpanded: $showAdvancedDirectIP) {
                HStack(spacing: 8) {
                    TextField("IP 或 wss:// 隧道地址", text: $directHostInput)
                        .font(.system(size: 12.5, design: .monospaced))
                        .foregroundStyle(LapDuoTheme.textPrimary)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .padding(.horizontal, 10)
                        .frame(height: 36)
                        .background(RoundedRectangle(cornerRadius: 8).fill(LapDuoTheme.canvasBg))

                    TextField("9480", text: $directPortInput)
                        .font(.system(size: 12.5, design: .monospaced))
                        .foregroundStyle(LapDuoTheme.textPrimary)
                        .keyboardType(.numberPad)
                        .padding(.horizontal, 8)
                        .frame(width: 68, height: 36)
                        .background(RoundedRectangle(cornerRadius: 8).fill(LapDuoTheme.canvasBg))

                    Button {
                        let host = directHostInput.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !host.isEmpty else { return }
                        let payload = HostPairingPayload(
                            hostName: host,
                            host: host,
                            port: Int(directPortInput) ?? 9480,
                            pin: permanentPasswordInput.trimmingCharacters(in: .whitespacesAndNewlines)
                        )
                        TapticEngineManager.shared.aiMacroFire()
                        session.connect(payload: payload, fps: settings.streamFPS, quality: settings.streamQuality)
                    } label: {
                        Text("直连")
                            .font(.system(size: 12.5, weight: .bold))
                            .foregroundStyle(Color.black)
                            .padding(.horizontal, 12)
                            .frame(height: 36)
                            .background(RoundedRectangle(cornerRadius: 8).fill(LapDuoTheme.cyan))
                    }
                    .buttonStyle(.plain)
                }
                .padding(.top, 8)
            }
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(LapDuoTheme.textSecondary)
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

    private func connectByNineDigitCode() {
        let clean = DeviceIDHelper.normalize(deviceIDInput)
        guard clean.count == 9 else { return }

        // Reuse any existing trustedDeviceToken if user already bound this 9-digit ID before!
        let existing = settings.savedHosts.first { DeviceIDHelper.normalize($0.deviceCode) == clean }
        let payload = HostPairingPayload(
            hostName: existing?.hostName ?? "远程电脑 \(DeviceIDHelper.formatDisplay(clean))",
            host: existing?.host ?? "",
            tailscaleHost: existing?.tailscaleHost,
            publicWssUrl: existing?.publicWssUrl,
            port: existing?.port ?? 9480,
            deviceCode: clean,
            pin: permanentPasswordInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? (existing?.pin ?? "")
                : permanentPasswordInput.trimmingCharacters(in: .whitespacesAndNewlines),
            trustedDeviceToken: existing?.trustedDeviceToken
        )
        TapticEngineManager.shared.aiMacroFire()
        settings.upsertHost(payload)
        session.connect(payload: payload, preferTailscale: false, fps: settings.streamFPS, quality: settings.streamQuality)
    }
}
