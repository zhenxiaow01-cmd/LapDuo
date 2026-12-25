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

public enum LowerDeckLayout: String, Codable, CaseIterable, Equatable, Sendable {
    case trackpad = "trackpad"
    case splitCombo = "split_combo"
    case keyboard = "keyboard"

    public var title: String {
        switch self {
        case .trackpad: return "触控板"
        case .splitCombo: return "触控+键盘"
        case .keyboard: return "全能键盘"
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

// MARK: - Host Discovery, 9-Digit Device ID & Unattended Trusted Device Token

public struct HostPairingPayload: Codable, Equatable, Identifiable, Sendable {
    /// Uniquely keyed by 9-digit `deviceCode` when present (so IP changes across reboots/networks never duplicate a PC!),
    /// falling back to `host:port` for legacy direct-IP entries.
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
    public var port: Int
    /// 9-digit fixed Sunlogin-style Device ID (`本机识别码`, e.g. `"518392746"`).
    public var deviceCode: String
    /// Optional permanent access password (`长期验证码，可为空`).
    public var pin: String
    /// Long-lived trusted device token issued by Windows Host on first successful login — enables 0-code unattended reconnect forever!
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
        self.port = port
        self.deviceCode = DeviceIDHelper.normalize(deviceCode)
        self.pin = pin
        self.trustedDeviceToken = trustedDeviceToken
        self.useTLS = useTLS
    }

    // Backward-compatible Codable init so v1.0.0 saved hosts upgrade seamlessly
    enum CodingKeys: String, CodingKey {
        case hostName, host, tailscaleHost, publicWssUrl, port, deviceCode, pin, trustedDeviceToken, useTLS
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.hostName = try c.decodeIfPresent(String.self, forKey: .hostName) ?? "Windows 电脑"
        self.host = try c.decodeIfPresent(String.self, forKey: .host) ?? ""
        self.tailscaleHost = try c.decodeIfPresent(String.self, forKey: .tailscaleHost)
        self.publicWssUrl = try c.decodeIfPresent(String.self, forKey: .publicWssUrl)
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

    /// Parses `lapduo://pair?id=518392746&host=192.168.1.8&port=9480&pin=...&token=...&wss=...`
    /// or a bare 9-digit ID string or JSON payload.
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
            let name = q["name"] ?? (code.count == 9 ? "电脑 \(DeviceIDHelper.formatDisplay(code))" : host)
            let ts = q["ts"] ?? q["tailscale"]
            let tls = (q["tls"] == "1" || q["tls"] == "true")
            return HostPairingPayload(
                hostName: name,
                host: host,
                tailscaleHost: (ts?.isEmpty == false) ? ts : nil,
                publicWssUrl: (wss?.isEmpty == false) ? wss : nil,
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
    public var fps: Int?
    public var quality: Int?
    public var mode: String?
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

    public init(type: String) {
        self.type = type
    }

    public static func auth(
        pin: String,
        deviceToken: String? = nil,
        issueTrustToken: Bool = true,
        deviceName: String,
        fps: Int = 22,
        quality: Int = 68,
        mode: UpperStageMode = .desktop
    ) -> LapDuoClientEnvelope {
        var env = LapDuoClientEnvelope(type: "auth")
        env.pin = pin
        env.deviceToken = deviceToken
        env.issueTrustToken = issueTrustToken
        env.deviceName = deviceName
        env.fps = fps
        env.quality = quality
        env.mode = mode.rawValue
        return env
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

    public static func setStreamConfig(fps: Int, quality: Int, mode: UpperStageMode, monitorId: Int? = nil) -> LapDuoClientEnvelope {
        var env = LapDuoClientEnvelope(type: "stream_config")
        env.fps = fps
        env.quality = quality
        env.mode = mode.rawValue
        env.monitorId = monitorId
        return env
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

    public static func ping(clientTs: Int64) -> LapDuoClientEnvelope {
        var env = LapDuoClientEnvelope(type: "ping")
        env.clientTs = clientTs
        return env
    }
}

// MARK: - Host -> Client JSON Envelope

public struct LapDuoServerEnvelope: Codable, Equatable, Sendable {
    public let type: String
    public let ok: Bool?
    public let hostName: String?
    public let deviceCode: String?
    /// Issued 256-bit persistent trust token so this iPhone Duo never needs a verification code again!
    public let trustedDeviceToken: String?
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
}

// MARK: - Low-Latency Binary Desktop Frame (`LDF1` 20-byte Header + Raw JPEG)

public struct LapDuoBinaryFrame: Equatable, Sendable {
    public static let magic: [UInt8] = [0x4C, 0x44, 0x46, 0x31] // "LDF1"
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
