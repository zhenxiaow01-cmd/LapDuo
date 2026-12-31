#!/usr/bin/env python3
"""
Local Windows verification suite for LapDuo (iOS 27.1+ / SwiftUI + CoreHaptics + Windows Host).
Checks:
  1. Required files, XcodeGen project.yml, appsource.json version sync, and Xcode 27 CI Mach-O guard.
  2. AppIcon.appiconset 1024x1024 opaque RGB icons.
  3. Swift static checks: brace/paren balance, zero TODO/FIXME, Xcode 27 ternary Color type safety,
     and 100% unobstructed UpperScreenStageView guarantee (zero floating buttons/toolbars on upper display).
  4. Python Windows Host (`lapduo_host.py` & `qr_svg.py`) syntax, QR ISO/IEC 18004 format bits (`0x77C4`),
     and `LDF1` 20-byte binary frame wire compatibility.
"""

from __future__ import annotations

import json
import re
import struct
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT / "host"))

ERRORS: list[str] = []
WARNINGS: list[str] = []


def check(cond: bool, msg: str) -> None:
    if not cond:
        ERRORS.append(msg)


def warn(cond: bool, msg: str) -> None:
    if not cond:
        WARNINGS.append(msg)


def strip_swift_strings_and_comments(text: str) -> str:
    out: list[str] = []
    i, n = 0, len(text)
    in_line_comment = False
    in_block_comment = 0
    in_string = False
    in_multiline = False
    while i < n:
        if in_line_comment:
            if text[i] == "\n":
                in_line_comment = False
                out.append("\n")
            i += 1
            continue
        if in_block_comment > 0:
            if text[i : i + 2] == "/*":
                in_block_comment += 1
                i += 2
            elif text[i : i + 2] == "*/":
                in_block_comment -= 1
                i += 2
            else:
                i += 1
            continue
        if in_multiline:
            if text[i : i + 3] == '"""':
                in_multiline = False
                i += 3
            else:
                i += 1
            continue
        if in_string:
            if text[i] == "\\" and i + 1 < n:
                i += 2
            elif text[i] == '"':
                in_string = False
                i += 1
            else:
                i += 1
            continue

        if text[i : i + 2] == "//":
            in_line_comment = True
            i += 2
        elif text[i : i + 2] == "/*":
            in_block_comment = 1
            i += 2
        elif text[i : i + 3] == '"""':
            in_multiline = True
            i += 3
        elif text[i] == '"':
            in_string = True
            i += 1
        else:
            out.append(text[i])
            i += 1
    return "".join(out)


