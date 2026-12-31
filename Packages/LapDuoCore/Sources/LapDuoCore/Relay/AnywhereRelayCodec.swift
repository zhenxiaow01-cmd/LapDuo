import CryptoKit
import Foundation

// MARK: - 9-Digit Sunlogin-Style Device ID Formatter & Topic Derivation

public enum DeviceIDHelper {
    public static func normalize(_ raw: String) -> String {
        raw.filter(\.isNumber)
    }

    public static func isValidNineDigitID(_ raw: String) -> Bool {
        normalize(raw).count == 9
    }

    public static func formatDisplay(_ raw: String) -> String {
        let digits = String(normalize(raw).prefix(9))
        var groups: [String] = []
        var idx = digits.startIndex
        while idx < digits.endIndex {
            let end = digits.index(idx, offsetBy: 3, limitedBy: digits.endIndex) ?? digits.endIndex
            groups.append(String(digits[idx..<end]))
            idx = end
        }
        return groups.joined(separator: " ")
    }

    public static func topicToken(forDeviceID rawID: String) -> String {
        let clean = normalize(rawID)
        let digest = SHA256.hash(data: Data(("lapduo-anywhere-topic-v2:" + clean).utf8))
        return digest.map { String(format: "%02x", $0) }.joined().prefix(24).description
    }

    public static func directoryTopic(forDeviceID rawID: String) -> String {
        "lapduo/v2/dir/\(topicToken(forDeviceID: rawID))"
    }

    public static func clientToHostTopic(forDeviceID rawID: String, sessionID: String) -> String {
        "lapduo/v2/c2h/\(topicToken(forDeviceID: rawID))/\(sessionID)"
    }

    public static func hostToClientTopic(forDeviceID rawID: String, sessionID: String) -> String {
        "lapduo/v2/h2c/\(topicToken(forDeviceID: rawID))/\(sessionID)"
    }

    /// Dedicated encrypted MQTT topic for WeChat-only notifications (works even on the Home Hub before entering desktop!).
    public static func wechatNotifyTopic(forDeviceID rawID: String) -> String {
        "lapduo/v2/wxnotify/\(topicToken(forDeviceID: rawID))"
    }
}

// MARK: - Encrypted Endpoint Directory Record (with TailRemote 120fps HEVC Stream URLs)

public struct AnywhereDirectoryRecord: Codable, Equatable, Sendable {
    public let hostName: String
    public let lanIp: String
    public let lanPort: Int
    public let tailscaleIp: String?
    public let publicWssUrl: String?
    /// Optional TailRemote 120fps hardware HEVC Direct LAN/VPN URL (`https://<ip>:7444/?token=...`).
    public let hevcDirectUrl: String?
    /// Optional TailRemote 120fps hardware HEVC Tailscale URL (`https://<machine>.ts.net:7443`).
    public let hevcTailscaleUrl: String?
    public let relayReady: Bool
    public let passwordRequired: Bool
    public let updatedAtEpoch: Int64
    // V3.0 Live Workstation Pulse Telemetry (optional & 100% backward-compatible)
    public let cpuPercent: Int?
    public let memPercent: Int?
    public let activeApp: String?
    public let audioReady: Bool?
    public let previewJpegBase64: String?

    public init(
        hostName: String,
        lanIp: String,
        lanPort: Int,
        tailscaleIp: String? = nil,
        publicWssUrl: String? = nil,
        hevcDirectUrl: String? = nil,
        hevcTailscaleUrl: String? = nil,
        relayReady: Bool = true,
        passwordRequired: Bool = false,
        updatedAtEpoch: Int64,
        cpuPercent: Int? = nil,
        memPercent: Int? = nil,
        activeApp: String? = nil,
        audioReady: Bool? = nil,
        previewJpegBase64: String? = nil
    ) {
        self.hostName = hostName
        self.lanIp = lanIp
        self.lanPort = lanPort
        self.tailscaleIp = tailscaleIp
        self.publicWssUrl = publicWssUrl
        self.hevcDirectUrl = hevcDirectUrl
        self.hevcTailscaleUrl = hevcTailscaleUrl
        self.relayReady = relayReady
        self.passwordRequired = passwordRequired
        self.updatedAtEpoch = updatedAtEpoch
        self.cpuPercent = cpuPercent
        self.memPercent = memPercent
        self.activeApp = activeApp
        self.audioReady = audioReady
        self.previewJpegBase64 = previewJpegBase64
    }

