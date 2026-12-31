import Foundation

// MARK: - Upper Stage & Lower Deck Modes

public enum UpperStageMode: String, Codable, CaseIterable, Equatable, Sendable {
    case desktop = "desktop"
    case terminal = "terminal"

    public var title: String {
        switch self {
        case .desktop: return "远程桌面"
        case .terminal: return "远程终端"
        }
    }
}

/// Clean MacBook-style Lower Deck layout modes (de-bloated from 3 cramped modes down to 2 ergonomic modes).
public enum LowerDeckLayout: String, Codable, CaseIterable, Equatable, Sendable {
    /// True Laptop C-Deck: 5-row ANSI Laptop Keyboard above + Centered MacBook Unibody Force-Touch Trackpad below!
    case laptopCDeck = "laptop_c_deck"
    /// Full-area Unibody Trackpad (keyboard collapsed when purely browsing).
    case trackpadOnly = "trackpad"

    public var title: String {
        switch self {
        case .laptopCDeck: return "笔记本键盘+触控板"
        case .trackpadOnly: return "全屏大触控板"
        }
    }

    public init(from decoder: Decoder) throws {
        let raw = (try? decoder.singleValueContainer().decode(String.self)) ?? "laptop_c_deck"
        switch raw {
        case "trackpad":
            self = .trackpadOnly
        default:
            self = .laptopCDeck
        }
    }
}

public enum PointerInteractionMode: String, Codable, CaseIterable, Equatable, Sendable {
    case virtualPointer = "virtual_pointer"
    case directTouch = "direct_touch"

    public var title: String {
        switch self {
        case .virtualPointer: return "指针模式"
        case .directTouch: return "直触点按"
        }
    }
}

// MARK: - Mouse & Keyboard Primitives

public enum RemoteMouseButton: String, Codable, Equatable, Sendable {
    case left
    case right
    case middle
}

public enum RemoteButtonAction: String, Codable, Equatable, Sendable {
    case click
    case doubleClick = "double_click"
    case down
    case up
    case move
}

public enum RemoteKeyModifier: String, Codable, CaseIterable, Hashable, Sendable {
    case ctrl
    case alt
    case shift
    case win
}

public enum RemoteKeyAction: String, Codable, Equatable, Sendable {
    case tap
    case down
    case up
}

// MARK: - Host Discovery, 9-Digit Device ID, Trusted Token & TailRemote HEVC Endpoints

public struct HostPairingPayload: Codable, Equatable, Identifiable, Sendable {
    public var id: String {
        let cleanCode = DeviceIDHelper.normalize(deviceCode)
        if cleanCode.count == 9 {
            return "id-\(cleanCode)"
        }
        return "\(host):\(port)"
    }

    public var hostName: String
    public var host: String
    public var tailscaleHost: String?
    public var publicWssUrl: String?
    public var hevcDirectUrl: String?
    public var hevcTailscaleUrl: String?
    public var port: Int
    public var deviceCode: String
    public var pin: String
    public var trustedDeviceToken: String?
    public var useTLS: Bool

    public var formattedDeviceCode: String {
        let clean = DeviceIDHelper.normalize(deviceCode)
        return clean.isEmpty ? host : DeviceIDHelper.formatDisplay(clean)
    }

    public var hasNineDigitID: Bool {
        DeviceIDHelper.isValidNineDigitID(deviceCode)
    }

    public var isTrustedBound: Bool {
        guard let tok = trustedDeviceToken else { return false }
        return !tok.isEmpty
    }

    public init(
        hostName: String,
        host: String = "",
        tailscaleHost: String? = nil,
        publicWssUrl: String? = nil,
        hevcDirectUrl: String? = nil,
        hevcTailscaleUrl: String? = nil,
        port: Int = 9480,
        deviceCode: String = "",
        pin: String = "",
        trustedDeviceToken: String? = nil,
        useTLS: Bool = false
    ) {
        self.hostName = hostName
        self.host = host
        self.tailscaleHost = tailscaleHost
        self.publicWssUrl = publicWssUrl
        self.hevcDirectUrl = hevcDirectUrl
        self.hevcTailscaleUrl = hevcTailscaleUrl
        self.port = port
        self.deviceCode = DeviceIDHelper.normalize(deviceCode)
        self.pin = pin
        self.trustedDeviceToken = trustedDeviceToken
        self.useTLS = useTLS
    }

