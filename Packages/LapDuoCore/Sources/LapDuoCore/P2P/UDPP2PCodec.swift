import CryptoKit
import Foundation

// MARK: - P2P Candidate & Signaling Models

public struct UDPP2PCandidate: Codable, Equatable, Hashable, Sendable {
    public let ip: String
    public let port: Int
    public let kind: String

    public init(ip: String, port: Int, kind: String) {
        self.ip = ip
        self.port = port
        self.kind = kind
    }
}

public struct UDPP2PAnswer: Codable, Equatable, Sendable {
    public let type: String
    public let ok: Bool
    public let sessionId: String?
    public let pubKey: String?
    public let candidates: [UDPP2PCandidate]?
    public let message: String?
}

// MARK: - Wire Codec (Byte-for-Byte Compatible with `host/udp_p2p.py`)

public struct UDPP2PSessionKeys: Sendable {
    public let aeadKey: SymmetricKey
    public let punchKey: SymmetricKey
    public let sessionTag: Data  // 4 bytes

    public init(aeadKey: SymmetricKey, punchKey: SymmetricKey, sessionTag: Data) {
        self.aeadKey = aeadKey
        self.punchKey = punchKey
        self.sessionTag = sessionTag
    }
}

public enum UDPP2PPacketType: UInt8, Sendable {
    case probe = 0x01
    case probeAck = 0x02
    case ctrlMsg = 0x10
    case ctrlAck = 0x11
    case frameFrag = 0x20
    case keepalive = 0x30
}

public struct UDPP2POuterHeader: Equatable, Sendable {
    public let ptype: UInt8
    public let flags: UInt16
    public let seq: UInt32
    public let sessionTag: Data  // 4 bytes
}

public enum UDPP2PCodec {
    public static let magic: [UInt8] = [0x4C, 0x44, 0x50, 0x32]  // "LDP2"
    public static let version: UInt8 = 1
    public static let outerHeaderSize = 16
    public static let frameFragHeaderSize = 8
    public static let frameFragPayloadMax = 1140
    public static let stunMagic: UInt32 = 0x2112A442

    // MARK: Key Derivation (X25519 + HKDF-SHA256)

    public static func deriveSessionKeys(
        myPrivateKey: Curve25519.KeyAgreement.PrivateKey,
        peerPublicKeyRaw: Data,
        sessionID: String
    ) throws -> UDPP2PSessionKeys {
        let peerPub = try Curve25519.KeyAgreement.PublicKey(rawRepresentation: peerPublicKeyRaw)
        let shared = try myPrivateKey.sharedSecretFromKeyAgreement(with: peerPub)
        let salt = Data("lapduo-p2p-v1:\(sessionID)".utf8)
        let info = Data("lapduo-udp-p2p-keys-v1".utf8)
        let derived = shared.hkdfDerivedSymmetricKey(
            using: SHA256.self,
            salt: salt,
            sharedInfo: info,
            outputByteCount: 68
        )
        let material = derived.withUnsafeBytes { Data($0) }
        let aeadKey = SymmetricKey(data: material.subdata(in: 0..<32))
        let punchKey = SymmetricKey(data: material.subdata(in: 32..<64))
        let tag = material.subdata(in: 64..<68)
        return UDPP2PSessionKeys(aeadKey: aeadKey, punchKey: punchKey, sessionTag: tag)
    }

    // MARK: Probe HMAC Token

    public static func makeProbeToken(
        punchKey: SymmetricKey,
        sessionTag: Data,
        ptype: UInt8,
        seq: UInt32
    ) -> Data {
        var msg = Data(capacity: 9)
        msg.append(sessionTag)
        msg.append(ptype)
        appendUInt32BE(seq, to: &msg)
        let mac = HMAC<SHA256>.authenticationCode(for: msg, using: punchKey)
        return Data(mac.prefix(16))
    }

    // MARK: Outer Header Pack / Unpack