    enum CodingKeys: String, CodingKey {
        case hostName, lanIp, lanPort, tailscaleIp, publicWssUrl, hevcDirectUrl, hevcTailscaleUrl, relayReady, passwordRequired, updatedAtEpoch
        case cpuPercent, memPercent, activeApp, audioReady, previewJpegBase64
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.hostName = try c.decodeIfPresent(String.self, forKey: .hostName) ?? "Windows PC"
        self.lanIp = try c.decodeIfPresent(String.self, forKey: .lanIp) ?? ""
        self.lanPort = try c.decodeIfPresent(Int.self, forKey: .lanPort) ?? 9480
        self.tailscaleIp = try c.decodeIfPresent(String.self, forKey: .tailscaleIp)
        self.publicWssUrl = try c.decodeIfPresent(String.self, forKey: .publicWssUrl)
        self.hevcDirectUrl = try c.decodeIfPresent(String.self, forKey: .hevcDirectUrl)
        self.hevcTailscaleUrl = try c.decodeIfPresent(String.self, forKey: .hevcTailscaleUrl)
        self.relayReady = try c.decodeIfPresent(Bool.self, forKey: .relayReady) ?? true
        self.passwordRequired = try c.decodeIfPresent(Bool.self, forKey: .passwordRequired) ?? false
        self.updatedAtEpoch = try c.decodeIfPresent(Int64.self, forKey: .updatedAtEpoch) ?? 0
        self.cpuPercent = try c.decodeIfPresent(Int.self, forKey: .cpuPercent)
        self.memPercent = try c.decodeIfPresent(Int.self, forKey: .memPercent)
        self.activeApp = try c.decodeIfPresent(String.self, forKey: .activeApp)
        self.audioReady = try c.decodeIfPresent(Bool.self, forKey: .audioReady)
        self.previewJpegBase64 = try c.decodeIfPresent(String.self, forKey: .previewJpegBase64)
    }

    public static func seal(_ record: AnywhereDirectoryRecord, deviceID: String, nonce: Data? = nil) throws -> Data {
        let plain = try JSONEncoder().encode(record)
        let clean = DeviceIDHelper.normalize(deviceID)
        let encKey = Data(SHA256.hash(data: Data(("lapduo-dir-enc-v2:" + clean).utf8)))
        let macKey = SymmetricKey(data: Data(SHA256.hash(data: Data(("lapduo-dir-mac-v2:" + clean).utf8))))

        let iv: Data = {
            if let nonce, nonce.count == 12 { return nonce }
            var bytes = [UInt8](repeating: 0, count: 12)
            for i in 0..<12 { bytes[i] = UInt8.random(in: 0...255) }
            return Data(bytes)
        }()

        let cipher = xorKeystream(data: plain, key: encKey, nonce: iv)
        var macInput = Data()
        macInput.append(iv)
        macInput.append(cipher)
        let tag = Data(HMAC<SHA256>.authenticationCode(for: macInput, using: macKey).prefix(16))

        var out = Data(capacity: 12 + cipher.count + 16)
        out.append(iv)
        out.append(cipher)
        out.append(tag)
        return out
    }

    public static func open(_ sealed: Data, deviceID: String) -> AnywhereDirectoryRecord? {
        guard sealed.count > 28 else { return nil }
        let clean = DeviceIDHelper.normalize(deviceID)
        let encKey = Data(SHA256.hash(data: Data(("lapduo-dir-enc-v2:" + clean).utf8)))
        let macKey = SymmetricKey(data: Data(SHA256.hash(data: Data(("lapduo-dir-mac-v2:" + clean).utf8))))

        let iv = sealed.subdata(in: 0..<12)
        let cipher = sealed.subdata(in: 12..<(sealed.count - 16))
        let tag = sealed.subdata(in: (sealed.count - 16)..<sealed.count)

        var macInput = Data()
        macInput.append(iv)
        macInput.append(cipher)
        let expectedTag = Data(HMAC<SHA256>.authenticationCode(for: macInput, using: macKey).prefix(16))
        guard expectedTag == tag else { return nil }

        let plain = xorKeystream(data: cipher, key: encKey, nonce: iv)
        return try? JSONDecoder().decode(AnywhereDirectoryRecord.self, from: plain)
    }