    enum CodingKeys: String, CodingKey {
        case hostName, host, tailscaleHost, publicWssUrl, hevcDirectUrl, hevcTailscaleUrl, port, deviceCode, pin, trustedDeviceToken, useTLS
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.hostName = try c.decodeIfPresent(String.self, forKey: .hostName) ?? "Windows 电脑"
        self.host = try c.decodeIfPresent(String.self, forKey: .host) ?? ""
        self.tailscaleHost = try c.decodeIfPresent(String.self, forKey: .tailscaleHost)
        self.publicWssUrl = try c.decodeIfPresent(String.self, forKey: .publicWssUrl)
        self.hevcDirectUrl = try c.decodeIfPresent(String.self, forKey: .hevcDirectUrl)
        self.hevcTailscaleUrl = try c.decodeIfPresent(String.self, forKey: .hevcTailscaleUrl)
        self.port = try c.decodeIfPresent(Int.self, forKey: .port) ?? 9480
        self.deviceCode = DeviceIDHelper.normalize(try c.decodeIfPresent(String.self, forKey: .deviceCode) ?? "")
        self.pin = try c.decodeIfPresent(String.self, forKey: .pin) ?? ""
        self.trustedDeviceToken = try c.decodeIfPresent(String.self, forKey: .trustedDeviceToken)
        self.useTLS = try c.decodeIfPresent(Bool.self, forKey: .useTLS) ?? false
    }

    public func webSocketURL(preferTailscale: Bool = false) -> URL? {
        let targetHost: String
        if preferTailscale, let ts = tailscaleHost, !ts.isEmpty {
            targetHost = ts
        } else {
            targetHost = host
        }
        let trimmed = targetHost.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if trimmed.hasPrefix("ws://") || trimmed.hasPrefix("wss://") {
            return URL(string: trimmed)
        }
        let scheme = useTLS ? "wss" : "ws"
        return URL(string: "\(scheme)://\(trimmed):\(port)/ws")
    }

    public static func parse(qrString: String) -> HostPairingPayload? {
        let raw = qrString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else { return nil }

        if DeviceIDHelper.isValidNineDigitID(raw) && raw.allSatisfy({ $0.isNumber || $0 == " " || $0 == "-" }) {
            let digits = DeviceIDHelper.normalize(raw)
            return HostPairingPayload(hostName: "远程电脑 \(DeviceIDHelper.formatDisplay(digits))", deviceCode: digits)
        }

        if raw.hasPrefix("{"), let data = raw.data(using: .utf8),
           let decoded = try? JSONDecoder().decode(HostPairingPayload.self, from: data) {
            return decoded
        }

        if let comps = URLComponents(string: raw),
           let scheme = comps.scheme?.lowercased(),
           scheme == "lapduo" {
            var q: [String: String] = [:]
            for item in comps.queryItems ?? [] {
                if let val = item.value {
                    q[item.name.lowercased()] = val
                }
            }
            let code = DeviceIDHelper.normalize(q["id"] ?? q["code"] ?? "")
            let host = q["host"] ?? ""
            guard !host.isEmpty || code.count == 9 else { return nil }
            let port = Int(q["port"] ?? "9480") ?? 9480
            let pin = q["pin"] ?? ""
            let token = q["token"]
            let wss = q["wss"]
            let hevc = q["hevc"]
            let name = q["name"] ?? (code.count == 9 ? "电脑 \(DeviceIDHelper.formatDisplay(code))" : host)
            let ts = q["ts"] ?? q["tailscale"]
            let tls = (q["tls"] == "1" || q["tls"] == "true")
            return HostPairingPayload(
                hostName: name,
                host: host,
                tailscaleHost: (ts?.isEmpty == false) ? ts : nil,
                publicWssUrl: (wss?.isEmpty == false) ? wss : nil,
                hevcDirectUrl: (hevc?.isEmpty == false) ? hevc : nil,
                port: port,
                deviceCode: code,
                pin: pin,
                trustedDeviceToken: (token?.isEmpty == false) ? token : nil,
                useTLS: tls
            )
        }

        return nil
    }
}

// MARK: - Remote Window & Monitor Metadata

