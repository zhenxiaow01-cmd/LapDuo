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

/// Manages real-time remote desktop/terminal streaming with Windows `lapduo_host.py` across 3 automatic tiers:
/// 1. Same-Wi-Fi LAN / Tailscale Direct WebSocket (`< 8 ms`, 24+ FPS)
/// 2. Cloudflare Public WSS Tunnel (`wss://*.trycloudflare.com/ws`, ~45 ms, 20+ FPS)
/// 3. Built-in 5G Global WSS Relay (`wss://broker.emqx.io:8084/mqtt`, zero router config / zero VPN anywhere!)
/// Automatically binds a persistent 256-bit `trustedDeviceToken` on first login so users never have to enter verification codes repeatedly.
@MainActor
final class RemoteSessionClient: ObservableObject {
    @Published var state: SessionConnectionState = .idle
    @Published var upperMode: UpperStageMode = .desktop
    @Published var deckLayout: LowerDeckLayout = .trackpad
    @Published var pointerMode: PointerInteractionMode = .virtualPointer
    @Published var routeBadge: String = "直连"

    @Published var currentFrameImage: UIImage?
    @Published var remoteScreenSize: CGSize = CGSize(width: 1920, height: 1080)
    @Published var cursorNormalized: CGPoint = CGPoint(x: 0.50, y: 0.50)
    @Published var zoomScale: CGFloat = 1.0

    @Published var terminalLines: [String] = [
        "Windows PowerShell · LapDuo Remote Session Ready",
        "PS D:\\> "
    ]
    @Published var remoteWindows: [RemoteWindowInfo] = []
    @Published var monitors: [RemoteMonitorInfo] = []
    @Published var activeMonitorId: Int = 0

    @Published var measuredFPS: Int = 0
    @Published var latencyMs: Int = 8
    @Published var statusToast: String?
    @Published var isDragLocked: Bool = false

    /// Invoked whenever a host issues or updates a persistent `trustedDeviceToken` / `deviceCode` so settings persist zero-code binding.
    var onTrustedHostBound: ((HostPairingPayload) -> Void)?

    private var activePayload: HostPairingPayload?
    private var webSocketTask: URLSessionWebSocketTask?
    private var urlSession: URLSession?
    private var relayTransport: AnywhereRelayTransport?
    private var connectTask: Task<Void, Never>?
    private var pingTimer: Timer?
    private var fpsCounter: Int = 0
    private var lastFPSWindow: TimeInterval = CACurrentMediaTime()

    private var pendingDX: Double = 0
    private var pendingDY: Double = 0
    private var pointerFlushScheduled = false

    private var isSandboxMode = false
    private var sandboxActiveApp = "Antigravity — D:\\LapDuo"
    private var sandboxAgentLogs: [String] = [
        "[Antigravity] 9 位识别码免密直连就绪，正在监听下半屏操控座...",
        "[Tip] 滑动触控板移动光标，或点击顶部『继续 ⏎ / 确认执行 / 切反重力』AI 宏！"
    ]
    private var sandboxScrollOffset: Int = 0

    // MARK: - Smart Anytime-Anywhere Connection Lifecycle

    func connect(payload: HostPairingPayload, preferTailscale: Bool = false, fps: Int = 24, quality: Int = 70) {
        disconnect(silent: true)
        activePayload = payload
        isSandboxMode = false
        ScreenAwakeGuard.shared.acquire(token: "remote-session")

        connectTask = Task { @MainActor [weak self] in
            guard let self else { return }
            await self.performSmartConnect(payload: payload, preferTailscale: preferTailscale, fps: fps, quality: quality)
        }
    }

