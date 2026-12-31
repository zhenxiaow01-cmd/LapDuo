import Combine
import CoreGraphics
import Foundation
import LapDuoCore
import UIKit

enum SessionConnectionState: Equatable {
    case idle
    case connecting(String)
    case connected(hostName: String, isSandbox: Bool)
    case failed(String)

    var isActive: Bool {
        if case .connected = self { return true }
        return false
    }
}

/// Live workstation status shown directly on the V3.0 Porcelain Laptop Home Hub.
struct HostLivePulse: Equatable {
    var isOnline: Bool
    var cpuPercent: Int?
    var memPercent: Int?
    var activeApp: String?
    var audioReady: Bool
    var latencyMs: Int?
    var updatedAt: Date
}

private struct HostStatusHTTPPayload: Decodable {
    let ok: Bool?
    let hostName: String?
    let cpuPercent: Int?
    let memPercent: Int?
    let activeApp: String?
    let audioReady: Bool?
}

/// Coordinates dual-engine video (`TailRemote 120fps Hardware WebRTC` + `LapDuo LDF1 5G Relay Fallback`)
/// alongside low-latency control, Unicode Chinese direct injection, window switching, and PowerShell terminal.
@MainActor
final class RemoteSessionClient: ObservableObject {
    @Published var state: SessionConnectionState = .idle
    @Published var upperMode: UpperStageMode = .desktop
    @Published var deckLayout: LowerDeckLayout = .laptopCDeck
    @Published var pointerMode: PointerInteractionMode = .directTouch
    @Published var routeBadge: String = "直连"

    /// Isolated high-frequency video/cursor state so 60fps frames & 120Hz cursor updates
    /// ONLY invalidate `UpperScreenStageView` (never keyboards, menus, or `LapDuoRootView`!).
    let videoStage = RemoteVideoStageModel()

    // Dual-Engine Video State (proxied to `videoStage` for backward-compatible callers)
    var activeHEVCURL: URL? {
        get { videoStage.activeHEVCURL }
        set { videoStage.activeHEVCURL = newValue }
    }
    var isHEVCPlaying: Bool {
        get { videoStage.isHEVCPlaying }
        set { videoStage.isHEVCPlaying = newValue }
    }
    @Published var hevcCodecName: String = "HEVC"

    var currentFrameImage: UIImage? {
        get { videoStage.currentFrameImage }
        set { videoStage.currentFrameImage = newValue }
    }
    var hasReceivedLiveFrame: Bool {
        get { videoStage.hasReceivedLiveFrame }
        set { videoStage.hasReceivedLiveFrame = newValue }
    }
    var remoteScreenSize: CGSize {
        get { videoStage.remoteScreenSize }
        set { videoStage.remoteScreenSize = newValue }
    }
    var cursorNormalized: CGPoint {
        get { videoStage.cursorNormalized }
        set { videoStage.cursorNormalized = newValue }
    }
    var isTrackpadPointerActive: Bool {
        get { videoStage.isTrackpadPointerActive }
        set { videoStage.isTrackpadPointerActive = newValue }
    }
    @Published var zoomScale: CGFloat = 1.0
    @Published var qualityPreset: StreamQualityPreset = .auto
    // V3.0 Audio, Optical Loupe, AirDrop Transfer, Seamless Handoff & Live Home Hub Pulse
    @Published var isAudioEnabled: Bool = false
    @Published var isHostAudioReady: Bool = true
    @Published var isLoupePrecisionMode: Bool = false
    @Published var activeTransferProgress: Double = 0
    @Published var activeTransferLabel: String?
    @Published var lastCompletedTransferNote: String = ""
    @Published var pulledClipboardImage: UIImage?
    @Published var isSeamlesslyReconnecting: Bool = false
    @Published var seamlessReconnectBanner: String?
    @Published var hostPulses: [String: HostLivePulse] = [:]
    @Published var isRefreshingLivePulse: Bool = false
    @Published var snapshotRevision: Int = 0
    // V3.1 HD Screenshot to iPhone Photos & WeChat-Only Notifications
    @Published var isCapturingScreenshot: Bool = false
    @Published var lastSavedScreenshotImage: UIImage?
    // V3.2 Bark Apple APNs Lock-Screen Push Sync State
    @Published var isSyncingBark: Bool = false
    @Published var barkSyncMessage: String?
    var wechatNotificationsEnabled: Bool = true
    private var screenshotPreviewDismissTask: Task<Void, Never>?

    @Published var terminalLines: [String] = [
        "Windows PowerShell · LapDuo Remote Session Ready",
        "PS D:\\> "
    ]
    @Published var remoteWindows: [RemoteWindowInfo] = []
    @Published var monitors: [RemoteMonitorInfo] = []
    @Published var activeMonitorId: Int = 0

    var measuredFPS: Int {
        get { videoStage.measuredFPS }
        set {
            if videoStage.measuredFPS != newValue {
                videoStage.measuredFPS = newValue
            }
        }
    }
    @Published var latencyMs: Int = 0
    @Published var hasMeasuredLatency: Bool = false
    @Published var statusToast: String?
    @Published var isDragLocked: Bool = false
    @Published var wakeStepIndex: Int = 0

    var onTrustedHostBound: ((HostPairingPayload) -> Void)?

    private var activePayload: HostPairingPayload?
    private var lastSnapshotSavedAt: TimeInterval = 0
    private var pendingOnConnectedAction: (() -> Void)?
    private var webSocketTask: URLSessionWebSocketTask?
    private var urlSession: URLSession?
    private var p2pTransport: UDPP2PTransport?
    private var relayTransport: AnywhereRelayTransport?
    private var connectTask: Task<Void, Never>?
    private var pingTimer: Timer?
    private var fpsCounter: Int = 0
    private var lastFPSWindow: TimeInterval = CACurrentMediaTime()
    private let tileCompositor = LDF2BackgroundCompositor()
    private let audioPlayer = RemoteAudioPlayer()
    private let networkMonitor = NetworkPathMonitor()
    private var lastConnectFPS: Int = 35
    private var lastConnectQuality: Int = 80
    private var lastFrameArrivedAt: TimeInterval = 0
    private var lastPongArrivedAt: TimeInterval = 0
    private var lastSyncedPasteboardChangeCount: Int = UIPasteboard.general.changeCount
    private var seamlessReconnectTask: Task<Void, Never>?
    private var seamlessRetryCount: Int = 0

    init() {
        networkMonitor.onNetworkHandoff = { [weak self] prev, next in
            Task { @MainActor [weak self] in
                guard let self, self.state.isActive, !self.isSandboxMode else { return }
                self.triggerSeamlessReconnect(reason: "\(prev.displayName) → \(next.displayName)")
            }
        }
        networkMonitor.start()
    }

    private var pendingDX: Double = 0
    private var pendingDY: Double = 0
    private var pointerFlushScheduled = false
    private var lastLocalPointerInputAt: TimeInterval = 0
    private var trackpadCursorFadeTask: Task<Void, Never>?

    private var isSandboxMode = false
    private var sandboxActiveApp = "Antigravity — D:\\LapDuo"
    private var sandboxAgentLogs: [String] = [
        "[LapDuo v1.2] 120fps 硬解引擎 + 真笔记本 C 面操控座已就绪",
        "[Tip] 上方 5 行笔记本键位支持 Shift+数字/Ctrl组合键，下方为 MacBook 一体式触控板"
    ]
    private var sandboxScrollOffset: Int = 0

    // MARK: - Smart Connection Lifecycle

    func lastSnapshot(for payload: HostPairingPayload) -> UIImage? {
        let key = payload.hasNineDigitID ? payload.deviceCode : payload.host
        return LastFrameSnapshotCache.shared.load(forKey: key)
    }

    func connect(
        payload: HostPairingPayload,
        preferTailscale: Bool = false,
        fps: Int = 35,
        quality: Int = 80,
        preset: StreamQualityPreset = .auto,
        initialMode: UpperStageMode = .desktop,
        onConnectedAction: (() -> Void)? = nil
    ) {
        disconnect(silent: true)
        activePayload = payload
        isSandboxMode = false
        upperMode = initialMode
        qualityPreset = preset
        lastConnectFPS = fps
        lastConnectQuality = quality
        seamlessRetryCount = 0
        isSeamlesslyReconnecting = false
        seamlessReconnectBanner = nil
        pendingOnConnectedAction = onConnectedAction
        hasReceivedLiveFrame = false
        // Pre-seed cached desktop frame immediately so the zoom fly-in NEVER flashes black!
        currentFrameImage = lastSnapshot(for: payload)
        wakeStepIndex = 1
        ScreenAwakeGuard.shared.acquire(token: "remote-session")

        connectTask = Task { @MainActor [weak self] in
            guard let self else { return }
            await self.performSmartConnect(payload: payload, preferTailscale: preferTailscale, fps: fps, quality: quality)
        }
    }