public struct RemoteMonitorInfo: Codable, Equatable, Identifiable, Sendable {
    public let id: Int
    public let name: String
    public let width: Int
    public let height: Int
    public let isPrimary: Bool

    public init(id: Int, name: String, width: Int, height: Int, isPrimary: Bool) {
        self.id = id
        self.name = name
        self.width = width
        self.height = height
        self.isPrimary = isPrimary
    }
}

public struct RemoteWindowInfo: Codable, Equatable, Identifiable, Sendable {
    public var id: Int { hwnd }
    public let hwnd: Int
    public let title: String
    public let processName: String
    public let isForeground: Bool

    public init(hwnd: Int, title: String, processName: String, isForeground: Bool) {
        self.hwnd = hwnd
        self.title = title
        self.processName = processName
        self.isForeground = isForeground
    }
}

// MARK: - Client -> Host JSON Envelope

public struct LapDuoClientEnvelope: Codable, Equatable, Sendable {
    public var type: String
    public var pin: String?
    public var deviceToken: String?
    public var issueTrustToken: Bool?
    public var deviceName: String?
    public var capabilities: [String]?
    public var fps: Int?
    public var quality: Int?
    public var preset: String?
    public var mode: String?
    public var seq: UInt32?
    public var dx: Double?
    public var dy: Double?
    public var nx: Double?
    public var ny: Double?
    public var button: String?
    public var action: String?
    public var key: String?
    public var modifiers: [String]?
    public var text: String?
    public var submitEnter: Bool?
    public var command: String?
    public var hwnd: Int?
    public var titleQuery: String?
    public var monitorId: Int?
    public var clientTs: Int64?
    public var enabled: Bool?
    public var transferId: String?
    public var fileName: String?
    public var mimeType: String?
    public var totalSize: Int?
    public var chunkIndex: Int?
    public var totalChunks: Int?
    public var dataBase64: String?
    public var autoClipboard: Bool?
    public var barkUrl: String?
    public var testPush: Bool?

    public init(type: String) {
        self.type = type
    }

    public static func auth(
        pin: String,
        deviceToken: String? = nil,
        issueTrustToken: Bool = true,
        deviceName: String,
        capabilities: [String] = ["ldf2_tiles", "frame_ack", "audio_lda1", "file_transfer"],
        fps: Int = 28,
        quality: Int = 68,
        mode: UpperStageMode = .desktop
    ) -> LapDuoClientEnvelope {
        var env = LapDuoClientEnvelope(type: "auth")
        env.pin = pin
        env.deviceToken = deviceToken
        env.issueTrustToken = issueTrustToken
        env.deviceName = deviceName
        env.capabilities = capabilities
        env.fps = fps
        env.quality = quality
        env.mode = mode.rawValue
        return env
    }

    public static func frameAck(seq: UInt32) -> LapDuoClientEnvelope {
        var env = LapDuoClientEnvelope(type: "frame_ack")
        env.seq = seq
        return env
    }

    public static func requestKeyframe() -> LapDuoClientEnvelope {
        LapDuoClientEnvelope(type: "request_keyframe")
    }

    public static func pointerMove(dx: Double, dy: Double) -> LapDuoClientEnvelope {
        var env = LapDuoClientEnvelope(type: "pointer_move")
        env.dx = dx
        env.dy = dy
        return env
    }

    public static func pointerAbsolute(nx: Double, ny: Double, clickButton: RemoteMouseButton? = nil, action: RemoteButtonAction? = nil) -> LapDuoClientEnvelope {
        var env = LapDuoClientEnvelope(type: "pointer_abs")
        env.nx = min(1.0, max(0.0, nx))
        env.ny = min(1.0, max(0.0, ny))
        env.button = clickButton?.rawValue
        env.action = action?.rawValue
        return env
    }

    public static func mouseButton(_ button: RemoteMouseButton, action: RemoteButtonAction) -> LapDuoClientEnvelope {
        var env = LapDuoClientEnvelope(type: "mouse_button")
        env.button = button.rawValue
        env.action = action.rawValue
        return env
    }

    public static func scroll(dx: Double, dy: Double) -> LapDuoClientEnvelope {
        var env = LapDuoClientEnvelope(type: "scroll")
        env.dx = dx
        env.dy = dy
        return env
    }