    public static func packOuterHeader(ptype: UInt8, flags: UInt16, seq: UInt32, sessionTag: Data) -> Data {
        var out = Data(capacity: outerHeaderSize)
        out.append(contentsOf: magic)
        out.append(version)
        out.append(ptype)
        appendUInt16BE(flags, to: &out)
        appendUInt32BE(seq, to: &out)
        out.append(sessionTag.prefix(4))
        return out
    }

    public static func unpackOuterHeader(_ data: Data) -> UDPP2POuterHeader? {
        guard data.count >= outerHeaderSize else { return nil }
        let b = [UInt8](data.prefix(outerHeaderSize))
        guard Array(b[0..<4]) == magic, b[4] == version else { return nil }
        let ptype = b[5]
        let flags = (UInt16(b[6]) << 8) | UInt16(b[7])
        let seq = (UInt32(b[8]) << 24) | (UInt32(b[9]) << 16) | (UInt32(b[10]) << 8) | UInt32(b[11])
        let tag = Data(b[12..<16])
        return UDPP2POuterHeader(ptype: ptype, flags: flags, seq: seq, sessionTag: tag)
    }

    // MARK: ChaCha20-Poly1305 AEAD Seal / Open

    public static func buildNonce(isHost: Bool, counter: UInt64) throws -> ChaChaPoly.Nonce {
        var raw = Data(capacity: 12)
        appendUInt32BE(isHost ? 1 : 2, to: &raw)
        appendUInt64BE(counter, to: &raw)
        return try ChaChaPoly.Nonce(data: raw)
    }

    public static func sealPacket(
        aeadKey: SymmetricKey,
        isHost: Bool,
        ptype: UInt8,
        flags: UInt16,
        seq: UInt32,
        sessionTag: Data,
        plaintext: Data
    ) throws -> Data {
        let hdr = packOuterHeader(ptype: ptype, flags: flags, seq: seq, sessionTag: sessionTag)
        let nonce = try buildNonce(isHost: isHost, counter: UInt64(seq))
        let sealed = try ChaChaPoly.seal(plaintext, using: aeadKey, nonce: nonce, authenticating: hdr)
        var out = Data(capacity: outerHeaderSize + sealed.ciphertext.count + 16)
        out.append(hdr)
        out.append(sealed.ciphertext)
        out.append(sealed.tag)
        return out
    }

    public static func openPacket(
        aeadKey: SymmetricKey,
        peerIsHost: Bool,
        data: Data
    ) -> (header: UDPP2POuterHeader, plaintext: Data)? {
        guard data.count >= outerHeaderSize + 16,
              let header = unpackOuterHeader(data) else {
            return nil
        }
        let hdr = data.subdata(in: 0..<outerHeaderSize)
        let body = data.subdata(in: outerHeaderSize..<data.count)
        let ct = body.subdata(in: 0..<(body.count - 16))
        let tag = body.subdata(in: (body.count - 16)..<body.count)
        guard let nonce = try? buildNonce(isHost: peerIsHost, counter: UInt64(header.seq)),
              let box = try? ChaChaPoly.SealedBox(nonce: nonce, ciphertext: ct, tag: tag),
              let pt = try? ChaChaPoly.open(box, using: aeadKey, authenticating: hdr) else {
            return nil
        }
        return (header, pt)
    }

    // MARK: STUN RFC 5389 Binding Request / Response

    public static func buildSTUNBindingRequest(txid: Data) -> Data {
        var out = Data(capacity: 20)
        appendUInt16BE(0x0001, to: &out)
        appendUInt16BE(0x0000, to: &out)
        appendUInt32BE(stunMagic, to: &out)
        out.append(txid.prefix(12))
        return out
    }

    public static func isSTUNResponse(_ data: Data) -> Bool {
        guard data.count >= 20 else { return false }
        let b = [UInt8](data.prefix(8))
        guard b[0] == 0x01 && b[1] == 0x01 else { return false }
        let magic = (UInt32(b[4]) << 24) | (UInt32(b[5]) << 16) | (UInt32(b[6]) << 8) | UInt32(b[7])
        return magic == stunMagic
    }