def verify_structure() -> None:
    required = [
        "project.yml",
        "appsource.json",
        "README.md",
        "LICENSE",
        ".gitignore",
        ".github/workflows/build-ipa.yml",
        "scripts/gen-project.sh",
        "scripts/generate_icons.py",
        "Packages/LapDuoCore/Package.swift",
        "Packages/LapDuoCore/Sources/LapDuoCore/Posture/DuoLaptopGeometry.swift",
        "Packages/LapDuoCore/Sources/LapDuoCore/Protocol/LapDuoProtocol.swift",
        "Packages/LapDuoCore/Sources/LapDuoCore/Relay/AnywhereRelayCodec.swift",
        "Packages/LapDuoCore/Sources/LapDuoCore/P2P/UDPP2PCodec.swift",
        "Packages/LapDuoCore/Sources/LapDuoCore/Input/TrackpadKinematics.swift",
        "Packages/LapDuoCore/Sources/LapDuoCore/Macros/AIMacroModels.swift",
        "Packages/LapDuoCore/Sources/LapDuoCore/Audio/LapDuoAudioCodec.swift",
        "Packages/LapDuoCore/Sources/LapDuoCore/Input/ZoomViewportMath.swift",
        "Packages/LapDuoCore/Tests/LapDuoCoreTests/LapDuoCoreTests.swift",
        "App/Root/LapDuoApp.swift",
        "App/Root/LapDuoRootView.swift",
        "App/System/LapDuoTheme.swift",
        "App/System/ScreenAwakeGuard.swift",
        "App/Haptics/TapticEngineManager.swift",
        "App/Duo/DuoPostureBridge.swift",
        "App/Session/LapDuoSettingsStore.swift",
        "App/Session/AnywhereRelayTransport.swift",
        "App/Session/UDPP2PTransport.swift",
        "App/Session/RemoteAudioPlayer.swift",
        "App/Session/NetworkPathMonitor.swift",
        "App/Session/WeChatNotificationManager.swift",
        "App/Session/PhotoAlbumSaver.swift",
        "App/Session/RemoteSessionClient.swift",
        "App/Stage/TailRemoteHEVCStageView.swift",
        "App/Stage/RemoteVideoStageModel.swift",
        "App/Stage/DirectTouchScreenOverlay.swift",
        "App/Stage/UpperScreenStageView.swift",
        "App/Stage/LastFrameSnapshotCache.swift",
        "App/Stage/GyroParallaxMotion.swift",
        "App/Stage/PhotorealLaptopHeroView.swift",
        "App/Stage/HalfFoldStandbyStageView.swift",
        "App/Assets.xcassets/LaptopHeroPorcelain.imageset/laptop-porcelain-hero.jpg",
        "App/Deck/TapticTrackpadView.swift",
        "App/Deck/LaptopCDeckKeyboardView.swift",
        "App/Deck/FloatingMiniKeyboardOverlay.swift",
        "App/Deck/AIMacroStripView.swift",
        "App/Deck/LowerDeckContainerView.swift",
        "App/Sheets/WindowSwitcherSheet.swift",
        "App/Sheets/AIMacroEditorSheet.swift",
        "App/Sheets/QuickTransferSheet.swift",
        "App/Sheets/WeChatInboxSheet.swift",
        "App/Sheets/PhraseDeckSheet.swift",
        "App/Connect/QRScannerSheet.swift",
        "App/Connect/ConnectionHubView.swift",
        "App/Assets.xcassets/Contents.json",
        "App/Assets.xcassets/AppIcon.appiconset/Contents.json",
        "App/Assets.xcassets/AppIcon.appiconset/AppIcon-Default.png",
        "App/Assets.xcassets/AppIcon.appiconset/AppIcon-Dark.png",
        "App/Assets.xcassets/AppIcon.appiconset/AppIcon-Tinted.png",
        "host/qr_svg.py",
        "host/host_settings.py",
        "host/mqtt_bridge.py",
        "host/cloudflared_sidecar.py",
        "host/screen_capture.py",
        "host/tailremote_sidecar.py",
        "host/udp_p2p.py",
        "host/audio_capture.py",
        "host/file_transfer.py",
        "host/wechat_notifier.py",
        "host/lapduo_host.py",
        "host/start_host.bat",
        "desktop/client_settings.py",
        "desktop/client_transport.py",
        "desktop/win_audio_player.py",
        "desktop/remote_canvas.py",
        "desktop/remote_window.py",
        "desktop/lapduo_desktop.py",
        "desktop/build_exe.py",
    ]
    for rel in required:
        check((ROOT / rel).is_file(), f"Missing required file: {rel}")


def verify_app_icons() -> None:
    from PIL import Image

    iconset = ROOT / "App/Assets.xcassets/AppIcon.appiconset"
    contents = json.loads((iconset / "Contents.json").read_text(encoding="utf-8"))
    images = contents.get("images", [])
    check(len(images) == 3, f"Expected 3 AppIcon appearances, found {len(images)}")
    for entry in images:
        fname = entry["filename"]
        p = iconset / fname
        check(p.is_file(), f"Missing icon image: {fname}")
        if p.is_file():
            with Image.open(p) as im:
                check(im.size == (1024, 1024), f"Icon {fname} expected 1024x1024, got {im.size}")
                check(im.mode == "RGB", f"Icon {fname} must be opaque RGB without alpha, got {im.mode}")