    public static func keyEvent(key: String, modifiers: [RemoteKeyModifier] = [], action: RemoteKeyAction = .tap) -> LapDuoClientEnvelope {
        var env = LapDuoClientEnvelope(type: "key_event")
        env.key = key
        env.modifiers = modifiers.map(\.rawValue)
        env.action = action.rawValue
        return env
    }

    public static func injectText(_ text: String, submitEnter: Bool) -> LapDuoClientEnvelope {
        var env = LapDuoClientEnvelope(type: "inject_text")
        env.text = text
        env.submitEnter = submitEnter
        return env
    }

    public static func terminalInput(_ command: String) -> LapDuoClientEnvelope {
        var env = LapDuoClientEnvelope(type: "terminal_input")
        env.command = command
        return env
    }

    /// Sets stream config; pass `wireModeOverride: "hevc_external"` when TailRemote 120fps WebRTC stream is active
    /// so the Windows Host pauses Python `ImageGrab` capture for 0% duplicate CPU usage.
    public static func setStreamConfig(
        fps: Int,
        quality: Int,
        mode: UpperStageMode,
        wireModeOverride: String? = nil,
        monitorId: Int? = nil,
        preset: String? = nil
    ) -> LapDuoClientEnvelope {
        var env = LapDuoClientEnvelope(type: "stream_config")
        env.fps = fps
        env.quality = quality
        env.mode = wireModeOverride ?? mode.rawValue
        env.monitorId = monitorId
        env.preset = preset
        return env
    }

    public static func lockScreen() -> LapDuoClientEnvelope {
        LapDuoClientEnvelope(type: "lock_screen")
    }

    public static func listWindows() -> LapDuoClientEnvelope {
        LapDuoClientEnvelope(type: "list_windows")
    }

    public static func focusWindow(hwnd: Int? = nil, titleQuery: String? = nil) -> LapDuoClientEnvelope {
        var env = LapDuoClientEnvelope(type: "focus_window")
        env.hwnd = hwnd
        env.titleQuery = titleQuery
        return env
    }

    public static func syncClipboard(text: String?) -> LapDuoClientEnvelope {
        var env = LapDuoClientEnvelope(type: "clipboard")
        env.text = text
        return env
    }

    public static func getClipboard() -> LapDuoClientEnvelope {
        LapDuoClientEnvelope(type: "get_clipboard")
    }

    public static func setAudioStream(enabled: Bool) -> LapDuoClientEnvelope {
        var env = LapDuoClientEnvelope(type: "audio_config")
        env.enabled = enabled
        return env
    }

    public static func setWeChatNotify(enabled: Bool) -> LapDuoClientEnvelope {
        var env = LapDuoClientEnvelope(type: "wechat_notify_config")
        env.enabled = enabled
        return env
    }

    public static func captureHDScreenshot() -> LapDuoClientEnvelope {
        LapDuoClientEnvelope(type: "capture_hd_screenshot")
    }

    public static func setBarkConfig(url: String, testPush: Bool = false) -> LapDuoClientEnvelope {
        var env = LapDuoClientEnvelope(type: "bark_config")
        env.barkUrl = url
        env.testPush = testPush
        return env
    }

    public static func fileTransferChunk(
        transferId: String,
        fileName: String,
        mimeType: String,
        totalSize: Int,
        chunkIndex: Int,
        totalChunks: Int,
        dataBase64: String,
        autoClipboard: Bool = true
    ) -> LapDuoClientEnvelope {
        var env = LapDuoClientEnvelope(type: "file_transfer_chunk")
        env.transferId = transferId
        env.fileName = fileName
        env.mimeType = mimeType
        env.totalSize = totalSize
        env.chunkIndex = chunkIndex
        env.totalChunks = totalChunks
        env.dataBase64 = dataBase64
        env.autoClipboard = autoClipboard
        return env
    }

    public static func ping(clientTs: Int64) -> LapDuoClientEnvelope {
        var env = LapDuoClientEnvelope(type: "ping")
        env.clientTs = clientTs
        return env
    }
}

// MARK: - Quick App Launch / Focus Shortcut (`LapDuo 3.0` TouchBar App Dock)

