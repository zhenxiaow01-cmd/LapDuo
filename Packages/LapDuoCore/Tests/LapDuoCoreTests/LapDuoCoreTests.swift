import CoreGraphics
import CryptoKit
import Foundation
import XCTest
@testable import LapDuoCore

final class LapDuoCoreTests: XCTestCase {
    func testHalfFoldHorizontalCreates100PercentSeparateUpperAndLowerRects() {
        let canvas = CGSize(width: 626, height: 844)
        let seam = CGRect(x: 0, y: 416, width: 626, height: 12)
        let geo = DuoLaptopGeometry.compute(
            size: canvas,
            divisionRect: seam,
            cameraOcclusionRect: CGRect(x: 280, y: 0, width: 66, height: 34),
            hingeDegrees: 112.0,
            isClosed: false
        )

        XCTAssertEqual(geo.posture, .laptopHalfFold)
        XCTAssertEqual(geo.upperStageRect, CGRect(x: 0, y: 0, width: 626, height: 416))
        XCTAssertEqual(geo.lowerDeckRect, CGRect(x: 0, y: 428, width: 626, height: 416))
        XCTAssertFalse(geo.upperStageRect.intersects(geo.lowerDeckRect!))
        XCTAssertTrue(geo.isHorizontalLaptopSplit)
        XCTAssertEqual(geo.cameraSafeTopInset, 40)
    }

    func testClosedCoverScreenAlwaysResolvesToCoverCompactEvenWithForceLaptopSplit() {
        let outerCanvas = CGSize(width: 360, height: 520)
        let closedGeo = DuoLaptopGeometry.compute(
            size: outerCanvas,
            divisionRect: nil,
            cameraOcclusionRect: nil,
            hingeDegrees: 0.0,
            isClosed: true,
            forceLaptopSplit: true,
            preferLaptopSplitWhenFlat: true
        )
        XCTAssertEqual(closedGeo.posture, .coverCompact)
        XCTAssertNil(closedGeo.lowerDeckRect)

        // Also when `isClosed` has not fired yet on narrow outer screen
        let narrowGeo = DuoLaptopGeometry.compute(
            size: outerCanvas,
            divisionRect: nil,
            cameraOcclusionRect: nil,
            hingeDegrees: nil,
            isClosed: false,
            forceLaptopSplit: true,
            preferLaptopSplitWhenFlat: true
        )
        XCTAssertEqual(narrowGeo.posture, .coverCompact)
        XCTAssertNil(narrowGeo.lowerDeckRect)
    }

    func testTouchDragAndLockScreenEnvelopesEncodeCleanly() throws {
        let moveEnv = LapDuoClientEnvelope.pointerAbsolute(nx: 0.0, ny: 0.25, clickButton: nil, action: .move)
        XCTAssertEqual(moveEnv.type, "pointer_abs")
        XCTAssertEqual(moveEnv.nx, 0.0)
        XCTAssertEqual(moveEnv.action, "move")

        let lockEnv = LapDuoClientEnvelope.lockScreen()
        XCTAssertEqual(lockEnv.type, "lock_screen")

        let cfgEnv = LapDuoClientEnvelope.setStreamConfig(fps: 35, quality: 80, mode: .desktop, preset: "hd")
        XCTAssertEqual(cfgEnv.preset, "hd")
    }

    func testNineDigitDeviceIDAndHEVCDirectoryRecordSealOpen() throws {
        let rec = AnywhereDirectoryRecord(
            hostName: "Office-PC",
            lanIp: "192.168.0.48",
            lanPort: 9480,
            tailscaleIp: "100.88.1.9",
            publicWssUrl: "wss://example-demo.trycloudflare.com/ws",
            hevcDirectUrl: "https://192.168.0.48:7444/?token=tr_tok_123",
            hevcTailscaleUrl: "https://office-pc.ts.net:7443",
            relayReady: true,
            passwordRequired: false,
            updatedAtEpoch: 1798438000
        )

        let sealed = try AnywhereDirectoryRecord.seal(rec, deviceID: "554 310 076")
        XCTAssertNil(AnywhereDirectoryRecord.open(sealed, deviceID: "111 222 333"))

        let opened = AnywhereDirectoryRecord.open(sealed, deviceID: "554310076")
        XCTAssertEqual(opened, rec)
        XCTAssertEqual(opened?.hevcDirectUrl, "https://192.168.0.48:7444/?token=tr_tok_123")
    }

    func testLegacyLowerDeckLayoutMigrationDefaultsToLaptopCDeck() throws {
        let legacySplit = try JSONDecoder().decode(LowerDeckLayout.self, from: Data("\"split_combo\"".utf8))
        XCTAssertEqual(legacySplit, .laptopCDeck)

        let trackpadOnly = try JSONDecoder().decode(LowerDeckLayout.self, from: Data("\"trackpad\"".utf8))
        XCTAssertEqual(trackpadOnly, .trackpadOnly)
    }

