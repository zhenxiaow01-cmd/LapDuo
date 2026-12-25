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

    func testBookVerticalCreaseSplitsLeftStageAndRightDeck() {
        let canvas = CGSize(width: 780, height: 640)
        let seam = CGRect(x: 384, y: 0, width: 12, height: 640)
        let geo = DuoLaptopGeometry.compute(
            size: canvas,
            divisionRect: seam,
            cameraOcclusionRect: nil,
            hingeDegrees: 125.0,
            isClosed: false
        )

        XCTAssertEqual(geo.posture, .bookDualPane)
        XCTAssertEqual(geo.upperStageRect.width, 384)
        XCTAssertEqual(geo.lowerDeckRect?.minX, 396)
        XCTAssertEqual(geo.lowerDeckRect?.width, 384)
    }

    func testNineDigitDeviceIDFormattingAndEncryptedDirectorySealOpen() throws {
        XCTAssertEqual(DeviceIDHelper.normalize("518 392 746"), "518392746")
        XCTAssertTrue(DeviceIDHelper.isValidNineDigitID("518 392 746"))
        XCTAssertEqual(DeviceIDHelper.formatDisplay("518392746"), "518 392 746")

        let rec = AnywhereDirectoryRecord(
            hostName: "Office-PC",
            lanIp: "192.168.1.66",
            lanPort: 9480,
            tailscaleIp: "100.88.1.9",
            publicWssUrl: "wss://example-demo.trycloudflare.com/ws",
            relayReady: true,
            passwordRequired: false,
            updatedAtEpoch: 1798186800
        )

        let sealed = try AnywhereDirectoryRecord.seal(rec, deviceID: "518 392 746")
        XCTAssertNil(AnywhereDirectoryRecord.open(sealed, deviceID: "111 222 333"))

        let opened = AnywhereDirectoryRecord.open(sealed, deviceID: "518392746")
        XCTAssertEqual(opened, rec)
    }

    func testMQTTWireCodecLargeBinaryFramePublishRoundTrip() {
        let largePayload = Data(repeating: 0xAB, count: 48_500)
        let pub = MQTTWireCodec.encodePublish(topic: "lapduo/v2/h2c/abcdef/s1", payload: largePayload, retain: false)
        let packets = MQTTWireCodec.decodePackets(from: pub)
        XCTAssertEqual(packets.count, 1)
        if case .publish(let topic, let decoded, let retain) = packets[0] {
            XCTAssertEqual(topic, "lapduo/v2/h2c/abcdef/s1")
            XCTAssertEqual(decoded.count, 48_500)
            XCTAssertEqual(decoded, largePayload)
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
        XCTAssertEqual(decoded?.sequence, 42)
        XCTAssertEqual(decoded?.jpegData, fakeJPEG)
    }

    func testQRPairingAndNineDigitParser() {
        let url = "lapduo://pair?id=518392746&host=192.168.31.88&port=9480&token=tok_abc&name=StudioPC"
        let parsed = HostPairingPayload.parse(qrString: url)
        XCTAssertNotNil(parsed)
        XCTAssertEqual(parsed?.deviceCode, "518392746")
        XCTAssertEqual(parsed?.formattedDeviceCode, "518 392 746")
        XCTAssertEqual(parsed?.trustedDeviceToken, "tok_abc")
        XCTAssertTrue(parsed?.isTrustedBound == true)

        let bare = HostPairingPayload.parse(qrString: "518 392 746")
        XCTAssertEqual(bare?.deviceCode, "518392746")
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