public struct QuickAppShortcut: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var title: String
    public var sfSymbol: String
    public var query: String
    public var accentHex: String

    public init(id: String = UUID().uuidString, title: String, sfSymbol: String, query: String, accentHex: String = "10C59B") {
        self.id = id
        self.title = title
        self.sfSymbol = sfSymbol
        self.query = query
        self.accentHex = accentHex
    }

    public static let defaultShortcuts: [QuickAppShortcut] = [
        QuickAppShortcut(id: "app-wechat", title: "微信", sfSymbol: "message.fill", query: "wechat", accentHex: "22C55E"),
        QuickAppShortcut(id: "app-chrome", title: "浏览器", sfSymbol: "globe", query: "chrome", accentHex: "38BDF8"),
        QuickAppShortcut(id: "app-antigravity", title: "Antigravity", sfSymbol: "sparkles", query: "antigravity", accentHex: "FF8A00")
    ]
}

// MARK: - WeChat-Only Notification Payload (`LapDuo 3.1`)

public struct WeChatNotificationEvent: Codable, Equatable, Identifiable, Sendable {
    public let id: String
    public let sender: String
    public let preview: String
    public let timestamp: Int64
    public let source: String
    public let thumbnailBase64: String?

    public init(
        id: String = UUID().uuidString,
        sender: String,
        preview: String,
        timestamp: Int64 = Int64(Date().timeIntervalSince1970),
        source: String = "wechat",
        thumbnailBase64: String? = nil
    ) {
        self.id = id
        self.sender = sender
        self.preview = preview
        self.timestamp = timestamp
        self.source = source
        self.thumbnailBase64 = thumbnailBase64
    }
}

// MARK: - Quick Phrase & Custom Hotkey Drawer Models (`LapDuo 3.1`)

public struct QuickPhraseItem: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var title: String
    public var content: String
    public var submitEnter: Bool
    public var category: String

    public init(
        id: String = UUID().uuidString,
        title: String,
        content: String,
        submitEnter: Bool = false,
        category: String = "常用回复"
    ) {
        self.id = id
        self.title = title
        self.content = content
        self.submitEnter = submitEnter
        self.category = category
    }

    public static let defaultPhrases: [QuickPhraseItem] = [
        QuickPhraseItem(
            id: "phrase-received",
            title: "收到，马上处理",
            content: "好的收到，我这边马上确认并回复您。",
            submitEnter: true,
            category: "中文办公"
        ),
        QuickPhraseItem(
            id: "phrase-later",
            title: "稍后发报价单",
            content: "好的，我核对一下型号和价格，稍后发最新报价单给您。",
            submitEnter: true,
            category: "中文办公"
        ),
        QuickPhraseItem(
            id: "phrase-en-intro",
            title: "EN: 发送目录与报价",
            content: "Thanks for reaching out! I'll send over our latest catalogue and quotation right away. Which model and quantity are you looking for?",
            submitEnter: false,
            category: "外贸英文"
        ),
        QuickPhraseItem(
            id: "phrase-en-follow",
            title: "EN: 跟进确认",
            content: "Hi, just following up on my previous message. Please let me know if you need samples or detailed specs!",
            submitEnter: false,
            category: "外贸英文"
        )
    ]
}

public struct CustomHotkeyItem: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var title: String
    public var key: String
    public var modifiers: [RemoteKeyModifier]
    public var sfSymbol: String

    public init(
        id: String = UUID().uuidString,
        title: String,
        key: String,
        modifiers: [RemoteKeyModifier],
        sfSymbol: String = "command"
    ) {
        self.id = id
        self.title = title
        self.key = key
        self.modifiers = modifiers
        self.sfSymbol = sfSymbol
    }

    public var shortcutLabel: String {
        let mods = modifiers.map { $0.rawValue.capitalized }
        return (mods + [key.uppercased()]).joined(separator: "+")
    }

    public static let defaultHotkeys: [CustomHotkeyItem] = [
        CustomHotkeyItem(id: "hk-snip", title: "区域截屏", key: "s", modifiers: [.win, .shift], sfSymbol: "crop"),
        CustomHotkeyItem(id: "hk-copy", title: "复制", key: "c", modifiers: [.ctrl], sfSymbol: "doc.on.doc"),
        CustomHotkeyItem(id: "hk-paste", title: "粘贴", key: "v", modifiers: [.ctrl], sfSymbol: "doc.on.clipboard"),
        CustomHotkeyItem(id: "hk-undo", title: "撤销", key: "z", modifiers: [.ctrl], sfSymbol: "arrow.uturn.backward"),
        CustomHotkeyItem(id: "hk-all", title: "全选", key: "a", modifiers: [.ctrl], sfSymbol: "checkmark.square"),
        CustomHotkeyItem(id: "hk-alttab", title: "切换窗口", key: "tab", modifiers: [.alt], sfSymbol: "macwindow.on.rectangle"),
        CustomHotkeyItem(id: "hk-close-tab", title: "关标签页", key: "w", modifiers: [.ctrl], sfSymbol: "xmark.square"),
        CustomHotkeyItem(id: "hk-desktop", title: "显示桌面", key: "d", modifiers: [.win], sfSymbol: "desktopcomputer")
    ]
}