    /// Encrypts/decrypts any Codable payload (e.g. `WeChatNotificationEvent`) using the device-scoped directory cipher.
    public static func sealGenericJSON<T: Encodable>(_ value: T, deviceID: String, nonce: Data? = nil) throws -> Data {
        let plain = try JSONEncoder().encode(value)
        let clean = DeviceIDHelper.normalize(deviceID)
        let encKey = Data(SHA256.hash(data: Data(("lapduo-dir-enc-v2:" + clean).utf8)))
        let macKey = SymmetricKey(data: Data(SHA256.hash(data: Data(("lapduo-dir-mac-v2:" + clean).utf8))))

        let iv: Data = {
            if let nonce, nonce.count == 12 { return nonce }
            var bytes = [UInt8](repeating: 0, count: 12)
            for i in 0..<12 { bytes[i] = UInt8.random(in: 0...255) }
            return Data(bytes)
        }()

        let cipher = xorKeystream(data: plain, key: encKey, nonce: iv)
        var macInput = Data()
        macInput.append(iv)
        macInput.append(cipher)
        let tag = Data(HMAC<SHA256>.authenticationCode(for: macInput, using: macKey).prefix(16))

        var out = Data(capacity: 12 + cipher.count + 16)
        out.append(iv)
        out.append(cipher)
        out.append(tag)
        return out
    }

    public static func openGenericJSON<T: Decodable>(_ type: T.Type, from sealed: Data, deviceID: String) -> T? {
        guard sealed.count > 28 else { return nil }
        let clean = DeviceIDHelper.normalize(deviceID)
        let encKey = Data(SHA256.hash(data: Data(("lapduo-dir-enc-v2:" + clean).utf8)))
        let macKey = SymmetricKey(data: Data(SHA256.hash(data: Data(("lapduo-dir-mac-v2:" + clean).utf8))))

        let iv = sealed.subdata(in: 0..<12)
        let cipher = sealed.subdata(in: 12..<(sealed.count - 16))
        let tag = sealed.subdata(in: (sealed.count - 16)..<sealed.count)

        var macInput = Data()
        macInput.append(iv)
        macInput.append(cipher)
        let expectedTag = Data(HMAC<SHA256>.authenticationCode(for: macInput, using: macKey).prefix(16))
        guard expectedTag == tag else { return nil }

        let plain = xorKeystream(data: cipher, key: encKey, nonce: iv)
        return try? JSONDecoder().decode(T.self, from: plain)
    }

    private static func xorKeystream(data: Data, key: Data, nonce: Data) -> Data {
        let src = [UInt8](data)
        var out = [UInt8](repeating: 0, count: src.count)
        var blockIndex: UInt32 = 0
        var offset = 0
        while offset < src.count {
            var seed = Data()
            seed.append(key)
            seed.append(nonce)
            seed.append(UInt8((blockIndex >> 24) & 0xFF))
            seed.append(UInt8((blockIndex >> 16) & 0xFF))
            seed.append(UInt8((blockIndex >> 8) & 0xFF))
            seed.append(UInt8(blockIndex & 0xFF))
            let block = [UInt8](SHA256.hash(data: seed))
            let chunk = min(32, src.count - offset)
            for i in 0..<chunk {
                out[offset + i] = src[offset + i] ^ block[i]
            }
            offset += chunk
            blockIndex += 1
        }
        return Data(out)
    }
}

// MARK: - Minimal Pure-Swift MQTT 3.1.1 Binary Packet Codec

public enum MQTTParsedPacket: Equatable, Sendable {
    case connAck(returnCode: UInt8)
    case subAck(packetId: UInt16)
    case publish(topic: String, payload: Data, retain: Bool)
    case pingResp
    case other(type: UInt8)
}