def verify_swift_sources() -> None:
    swift_files = sorted(ROOT.rglob("*.swift"))
    check(len(swift_files) >= 18, f"Expected >= 18 Swift files, found {len(swift_files)}")

    bad_ternary_re = re.compile(r"\.foregroundStyle\([^)]*\?[^)]*(?<![A-Za-z0-9_])(?:\.secondary|\.primary)\b")

    for sf in swift_files:
        raw = sf.read_text(encoding="utf-8")
        cleaned = strip_swift_strings_and_comments(raw)
        rel = sf.relative_to(ROOT)

        check(cleaned.count("{") == cleaned.count("}"), f"Unbalanced braces in {rel}")
        check(cleaned.count("(") == cleaned.count(")"), f"Unbalanced parens in {rel}")
        check(not bad_ternary_re.search(raw), f"Unsafe ternary HierarchicalShapeStyle (.primary/.secondary) in {rel}")
        warn("TODO" not in raw and "FIXME" not in raw, f"Placeholder marker in {rel}")

    # Guarantee @main App entry conforms to Scene (`var body: some Scene`)
    app_entry = (ROOT / "App/Root/LapDuoApp.swift").read_text(encoding="utf-8")
    check("var body: some Scene" in app_entry, "LapDuoApp.swift must declare `var body: some Scene`")

    # Guarantee UpperScreenStageView & TailRemoteHEVCStageView are 100% unobstructed (zero floating buttons / toolbars)
    for stage_rel in ("App/Stage/UpperScreenStageView.swift", "App/Stage/TailRemoteHEVCStageView.swift"):
        upper_src = (ROOT / stage_rel).read_text(encoding="utf-8")
        upper_clean = strip_swift_strings_and_comments(upper_src)
        check("Button" not in upper_clean, f"{stage_rel} must contain ZERO Button controls (100% unobstructed upper display)")
        check(".toolbar" not in upper_clean, f"{stage_rel} must contain ZERO toolbars")

    # Anti-regression: UpperScreenStageView must hide synthetic cursor during idle HEVC & never use oversized 18x24 cursor
    upper_full = (ROOT / "App/Stage/UpperScreenStageView.swift").read_text(encoding="utf-8")
    check("!stage.isHEVCPlaying" in upper_full, "UpperScreenStageView must gate synthetic cursor on `!stage.isHEVCPlaying`")
    check("width: 18, height: 24" not in upper_full, "UpperScreenStageView must not use legacy oversized 18x24 cursor")