// MARK: - Host -> Client JSON Envelope

public struct LapDuoServerEnvelope: Codable, Equatable, Sendable {
    public let type: String
    public let ok: Bool?
    public let hostName: String?
    public let deviceCode: String?
    public let trustedDeviceToken: String?
    public let hevcDirectUrl: String?
    public let hevcTailscaleUrl: String?
    public let hevcCodec: String?
    public let screenWidth: Int?
    public let screenHeight: Int?
    public let monitors: [RemoteMonitorInfo]?
    public let windows: [RemoteWindowInfo]?
    public let chunk: String?
    public let cwd: String?
    public let text: String?
    public let message: String?
    public let clientTs: Int64?
    public let cursorNx: Double?
    public let cursorNy: Double?
    public let jpegBase64: String?
    public let imageBase64: String?
    public let transferId: String?
    public let fileName: String?
    public let savedPath: String?
    public let audioReady: Bool?
    public let cpuPercent: Int?
    public let memPercent: Int?
    public let activeApp: String?
    // V3.1 WeChat-only notification fields
    public let notificationId: String?
    public let sender: String?
    public let preview: String?
    public let timestamp: Int64?
    public let source: String?
    public let thumbnailBase64: String?
    public let barkConfigured: Bool?
}

// MARK: - Low-Latency Binary Desktop Frame (`LDF1` 20-byte Header + Raw JPEG)

public struct LapDuoBinaryFrame: Equatable, Sendable {
    public static let magic: [UInt8] = [0x4C, 0x44, 0x46, 0x31]
    public static let headerSize = 20

    public let screenWidth: Int
    public let screenHeight: Int
    public let cursorNormalizedX: Double
    public let cursorNormalizedY: Double
    public let sequence: UInt32
    public let cursorVisible: Bool
    public let jpegData: Data

    public init(
        screenWidth: Int,
        screenHeight: Int,
        cursorNormalizedX: Double,
        cursorNormalizedY: Double,
        sequence: UInt32,
        cursorVisible: Bool = true,
        jpegData: Data
    ) {
        self.screenWidth = screenWidth
        self.screenHeight = screenHeight
        self.cursorNormalizedX = min(1.0, max(0.0, cursorNormalizedX))
        self.cursorNormalizedY = min(1.0, max(0.0, cursorNormalizedY))
        self.sequence = sequence
        self.cursorVisible = cursorVisible
        self.jpegData = jpegData
    }

    public func encode() -> Data {
        var out = Data(capacity: Self.headerSize + jpegData.count)
        out.append(contentsOf: Self.magic)

        let w = UInt16(clamping: screenWidth)
        let h = UInt16(clamping: screenHeight)
        let cx = UInt16(clamping: Int((cursorNormalizedX * 65535.0).rounded()))
        let cy = UInt16(clamping: Int((cursorNormalizedY * 65535.0).rounded()))

        Self.appendUInt16BE(w, to: &out)
        Self.appendUInt16BE(h, to: &out)
        Self.appendUInt16BE(cx, to: &out)
        Self.appendUInt16BE(cy, to: &out)
        Self.appendUInt32BE(sequence, to: &out)
        Self.appendUInt32BE(cursorVisible ? 1 : 0, to: &out)
        out.append(jpegData)
        return out
    }

