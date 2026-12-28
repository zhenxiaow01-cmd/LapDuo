import LapDuoCore
import SwiftUI

/// Flagship Industrial-Titanium Connection Hub for 折本 LapDuo:
/// - Clean hardware-inspired typography & ambient dark-anodized glass cards.
/// - Single-line prominent 9-digit Device ID (`554 310 076`) that never wraps on narrow cover or split screens.
/// - 1-tap zero-code reconnect cards, unified 9-digit pairing bar, compact sandbox preview, and non-clipped tactile settings.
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
        ZStack {
            ambientStudioBackdrop

            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 18) {
                    heroHeader

                    if case .failed(let message) = session.state {
                        errorBanner(message: message)
                    }

                    if !settings.savedHosts.isEmpty {
                        savedDevicesSection
                    }

                    nineDigitConnectCard

                    sandboxInlineBar

                    preferencesCard
                }
                .padding(.horizontal, 18)
                .padding(.top, 14)
                .padding(.bottom, 52)
            }
        }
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

    // MARK: - Ambient Titanium Backdrop

    private var ambientStudioBackdrop: some View {
        ZStack(alignment: .topTrailing) {
            LinearGradient(
                colors: [
                    Color(red: 0.042, green: 0.046, blue: 0.058),
                    Color(red: 0.026, green: 0.029, blue: 0.037)
                ],
                startPoint: .top,
                endPoint: .bottom
            )
            .ignoresSafeArea()

            Circle()
                .fill(
                    RadialGradient(
                        colors: [LapDuoTheme.amber.opacity(0.16), Color.clear],
                        center: .center,
                        startRadius: 10,
                        endRadius: 210
                    )
                )
                .frame(width: 360, height: 360)
                .offset(x: 110, y: -120)
                .allowsHitTesting(false)
        }
    }

    // MARK: - Minimal Precision Brand Header

    private var heroHeader: some View {
        HStack(alignment: .center, spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: [
                                Color(red: 0.16, green: 0.17, blue: 0.21),
                                Color(red: 0.09, green: 0.10, blue: 0.13)
                            ],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
                    .frame(width: 46, height: 46)
                    .overlay(
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .strokeBorder(
                                LinearGradient(
                                    colors: [LapDuoTheme.amber.opacity(0.75), Color.white.opacity(0.08)],
                                    startPoint: .topLeading,
                                    endPoint: .bottomTrailing
                                ),
                                lineWidth: 1.1
                            )
                    )
                    .shadow(color: LapDuoTheme.amber.opacity(0.22), radius: 10, x: 0, y: 4)

                Image(systemName: "laptopcomputer")
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundStyle(LapDuoTheme.amber)
            }

            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text("折本")
                        .font(.system(size: 22, weight: .bold))
                        .foregroundStyle(LapDuoTheme.textPrimary)

                    Text("LAPDUO")
                        .font(.system(size: 11, weight: .bold, design: .monospaced))
                        .tracking(1.6)
                        .foregroundStyle(LapDuoTheme.amber.opacity(0.9))
                }

                Text("掌上折叠远程工作站")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(LapDuoTheme.textSecondary)
            }

            Spacer(minLength: 8)

            HStack(spacing: 5) {
                Circle()
                    .fill(LapDuoTheme.amber)
                    .frame(width: 6, height: 6)
                Text(postureBadgeTitle)
                    .font(.system(size: 11, weight: .semibold, design: .monospaced))
                    .foregroundStyle(LapDuoTheme.textPrimary)
                    .lineLimit(1)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(
                Capsule()
                    .fill(Color.white.opacity(0.06))
                    .overlay(
                        Capsule()
                            .strokeBorder(Color.white.opacity(0.12), lineWidth: 0.8)
                    )
            )
        }
        .padding(.bottom, 2)
    }

    private func errorBanner(message: String) -> some View {
        HStack(spacing: 9) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 14))
                .foregroundStyle(LapDuoTheme.crimson)
            Text(message)
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(LapDuoTheme.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 13, style: .continuous)
                .fill(LapDuoTheme.crimson.opacity(0.14))
                .overlay(
                    RoundedRectangle(cornerRadius: 13, style: .continuous)
                        .strokeBorder(LapDuoTheme.crimson.opacity(0.40), lineWidth: 1)
                )
        )
    }

    // MARK: - Hero Saved Devices (Single-Line Tabular ID + Metallic Hardware Card)

    private var savedDevicesSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("我的电脑")
                    .font(.system(size: 12.5, weight: .bold))
                    .tracking(0.6)
                    .foregroundStyle(LapDuoTheme.textSecondary)

                Spacer()

                HStack(spacing: 5) {
                    Circle()
                        .fill(LapDuoTheme.emerald)
                        .frame(width: 6, height: 6)
                    Text("Wi-Fi / 5G 自动穿透")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(LapDuoTheme.emerald)
                }
            }
            .padding(.horizontal, 2)

            ForEach(settings.savedHosts) { item in
                savedHostHardwareCard(item)
            }
        }
    }

    private func savedHostHardwareCard(_ item: HostPairingPayload) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            // Top metadata row: host name + trusted badge + subtle delete
            HStack(spacing: 8) {
                ZStack {
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .fill(Color.white.opacity(0.06))
                        .frame(width: 30, height: 30)
                        .overlay(
                            RoundedRectangle(cornerRadius: 9, style: .continuous)
                                .strokeBorder(Color.white.opacity(0.10), lineWidth: 0.8)
                        )
                    Image(systemName: "desktopcomputer")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(LapDuoTheme.amber)
                }

                VStack(alignment: .leading, spacing: 1) {
                    Text(item.hostName)
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(LapDuoTheme.textPrimary)
                        .lineLimit(1)
                }

                Text(item.isTrustedBound ? "免密" : "常驻")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(item.isTrustedBound ? LapDuoTheme.emerald : LapDuoTheme.amber)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2.5)
                    .background(
                        Capsule()
                            .fill(item.isTrustedBound ? LapDuoTheme.emerald.opacity(0.14) : LapDuoTheme.amber.opacity(0.14))
                    )

                Spacer()

                Button {
                    settings.removeHost(item)
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(LapDuoTheme.textMuted)
                        .frame(width: 26, height: 26)
                        .background(Circle().fill(Color.white.opacity(0.04)))
                }
                .buttonStyle(.plain)
            }

            // Center hero row: Unwrapped full-width 9-digit code + bold amber Launch pill
            HStack(alignment: .center, spacing: 10) {
                Text(item.formattedDeviceCode)
                    .font(.system(size: 26, weight: .bold, design: .monospaced))
                    .monospacedDigit()
                    .tracking(1.2)
                    .foregroundStyle(Color.white)
                    .lineLimit(1)
                    .minimumScaleFactor(0.72)

                Spacer(minLength: 6)

                Button {
                    TapticEngineManager.shared.aiMacroFire()
                    session.connect(
                        payload: item,
                        preferTailscale: false,
                        fps: settings.streamFPS,
                        quality: settings.streamQuality
                    )
                } label: {
                    HStack(spacing: 5) {
                        Text("连接")
                            .font(.system(size: 13.5, weight: .bold))
                        Image(systemName: "arrow.up.right")
                            .font(.system(size: 11.5, weight: .bold))
                    }
                    .foregroundStyle(Color.black)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 9)
                    .background(
                        Capsule()
                            .fill(
                                LinearGradient(
                                    colors: [Color(red: 1.0, green: 0.60, blue: 0.12), LapDuoTheme.amber],
                                    startPoint: .top,
                                    endPoint: .bottom
                                )
                            )
                    )
                    .shadow(color: LapDuoTheme.amber.opacity(0.28), radius: 8, x: 0, y: 3)
                }
                .buttonStyle(.plain)
            }

            // Bottom micro-telemetry hairline
            HStack(spacing: 6) {
                Image(systemName: "bolt.horizontal.fill")
                    .font(.system(size: 10))
                    .foregroundStyle(LapDuoTheme.textMuted)
                Text("局域网 120Hz 硬件流 · 跨网 LDF2 增量传输")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(LapDuoTheme.textMuted)
                    .lineLimit(1)
            }
        }
        .padding(16)
        .background(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .fill(
                    LinearGradient(
                        colors: [
                            Color(red: 0.125, green: 0.135, blue: 0.162),
                            Color(red: 0.082, green: 0.088, blue: 0.106)
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 20, style: .continuous)
                        .strokeBorder(
                            LinearGradient(
                                colors: [
                                    LapDuoTheme.amber.opacity(0.42),
                                    Color.white.opacity(0.10),
                                    Color.white.opacity(0.04)
                                ],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            ),
                            lineWidth: 1.1
                        )
                )
                .shadow(color: Color.black.opacity(0.45), radius: 16, x: 0, y: 8)
        )
    }

    // MARK: - Unified 9-Digit Connect Card

    private var nineDigitConnectCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("连接新电脑")
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(LapDuoTheme.textPrimary)

                Spacer()

                Button {
                    TapticEngineManager.shared.mechKeyPress(isModifier: true)
                    showQRScanner = true
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "qrcode.viewfinder")
                            .font(.system(size: 12, weight: .semibold))
                        Text("扫码配对")
                            .font(.system(size: 12, weight: .semibold))
                    }
                    .foregroundStyle(LapDuoTheme.amber)
                    .padding(.horizontal, 11)
                    .padding(.vertical, 6)
                    .background(
                        Capsule()
                            .fill(LapDuoTheme.amber.opacity(0.13))
                            .overlay(
                                Capsule()
                                    .strokeBorder(LapDuoTheme.amber.opacity(0.35), lineWidth: 0.8)
                            )
                    )
                }
                .buttonStyle(.plain)
            }

            VStack(spacing: 9) {
                HStack(spacing: 9) {
                    Image(systemName: "number")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(LapDuoTheme.amber)

                    TextField("输入 9 位识别码（如 554 310 076）", text: $deviceIDInput)
                        .font(.system(size: 17, weight: .bold, design: .monospaced))
                        .monospacedDigit()
                        .foregroundStyle(LapDuoTheme.textPrimary)
                        .keyboardType(.numberPad)
                        .onChange(of: deviceIDInput) { _, newValue in
                            let formatted = DeviceIDHelper.formatDisplay(newValue)
                            if formatted != newValue {
                                deviceIDInput = formatted
                            }
                        }
                }
                .padding(.horizontal, 13)
                .frame(height: 46)
                .background(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(Color(red: 0.045, green: 0.050, blue: 0.062))
                        .overlay(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .strokeBorder(
                                    DeviceIDHelper.isValidNineDigitID(deviceIDInput) ? LapDuoTheme.amber.opacity(0.8) : Color.white.opacity(0.09),
                                    lineWidth: 1
                                )
                        )
                )

                HStack(spacing: 8) {
                    TextField("访问密码（免密可留空）", text: $permanentPasswordInput)
                        .font(.system(size: 13.5, design: .monospaced))
                        .foregroundStyle(LapDuoTheme.textPrimary)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .padding(.horizontal, 13)
                        .frame(height: 42)
                        .background(
                            RoundedRectangle(cornerRadius: 11, style: .continuous)
                                .fill(Color(red: 0.045, green: 0.050, blue: 0.062))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                                        .strokeBorder(Color.white.opacity(0.07), lineWidth: 0.8)
                                )
                        )

                    Button {
                        connectByNineDigitCode()
                    } label: {
                        HStack(spacing: 5) {
                            if case .connecting = session.state {
                                ProgressView()
                                    .tint(Color.black)
                            } else {
                                Image(systemName: "arrow.right")
                                    .font(.system(size: 13, weight: .bold))
                            }
                            Text("远控")
                                .font(.system(size: 14, weight: .bold))
                        }
                        .foregroundStyle(DeviceIDHelper.isValidNineDigitID(deviceIDInput) ? Color.black : LapDuoTheme.textSecondary)
                        .padding(.horizontal, 18)
                        .frame(height: 42)
                        .background(
                            RoundedRectangle(cornerRadius: 11, style: .continuous)
                                .fill(DeviceIDHelper.isValidNineDigitID(deviceIDInput) ? LapDuoTheme.amber : Color.white.opacity(0.08))
                        )
                    }
                    .buttonStyle(.plain)
                    .disabled(!DeviceIDHelper.isValidNineDigitID(deviceIDInput))
                }
            }

            if case .connecting(let stepInfo) = session.state {
                HStack(spacing: 7) {
                    ProgressView()
                        .scaleEffect(0.78)
                        .tint(LapDuoTheme.amber)
                    Text(stepInfo)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(LapDuoTheme.amber)
                        .lineLimit(1)
                }
                .padding(.top, 2)
            }
        }
        .padding(16)
        .background(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .fill(LapDuoTheme.surface.opacity(0.88))
                .overlay(
                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.09), lineWidth: 1)
                )
        )
    }

    // MARK: - Compact Inline Sandbox Bar

    private var sandboxInlineBar: some View {
        Button {
            TapticEngineManager.shared.aiMacroFire()
            session.startInteractiveSandbox()
        } label: {
            HStack(spacing: 11) {
                ZStack {
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .fill(LapDuoTheme.cyan.opacity(0.14))
                        .frame(width: 34, height: 34)
                    Image(systemName: "sparkles")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(LapDuoTheme.cyan)
                }

                VStack(alignment: .leading, spacing: 2) {
                    Text("离线交互沙盒")
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(LapDuoTheme.textPrimary)
                    Text("无需电脑 · 预览半折叠桌面与 C 面触控座")
                        .font(.system(size: 11.5))
                        .foregroundStyle(LapDuoTheme.textSecondary)
                        .lineLimit(1)
                }

                Spacer()

                Image(systemName: "chevron.right")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(LapDuoTheme.cyan)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 11)
            .background(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(LapDuoTheme.surface.opacity(0.68))
                    .overlay(
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .strokeBorder(LapDuoTheme.cyan.opacity(0.24), lineWidth: 0.9)
                    )
            )
        }
        .buttonStyle(.plain)
    }

    // MARK: - Refined Preferences Card

    private var preferencesCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("手感与折叠偏好")
                .font(.system(size: 12.5, weight: .bold))
                .tracking(0.5)
                .foregroundStyle(LapDuoTheme.textSecondary)

            VStack(alignment: .leading, spacing: 8) {
                Text("Taptic 轴体震感")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(LapDuoTheme.textPrimary)

                HStack(spacing: 6) {
                    ForEach(HapticIntensityProfile.allCases, id: \.self) { p in
                        let active = settings.hapticProfile == p
                        Button {
                            settings.hapticProfile = p
                            TapticEngineManager.shared.trackpadPressDown()
                        } label: {
                            Text(p.title)
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(active ? Color.black : LapDuoTheme.textSecondary)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 7)
                                .background(
                                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                                        .fill(active ? LapDuoTheme.amber : Color.white.opacity(0.05))
                                )
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text("触控板指针速度")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(LapDuoTheme.textPrimary)
                    Spacer()
                    Text(String(format: "%.2fx", settings.trackpadSensitivity))
                        .font(.system(size: 12.5, weight: .bold, design: .monospaced))
                        .foregroundStyle(LapDuoTheme.amber)
                }
                Slider(value: $settings.trackpadSensitivity, in: 0.5...2.4, step: 0.05)
                    .tint(LapDuoTheme.amber)
            }

            Toggle(isOn: $settings.forceLaptopSplit) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("180° 展开仍保持上下分屏")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(LapDuoTheme.textPrimary)
                    Text("上屏纯净显示 · 下屏笔记本键鼠座")
                        .font(.system(size: 11))
                        .foregroundStyle(LapDuoTheme.textSecondary)
                }
            }
            .tint(LapDuoTheme.amber)

            Divider().overlay(Color.white.opacity(0.08))

            DisclosureGroup("高级：手动 IP / 隧道直连", isExpanded: $showAdvancedDirectIP) {
                HStack(spacing: 8) {
                    TextField("IP 或 wss:// 地址", text: $directHostInput)
                        .font(.system(size: 12.5, design: .monospaced))
                        .foregroundStyle(LapDuoTheme.textPrimary)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .padding(.horizontal, 10)
                        .frame(height: 36)
                        .background(RoundedRectangle(cornerRadius: 8).fill(Color(red: 0.045, green: 0.050, blue: 0.062)))

                    TextField("9480", text: $directPortInput)
                        .font(.system(size: 12.5, design: .monospaced))
                        .foregroundStyle(LapDuoTheme.textPrimary)
                        .keyboardType(.numberPad)
                        .padding(.horizontal, 8)
                        .frame(width: 66, height: 36)
                        .background(RoundedRectangle(cornerRadius: 8).fill(Color(red: 0.045, green: 0.050, blue: 0.062)))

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
        .padding(16)
        .background(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .fill(LapDuoTheme.surface.opacity(0.76))
                .overlay(
                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.08), lineWidth: 1)
                )
        )
    }

    private var postureBadgeTitle: String {
        if let deg = hingeDegrees, deg > 1.0 {
            return "\(postureLabel) \(Int(deg.rounded()))°"
        }
        return postureLabel
    }

    private var postureLabel: String {
        switch posture {
        case .laptopHalfFold: return "折叠本态"
        case .bookDualPane: return "双屏态"
        case .expandedFlat: return "全开态"
        case .coverCompact: return "外屏态"
        }
    }

    private func connectByNineDigitCode() {
        let clean = DeviceIDHelper.normalize(deviceIDInput)
        guard clean.count == 9 else { return }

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
