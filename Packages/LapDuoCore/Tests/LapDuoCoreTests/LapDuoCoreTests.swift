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

    func testClosedCoverPostureHasNoLowerDeckUnlessForced() {
        let canvas = CGSize(width: 393, height: 852)
        let closedGeo = DuoLaptopGeometry.compute(
            size: canvas,
            divisionRect: nil,
            cameraOcclusionRect: nil,
            hingeDegrees: 0,
            isClosed: true,
            forceLaptopSplit: false
        )
        XCTAssertEqual(closedGeo.posture, .coverCompact)
        XCTAssertNil(closedGeo.lowerDeckRect)

        let forcedGeo = DuoLaptopGeometry.compute(
            size: canvas,
            divisionRect: nil,
            cameraOcclusionRect: nil,
            hingeDegrees: 180,
            isClosed: false,
            forceLaptopSplit: true
        )
        XCTAssertEqual(forcedGeo.posture, .laptopHalfFold)
        XCTAssertNotNil(forcedGeo.lowerDeckRect)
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
        XCTAssertEqual(encoded.count, LapDuoBinaryFrame.headerSize + fakeJPEG.count)

        let decoded = LapDuoBinaryFrame.decode(from: encoded)
        XCTAssertNotNil(decoded)
        XCTAssertEqual(decoded?.screenWidth, 2560)
        XCTAssertEqual(decoded?.screenHeight, 1440)
        XCTAssertEqual(decoded?.sequence, 42)
        XCTAssertEqual(decoded?.cursorVisible, true)
        XCTAssertEqual(decoded?.jpegData, fakeJPEG)
        XCTAssertEqual(decoded!.cursorNormalizedX, 0.25, accuracy: 0.0005)
        XCTAssertEqual(decoded!.cursorNormalizedY, 0.75, accuracy: 0.0005)
    }

    func testQRPairingURLParser() {
        let url = "lapduo://pair?host=192.168.31.88&port=9480&pin=604921&code=881204&name=StudioPC&ts=100.72.14.9"
        let parsed = HostPairingPayload.parse(qrString: url)
        XCTAssertNotNil(parsed)
        XCTAssertEqual(parsed?.host, "192.168.31.88")
        XCTAssertEqual(parsed?.port, 9480)
        XCTAssertEqual(parsed?.pin, "604921")
        XCTAssertEqual(parsed?.deviceCode, "881204")
        XCTAssertEqual(parsed?.hostName, "StudioPC")
        XCTAssertEqual(parsed?.tailscaleHost, "100.72.14.9")
        XCTAssertEqual(parsed?.webSocketURL(preferTailscale: false)?.absoluteString, "ws://192.168.31.88:9480/ws")
        XCTAssertEqual(parsed?.webSocketURL(preferTailscale: true)?.absoluteString, "ws://100.72.14.9:9480/ws")
    }

    func testTrackpadBallisticAccelerationAndScrollRatchet() {
        let kinematics = TrackpadKinematics(sensitivity: 1.0, scrollStepPoints: 12.0, leftEdgeSystemGuardPoints: 24.0)
        XCTAssertTrue(kinematics.isInsideLeftEdgeGuard(startX: 12))
        XCTAssertFalse(kinematics.isInsideLeftEdgeGuard(startX: 40))

        let slow = kinematics.acceleratedDelta(rawDX: 1.0, rawDY: 0, dtSeconds: 0.05) // 20 pt/s
        let fast = kinematics.acceleratedDelta(rawDX: 20.0, rawDY: 0, dtSeconds: 0.016) // 1250 pt/s
        XCTAssertEqual(slow.dx, 1.05, accuracy: 0.01)
        XCTAssertEqual(fast.dx, 68.0, accuracy: 0.1)

        var ratchet = ScrollRatchetAccumulator(stepPoints: 10.0)
        let first = ratchet.consume(dx: 0, dy: 6)
        XCTAssertEqual(first.ticksY, 0)
        let second = ratchet.consume(dx: 0, dy: 17) // total 23 -> 2 ticks, remainder 3
        XCTAssertEqual(second.ticksY, 2)
        XCTAssertEqual(ratchet.remainderY, 3.0, accuracy: 0.001)
    }

    func testBackwardCompatibleMacroDecodingAndEnvelopeGeneration() throws {
        let legacyJSON = """
        {"title":"继续","kind":"send_prompt","textPayload":"继续推进"}
        """.data(using: .utf8)!
        let macro = try JSONDecoder().decode(AIMacroButton.self, from: legacyJSON)
        XCTAssertEqual(macro.title, "继续")
        XCTAssertTrue(macro.submitEnter)

        let envs = macro.buildEnvelopes()
        XCTAssertEqual(envs.count, 1)
        XCTAssertEqual(envs.first?.type, "inject_text")
        XCTAssertEqual(envs.first?.text, "继续推进")
        XCTAssertEqual(envs.first?.submitEnter, true)
    }
}