    private func performSmartConnect(payload: HostPairingPayload, preferTailscale: Bool, fps: Int, quality: Int) async {
        let deviceName = UIDevice.current.name

        if payload.hasNineDigitID {
            let formattedID = payload.formattedDeviceCode
            state = .connecting("正在寻址识别码 \(formattedID)...")

            let directory = await AnywhereRelayTransport.resolveDirectory(deviceID: payload.deviceCode, timeoutSeconds: 3.2)
            if Task.isCancelled { return }

            var merged = payload
            if let dir = directory {
                merged.hostName = dir.hostName
                merged.host = dir.lanIp
                merged.port = dir.lanPort
                if let ts = dir.tailscaleIp, !ts.isEmpty { merged.tailscaleHost = ts }
                if let wss = dir.publicWssUrl, !wss.isEmpty { merged.publicWssUrl = wss }
                if let hd = dir.hevcDirectUrl, !hd.isEmpty { merged.hevcDirectUrl = hd }
                if let hts = dir.hevcTailscaleUrl, !hts.isEmpty { merged.hevcTailscaleUrl = hts }
                activePayload = merged
            }

            // Stage 1: Direct zero-hop routes ONLY (LAN + Tailscale) with fast timeout so away-from-home skips quickly!
            var directRoutes: [(url: URL, label: String, timeout: Double)] = []
            if preferTailscale, let ts = merged.tailscaleHost, let tsURL = URL(string: "ws://\(ts):\(merged.port)/ws") {
                directRoutes.append((tsURL, "Tailscale", 1.1))
            }
            if !merged.host.isEmpty, let lanURL = URL(string: "ws://\(merged.host):\(merged.port)/ws") {
                directRoutes.append((lanURL, "局域网", 0.85))
            }
            if !preferTailscale, let ts = merged.tailscaleHost, let tsURL = URL(string: "ws://\(ts):\(merged.port)/ws") {
                directRoutes.append((tsURL, "Tailscale", 1.1))
            }

            for candidate in directRoutes {
                if Task.isCancelled { return }
                wakeStepIndex = 2
                state = .connecting("正在通过\(candidate.label)直连 \(formattedID)...")
                if await tryDirectWebSocket(
                    url: candidate.url,
                    routeName: candidate.label,
                    payload: merged,
                    deviceName: deviceName,
                    fps: max(fps, 35),
                    quality: max(quality, 80),
                    timeoutSeconds: candidate.timeout
                ) {
                    return
                }
            }

            // Stage 2: PRIMARY Cross-Network Path — Native Domestic UDP P2P Hole-Punching (20-45ms domestic direct!)
            // MUST run BEFORE overseas Cloudflare WSS tunnel so far-from-PC sessions stay razor-sharp & butter-smooth!
            if Task.isCancelled { return }
            wakeStepIndex = 2
            state = .connecting("正在进行国内 UDP P2P 打洞直连 (\(formattedID))...")
            if await tryUDPP2PConnect(payload: merged, deviceName: deviceName, fps: max(fps, 34), quality: max(quality, 78)) {
                return
            }

            // Stage 3: Fallback Cloudflare WSS Tunnel (only if strict carrier symmetric NAT blocked UDP P2P)
            if let wss = merged.publicWssUrl, let pubURL = URL(string: wss) {
                if Task.isCancelled { return }
                wakeStepIndex = 3
                state = .connecting("P2P 受限，切换高速云隧道 (\(formattedID))...")
                if await tryDirectWebSocket(
                    url: pubURL,
                    routeName: "云隧道",
                    payload: merged,
                    deviceName: deviceName,
                    fps: min(max(fps, 24), 28),
                    quality: min(max(quality, 72), 78),
                    timeoutSeconds: 3.2
                ) {
                    return
                }
            }

            // Stage 4: Ultimate NAT-Proof Fallback — 5G WSS MQTT Relay
            if Task.isCancelled { return }
            wakeStepIndex = 3
            state = .connecting("正在建立 5G 异地中继通道 (\(formattedID))...")
            let relay = AnywhereRelayTransport(deviceID: merged.deviceCode)
            let opened = await relay.connect(
                onBinaryFrame: { [weak self] data in
                    self?.handleBinaryFrame(data)
                },
                onJSONText: { [weak self] text in
                    Task { @MainActor [weak self] in
                        self?.handleServerJSON(text)
                    }
                },
                onDisconnect: { [weak self] reason in
                    Task { @MainActor [weak self] in
                        guard let self, self.state != .idle, !self.isSandboxMode else { return }
                        if self.state.isActive && !self.isSeamlesslyReconnecting && self.seamlessRetryCount < 2 {
                            self.triggerSeamlessReconnect(reason: "中继重连")
                            return
                        }
                        self.isSeamlesslyReconnecting = false
                        self.seamlessReconnectBanner = nil
                        self.state = .failed(reason)
                        ScreenAwakeGuard.shared.release(token: "remote-session")
                    }
                }
            )

            guard opened else {
                state = .failed("无法连接异地中继服务，请检查手机网络")
                ScreenAwakeGuard.shared.release(token: "remote-session")
                return
            }

            self.relayTransport = relay
            self.routeBadge = "5G中继"
            send(.auth(
                pin: merged.pin,
                deviceToken: merged.trustedDeviceToken,
                issueTrustToken: true,
                deviceName: deviceName,
                fps: 22,
                quality: 68,
                mode: upperMode
            ))
            startPingLoop()

            Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 6_000_000_000)
                guard let self else { return }
                if case .connecting = self.state {
                    self.disconnect(silent: true)
                    self.state = .failed("未检测到识别码 \(formattedID) 在线，请确认电脑端已启动 LapDuo 被控端")
                }
            }
            return
        }

        guard let wsURL = payload.webSocketURL(preferTailscale: preferTailscale) else {
            state = .failed("请输入 9 位本机识别码，或有效的电脑地址")
            ScreenAwakeGuard.shared.release(token: "remote-session")
            return
        }
        state = .connecting("正在直连 \(wsURL.host ?? payload.host)...")
        let ok = await tryDirectWebSocket(
            url: wsURL,
            routeName: preferTailscale ? "Tailscale" : "直连",
            payload: payload,
            deviceName: deviceName,
            fps: fps,
            quality: quality,
            timeoutSeconds: 6.0
        )
        if !ok, case .connecting = state {
            state = .failed("无法连接 \(payload.host):\(payload.port)")
            ScreenAwakeGuard.shared.release(token: "remote-session")
        }
    }

    private func tryDirectWebSocket(
        url: URL,
        routeName: String,
        payload: HostPairingPayload,
        deviceName: String,
        fps: Int,
        quality: Int,
        timeoutSeconds: Double
    ) async -> Bool {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = timeoutSeconds
        let session = URLSession(configuration: config)
        let task = session.webSocketTask(with: url)
        task.maximumMessageSize = 12 * 1024 * 1024
        task.resume()

        let authEnv = LapDuoClientEnvelope.auth(
            pin: payload.pin,
            deviceToken: payload.trustedDeviceToken,
            issueTrustToken: true,
            deviceName: deviceName,
            fps: fps,
            quality: quality,
            mode: upperMode
        )
        guard let authData = try? JSONEncoder().encode(authEnv),
              let authStr = String(data: authData, encoding: .utf8) else {
            task.cancel()
            session.invalidateAndCancel()
            return false
        }

        do {
            let handshakeOK = try await withThrowingTaskGroup(of: Bool.self) { group in
                group.addTask {
                    try await task.send(.string(authStr))
                    let firstMsg = try await task.receive()
                    if case .string(let txt) = firstMsg {
                        await MainActor.run {
                            self.urlSession = session
                            self.webSocketTask = task
                            self.routeBadge = routeName
                            self.handleServerJSON(txt)
                        }
                        return true
                    }
                    return false
                }
                group.addTask {
                    try await Task.sleep(nanoseconds: UInt64(timeoutSeconds * 1_000_000_000))
                    return false
                }
                let res = try await group.next() ?? false
                group.cancelAll()
                return res
            }

            if handshakeOK {
                if case .failed = state {
                    return true
                }
                receiveNextWebSocketMessage()
                startPingLoop()
                return true
            }
        } catch {
            // Try next candidate
        }

        task.cancel(with: .goingAway, reason: nil)
        session.invalidateAndCancel()
        return false
    }

    private func tryUDPP2PConnect(
        payload: HostPairingPayload,
        deviceName: String,
        fps: Int,
        quality: Int
    ) async -> Bool {
        let sid = String(format: "p2p_%08x", UInt32.random(in: 1...UInt32.max))
        let transport = UDPP2PTransport(
            sessionID: sid,
            onBinaryFrame: { [weak self] data in
                self?.handleBinaryFrame(data)
            },
            onJSONText: { [weak self] text in
                Task { @MainActor [weak self] in
                    self?.handleServerJSON(text)
                }
            },
            onDisconnect: { [weak self] reason in
                Task { @MainActor [weak self] in
                    guard let self, self.state != .idle, !self.isSandboxMode, self.p2pTransport != nil else { return }
                    if self.state.isActive && !self.isSeamlesslyReconnecting && self.seamlessRetryCount < 2 {
                        self.triggerSeamlessReconnect(reason: "P2P 切网恢复")
                        return
                    }
                    self.isSeamlesslyReconnecting = false
                    self.seamlessReconnectBanner = nil
                    self.state = .failed(reason)
                    ScreenAwakeGuard.shared.release(token: "remote-session")
                }
            },
            onFrameDropped: { [weak self] in
                Task { @MainActor [weak self] in
                    guard let self, self.state.isActive, !self.isHEVCPlaying else { return }
                    self.send(.requestKeyframe())
                }
            }
        )

        guard transport.openSocket() else {
            return false
        }

        let myCandidates = await transport.discoverSTUNCandidates(timeoutSeconds: 1.5)
        if Task.isCancelled || myCandidates.isEmpty {
            transport.close()
            return false
        }

        guard let answer = await AnywhereRelayTransport.exchangeP2PSignaling(
            deviceID: payload.deviceCode,
            sessionID: sid,
            pubKeyBase64: transport.publicKeyBase64,
            candidates: myCandidates,
            timeoutSeconds: 7.0
        ), answer.ok, let peerPub = answer.pubKey, let peerCands = answer.candidates, !peerCands.isEmpty else {
            transport.close()
            return false
        }

        guard transport.configurePeerPublicKey(base64: peerPub) else {
            transport.close()
            return false
        }

        let punched = await transport.punch(peerCandidates: peerCands, timeoutSeconds: 4.2)
        if Task.isCancelled || !punched {
            transport.close()
            return false
        }

        // Direct encrypted UDP tunnel punched! Authenticate over reliable UDP control channel.
        self.p2pTransport = transport
        self.routeBadge = "P2P直连"
        send(.auth(
            pin: payload.pin,
            deviceToken: payload.trustedDeviceToken,
            issueTrustToken: true,
            deviceName: deviceName,
            fps: fps,
            quality: quality,
            mode: upperMode
        ))

        // Wait up to 3.8s for auth_result over UDP P2P
        let deadline = CACurrentMediaTime() + 3.8
        while CACurrentMediaTime() < deadline {
            if Task.isCancelled {
                transport.close()
                self.p2pTransport = nil
                return false
            }
            if case .connected = state {
                startPingLoop()
                return true
            }
            if case .failed = state {
                return true
            }
            try? await Task.sleep(nanoseconds: 60_000_000)
        }

        transport.close()
        self.p2pTransport = nil
        return false
    }

    // MARK: - TailRemote 120fps Hardware HEVC Engine Callbacks

    func notifyHEVCStreamPlaying(fps: Int, width: Int, height: Int) {
        let wasPlaying = isHEVCPlaying
        isHEVCPlaying = true
        hasReceivedLiveFrame = true
        measuredFPS = fps
        if width > 0 && height > 0 {
            remoteScreenSize = CGSize(width: width, height: height)
        }
        if !wasPlaying {
            routeBadge = "\(hevcCodecName)高刷"
            // Pause host Python ImageGrab JPEG loop so PC saves 100% duplicate capture CPU!
            send(.setStreamConfig(fps: fps, quality: 80, mode: .desktop, wireModeOverride: "hevc_external", monitorId: activeMonitorId, preset: qualityPreset.rawValue))
        }
    }

    func fallbackFromHEVCToLDF1() {
        guard activeHEVCURL != nil else { return }
        activeHEVCURL = nil
        if isHEVCPlaying {
            isHEVCPlaying = false
            routeBadge = (relayTransport != nil) ? "5G中继" : (p2pTransport != nil ? "P2P直连" : "局域网")
            let effFPS = (relayTransport != nil) ? 20 : 35
            let effQual = (relayTransport != nil) ? 68 : 80
            send(.setStreamConfig(fps: effFPS, quality: effQual, mode: upperMode, monitorId: activeMonitorId, preset: qualityPreset.rawValue))
        }
    }

    private func activateCandidateHEVCURL(directUrl: String?, tailscaleUrl: String?, codec: String?) {
        if let codec, !codec.isEmpty {
            hevcCodecName = codec.uppercased().contains("HEVC") ? "HEVC" : "硬解"
        }
        // Only engage LAN Direct WebRTC when we are actually on a local LAN / Tailscale direct path
        if relayTransport == nil && p2pTransport == nil && routeBadge != "云隧道" {
            if routeBadge == "Tailscale", let ts = tailscaleUrl, let u = URL(string: ts) {
                activeHEVCURL = u
                return
            }
            if routeBadge == "局域网", let d = directUrl, let u = URL(string: d) {
                activeHEVCURL = u
                return
            }
        }
    }

    func setQualityPreset(_ preset: StreamQualityPreset, fps: Int = 35, quality: Int = 80) {
        qualityPreset = preset
        guard !isSandboxMode, state.isActive else { return }
        let targetFPS: Int
        let targetQ: Int
        switch preset {
        case .hd:
            targetFPS = min(32, max(24, fps))
            targetQ = 86
        case .smooth:
            targetFPS = min(40, max(32, fps))
            targetQ = 66
        case .auto:
            targetFPS = max(32, fps)
            targetQ = max(78, quality)
        }
        if !isHEVCPlaying {
            send(.setStreamConfig(fps: targetFPS, quality: targetQ, mode: upperMode, monitorId: activeMonitorId, preset: preset.rawValue))
            send(.requestKeyframe())
        }
        showToast("已切换画质：\(preset.title)")
    }

    func startInteractiveSandbox() {
        disconnect(silent: true)
        isSandboxMode = true
        hasReceivedLiveFrame = true
        hasMeasuredLatency = true
        routeBadge = "沙盒"
        ScreenAwakeGuard.shared.acquire(token: "remote-session")
        remoteScreenSize = CGSize(width: 1440, height: 900)
        cursorNormalized = CGPoint(x: 0.54, y: 0.48)
        measuredFPS = 120
        latencyMs = 2
        remoteWindows = [
            RemoteWindowInfo(hwnd: 101, title: "Antigravity — D:\\LapDuo", processName: "Antigravity.exe", isForeground: true),
            RemoteWindowInfo(hwnd: 102, title: "Windows PowerShell (Admin)", processName: "powershell.exe", isForeground: false),
            RemoteWindowInfo(hwnd: 103, title: "Google Chrome — GitHub Release", processName: "chrome.exe", isForeground: false)
        ]
        terminalLines = [
            "LapDuo Sandbox PowerShell 7.4 (iPhone Duo Laptop C-Deck Preview)",
            "上半屏 100% 零遮挡纯净显示；下半屏为 MacBook C 面键位 + 一体式触控板。",
            "PS D:\\LapDuo> "
        ]
        state = .connected(hostName: "本地交互沙盒 PC", isSandbox: true)
        renderSandboxDesktopFrame()
    }

    func disconnect(silent: Bool = false) {
        // Persist latest LIVE desktop frame before tearing down so launch screen immediately mirrors the real desktop
        if hasReceivedLiveFrame, let frame = currentFrameImage, !isSandboxMode, let p = activePayload {
            let key = p.hasNineDigitID ? p.deviceCode : p.host
            LastFrameSnapshotCache.shared.save(frame, forKey: key)
            snapshotRevision += 1
        }
        seamlessReconnectTask?.cancel()
        seamlessReconnectTask = nil
        isSeamlesslyReconnecting = false
        seamlessReconnectBanner = nil
        connectTask?.cancel()
        connectTask = nil
        pendingOnConnectedAction = nil
        wakeStepIndex = 0
        hasReceivedLiveFrame = false
        pingTimer?.invalidate()
        pingTimer = nil
        isDragLocked = false
        isLoupePrecisionMode = false
        videoStage.loupeActive = false
        if isAudioEnabled {
            send(.setAudioStream(enabled: false))
        }
        isAudioEnabled = false
        audioPlayer.stop()
        activeHEVCURL = nil
        isHEVCPlaying = false
        tileCompositor.reset()

        webSocketTask?.cancel(with: .goingAway, reason: nil)
        webSocketTask = nil
        urlSession?.invalidateAndCancel()
        urlSession = nil

        if let p2p = p2pTransport {
            p2pTransport = nil
            p2p.close()
        }

        if let relay = relayTransport {
            relayTransport = nil
            Task { await relay.close() }
        }

        isSandboxMode = false
        ScreenAwakeGuard.shared.release(token: "remote-session")
        if !silent {
            state = .idle
        }
    }

    // MARK: - V3.0 Audio, Quick Apps, AirDrop File Transfer, Seamless Handoff & Live Home Hub Pulse

    func toggleAudio() {
        TapticEngineManager.shared.mechKeyPress(isModifier: true)
        if isSandboxMode {
            isAudioEnabled.toggle()
            showToast(isAudioEnabled ? "沙盒音频模拟已开启" : "已静音")
            return
        }
        let next = !isAudioEnabled
        isAudioEnabled = next
        if next {
            audioPlayer.start()
            send(.setAudioStream(enabled: true))
        } else {
            send(.setAudioStream(enabled: false))
            audioPlayer.stop()
            showToast("电脑声音已静音")
        }
    }

    func focusQuickApp(_ app: QuickAppShortcut) {
        TapticEngineManager.shared.mechKeyPress(isModifier: true)
        if isSandboxMode {
            sandboxActiveApp = "\(app.title) — 已置顶激活"
            renderSandboxDesktopFrame()
            showToast("已切到 \(app.title)")
            return
        }
        send(.focusWindow(hwnd: nil, titleQuery: app.query))
        showToast("正在切到 \(app.title)...")
    }

    func pullClipboardFromHost() {
        if isSandboxMode {
            showToast("沙盒剪贴板已同步")
            return
        }
        send(.getClipboard())
    }

    func setWeChatNotificationsEnabled(_ enabled: Bool) {
        wechatNotificationsEnabled = enabled
        if state.isActive && !isSandboxMode {
            send(.setWeChatNotify(enabled: enabled))
        }
    }

    /// Syncs the user's Bark Apple APNs push link to the Windows Host (over active session, LAN HTTP, or 5G MQTT).
    func syncBarkConfig(barkUrl: String, for host: HostPairingPayload?, testPush: Bool = true) {
        isSyncingBark = true
        barkSyncMessage = testPush ? "正在同步给电脑并发送锁屏测试通知..." : "正在同步配置给电脑..."

        if state.isActive && !isSandboxMode {
            send(.setBarkConfig(url: barkUrl, testPush: testPush))
            Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 6_000_000_000)
                if self?.isSyncingBark == true {
                    self?.isSyncingBark = false
                }
            }
            return
        }

        guard let target = host ?? activePayload else {
            isSyncingBark = false
            barkSyncMessage = "请先在主页绑定你的电脑（9 位识别码）"
            return
        }

        Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.isSyncingBark = false }

            // 1. Try fast LAN HTTP `/api/bark`
            if !target.host.isEmpty, let url = URL(string: "http://\(target.host):\(target.port)/api/bark") {
                struct BarkReq: Encodable {
                    let barkUrl: String
                    let testPush: Bool
                }
                struct BarkResp: Decodable {
                    let ok: Bool?
                    let message: String?
                }
                var req = URLRequest(url: url)
                req.httpMethod = "POST"
                req.setValue("application/json", forHTTPHeaderField: "Content-Type")
                req.timeoutInterval = 3.5
                req.httpBody = try? JSONEncoder().encode(BarkReq(barkUrl: barkUrl, testPush: testPush))
                if let (data, resp) = try? await URLSession.shared.data(for: req),
                   (resp as? HTTPURLResponse)?.statusCode == 200,
                   let parsed = try? JSONDecoder().decode(BarkResp.self, from: data) {
                    self.barkSyncMessage = parsed.message ?? (parsed.ok == true ? "已同步并发送测试锁屏通知" : "同步失败")
                    return
                }
            }

            // 2. Fallback to 5G Encrypted MQTT remote sync
            if target.hasNineDigitID {
                let res = await AnywhereRelayTransport.syncBarkConfigOverMQTT(
                    deviceID: target.deviceCode,
                    pin: target.pin,
                    deviceToken: target.trustedDeviceToken,
                    barkUrl: barkUrl,
                    testPush: testPush
                )
                self.barkSyncMessage = res.message
            } else {
                self.barkSyncMessage = "未连上电脑，请确认电脑端 LapDuo 在线"
            }
        }
    }

    /// Requests a crisp full-resolution original PC screenshot and saves it straight to iPhone Photos!
    func captureHDScreenshotToPhotos() {
        TapticEngineManager.shared.mechKeyPress(isModifier: true)
        if isSandboxMode, let img = currentFrameImage {
            saveReceivedScreenshotToPhotos(img)
            return
        }
        guard !isCapturingScreenshot else { return }
        isCapturingScreenshot = true
        showToast("正在抓取电脑原画高清截屏...")
        send(.captureHDScreenshot())
        // Fallback: if host is older and doesn't reply within 2.5s, save current live frame directly
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 2_500_000_000)
            guard let self, self.isCapturingScreenshot else { return }
            self.isCapturingScreenshot = false
            if let fallback = self.currentFrameImage {
                self.saveReceivedScreenshotToPhotos(fallback)
            } else {
                self.showToast("截屏超时，请重试")
            }
        }
    }

    private func saveReceivedScreenshotToPhotos(_ image: UIImage) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            let result = await PhotoAlbumSaver.saveToPhotos(image)
            switch result {
            case .saved:
                self.lastSavedScreenshotImage = image
                self.showToast("高清原图已存入 iPhone 相册")
                self.screenshotPreviewDismissTask?.cancel()
                self.screenshotPreviewDismissTask = Task { @MainActor [weak self] in
                    try? await Task.sleep(nanoseconds: 4_800_000_000)
                    guard !Task.isCancelled else { return }
                    self?.lastSavedScreenshotImage = nil
                }
            case .denied:
                self.showToast("请在系统设置中允许折本保存照片到相册")
            case .failed(let msg):
                self.showToast("保存相册失败：\(msg)")
            }
        }
    }

    func dismissSavedScreenshotPreview() {
        screenshotPreviewDismissTask?.cancel()
        screenshotPreviewDismissTask = nil
        lastSavedScreenshotImage = nil
    }

    func autoSyncClipboardIfNeeded() {
        guard state.isActive, !isSandboxMode else { return }
        let currentCount = UIPasteboard.general.changeCount
        guard currentCount != lastSyncedPasteboardChangeCount else { return }
        lastSyncedPasteboardChangeCount = currentCount
        if let str = UIPasteboard.general.string, !str.isEmpty, str.count <= 20_000 {
            send(.syncClipboard(text: str))
            showToast("已自动同步手机剪贴板到电脑")
        }
    }

    func sendFileData(fileName: String, mimeType: String, data: Data, autoClipboard: Bool = true) {
        Task { @MainActor [weak self] in
            await self?.sendFileDataAsync(fileName: fileName, mimeType: mimeType, data: data, autoClipboard: autoClipboard)
        }
    }

    func sendFileDataAsync(fileName: String, mimeType: String, data: Data, autoClipboard: Bool = true) async {
        guard !data.isEmpty else { return }
        if isSandboxMode {
            activeTransferLabel = "模拟发送 \(fileName)"
            activeTransferProgress = 1.0
            lastCompletedTransferNote = "\(fileName) (沙盒)"
            showToast("沙盒已模拟接收 \(fileName)")
            try? await Task.sleep(nanoseconds: 500_000_000)
            activeTransferLabel = nil
            activeTransferProgress = 0
            return
        }
        let chunkSize = 48 * 1024
        let totalChunks = max(1, (data.count + chunkSize - 1) / chunkSize)
        let tid = String(format: "tx_%08x", UInt32.random(in: 1...UInt32.max))
        activeTransferLabel = "正在传送 \(fileName)"
        activeTransferProgress = 0.02

        for idx in 0..<totalChunks {
            let start = idx * chunkSize
            let end = min(data.count, start + chunkSize)
            let slice = data.subdata(in: start..<end)
            let b64 = slice.base64EncodedString()
            send(.fileTransferChunk(
                transferId: tid,
                fileName: fileName,
                mimeType: mimeType,
                totalSize: data.count,
                chunkIndex: idx,
                totalChunks: totalChunks,
                dataBase64: b64,
                autoClipboard: autoClipboard
            ))
            activeTransferProgress = Double(idx + 1) / Double(totalChunks)
            if totalChunks > 1 {
                try? await Task.sleep(nanoseconds: 10_000_000)
            }
        }
        try? await Task.sleep(nanoseconds: 350_000_000)
        if activeTransferLabel == "正在传送 \(fileName)" {
            activeTransferLabel = nil
            activeTransferProgress = 0
        }
    }

    /// Called when the iPhone returns to foreground from WeChat / other apps:
    /// automatically syncs new clipboard text AND silently revives stale sockets without flashing black!
    func handleAppBecameActive(autoSyncClipboard: Bool) {
        if autoSyncClipboard {
            autoSyncClipboardIfNeeded()
        }
        guard state.isActive, !isSandboxMode, !isSeamlesslyReconnecting else { return }
        let now = CACurrentMediaTime()
        let noRecentFrame = !isHEVCPlaying && lastFrameArrivedAt > 0 && (now - lastFrameArrivedAt) > 3.2
        let noRecentPong = lastPongArrivedAt > 0 && (now - lastPongArrivedAt) > 6.0
        if noRecentFrame || noRecentPong {
            triggerSeamlessReconnect(reason: "后台切回极速续连")
        } else {
            let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
            send(.ping(clientTs: nowMs))
            if !isHEVCPlaying {
                send(.requestKeyframe())
            }
        }
    }

    /// Keeps the current live desktop frame frozen on screen (ZERO black screen, ZERO bounce back to Home!)
    /// while tearing down the dead transport and re-negotiating the optimal route (`LAN -> UDP P2P -> Tunnel -> Relay`).
    func triggerSeamlessReconnect(reason: String) {
        guard !isSandboxMode, !isSeamlesslyReconnecting, let payload = activePayload else { return }
        let resumeAudio = isAudioEnabled
        let preservedFrame = currentFrameImage
        seamlessRetryCount += 1
        isSeamlesslyReconnecting = true
        seamlessReconnectBanner = "\(reason) · 正在无感重连..."

        // Tear down old transports ONLY — keep `state = .connected` & `currentFrameImage` intact!
        connectTask?.cancel()
        connectTask = nil
        pingTimer?.invalidate()
        pingTimer = nil
        activeHEVCURL = nil
        isHEVCPlaying = false
        tileCompositor.reset()
        webSocketTask?.cancel(with: .goingAway, reason: nil)
        webSocketTask = nil
        urlSession?.invalidateAndCancel()
        urlSession = nil
        if let p2p = p2pTransport {
            p2pTransport = nil
            p2p.close()
        }
        if let relay = relayTransport {
            relayTransport = nil
            Task { await relay.close() }
        }
        if let preservedFrame {
            currentFrameImage = preservedFrame
        }

        seamlessReconnectTask?.cancel()
        seamlessReconnectTask = Task { @MainActor [weak self] in
            guard let self else { return }
            let ok = await self.performSeamlessTransportRebuild(
                payload: payload,
                fps: self.lastConnectFPS,
                quality: self.lastConnectQuality
            )
            guard !Task.isCancelled else { return }
            self.isSeamlesslyReconnecting = false
            self.seamlessReconnectBanner = nil
            if ok {
                self.seamlessRetryCount = 0
                if resumeAudio {
                    self.isAudioEnabled = true
                    self.audioPlayer.start()
                    self.send(.setAudioStream(enabled: true))
                }
                self.showToast("已无缝切至 \(self.routeBadge)")
            } else if self.state.isActive {
                self.state = .failed("网络切换后连接中断，请点击屏幕重新进入")
                ScreenAwakeGuard.shared.release(token: "remote-session")
            }
        }
    }

    private func performSeamlessTransportRebuild(payload: HostPairingPayload, fps: Int, quality: Int) async -> Bool {
        let deviceName = UIDevice.current.name
        var merged = payload
        if payload.hasNineDigitID {
            if let dir = await AnywhereRelayTransport.resolveDirectory(deviceID: payload.deviceCode, timeoutSeconds: 2.8) {
                merged.hostName = dir.hostName
                merged.host = dir.lanIp
                merged.port = dir.lanPort
                if let ts = dir.tailscaleIp, !ts.isEmpty { merged.tailscaleHost = ts }
                if let wss = dir.publicWssUrl, !wss.isEmpty { merged.publicWssUrl = wss }
                if let hd = dir.hevcDirectUrl, !hd.isEmpty { merged.hevcDirectUrl = hd }
                if let hts = dir.hevcTailscaleUrl, !hts.isEmpty { merged.hevcTailscaleUrl = hts }
                activePayload = merged
            }
            if !merged.host.isEmpty, let lanURL = URL(string: "ws://\(merged.host):\(merged.port)/ws") {
                if await tryDirectWebSocket(url: lanURL, routeName: "局域网", payload: merged, deviceName: deviceName, fps: max(fps, 35), quality: max(quality, 80), timeoutSeconds: 0.85) {
                    return true
                }
            }
            if let ts = merged.tailscaleHost, let tsURL = URL(string: "ws://\(ts):\(merged.port)/ws") {
                if await tryDirectWebSocket(url: tsURL, routeName: "Tailscale", payload: merged, deviceName: deviceName, fps: max(fps, 35), quality: max(quality, 80), timeoutSeconds: 1.0) {
                    return true
                }
            }
            if await tryUDPP2PConnect(payload: merged, deviceName: deviceName, fps: max(fps, 34), quality: max(quality, 78)) {
                return true
            }
            if let wss = merged.publicWssUrl, let pubURL = URL(string: wss) {
                if await tryDirectWebSocket(url: pubURL, routeName: "云隧道", payload: merged, deviceName: deviceName, fps: min(max(fps, 24), 28), quality: min(max(quality, 72), 78), timeoutSeconds: 2.8) {
                    return true
                }
            }
            let relay = AnywhereRelayTransport(deviceID: merged.deviceCode)
            let opened = await relay.connect(
                onBinaryFrame: { [weak self] data in self?.handleBinaryFrame(data) },
                onJSONText: { [weak self] text in Task { @MainActor [weak self] in self?.handleServerJSON(text) } },
                onDisconnect: { [weak self] reason in
                    Task { @MainActor [weak self] in
                        guard let self, self.state != .idle, !self.isSandboxMode else { return }
                        self.state = .failed(reason)
                        ScreenAwakeGuard.shared.release(token: "remote-session")
                    }
                }
            )
            if opened {
                self.relayTransport = relay
                self.routeBadge = "5G中继"
                send(.auth(pin: merged.pin, deviceToken: merged.trustedDeviceToken, issueTrustToken: true, deviceName: deviceName, fps: 22, quality: 68, mode: upperMode))
                startPingLoop()
                return true
            }
            return false
        }
        guard let wsURL = merged.webSocketURL(preferTailscale: false) else { return false }
        return await tryDirectWebSocket(url: wsURL, routeName: "直连", payload: merged, deviceName: deviceName, fps: fps, quality: quality, timeoutSeconds: 3.5)
    }

    /// V3.0 Live Workstation Home Hub Pulse:
    /// Fetches live CPU/MEM, active foreground app name, and fresh desktop preview over LAN (0.6s) or 5G MQTT!
    func refreshLivePulse(for host: HostPairingPayload) {
        guard !state.isActive else { return }
        let hostKey = host.id
        let cacheKey = host.hasNineDigitID ? host.deviceCode : host.host
        isRefreshingLivePulse = true

        Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.isRefreshingLivePulse = false }

            // 1. Fast LAN Probe (`/api/status` + `/api/preview`)
            if !host.host.isEmpty,
               let statusURL = URL(string: "http://\(host.host):\(host.port)/api/status"),
               let previewURL = URL(string: "http://\(host.host):\(host.port)/api/preview") {
                let cfg = URLSessionConfiguration.ephemeral
                cfg.timeoutIntervalForRequest = 0.75
                cfg.timeoutIntervalForResource = 1.2
                let http = URLSession(configuration: cfg)
                let t0 = CACurrentMediaTime()
                if let (sData, sResp) = try? await http.data(from: statusURL),
                   (sResp as? HTTPURLResponse)?.statusCode == 200,
                   let parsed = try? JSONDecoder().decode(HostStatusHTTPPayload.self, from: sData),
                   parsed.ok == true {
                    let rtt = max(1, Int((CACurrentMediaTime() - t0) * 1000.0))
                    if let (pData, pResp) = try? await http.data(from: previewURL),
                       (pResp as? HTTPURLResponse)?.statusCode == 200,
                       let img = UIImage(data: pData) {
                        LastFrameSnapshotCache.shared.save(img, forKey: cacheKey)
                        self.snapshotRevision += 1
                    }
                    self.hostPulses[hostKey] = HostLivePulse(
                        isOnline: true,
                        cpuPercent: parsed.cpuPercent,
                        memPercent: parsed.memPercent,
                        activeApp: parsed.activeApp,
                        audioReady: parsed.audioReady ?? true,
                        latencyMs: rtt,
                        updatedAt: Date()
                    )
                    if !self.hasMeasuredLatency {
                        self.latencyMs = rtt
                        self.hasMeasuredLatency = true
                    }
                    return
                }
            }

            // 2. Cross-Network 5G/Wi-Fi Encrypted Live Preview over MQTT Directory
            if host.hasNineDigitID {
                let t0 = CACurrentMediaTime()
                if let rec = await AnywhereRelayTransport.fetchLivePreview(deviceID: host.deviceCode, timeoutSeconds: 3.4) {
                    let rtt = max(15, Int((CACurrentMediaTime() - t0) * 1000.0 / 3.0))
                    if let b64 = rec.previewJpegBase64,
                       let imgData = Data(base64Encoded: b64),
                       let img = UIImage(data: imgData) {
                        LastFrameSnapshotCache.shared.save(img, forKey: cacheKey)
                        self.snapshotRevision += 1
                    }
                    self.hostPulses[hostKey] = HostLivePulse(
                        isOnline: true,
                        cpuPercent: rec.cpuPercent,
                        memPercent: rec.memPercent,
                        activeApp: rec.activeApp,
                        audioReady: rec.audioReady ?? true,
                        latencyMs: rtt,
                        updatedAt: Date()
                    )
                    return
                }
            }
        }
    }

    // MARK: - Upper Mode & Config

    func setUpperMode(_ mode: UpperStageMode, fps: Int = 24, quality: Int = 70) {
        upperMode = mode
        if !isSandboxMode {
            if mode == .desktop, isHEVCPlaying {
                send(.setStreamConfig(fps: fps, quality: quality, mode: .desktop, wireModeOverride: "hevc_external", monitorId: activeMonitorId))
            } else {
                let effFPS = (relayTransport != nil) ? min(12, fps) : fps
                let effQual = (relayTransport != nil) ? min(55, quality) : quality
                send(.setStreamConfig(fps: effFPS, quality: effQual, mode: mode, monitorId: activeMonitorId))
            }
        } else if mode == .desktop {
            renderSandboxDesktopFrame()
        }
    }

    func selectMonitor(_ id: Int, fps: Int = 24, quality: Int = 70) {
        activeMonitorId = id
        if !isSandboxMode {
            send(.setStreamConfig(fps: fps, quality: quality, mode: upperMode, monitorId: id))
        }
    }

    // MARK: - Input Dispatch

    private var isLocalPointerAuthoritative: Bool {
        let grace = max(0.85, min(2.2, Double(latencyMs) * 0.003))
        return (CACurrentMediaTime() - lastLocalPointerInputAt) < grace
    }

    func sendPointerDelta(dx: Double, dy: Double) {
        lastLocalPointerInputAt = CACurrentMediaTime()
        activateTrackpadPointerVisibility()
        let nextX = min(1.0, max(0.0, cursorNormalized.x + CGFloat(dx) / max(320.0, remoteScreenSize.width)))
        let nextY = min(1.0, max(0.0, cursorNormalized.y + CGFloat(dy) / max(240.0, remoteScreenSize.height)))
        cursorNormalized = CGPoint(x: nextX, y: nextY)

        if isSandboxMode {
            renderSandboxDesktopFrame()
            return
        }

        // When Hardware HEVC stream is active, send pixel-exact absolute cursor coordinates (`pointer_abs` + `move`)
        // so the visible vector pointer and the real Windows cursor stay 100.0% pixel-locked with zero drift!
        if isHEVCPlaying {
            guard !pointerFlushScheduled else { return }
            pointerFlushScheduled = true
            Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 8_000_000)
                guard let self else { return }
                self.pointerFlushScheduled = false
                let cx = Double(self.cursorNormalized.x)
                let cy = Double(self.cursorNormalized.y)
                self.send(.pointerAbsolute(nx: cx, ny: cy, clickButton: nil, action: .move))
            }
            return
        }

        pendingDX += dx
        pendingDY += dy
        guard !pointerFlushScheduled else { return }
        pointerFlushScheduled = true
        let coalesceNs: UInt64 = (relayTransport != nil) ? 24_000_000 : 8_000_000
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: coalesceNs)
            guard let self else { return }
            self.pointerFlushScheduled = false
            let sendX = self.pendingDX
            let sendY = self.pendingDY
            self.pendingDX = 0
            self.pendingDY = 0
            if abs(sendX) > 0.05 || abs(sendY) > 0.05 {
                self.send(.pointerMove(dx: sendX, dy: sendY))
            }
        }
    }

    private func activateTrackpadPointerVisibility() {
        if !isTrackpadPointerActive {
            isTrackpadPointerActive = true
        }
        trackpadCursorFadeTask?.cancel()
        trackpadCursorFadeTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 4_500_000_000)
            guard let self, !Task.isCancelled else { return }
            if (CACurrentMediaTime() - self.lastLocalPointerInputAt) >= 4.4 {
                self.isTrackpadPointerActive = false
            }
        }
    }

    func sendDirectTouch(nx: Double, ny: Double, button: RemoteMouseButton = .left, action: RemoteButtonAction = .click) {
        lastLocalPointerInputAt = CACurrentMediaTime()
        activateTrackpadPointerVisibility()
        let clampedX = min(1.0, max(0.0, nx))
        let clampedY = min(1.0, max(0.0, ny))
        cursorNormalized = CGPoint(x: clampedX, y: clampedY)
        if isSandboxMode {
            let label = (button == .right) ? "右键" : (action == .doubleClick ? "双击" : "左键")
            sandboxAgentLogs.append(String(format: "[触摸屏%@] (%.0f, %.0f)", label, clampedX * remoteScreenSize.width, clampedY * remoteScreenSize.height))
            trimSandboxLogs()
            renderSandboxDesktopFrame()
            return
        }
        send(.pointerAbsolute(nx: clampedX, ny: clampedY, clickButton: button, action: action))
    }

    func sendDirectTouchMove(nx: Double, ny: Double) {
        lastLocalPointerInputAt = CACurrentMediaTime()
        let clampedX = min(1.0, max(0.0, nx))
        let clampedY = min(1.0, max(0.0, ny))
        cursorNormalized = CGPoint(x: clampedX, y: clampedY)
        if isSandboxMode {
            renderSandboxDesktopFrame()
            return
        }
        send(.pointerAbsolute(nx: clampedX, ny: clampedY, clickButton: nil, action: .move))
    }

    func sendRemoteLockScreen() {
        if isSandboxMode {
            showToast("沙盒模式已模拟锁屏")
            return
        }
        send(.lockScreen())
        showToast("已向电脑发送锁屏指令")
    }

    func sendMouseButton(_ button: RemoteMouseButton, action: RemoteButtonAction) {
        lastLocalPointerInputAt = CACurrentMediaTime()
        activateTrackpadPointerVisibility()
        if isSandboxMode {
            let label = (button == .right) ? "右键菜单" : (action == .doubleClick ? "双击左键" : "左键点击")
            sandboxAgentLogs.append(String(format: "[触控板微动] %@ @ (%.0f, %.0f)", label, cursorNormalized.x * remoteScreenSize.width, cursorNormalized.y * remoteScreenSize.height))
            trimSandboxLogs()
            renderSandboxDesktopFrame()
            return
        }
        if isHEVCPlaying {
            send(.pointerAbsolute(nx: Double(cursorNormalized.x), ny: Double(cursorNormalized.y), clickButton: button, action: action))
        } else {
            send(.mouseButton(button, action: action))
        }
    }

    func toggleDragLock() {
        isDragLocked.toggle()
        TapticEngineManager.shared.trackpadPressDown()
        if !isSandboxMode {
            send(.mouseButton(.left, action: isDragLocked ? .down : .up))
        } else {
            showToast(isDragLocked ? "拖拽锁已开启" : "拖拽锁已释放")
        }
    }

    func sendScroll(dx: Double, dy: Double) {
        if isSandboxMode {
            sandboxScrollOffset += Int(dy)
            renderSandboxDesktopFrame()
            return
        }
        send(.scroll(dx: dx, dy: dy))
    }

    func sendKey(key: String, modifiers: [RemoteKeyModifier] = []) {
        if upperMode == .terminal && modifiers.isEmpty {
            handleLocalOrRemoteTerminalKey(key: key)
            if isSandboxMode { return }
        }
        if isSandboxMode {
            let modPrefix = modifiers.map { $0.rawValue.uppercased() }.joined(separator: "+")
            let chord = modPrefix.isEmpty ? key : "\(modPrefix)+\(key.uppercased())"
            sandboxAgentLogs.append("[笔记本键盘] 按键: \(chord)")
            trimSandboxLogs()
            renderSandboxDesktopFrame()
            return
        }
        send(.keyEvent(key: key, modifiers: modifiers, action: .tap))
    }

    func injectPromptText(_ text: String, submitEnter: Bool = true) {
        guard !text.isEmpty else { return }
        if upperMode == .terminal {
            let cmd = submitEnter ? (text + "\r\n") : text
            if isSandboxMode {
                executeSandboxTerminalCommand(text)
            } else {
                send(.terminalInput(cmd))
            }
            return
        }

        if isSandboxMode {
            sandboxAgentLogs.append("[AI 直输指令] \(text)\(submitEnter ? " ⏎" : "")")
            sandboxAgentLogs.append("[Antigravity] 已收到指令「\(text)」，正在后台执行...")
            trimSandboxLogs()
            renderSandboxDesktopFrame()
            showToast("已发送: \(text)")
            return
        }
        send(.injectText(text, submitEnter: submitEnter))
        showToast("已直输电脑: \(text.prefix(18))")
    }

    func triggerMacro(_ macro: AIMacroButton) {
        TapticEngineManager.shared.aiMacroFire()
        if isSandboxMode {
            switch macro.kind {
            case .sendPrompt:
                injectPromptText(macro.textPayload, submitEnter: macro.submitEnter)
            case .focusWindow:
                sandboxActiveApp = "\(macro.windowQuery) — 已置顶激活"
                remoteWindows = remoteWindows.map {
                    RemoteWindowInfo(
                        hwnd: $0.hwnd,
                        title: $0.title,
                        processName: $0.processName,
                        isForeground: $0.title.localizedCaseInsensitiveContains(macro.windowQuery)
                    )
                }
                sandboxAgentLogs.append("[窗口切换] 已将「\(macro.windowQuery)」置顶到最前")
                trimSandboxLogs()
                renderSandboxDesktopFrame()
                showToast("已切到: \(macro.windowQuery)")
            case .hotkey:
                sendKey(key: macro.key, modifiers: macro.modifiers)
                showToast("快捷键: \(macro.title)")
            case .terminalCommand:
                upperMode = .terminal
                executeSandboxTerminalCommand(macro.textPayload)
                showToast("终端执行: \(macro.textPayload)")
            }
            return
        }

        if macro.kind == .terminalCommand {
            upperMode = .terminal
        }
        for env in macro.buildEnvelopes() {
            send(env)
        }
        showToast("已触发: \(macro.title)")
    }

    func refreshWindows() {
        guard !isSandboxMode else { return }
        send(.listWindows())
    }

    func focusRemoteWindow(_ win: RemoteWindowInfo) {
        TapticEngineManager.shared.mechKeyPress(isModifier: true)
        if isSandboxMode {
            sandboxActiveApp = win.title
            remoteWindows = remoteWindows.map {
                RemoteWindowInfo(hwnd: $0.hwnd, title: $0.title, processName: $0.processName, isForeground: $0.hwnd == win.hwnd)
            }
            renderSandboxDesktopFrame()
            showToast("已置顶: \(win.title)")
            return
        }
        send(.focusWindow(hwnd: win.hwnd, titleQuery: win.title))
        showToast("正在置顶: \(win.processName)")
    }

    func pushLocalClipboardToHost() {
        if let str = UIPasteboard.general.string, !str.isEmpty {
            if isSandboxMode {
                sandboxAgentLogs.append("[剪贴板同步] 已推送手机剪贴板 (\(str.count) 字)")
                trimSandboxLogs()
                renderSandboxDesktopFrame()
            } else {
                send(.syncClipboard(text: str))
            }
            showToast("手机剪贴板已同步到电脑")
        } else {
            showToast("手机剪贴板为空")
        }
    }

    // MARK: - Unified Send / Receive

    private func send(_ envelope: LapDuoClientEnvelope) {
        guard let data = try? JSONEncoder().encode(envelope),
              let jsonString = String(data: data, encoding: .utf8) else {
            return
        }
        if let task = webSocketTask {
            task.send(.string(jsonString)) { _ in }
        } else if let p2p = p2pTransport {
            p2p.sendJSON(jsonString)
        } else if let relay = relayTransport {
            Task { await relay.sendJSON(jsonString) }
        }
    }

    private func receiveNextWebSocketMessage() {
        guard let task = webSocketTask else { return }
        task.receive { [weak self] result in
            guard let self else { return }
            switch result {
            case .failure(let error):
                Task { @MainActor in
                    if self.state != .idle && !self.isSandboxMode && self.webSocketTask != nil {
                        if self.state.isActive && !self.isSeamlesslyReconnecting && self.seamlessRetryCount < 2 {
                            self.triggerSeamlessReconnect(reason: "连接抖动自动恢复")
                            return
                        }
                        self.state = .failed("连接中断: \(error.localizedDescription)")
                        ScreenAwakeGuard.shared.release(token: "remote-session")
                    }
                }
            case .success(let message):
                switch message {
                case .data(let binaryData):
                    self.handleBinaryFrame(binaryData)
                case .string(let text):
                    Task { @MainActor in
                        self.handleServerJSON(text)
                    }
                @unknown default:
                    break
                }
                Task { @MainActor in
                    self.receiveNextWebSocketMessage()
                }
            }
        }
    }

    nonisolated private func handleBinaryFrame(_ data: Data) {
        // V3.0 Real-Time System Audio (`LDA1`): decode & play 100% off the Main Thread!
        if let audioFrame = LapDuoAudioFrame.decode(from: data) {
            audioPlayer.enqueue(audioFrame)
            return
        }

        if let tileFrame = LapDuoTileFrame.decode(from: data) {
            let patchTuples = tileFrame.tiles.map { (x: $0.x, y: $0.y, width: $0.width, height: $0.height, jpegData: $0.jpegData) }
            if patchTuples.isEmpty {
                Task { @MainActor in
                    if tileFrame.cursorVisible && !self.isLocalPointerAuthoritative {
                        self.cursorNormalized = CGPoint(x: tileFrame.cursorNormalizedX, y: tileFrame.cursorNormalizedY)
                    }
                }
                return
            }
            tileCompositor.composite(
                frameWidth: tileFrame.frameWidth,
                frameHeight: tileFrame.frameHeight,
                isKeyframe: tileFrame.isKeyframe,
                patches: patchTuples
            ) { [weak self] composited in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    if tileFrame.sequence > 0 {
                        self.send(.frameAck(seq: tileFrame.sequence))
                    }
                    if tileFrame.cursorVisible && !self.isLocalPointerAuthoritative {
                        self.cursorNormalized = CGPoint(x: tileFrame.cursorNormalizedX, y: tileFrame.cursorNormalizedY)
                    }
                    if !self.isHEVCPlaying {
                        if tileFrame.screenWidth > 0 && tileFrame.screenHeight > 0 {
                            self.remoteScreenSize = CGSize(width: tileFrame.screenWidth, height: tileFrame.screenHeight)
                        }
                        if let composited {
                            self.currentFrameImage = composited
                            self.hasReceivedLiveFrame = true
                        }
                        self.recordFrameArrival()
                    }
                }
            }
            return
        }

        guard let parsed = LapDuoBinaryFrame.decode(from: data),
              let image = UIImage(data: parsed.jpegData) else {
            return
        }
        Task { @MainActor in
            if parsed.sequence > 0 {
                self.send(.frameAck(seq: parsed.sequence))
            }
            if !self.isHEVCPlaying {
                self.currentFrameImage = image
                self.hasReceivedLiveFrame = true
                if parsed.screenWidth > 0 && parsed.screenHeight > 0 {
                    self.remoteScreenSize = CGSize(width: parsed.screenWidth, height: parsed.screenHeight)
                }
                self.recordFrameArrival()
            }
            if parsed.cursorVisible && !self.isLocalPointerAuthoritative {
                self.cursorNormalized = CGPoint(x: parsed.cursorNormalizedX, y: parsed.cursorNormalizedY)
            }
        }
    }

    private func handleServerJSON(_ text: String) {
        guard let data = text.data(using: .utf8),
              let env = try? JSONDecoder().decode(LapDuoServerEnvelope.self, from: data) else {
            return
        }

        switch env.type {
        case "auth_result":
            if env.ok == true {
                let host = env.hostName ?? "Windows 主机"
                if let w = env.screenWidth, let h = env.screenHeight, w > 0, h > 0 {
                    remoteScreenSize = CGSize(width: w, height: h)
                }
                if let cx = env.cursorNx, let cy = env.cursorNy {
                    cursorNormalized = CGPoint(x: min(1.0, max(0.0, cx)), y: min(1.0, max(0.0, cy)))
                }
                if let audioReady = env.audioReady {
                    isHostAudioReady = audioReady
                }
                lastPongArrivedAt = CACurrentMediaTime()
                lastFrameArrivedAt = CACurrentMediaTime()
                monitors = env.monitors ?? []
                wakeStepIndex = 3
                state = .connected(hostName: host, isSandbox: false)

                let directHEVC = env.hevcDirectUrl ?? activePayload?.hevcDirectUrl
                let tsHEVC = env.hevcTailscaleUrl ?? activePayload?.hevcTailscaleUrl
                activateCandidateHEVCURL(directUrl: directHEVC, tailscaleUrl: tsHEVC, codec: env.hevcCodec)

                if var updated = activePayload {
                    updated.hostName = host
                    if let code = env.deviceCode, !code.isEmpty {
                        updated.deviceCode = DeviceIDHelper.normalize(code)
                    }
                    if let issuedToken = env.trustedDeviceToken, !issuedToken.isEmpty {
                        updated.trustedDeviceToken = issuedToken
                    }
                    if let directHEVC { updated.hevcDirectUrl = directHEVC }
                    if let tsHEVC { updated.hevcTailscaleUrl = tsHEVC }
                    activePayload = updated
                    onTrustedHostBound?(updated)
                }

                send(.listWindows())
                send(.setWeChatNotify(enabled: wechatNotificationsEnabled))
                if qualityPreset != .auto {
                    send(.setStreamConfig(fps: 35, quality: 82, mode: upperMode, monitorId: activeMonitorId, preset: qualityPreset.rawValue))
                }
                // Fire immediate RTT ping so latency badge is real within 100ms
                let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
                send(.ping(clientTs: nowMs))
                if let action = pendingOnConnectedAction {
                    pendingOnConnectedAction = nil
                    Task { @MainActor in
                        try? await Task.sleep(nanoseconds: 240_000_000)
                        action()
                    }
                }
            } else {
                let msg = env.message ?? "访问码校验未通过"
                disconnect(silent: true)
                state = .failed(msg)
                ScreenAwakeGuard.shared.release(token: "remote-session")
            }

        case "frame":
            if !isHEVCPlaying,
               let b64 = env.jpegBase64,
               let imgData = Data(base64Encoded: b64),
               let img = UIImage(data: imgData) {
                currentFrameImage = img
                hasReceivedLiveFrame = true
                if let cx = env.cursorNx, let cy = env.cursorNy {
                    cursorNormalized = CGPoint(x: cx, y: cy)
                }
                recordFrameArrival()
            }

        case "terminal_output":
            if let chunk = env.chunk, !chunk.isEmpty {
                appendTerminalChunk(chunk)
            }

        case "window_list":
            remoteWindows = env.windows ?? []

        case "clipboard":
            if let imgB64 = env.imageBase64,
               let imgData = Data(base64Encoded: imgB64),
               let img = UIImage(data: imgData) {
                UIPasteboard.general.image = img
                lastSyncedPasteboardChangeCount = UIPasteboard.general.changeCount
                pulledClipboardImage = img
                showToast("电脑剪贴板截图已同步到 iPhone")
            } else if let clip = env.text, !clip.isEmpty {
                UIPasteboard.general.string = clip
                lastSyncedPasteboardChangeCount = UIPasteboard.general.changeCount
                showToast("已收到电脑剪贴板文字")
            }

        case "file_transfer_result":
            activeTransferLabel = nil
            activeTransferProgress = 0
            if let name = env.fileName {
                lastCompletedTransferNote = env.ok == true ? "\(name) · 已送达" : "\(name) · 失败"
            }

        case "hd_screenshot":
            isCapturingScreenshot = false
            if let b64 = env.imageBase64,
               let imgData = Data(base64Encoded: b64),
               let img = UIImage(data: imgData) {
                saveReceivedScreenshotToPhotos(img)
            } else {
                showToast("未能解析电脑原画截图")
            }

        case "wechat_notification":
            let evt = WeChatNotificationEvent(
                id: env.notificationId ?? UUID().uuidString,
                sender: env.sender ?? "微信联系人",
                preview: env.preview ?? "收到新微信消息",
                timestamp: env.timestamp ?? Int64(Date().timeIntervalSince1970),
                source: env.source ?? "wechat",
                thumbnailBase64: env.thumbnailBase64
            )
            WeChatNotificationManager.shared.receiveWeChatEvent(evt, enabled: wechatNotificationsEnabled)

        case "bark_result":
            isSyncingBark = false
            if let msg = env.message {
                barkSyncMessage = msg
                showToast(msg)
            }

        case "pong":
            lastPongArrivedAt = CACurrentMediaTime()
            if let sent = env.clientTs {
                let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
                let newLatency = max(1, Int(nowMs - sent))
                // Only publish on meaningful change (>= 4ms) or first measurement to avoid 2.5s root invalidation churn
                if !hasMeasuredLatency || abs(newLatency - latencyMs) >= 4 {
                    latencyMs = newLatency
                    hasMeasuredLatency = true
                }
            }

        case "toast":
            if let msg = env.message {
                showToast(msg)
            }

        default:
            break
        }
    }

    private func recordFrameArrival() {
        fpsCounter += 1
        let now = CACurrentMediaTime()
        lastFrameArrivedAt = now
        if now - lastFPSWindow >= 1.0 {
            measuredFPS = fpsCounter
            fpsCounter = 0
            lastFPSWindow = now
        }
        if !isSandboxMode, now - lastSnapshotSavedAt >= 10.0, let frame = currentFrameImage, let p = activePayload {
            lastSnapshotSavedAt = now
            let key = p.hasNineDigitID ? p.deviceCode : p.host
            LastFrameSnapshotCache.shared.save(frame, forKey: key)
        }
    }

    private func startPingLoop() {
        pingTimer?.invalidate()
        pingTimer = Timer.scheduledTimer(withTimeInterval: 2.5, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, !self.isSandboxMode, self.state.isActive else { return }
                let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
                self.send(.ping(clientTs: nowMs))
            }
        }
    }

    private func appendTerminalChunk(_ chunk: String) {
        let cleaned = Self.stripANSICodes(chunk).replacingOccurrences(of: "\r\n", with: "\n")
        let incoming = cleaned.components(separatedBy: "\n")
        guard !incoming.isEmpty else { return }

        if terminalLines.isEmpty {
            terminalLines = incoming
        } else {
            terminalLines[terminalLines.count - 1] += incoming[0]
            if incoming.count > 1 {
                terminalLines.append(contentsOf: incoming.dropFirst())
            }
        }
        if terminalLines.count > 260 {
            terminalLines.removeFirst(terminalLines.count - 260)
        }
    }

    nonisolated static func stripANSICodes(_ raw: String) -> String {
        guard let regex = try? NSRegularExpression(pattern: "\\x1B\\[[0-?]*[ -/]*[@-~]", options: []) else {
            return raw
        }
        let range = NSRange(raw.startIndex..<raw.endIndex, in: raw)
        return regex.stringByReplacingMatches(in: raw, options: [], range: range, withTemplate: "")
    }

    private func showToast(_ msg: String) {
        statusToast = msg
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 1_800_000_000)
            if self?.statusToast == msg {
                self?.statusToast = nil
            }
        }
    }

    // MARK: - Offline Interactive Sandbox Renderer

    private func handleLocalOrRemoteTerminalKey(key: String) {
        if isSandboxMode {
            var last = terminalLines.last ?? "PS D:\\LapDuo> "
            switch key.lowercased() {
            case "enter":
                let cmd = last.replacingOccurrences(of: "PS D:\\LapDuo> ", with: "")
                executeSandboxTerminalCommand(cmd)
            case "backspace":
                if last.count > "PS D:\\LapDuo> ".count {
                    last.removeLast()
                    terminalLines[max(0, terminalLines.count - 1)] = last
                }
            case "space":
                terminalLines[max(0, terminalLines.count - 1)] = last + " "
            default:
                if key.count == 1 {
                    terminalLines[max(0, terminalLines.count - 1)] = last + key
                }
            }
        } else {
            switch key.lowercased() {
            case "enter": send(.terminalInput("\r\n"))
            case "backspace": send(.terminalInput("\u{0008}"))
            case "tab": send(.terminalInput("\t"))
            case "space": send(.terminalInput(" "))
            default:
                if key.count == 1 {
                    send(.terminalInput(key))
                }
            }
        }
    }

    private func executeSandboxTerminalCommand(_ cmd: String) {
        let trimmed = cmd.trimmingCharacters(in: .whitespacesAndNewlines)
        if let lastIdx = terminalLines.indices.last, terminalLines[lastIdx].hasPrefix("PS ") {
            terminalLines[lastIdx] = "PS D:\\LapDuo> \(trimmed)"
        } else {
            terminalLines.append("PS D:\\LapDuo> \(trimmed)")
        }

        if trimmed.isEmpty {
            terminalLines.append("PS D:\\LapDuo> ")
            return
        }
        if trimmed.lowercased().contains("git status") {
            terminalLines.append("On branch main — clean working tree (120fps Laptop C-Deck active)")
        } else if trimmed.lowercased() == "cls" || trimmed.lowercased() == "clear" {
            terminalLines = ["PS D:\\LapDuo> "]
            return
        } else {
            terminalLines.append("[Sandbox Exec] 已执行: \(trimmed)")
        }
        terminalLines.append("PS D:\\LapDuo> ")
    }

    private func trimSandboxLogs() {
        if sandboxAgentLogs.count > 9 {
            sandboxAgentLogs.removeFirst(sandboxAgentLogs.count - 9)
        }
    }

    private func renderSandboxDesktopFrame() {
        let size = CGSize(width: 1280, height: 800)
        let renderer = UIGraphicsImageRenderer(size: size)
        let img = renderer.image { ctx in
            let cg = ctx.cgContext

            let colors = [
                UIColor(red: 0.05, green: 0.07, blue: 0.12, alpha: 1).cgColor,
                UIColor(red: 0.09, green: 0.12, blue: 0.20, alpha: 1).cgColor
            ] as CFArray
            if let grad = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: [0, 1]) {
                cg.drawLinearGradient(grad, start: .zero, end: CGPoint(x: size.width, y: size.height), options: [])
            }

            let winRect = CGRect(x: 68, y: 42, width: 1144, height: 684)
            let winPath = UIBezierPath(roundedRect: winRect, cornerRadius: 14)
            UIColor(red: 0.08, green: 0.09, blue: 0.12, alpha: 0.97).setFill()
            winPath.fill()
            UIColor(white: 1.0, alpha: 0.14).setStroke()
            winPath.lineWidth = 1.5
            winPath.stroke()

            let titleAttrs: [NSAttributedString.Key: Any] = [
                .font: UIFont.monospacedSystemFont(ofSize: 16, weight: .semibold),
                .foregroundColor: UIColor(red: 1.0, green: 0.62, blue: 0.12, alpha: 1)
            ]
            ("●  " + sandboxActiveApp).draw(at: CGPoint(x: 96, y: 60), withAttributes: titleAttrs)

            let subAttrs: [NSAttributedString.Key: Any] = [
                .font: UIFont.monospacedSystemFont(ofSize: 14, weight: .regular),
                .foregroundColor: UIColor(white: 0.72, alpha: 1)
            ]
            let headerInfo = "上半屏 100% 零遮挡远程桌面  |  滚轮: \(sandboxScrollOffset)  |  光标: (\(Int(cursorNormalized.x * 1280)), \(Int(cursorNormalized.y * 800)))"
            headerInfo.draw(at: CGPoint(x: 96, y: 92), withAttributes: subAttrs)

            let logAttrs: [NSAttributedString.Key: Any] = [
                .font: UIFont.monospacedSystemFont(ofSize: 18, weight: .medium),
                .foregroundColor: UIColor(red: 0.88, green: 0.93, blue: 0.98, alpha: 1)
            ]
            for (idx, line) in sandboxAgentLogs.enumerated() {
                let y = CGFloat(146 + idx * 46)
                line.draw(at: CGPoint(x: 104, y: y), withAttributes: logAttrs)
            }

            let barRect = CGRect(x: 0, y: size.height - 44, width: size.width, height: 44)
            UIColor(red: 0.04, green: 0.05, blue: 0.07, alpha: 0.94).setFill()
            cg.fill(barRect)
            let barAttrs: [NSAttributedString.Key: Any] = [
                .font: UIFont.systemFont(ofSize: 14, weight: .medium),
                .foregroundColor: UIColor(white: 0.82, alpha: 1)
            ]
            "⊞ Windows 11  ·  Antigravity IDE  ·  TailRemote 120fps + MacBook C-Deck".draw(
                at: CGPoint(x: 24, y: size.height - 31),
                withAttributes: barAttrs
            )
        }
        currentFrameImage = img
    }
}