public enum MQTTWireCodec {
    public static func encodeConnect(clientId: String, keepAliveSeconds: UInt16 = 45) -> Data {
        var vh = Data([0x00, 0x04, 0x4D, 0x51, 0x54, 0x54, 0x04, 0x02])
        vh.append(UInt8((keepAliveSeconds >> 8) & 0xFF))
        vh.append(UInt8(keepAliveSeconds & 0xFF))
        let cidBytes = Data(clientId.utf8)
        vh.append(UInt8((cidBytes.count >> 8) & 0xFF))
        vh.append(UInt8(cidBytes.count & 0xFF))
        vh.append(cidBytes)

        var pkt = Data([0x10])
        pkt.append(encodeVarLen(vh.count))
        pkt.append(vh)
        return pkt
    }

    public static func encodeSubscribe(packetId: UInt16, topic: String) -> Data {
        let tBytes = Data(topic.utf8)
        var body = Data()
        body.append(UInt8((packetId >> 8) & 0xFF))
        body.append(UInt8(packetId & 0xFF))
        body.append(UInt8((tBytes.count >> 8) & 0xFF))
        body.append(UInt8(tBytes.count & 0xFF))
        body.append(tBytes)
        body.append(0x00)

        var pkt = Data([0x82])
        pkt.append(encodeVarLen(body.count))
        pkt.append(body)
        return pkt
    }

    public static func encodePublish(topic: String, payload: Data, retain: Bool = false) -> Data {
        let tBytes = Data(topic.utf8)
        var body = Data(capacity: 2 + tBytes.count + payload.count)
        body.append(UInt8((tBytes.count >> 8) & 0xFF))
        body.append(UInt8(tBytes.count & 0xFF))
        body.append(tBytes)
        body.append(payload)

        let headerByte: UInt8 = retain ? 0x31 : 0x30
        var pkt = Data([headerByte])
        pkt.append(encodeVarLen(body.count))
        pkt.append(body)
        return pkt
    }

    public static func encodePingReq() -> Data {
        Data([0xC0, 0x00])
    }

    public static func encodeVarLen(_ length: Int) -> Data {
        var n = max(0, length)
        var out = Data()
        repeat {
            var byte = UInt8(n % 128)
            n /= 128
            if n > 0 { byte |= 0x80 }
            out.append(byte)
        } while n > 0
        return out
    }

    public static func decodePackets(from buffer: Data) -> [MQTTParsedPacket] {
        let bytes = [UInt8](buffer)
        var idx = 0
        var results: [MQTTParsedPacket] = []

        while idx < bytes.count {
            let first = bytes[idx]
            let packetType = first >> 4
            let flags = first & 0x0F
            idx += 1

            var multiplier = 1
            var remLen = 0
            var validLen = false
            for _ in 0..<4 {
                guard idx < bytes.count else { return results }
                let enc = bytes[idx]
                idx += 1
                remLen += Int(enc & 0x7F) * multiplier
                if (enc & 0x80) == 0 {
                    validLen = true
                    break
                }
                multiplier *= 128
            }
            guard validLen, idx + remLen <= bytes.count else { return results }
            let bodyStart = idx
            let bodyEnd = idx + remLen
            idx = bodyEnd

            switch packetType {
            case 2:
                let rc = (remLen >= 2) ? bytes[bodyStart + 1] : 0xFF
                results.append(.connAck(returnCode: rc))
            case 9:
                let pid = (remLen >= 2) ? ((UInt16(bytes[bodyStart]) << 8) | UInt16(bytes[bodyStart + 1])) : 0
                results.append(.subAck(packetId: pid))
            case 3:
                guard remLen >= 2 else { continue }
                let tLen = (Int(bytes[bodyStart]) << 8) | Int(bytes[bodyStart + 1])
                var cursor = bodyStart + 2
                guard cursor + tLen <= bodyEnd else { continue }
                let topic = String(decoding: bytes[cursor..<(cursor + tLen)], as: UTF8.self)
                cursor += tLen
                let qos = (flags >> 1) & 0x03
                if qos > 0 {
                    guard cursor + 2 <= bodyEnd else { continue }
                    cursor += 2
                }
                let payload = Data(bytes[cursor..<bodyEnd])
                results.append(.publish(topic: topic, payload: payload, retain: (flags & 0x01) != 0))
            case 13:
                results.append(.pingResp)
            default:
                results.append(.other(type: packetType))
            }
        }
        return results
    }
}