    func testMQTTWireCodecLargeBinaryFramePublishRoundTrip() {
        let largePayload = Data(repeating: 0xAB, count: 48_500)
        let pub = MQTTWireCodec.encodePublish(topic: "lapduo/v2/h2c/abcdef/s1", payload: largePayload, retain: false)
        let packets = MQTTWireCodec.decodePackets(from: pub)
        XCTAssertEqual(packets.count, 1)
        if case .publish(let topic, let decoded, let retain) = packets[0] {
            XCTAssertEqual(topic, "lapduo/v2/h2c/abcdef/s1")
            XCTAssertEqual(decoded.count, 48_500)
            XCTAssertFalse(retain)
        } else {
            XCTFail("Expected MQTT publish packet")
        }
    }

    func testBinaryDesktopFrameRoundTrip() {
        let fakeJPEG = Data([0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10, 0x4A, 0x46, 0x49, 0x46, 0xFF, 0xD9])
        let frame = LapDuoBinaryFrame(
            screenWidth: 2560,
            screenHeight: 1440,
            cursorNormalizedX: 0.25,
            cursorNormalizedY: 0.75,
            sequence: 42,
            cursorVisible: true,
            jpegData: fakeJPEG
        )

        let encoded = frame.encode()
        let decoded = LapDuoBinaryFrame.decode(from: encoded)
        XCTAssertNotNil(decoded)
        XCTAssertEqual(decoded?.screenWidth, 2560)
        XCTAssertEqual(decoded?.screenHeight, 1440)
        XCTAssertEqual(decoded?.jpegData, fakeJPEG)
    }

    func testLDF2TileFrameRoundTripAndZeroTileCursorOnly() {
        let cursorOnly = LapDuoTileFrame(
            screenWidth: 1440,
            screenHeight: 900,
            frameWidth: 1280,
            frameHeight: 800,
            cursorNormalizedX: 0.42,
            cursorNormalizedY: 0.68,
            sequence: 101,
            cursorVisible: true,
            isKeyframe: false,
            tiles: []
        )
        let cursorEncoded = cursorOnly.encode()
        XCTAssertEqual(cursorEncoded.count, LapDuoTileFrame.headerSize)
        let cursorDecoded = LapDuoTileFrame.decode(from: cursorEncoded)
        XCTAssertEqual(cursorDecoded?.sequence, 101)
        XCTAssertEqual(cursorDecoded?.tiles.count, 0)
        XCTAssertEqual(cursorDecoded?.isKeyframe, false)

        let patchA = LapDuoTilePatch(x: 64, y: 128, width: 128, height: 64, jpegData: Data([0xFF, 0xD8, 0x01, 0xFF, 0xD9]))
        let patchB = LapDuoTilePatch(x: 320, y: 256, width: 64, height: 128, jpegData: Data([0xFF, 0xD8, 0x02, 0x03, 0xFF, 0xD9]))
        let multi = LapDuoTileFrame(
            screenWidth: 1920,
            screenHeight: 1080,
            frameWidth: 1280,
            frameHeight: 720,
            cursorNormalizedX: 0.1,
            cursorNormalizedY: 0.9,
            sequence: 102,
            cursorVisible: true,
            isKeyframe: true,
            tiles: [patchA, patchB]
        )
        let decodedMulti = LapDuoTileFrame.decode(from: multi.encode())
        XCTAssertEqual(decodedMulti?.frameWidth, 1280)
        XCTAssertEqual(decodedMulti?.frameHeight, 720)
        XCTAssertEqual(decodedMulti?.isKeyframe, true)
        XCTAssertEqual(decodedMulti?.tiles, [patchA, patchB])
    }

