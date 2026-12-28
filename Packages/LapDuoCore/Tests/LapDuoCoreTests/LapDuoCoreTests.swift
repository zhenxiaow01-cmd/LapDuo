import CoreGraphics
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