    private func performSmartConnect(payload: HostPairingPayload, preferTailscale: Bool, fps: Int, quality: Int) async {
        let deviceName = UIDevice.current.name

        // Path A: 9-digit Device ID (`本机识别码`) smart resolution + 3-tier fallback
        if payload.hasNineDigitID {
            let formattedID = payload.formattedDeviceCode
            state = .connecting("正在寻址识别码 \(formattedID)...")

            let directory = await AnywhereRelayTransport.resolveDirectory(deviceID: payload.deviceCode, timeoutSeconds: 3.5)
            if Task.isCancelled { return }

            var merged = payload
            if let dir = directory {
                merged.hostName = dir.hostName
                merged.host = dir.lanIp
                merged.port = dir.lanPort
                if let ts = dir.tailscaleIp, !ts.isEmpty {
                    merged.tailscaleHost = ts
                }
                if let wss = dir.publicWssUrl, !wss.isEmpty {
                    merged.publicWssUrl = wss
                }
                activePayload = merged
            }

            // Build candidate direct WebSocket routes in priority order:
            // 1. Tailscale (if preferred) or LAN IP fast probe (1.3s)
            // 2. Public Cloudflare WSS Tunnel (`wss://*.trycloudflare.com/ws`) (2.8s)
            var candidateRoutes: [(url: URL, label: String, timeout: Double)] = []
            if preferTailscale, let ts = merged.tailscaleHost, let tsURL = URL(string: "ws://\(ts):\(merged.port)/ws") {
                candidateRoutes.append((tsURL, "Tailscale", 1.5))
            }
            if !merged.host.isEmpty, let lanURL = URL(string: "ws://\(merged.host):\(merged.port)/ws") {
                candidateRoutes.append((lanURL, "局域网", 1.25))
            }
            if !preferTailscale, let ts = merged.tailscaleHost, let tsURL = URL(string: "ws://\(ts):\(merged.port)/ws") {
                candidateRoutes.append((tsURL, "Tailscale", 1.4))
            }
            if let wss = merged.publicWssUrl, let pubURL = URL(string: wss) {
                candidateRoutes.append((pubURL, "云隧道", 2.8))
            }

            for candidate in candidateRoutes {
                if Task.isCancelled { return }
                state = .connecting("正在通过\(candidate.label)连接 \(formattedID)...")
                if await tryDirectWebSocket(
                    url: candidate.url,
                    routeName: candidate.label,
                    payload: merged,
                    deviceName: deviceName,
                    fps: candidate.label == "云隧道" ? min(fps, 20) : fps,
                    quality: candidate.label == "云隧道" ? min(quality, 62) : quality,
                    timeoutSeconds: candidate.timeout
                ) {
                    return
                }
            }

            // Tier 3 Fallback: 100% NAT-proof Built-in 5G Global WSS Relay!
            if Task.isCancelled { return }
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
            self.routeBadge = "异地中继"
            // Send auth with 5G-optimized initial stream config (10 FPS / Q52) so frames stay crisp and responsive
            send(.auth(
                pin: merged.pin,
                deviceToken: merged.trustedDeviceToken,
                issueTrustToken: true,
                deviceName: deviceName,
                fps: 10,
                quality: 52,
                mode: upperMode
            ))
            startPingLoop()

            // Verify host responds to auth within 6 seconds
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

        // Path B: Explicit Direct IP / Custom WSS URL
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
            state = .failed("无法连接 \(payload.host):\(payload.port)，建议改用 9 位本机识别码随时随地连接")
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
                    // PIN/Token rejected explicitly by host — don't try slower fallback routes with same bad password
                    return true
                }
                receiveNextWebSocketMessage()
                startPingLoop()
                return true
            }
        } catch {
            // Fall through to next route
        }

        task.cancel(with: .goingAway, reason: nil)
        session.invalidateAndCancel()
        return false
    }

    func startInteractiveSandbox() {
        disconnect(silent: true)
        isSandboxMode = true
        routeBadge = "沙盒"
        ScreenAwakeGuard.shared.acquire(token: "remote-session")
        remoteScreenSize = CGSize(width: 1440, height: 900)
        cursorNormalized = CGPoint(x: 0.54, y: 0.48)
        measuredFPS = 60
        latencyMs = 2
        remoteWindows = [
            RemoteWindowInfo(hwnd: 101, title: "Antigravity — D:\\LapDuo", processName: "Antigravity.exe", isForeground: true),
            RemoteWindowInfo(hwnd: 102, title: "Windows PowerShell (Admin)", processName: "powershell.exe", isForeground: false),
            RemoteWindowInfo(hwnd: 103, title: "Google Chrome — GitHub Release", processName: "chrome.exe", isForeground: false)
        ]
        terminalLines = [
            "LapDuo Sandbox PowerShell 7.4 (iPhone Duo Half-Fold Preview)",
            "上半屏 100% 零遮挡纯净显示，所有控制收进折痕下方机械操控座。",
            "PS D:\\LapDuo> "
        ]
        state = .connected(hostName: "本地交互沙盒 PC", isSandbox: true)
        renderSandboxDesktopFrame()
    }

    func disconnect(silent: Bool = false) {
        connectTask?.cancel()
        connectTask = nil
        pingTimer?.invalidate()
        pingTimer = nil
        isDragLocked = false

        webSocketTask?.cancel(with: .goingAway, reason: nil)
        webSocketTask = nil
        urlSession?.invalidateAndCancel()
        urlSession = nil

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

    // MARK: - Upper Mode & Config

    func setUpperMode(_ mode: UpperStageMode, fps: Int = 24, quality: Int = 70) {
        upperMode = mode
        if !isSandboxMode {
            let effFPS = (relayTransport != nil) ? min(12, fps) : fps
            let effQual = (relayTransport != nil) ? min(55, quality) : quality
            send(.setStreamConfig(fps: effFPS, quality: effQual, mode: mode, monitorId: activeMonitorId))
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

    func sendPointerDelta(dx: Double, dy: Double) {
        let nextX = min(1.0, max(0.0, cursorNormalized.x + CGFloat(dx) / max(320.0, remoteScreenSize.width)))
        let nextY = min(1.0, max(0.0, cursorNormalized.y + CGFloat(dy) / max(240.0, remoteScreenSize.height)))
        cursorNormalized = CGPoint(x: nextX, y: nextY)

        if isSandboxMode {
            renderSandboxDesktopFrame()
            return
        }

        pendingDX += dx
        pendingDY += dy
        guard !pointerFlushScheduled else { return }
        pointerFlushScheduled = true
        let coalesceNs: UInt64 = (relayTransport != nil) ? 38_000_000 : 14_000_000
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

    func sendDirectTouch(nx: Double, ny: Double, button: RemoteMouseButton = .left, action: RemoteButtonAction = .click) {
        let clampedX = min(1.0, max(0.0, nx))
        let clampedY = min(1.0, max(0.0, ny))
        cursorNormalized = CGPoint(x: clampedX, y: clampedY)
        if isSandboxMode {
            sandboxAgentLogs.append(String(format: "[直触点击] 坐标 (%.0f, %.0f) %@", clampedX * remoteScreenSize.width, clampedY * remoteScreenSize.height, button == .right ? "右键" : "左键"))
            trimSandboxLogs()
            renderSandboxDesktopFrame()
            return
        }
        send(.pointerAbsolute(nx: clampedX, ny: clampedY, clickButton: button, action: action))
    }

    func sendMouseButton(_ button: RemoteMouseButton, action: RemoteButtonAction) {
        if isSandboxMode {
            let label = (button == .right) ? "右键菜单" : (action == .doubleClick ? "双击左键" : "左键点击")
            sandboxAgentLogs.append(String(format: "[触控板微动] %@ @ (%.0f, %.0f)", label, cursorNormalized.x * remoteScreenSize.width, cursorNormalized.y * remoteScreenSize.height))
            trimSandboxLogs()
            renderSandboxDesktopFrame()
            return
        }
        send(.mouseButton(button, action: action))
    }

    func toggleDragLock() {
        isDragLocked.toggle()
        TapticEngineManager.shared.trackpadPressDown()
        if !isSandboxMode {
            send(.mouseButton(.left, action: isDragLocked ? .down : .up))
        } else {
            showToast(isDragLocked ? "已开启左键拖拽锁" : "已释放拖拽锁")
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
            let chord = modPrefix.isEmpty ? key.uppercased() : "\(modPrefix)+\(key.uppercased())"
            sandboxAgentLogs.append("[机械键盘] 触发按键: \(chord)")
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

    // MARK: - Unified Send / Receive (Direct WebSocket + 5G WSS Relay)

    private func send(_ envelope: LapDuoClientEnvelope) {
        guard let data = try? JSONEncoder().encode(envelope),
              let jsonString = String(data: data, encoding: .utf8) else {
            return
        }
        if let task = webSocketTask {
            task.send(.string(jsonString)) { _ in }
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
        guard let parsed = LapDuoBinaryFrame.decode(from: data),
              let image = UIImage(data: parsed.jpegData) else {
            return
        }
        Task { @MainActor in
            self.currentFrameImage = image
            if parsed.screenWidth > 0 && parsed.screenHeight > 0 {
                self.remoteScreenSize = CGSize(width: parsed.screenWidth, height: parsed.screenHeight)
            }
            if parsed.cursorVisible {
                self.cursorNormalized = CGPoint(x: parsed.cursorNormalizedX, y: parsed.cursorNormalizedY)
            }
            self.recordFrameArrival()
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
                monitors = env.monitors ?? []
                state = .connected(hostName: host, isSandbox: false)

                // Persist permanent 9-digit deviceCode & 256-bit trustedDeviceToken so user NEVER needs a verification code again!
                if var updated = activePayload {
                    updated.hostName = host
                    if let code = env.deviceCode, !code.isEmpty {
                        updated.deviceCode = DeviceIDHelper.normalize(code)
                    }
                    if let issuedToken = env.trustedDeviceToken, !issuedToken.isEmpty {
                        updated.trustedDeviceToken = issuedToken
                    }
                    activePayload = updated
                    onTrustedHostBound?(updated)
                }

                send(.listWindows())
            } else {
                let msg = env.message ?? "访问码校验未通过（若电脑开启了长期验证码，首次连接请填写一次，绑定后永久免输）"
                disconnect(silent: true)
                state = .failed(msg)
            }

        case "frame":
            if let b64 = env.jpegBase64,
               let imgData = Data(base64Encoded: b64),
               let img = UIImage(data: imgData) {
                currentFrameImage = img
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
            if let clip = env.text, !clip.isEmpty {
                UIPasteboard.general.string = clip
                showToast("已收到电脑剪贴板")
            }

        case "pong":
            if let sent = env.clientTs {
                let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
                latencyMs = max(1, Int(nowMs - sent))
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
        if now - lastFPSWindow >= 1.0 {
            measuredFPS = fpsCounter
            fpsCounter = 0
            lastFPSWindow = now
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
            try? await Task.sleep(nanoseconds: 2_000_000_000)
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
            terminalLines.append("On branch main — clean working tree (iPhone Duo Half-Fold Mode active)")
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
            let headerInfo = "上半屏 100% 零遮挡远程桌面预览  |  滚动偏移: \(sandboxScrollOffset)  |  光标: (\(Int(cursorNormalized.x * 1280)), \(Int(cursorNormalized.y * 800)))"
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
            "⊞ Windows 11  ·  Antigravity IDE  ·  9 位识别码随时随地无人值守已开启".draw(
                at: CGPoint(x: 24, y: size.height - 31),
                withAttributes: barAttrs
            )
        }
        currentFrameImage = img
    }
}