    public static func decode(from data: Data) -> LapDuoBinaryFrame? {
        guard data.count > Self.headerSize else { return nil }
        let bytes = [UInt8](data.prefix(Self.headerSize))
        guard Array(bytes[0..<4]) == Self.magic else { return nil }

        let w = Int(readUInt16BE(bytes, offset: 4))
        let h = Int(readUInt16BE(bytes, offset: 6))
        let cx = Double(readUInt16BE(bytes, offset: 8)) / 65535.0
        let cy = Double(readUInt16BE(bytes, offset: 10)) / 65535.0
        let seq = readUInt32BE(bytes, offset: 12)
        let flags = readUInt32BE(bytes, offset: 16)
        let jpeg = data.subdata(in: Self.headerSize..<data.count)

        return LapDuoBinaryFrame(
            screenWidth: w,
            screenHeight: h,
            cursorNormalizedX: cx,
            cursorNormalizedY: cy,
            sequence: seq,
            cursorVisible: (flags & 1) != 0,
            jpegData: jpeg
        )
    }

    private static func appendUInt16BE(_ v: UInt16, to data: inout Data) {
        data.append(UInt8((v >> 8) & 0xFF))
        data.append(UInt8(v & 0xFF))
    }

    private static func appendUInt32BE(_ v: UInt32, to data: inout Data) {
        data.append(UInt8((v >> 24) & 0xFF))
        data.append(UInt8((v >> 16) & 0xFF))
        data.append(UInt8((v >> 8) & 0xFF))
        data.append(UInt8(v & 0xFF))
    }

    private static func readUInt16BE(_ b: [UInt8], offset: Int) -> UInt16 {
        (UInt16(b[offset]) << 8) | UInt16(b[offset + 1])
    }

    private static func readUInt32BE(_ b: [UInt8], offset: Int) -> UInt32 {
        (UInt32(b[offset]) << 24)
            | (UInt32(b[offset + 1]) << 16)
            | (UInt32(b[offset + 2]) << 8)
            | UInt32(b[offset + 3])
    }
}

// MARK: - Dirty-Tile Delta Frame (`LDF2` 24-byte Header + N JPEG Rectangles)

public struct LapDuoTilePatch: Equatable, Sendable {
    public let x: Int
    public let y: Int
    public let width: Int
    public let height: Int
    public let jpegData: Data

    public init(x: Int, y: Int, width: Int, height: Int, jpegData: Data) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
        self.jpegData = jpegData
    }
}

public struct LapDuoTileFrame: Equatable, Sendable {
    public static let magic: [UInt8] = [0x4C, 0x44, 0x46, 0x32]
    public static let headerSize = 24
    public static let tileHeaderSize = 12

    public let screenWidth: Int
    public let screenHeight: Int
    public let frameWidth: Int
    public let frameHeight: Int
    public let cursorNormalizedX: Double
    public let cursorNormalizedY: Double
    public let sequence: UInt32
    public let cursorVisible: Bool
    public let isKeyframe: Bool
    public let tiles: [LapDuoTilePatch]

    public init(
        screenWidth: Int,
        screenHeight: Int,
        frameWidth: Int,
        frameHeight: Int,
        cursorNormalizedX: Double,
        cursorNormalizedY: Double,
        sequence: UInt32,
        cursorVisible: Bool = true,
        isKeyframe: Bool = false,
        tiles: [LapDuoTilePatch]
    ) {
        self.screenWidth = screenWidth
        self.screenHeight = screenHeight
        self.frameWidth = frameWidth
        self.frameHeight = frameHeight
        self.cursorNormalizedX = min(1.0, max(0.0, cursorNormalizedX))
        self.cursorNormalizedY = min(1.0, max(0.0, cursorNormalizedY))
        self.sequence = sequence
        self.cursorVisible = cursorVisible
        self.isKeyframe = isKeyframe
        self.tiles = tiles
    }