    public static func parseSTUNBindingResponse(_ data: Data, expectedTxid: Data? = nil) -> (ip: String, port: Int)? {
        guard data.count >= 20, isSTUNResponse(data) else { return nil }
        if let expectedTxid, data.subdata(in: 8..<20) != expectedTxid {
            return nil
        }
        let bytes = [UInt8](data)
        let mlen = Int((UInt16(bytes[2]) << 8) | UInt16(bytes[3]))
        let end = min(bytes.count, 20 + mlen)
        var pos = 20
        while pos + 4 <= end {
            let atype = (UInt16(bytes[pos]) << 8) | UInt16(bytes[pos + 1])
            let alen = Int((UInt16(bytes[pos + 2]) << 8) | UInt16(bytes[pos + 3]))
            let valStart = pos + 4
            let valEnd = valStart + alen
            pos = valStart + ((alen + 3) & ~3)
            guard valEnd <= end else { break }

            if atype == 0x0020 && alen >= 8 && bytes[valStart + 1] == 0x01 {
                let rawPort = (UInt16(bytes[valStart + 2]) << 8) | UInt16(bytes[valStart + 3])
                let xport = Int(rawPort ^ UInt16(stunMagic >> 16))
                let rawIP = (UInt32(bytes[valStart + 4]) << 24)
                    | (UInt32(bytes[valStart + 5]) << 16)
                    | (UInt32(bytes[valStart + 6]) << 8)
                    | UInt32(bytes[valStart + 7])
                let xip = rawIP ^ stunMagic
                let ip = "\((xip >> 24) & 0xFF).\((xip >> 16) & 0xFF).\((xip >> 8) & 0xFF).\(xip & 0xFF)"
                return (ip, xport)
            }
            if atype == 0x0001 && alen >= 8 && bytes[valStart + 1] == 0x01 {
                let port = Int((UInt16(bytes[valStart + 2]) << 8) | UInt16(bytes[valStart + 3]))
                let ip = "\(bytes[valStart + 4]).\(bytes[valStart + 5]).\(bytes[valStart + 6]).\(bytes[valStart + 7])"
                return (ip, port)
            }
        }
        return nil
    }

    // MARK: Frame Fragmentation & Reassembly Helpers

    public static func parseFrameFragment(_ plaintext: Data) -> (frameID: UInt32, index: Int, total: Int, chunk: Data)? {
        guard plaintext.count >= frameFragHeaderSize else { return nil }
        let b = [UInt8](plaintext.prefix(frameFragHeaderSize))
        let fid = (UInt32(b[0]) << 24) | (UInt32(b[1]) << 16) | (UInt32(b[2]) << 8) | UInt32(b[3])
        let idx = Int((UInt16(b[4]) << 8) | UInt16(b[5]))
        let total = Int((UInt16(b[6]) << 8) | UInt16(b[7]))
        guard total > 0, idx < total else { return nil }
        return (fid, idx, total, plaintext.subdata(in: frameFragHeaderSize..<plaintext.count))
    }

    public static func encodeCtrlMessage(ctrlSeq: UInt32, jsonUTF8: Data) -> Data {
        var out = Data(capacity: 4 + jsonUTF8.count)
        appendUInt32BE(ctrlSeq, to: &out)
        out.append(jsonUTF8)
        return out
    }

    public static func encodeCtrlAck(ctrlSeq: UInt32) -> Data {
        var out = Data(capacity: 4)
        appendUInt32BE(ctrlSeq, to: &out)
        return out
    }

    public static func parseCtrlSeq(_ plaintext: Data) -> UInt32? {
        guard plaintext.count >= 4 else { return nil }
        let b = [UInt8](plaintext.prefix(4))
        return (UInt32(b[0]) << 24) | (UInt32(b[1]) << 16) | (UInt32(b[2]) << 8) | UInt32(b[3])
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

    private static func appendUInt64BE(_ v: UInt64, to data: inout Data) {
        for shift in stride(from: 56, through: 0, by: -8) {
            data.append(UInt8((v >> shift) & 0xFF))
        }
    }
}