    func testUDPP2PEncryptionAndSTUNCodecRoundTrip() throws {
        let hostPriv = Curve25519.KeyAgreement.PrivateKey()
        let clientPriv = Curve25519.KeyAgreement.PrivateKey()
        let sid = "p2p_test_01"

        let hostKeys = try UDPP2PCodec.deriveSessionKeys(
            myPrivateKey: hostPriv,
            peerPublicKeyRaw: clientPriv.publicKey.rawRepresentation,
            sessionID: sid
        )
        let clientKeys = try UDPP2PCodec.deriveSessionKeys(
            myPrivateKey: clientPriv,
            peerPublicKeyRaw: hostPriv.publicKey.rawRepresentation,
            sessionID: sid
        )
        XCTAssertEqual(hostKeys.sessionTag, clientKeys.sessionTag)

        let hostProbe = UDPP2PCodec.makeProbeToken(punchKey: hostKeys.punchKey, sessionTag: hostKeys.sessionTag, ptype: UDPP2PPacketType.probe.rawValue, seq: 7)
        let clientProbe = UDPP2PCodec.makeProbeToken(punchKey: clientKeys.punchKey, sessionTag: clientKeys.sessionTag, ptype: UDPP2PPacketType.probe.rawValue, seq: 7)
        XCTAssertEqual(hostProbe, clientProbe)

        let payload = Data("{\"type\":\"ping\",\"clientTs\":12345}".utf8)
        let sealed = try UDPP2PCodec.sealPacket(
            aeadKey: clientKeys.aeadKey,
            isHost: false,
            ptype: UDPP2PPacketType.ctrlMsg.rawValue,
            flags: 0,
            seq: 42,
            sessionTag: clientKeys.sessionTag,
            plaintext: UDPP2PCodec.encodeCtrlMessage(ctrlSeq: 1, jsonUTF8: payload)
        )
        let opened = UDPP2PCodec.openPacket(aeadKey: hostKeys.aeadKey, peerIsHost: false, data: sealed)
        XCTAssertNotNil(opened)
        XCTAssertEqual(opened?.header.seq, 42)
        XCTAssertEqual(UDPP2PCodec.parseCtrlSeq(opened!.plaintext), 1)
        XCTAssertEqual(opened?.plaintext.subdata(in: 4..<opened!.plaintext.count), payload)

        // Synthetic STUN XOR-MAPPED-ADDRESS response for 122.245.22.51:21673
        let txid = Data([1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12])
        var resp = Data([0x01, 0x01, 0x00, 0x0C, 0x21, 0x12, 0xA4, 0x42])
        resp.append(txid)
        let xport: UInt16 = 21673 ^ 0x2112
        let ipRaw: UInt32 = (122 << 24) | (245 << 16) | (22 << 8) | 51
        let xip = ipRaw ^ 0x2112A442
        resp.append(contentsOf: [
            0x00, 0x20, 0x00, 0x08, 0x00, 0x01,
            UInt8((xport >> 8) & 0xFF), UInt8(xport & 0xFF),
            UInt8((xip >> 24) & 0xFF), UInt8((xip >> 16) & 0xFF), UInt8((xip >> 8) & 0xFF), UInt8(xip & 0xFF)
        ])
        let parsed = UDPP2PCodec.parseSTUNBindingResponse(resp, expectedTxid: txid)
        XCTAssertEqual(parsed?.ip, "122.245.22.51")
        XCTAssertEqual(parsed?.port, 21673)
    }

    func testUDPP2PCrossLanguagePythonCryptoVector() throws {
        // Generated directly by `host/udp_p2p.py` (cryptography X25519 + HKDF-SHA256 + ChaCha20-Poly1305)
        func hexData(_ hex: String) -> Data {
            var bytes: [UInt8] = []
            var idx = hex.startIndex
            while idx < hex.endIndex {
                let next = hex.index(idx, offsetBy: 2)
                bytes.append(UInt8(hex[idx..<next], radix: 16)!)
                idx = next
            }
            return Data(bytes)
        }

        let clientPriv = try Curve25519.KeyAgreement.PrivateKey(rawRepresentation: hexData("2122232425262728292a2b2c2d2e2f303132333435363738393a3b3c3d3e3f40"))
        let hostPub = hexData("07a37cbc142093c8b755dc1b10e86cb426374ad16aa853ed0bdfc0b2b86d1c7c")
        let keys = try UDPP2PCodec.deriveSessionKeys(myPrivateKey: clientPriv, peerPublicKeyRaw: hostPub, sessionID: "vec_cross_01")

        XCTAssertEqual(keys.sessionTag, hexData("36ad5077"))
        let probe = UDPP2PCodec.makeProbeToken(punchKey: keys.punchKey, sessionTag: keys.sessionTag, ptype: UDPP2PPacketType.probe.rawValue, seq: 13)
        XCTAssertEqual(probe, hexData("357d60f573dfc804de1f226602273c79"))

        let pythonWire = hexData("4c445032011000000000006336ad50777988572d1d8b13b4120fcf80762391b7e1d99375e26136fb2e01501b3ca4b5")
        let opened = UDPP2PCodec.openPacket(aeadKey: keys.aeadKey, peerIsHost: true, data: pythonWire)
        XCTAssertNotNil(opened)
        XCTAssertEqual(opened?.header.seq, 99)
        XCTAssertEqual(UDPP2PCodec.parseCtrlSeq(opened!.plaintext), 1)
        XCTAssertEqual(String(data: opened!.plaintext.subdata(in: 4..<opened!.plaintext.count), encoding: .utf8), "{\"ok\":true}")
    }

    func testTrackpadBallisticAccelerationAndScrollRatchet() {
        let kinematics = TrackpadKinematics(sensitivity: 1.0, scrollStepPoints: 12.0, leftEdgeSystemGuardPoints: 24.0)
        XCTAssertTrue(kinematics.isInsideLeftEdgeGuard(startX: 12))
        XCTAssertFalse(kinematics.isInsideLeftEdgeGuard(startX: 40))

        var ratchet = ScrollRatchetAccumulator(stepPoints: 10.0)
        _ = ratchet.consume(dx: 0, dy: 6)
        let second = ratchet.consume(dx: 0, dy: 17)
        XCTAssertEqual(second.ticksY, 2)
    }
}