    public func encode() -> Data {
        let totalTileBytes = tiles.reduce(0) { $0 + Self.tileHeaderSize + $1.jpegData.count }
        var out = Data(capacity: Self.headerSize + totalTileBytes)
        out.append(contentsOf: Self.magic)

        appendUInt16BE(UInt16(clamping: screenWidth), to: &out)
        appendUInt16BE(UInt16(clamping: screenHeight), to: &out)
        appendUInt16BE(UInt16(clamping: frameWidth), to: &out)
        appendUInt16BE(UInt16(clamping: frameHeight), to: &out)
        appendUInt16BE(UInt16(clamping: Int((cursorNormalizedX * 65535.0).rounded())), to: &out)
        appendUInt16BE(UInt16(clamping: Int((cursorNormalizedY * 65535.0).rounded())), to: &out)
        appendUInt32BE(sequence, to: &out)

        let flags: UInt16 = (cursorVisible ? 1 : 0) | (isKeyframe ? 2 : 0)
        appendUInt16BE(flags, to: &out)
        appendUInt16BE(UInt16(clamping: tiles.count), to: &out)

        for tile in tiles {
            appendUInt16BE(UInt16(clamping: tile.x), to: &out)
            appendUInt16BE(UInt16(clamping: tile.y), to: &out)
            appendUInt16BE(UInt16(clamping: tile.width), to: &out)
            appendUInt16BE(UInt16(clamping: tile.height), to: &out)
            appendUInt32BE(UInt32(clamping: tile.jpegData.count), to: &out)
            out.append(tile.jpegData)
        }
        return out
    }

    public static func decode(from data: Data) -> LapDuoTileFrame? {
        guard data.count >= Self.headerSize else { return nil }
        let header = [UInt8](data.prefix(Self.headerSize))
        guard Array(header[0..<4]) == Self.magic else { return nil }

        let sw = Int(readUInt16BE(header, offset: 4))
        let sh = Int(readUInt16BE(header, offset: 6))
        let fw = Int(readUInt16BE(header, offset: 8))
        let fh = Int(readUInt16BE(header, offset: 10))
        let cx = Double(readUInt16BE(header, offset: 12)) / 65535.0
        let cy = Double(readUInt16BE(header, offset: 14)) / 65535.0
        let seq = readUInt32BE(header, offset: 16)
        let flags = readUInt16BE(header, offset: 20)
        let tileCount = Int(readUInt16BE(header, offset: 22))

        var cursor = Self.headerSize
        var parsedTiles: [LapDuoTilePatch] = []
        parsedTiles.reserveCapacity(tileCount)

        for _ in 0..<tileCount {
            guard cursor + Self.tileHeaderSize <= data.count else { return nil }
            let th = [UInt8](data.subdata(in: cursor..<(cursor + Self.tileHeaderSize)))
            let tx = Int(readUInt16BE(th, offset: 0))
            let ty = Int(readUInt16BE(th, offset: 2))
            let tw = Int(readUInt16BE(th, offset: 4))
            let thh = Int(readUInt16BE(th, offset: 6))
            let len = Int(readUInt32BE(th, offset: 8))
            cursor += Self.tileHeaderSize
            guard len >= 0, cursor + len <= data.count else { return nil }
            let jpeg = data.subdata(in: cursor..<(cursor + len))
            cursor += len
            parsedTiles.append(LapDuoTilePatch(x: tx, y: ty, width: tw, height: thh, jpegData: jpeg))
        }

        return LapDuoTileFrame(
            screenWidth: sw,
            screenHeight: sh,
            frameWidth: fw,
            frameHeight: fh,
            cursorNormalizedX: cx,
            cursorNormalizedY: cy,
            sequence: seq,
            cursorVisible: (flags & 1) != 0,
            isKeyframe: (flags & 2) != 0,
            tiles: parsedTiles
        )
    }

    private func appendUInt16BE(_ v: UInt16, to data: inout Data) {
        data.append(UInt8((v >> 8) & 0xFF))
        data.append(UInt8(v & 0xFF))
    }

    private func appendUInt32BE(_ v: UInt32, to data: inout Data) {
        data.append(UInt8((v >> 24) & 0xFF))
        data.append(UInt8((v >> 16) & 0xFF))
        data.append(UInt8((v >> 8) & 0xFF))
        data.append(UInt8(v & 0xFF))
    }

    private static func readUInt16BE(_ b: [UInt8], offset: Int) -> UInt16 {
        (UInt16(b[offset]) << 8) | UInt16(b[offset + 1])
    }

    private static func readUInt32BE(_ b: [UInt8], offset: Int) -> UInt32 {
        (UInt32(b[offset]) << 24)
            | (UInt32(b[offset + 1]) << 16)
            | (UInt32(b[offset + 2]) << 8)
            | UInt32(b[offset + 3])
    }
}