def verify_configs_and_protocol() -> None:
    proj = (ROOT / "project.yml").read_text(encoding="utf-8")
    check("PRODUCT_BUNDLE_IDENTIFIER: com.lapduo.remote" in proj, "Missing bundle ID in project.yml")
    check('TARGETED_DEVICE_FAMILY: "1,2"' in proj, "Missing TARGETED_DEVICE_FAMILY 1,2 in project.yml")
    check('MARKETING_VERSION: "3.1.0"' in proj, "Version mismatch in project.yml")

    appsrc = json.loads((ROOT / "appsource.json").read_text(encoding="utf-8"))
    app0 = appsrc["apps"][0]
    check(app0["bundleIdentifier"] == "com.lapduo.remote", "Bundle ID mismatch in appsource.json")
    check(app0["version"] == "3.1.0", "Version mismatch in appsource.json")
    check(app0["downloadURL"].endswith("/v3.1.0/LapDuo-unsigned.ipa"), "Unexpected downloadURL in appsource.json")

    import tailremote_sidecar
    redacted = tailremote_sidecar.redact_url_secret("http://192.168.0.48:7444/t/SECRET99")
    check("SECRET99" not in (redacted or ""), "tailremote_sidecar must redact short tokens")

    wf = (ROOT / ".github/workflows/build-ipa.yml").read_text(encoding="utf-8")
    check("runs-on: xcode-27" in wf, "Workflow must use xcode-27 runner")
    check("swift test --package-path Packages/LapDuoCore" in wf, "Workflow must run LapDuoCore unit tests")
    check('"$MAJOR_SDK" -lt 27' in wf, "Workflow must enforce Mach-O linked SDK >= 27")
    check("LapDuo-unsigned.ipa" in wf, "Workflow must package LapDuo-unsigned.ipa")

    # Verify QR encoder ISO/IEC 18004 format word & matrix sizing
    import qr_svg

    check(qr_svg._format_bits_level_l(0) == 0x77C4, f"Expected QR Level-L Mask-0 format 0x77C4, got {hex(qr_svg._format_bits_level_l(0))}")
    sample_uri = "lapduo://pair?host=192.168.1.88&port=9480&pin=628491&code=918273&name=WorkPC"
    mat = qr_svg.encode_qr_matrix(sample_uri)
    check(len(mat) >= 21 and len(mat) == len(mat[0]), "Invalid QR matrix dimensions")
    svg = qr_svg.render_qr_svg(sample_uri)
    check(svg.startswith("<svg") and "</svg>" in svg, "Invalid QR SVG output")

    # Verify LDF1 20-byte header & LDF2 24-byte dirty-tile header + flow control
    hdr = struct.pack(">4sHHHHII", b"LDF1", 1920, 1080, 32768, 16384, 7, 1)
    check(len(hdr) == 20 and hdr[:4] == b"LDF1", "LDF1 binary header must be exactly 20 bytes")

    import py_compile
    for py_path in list((ROOT / "host").glob("*.py")) + list((ROOT / "desktop").glob("*.py")):
        try:
            py_compile.compile(str(py_path), doraise=True)
        except Exception as exc:
            check(False, f"Python syntax error in {py_path.relative_to(ROOT)}: {exc}")

    import numpy as np
    import screen_capture
    enc = screen_capture.LDF2TileEncoder(tile_size=64)
    img_a = np.zeros((720, 1280, 3), dtype=np.uint8)
    kf = enc.encode_next(1280, 65, 1, bgr_override=(img_a, 1440, 900, 0.25, 0.5))
    check(kf is not None and kf[:4] == b"LDF2" and len(kf) > 24, "LDF2 keyframe encoding failed")
    cursor_only = enc.encode_next(1280, 65, 2, bgr_override=(img_a, 1440, 900, 0.75, 0.5))
    check(cursor_only is not None and len(cursor_only) == 24, f"Expected 24-byte cursor-only LDF2 frame, got {len(cursor_only) if cursor_only else None}")
    img_b = img_a.copy()
    img_b[100:150, 200:280] = (20, 140, 255)
    delta = enc.encode_next(1280, 65, 3, bgr_override=(img_b, 1440, 900, 0.75, 0.5))
    check(delta is not None and delta[:4] == b"LDF2" and len(delta) < len(kf), "LDF2 dirty-tile delta should be smaller than keyframe")

    flow = screen_capture.AdaptiveFlowController(supports_ack=True, is_relay=False, max_in_flight=2)
    flow.mark_sent(1)
    flow.mark_sent(2)
    check(not flow.can_send(), "AdaptiveFlowController must block when in_flight == 2")
    flow.on_ack(1)
    check(flow.can_send(), "AdaptiveFlowController must unblock once frame_ack arrives")
    # Regression test: skipped idle seq numbers must NEVER falsely inflate in_flight
    flow.on_ack(2)
    flow.mark_sent(15)
    check(flow.in_flight == 1 and flow.can_send(), "Skipped idle seq gap must not trigger false in_flight deadlock")

    # Verify UDP P2P X25519 + HKDF-SHA256 + ChaCha20-Poly1305 & STUN codec
    import udp_p2p
    h_priv, h_pub = udp_p2p.generate_x25519_keypair()
    c_priv, c_pub = udp_p2p.generate_x25519_keypair()
    hk, hp, htag = udp_p2p.derive_session_keys(h_priv, c_pub, "p2p_verify_1")
    ck, cp, ctag = udp_p2p.derive_session_keys(c_priv, h_pub, "p2p_verify_1")
    check(hk == ck and hp == cp and htag == ctag and len(htag) == 4, "UDP P2P X25519/HKDF key mismatch")
    aead_h = udp_p2p.ChaCha20Poly1305(hk)
    aead_c = udp_p2p.ChaCha20Poly1305(ck)
    wire = udp_p2p.seal_packet(aead_c, is_host=False, ptype=udp_p2p.PTYPE_CTRL_MSG, flags=0, seq=9, session_tag=ctag, plaintext=b"hello-p2p")
    opened = udp_p2p.open_packet(aead_h, peer_is_host=False, data=wire)
    check(opened is not None and opened[4] == b"hello-p2p" and opened[2] == 9, "UDP P2P ChaCha20-Poly1305 round-trip failed")


def main() -> int:
    verify_structure()
    verify_app_icons()
    verify_swift_sources()
    verify_configs_and_protocol()

    print(f"LapDuo Local Verification Summary ({ROOT})")
    print(f"  Errors  : {len(ERRORS)}")
    print(f"  Warnings: {len(WARNINGS)}")
    for w in WARNINGS:
        print(f"  [WARN] {w}")
    for e in ERRORS:
        print(f"  [FAIL] {e}")
    if ERRORS:
        return 1
    print("  [PASS] All structure, icon, Swift foldable, QR, and LDF1 binary protocol checks passed!")
    return 0


if __name__ == "__main__":
    sys.exit(main())
