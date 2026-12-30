import LapDuoCore
import SwiftUI

/// Upper Half of iPhone Duo in Half-Fold Laptop Mode:
/// Strictly 100% unobstructed remote PC desktop (120fps Hardware WebRTC HEVC engine + LDF1 seamless fallback) or live terminal.
/// ZERO floating toolbars, ZERO status badges, ZERO overlay chrome — all controls live on the lower deck!
struct UpperScreenStageView: View {
    @ObservedObject var session: RemoteSessionClient
    @ObservedObject var stage: RemoteVideoStageModel
    let topCameraInset: CGFloat

    @State private var manualPanOffset: CGSize = .zero

    init(session: RemoteSessionClient, topCameraInset: CGFloat) {
        self.session = session
        self._stage = ObservedObject(wrappedValue: session.videoStage)
        self.topCameraInset = topCameraInset
    }

    var body: some View {
        ZStack {
            Color.black

            switch session.upperMode {
            case .desktop:
                desktopCanvas
            case .terminal:
                terminalCanvas
            }
        }
        .clipped()
        .onChange(of: session.zoomScale) { _, newZoom in
            if newZoom <= 1.02 {
                manualPanOffset = .zero
            }
        }
    }

    // MARK: - 100% Unobstructed Dual-Engine Remote Desktop Stage

    private var desktopCanvas: some View {
        GeometryReader { geo in
            let containerSize = geo.size
            let effectiveZoom = min(4.0, max(1.0, session.zoomScale))
            let fittedRect = Self.aspectFitRect(content: stage.remoteScreenSize, in: containerSize)

            let panOffset: CGSize = {
                guard effectiveZoom > 1.02 else { return .zero }
                let maxPanX = (fittedRect.width * (effectiveZoom - 1.0)) * 0.5
                let maxPanY = (fittedRect.height * (effectiveZoom - 1.0)) * 0.5
                return CGSize(
                    width: max(-maxPanX, min(maxPanX, manualPanOffset.width)),
                    height: max(-maxPanY, min(maxPanY, manualPanOffset.height))
                )
            }()

            ZStack {
                if stage.currentFrameImage != nil || stage.activeHEVCURL != nil {
                    ZStack(alignment: .topLeading) {
                        // Base layer: ALWAYS keep latest snapshot/LDF2 frame behind HEVC so keyboard pop-up
                        // or GPU surface swap NEVER flashes a single black frame!
                        if let frame = stage.currentFrameImage {
                            Image(uiImage: frame)
                                .resizable()
                                .interpolation(.high)
                                .frame(width: fittedRect.width, height: fittedRect.height)
                                .blur(radius: (stage.hasReceivedLiveFrame || stage.isHEVCPlaying) ? 0 : 1.5)
                        }

                        // Turbo layer: TailRemote 60-120fps Hardware WebRTC HEVC/H.264 stream
                        if let hevcURL = stage.activeHEVCURL {
                            TailRemoteHEVCStageView(
                                streamURL: hevcURL,
                                onPlaying: { fps, w, h in
                                    session.notifyHEVCStreamPlaying(fps: fps, width: w, height: h)
                                },
                                onFallbackRequired: {
                                    session.fallbackFromHEVCToLDF1()
                                }
                            )
                            .frame(width: fittedRect.width, height: fittedRect.height)
                            .opacity(stage.isHEVCPlaying ? 1.0 : 0.01)
                        }

                        // Proportional vector cursor overlay:
                        // - Always shown in LDF2/LDF1 mode (`!stage.isHEVCPlaying`).
                        // - Also shown during TailRemote HEVC whenever the user slides the trackpad or touches (`isTrackpadPointerActive`)
                        //   so the mouse NEVER disappears when Windows DXGI hides the hardware pointer!
                        if !stage.isHEVCPlaying || stage.isTrackpadPointerActive {
                            let rawCursorH = fittedRect.height * (22.0 / max(480.0, stage.remoteScreenSize.height))
                            let cursorH = min(13.5, max(9.5, rawCursorH)) / effectiveZoom
                            let cursorW = cursorH * 0.65
                            let strokeW = max(0.65, 1.0 / effectiveZoom)

                            RemoteCursorVectorShape()
                                .fill(Color.white)
                                .overlay(
                                    RemoteCursorVectorShape()
                                        .stroke(Color.black, lineWidth: strokeW)
                                )
                                .frame(width: cursorW, height: cursorH)
                                .shadow(color: Color.black.opacity(0.55), radius: max(1.0, 1.8 / effectiveZoom), x: 0.5, y: 1.0)
                                .offset(
                                    x: stage.cursorNormalized.x * fittedRect.width,
                                    y: stage.cursorNormalized.y * fittedRect.height
                                )
                                .allowsHitTesting(false)
                        }
                    }
                    .frame(width: fittedRect.width, height: fittedRect.height)
                    .scaleEffect(effectiveZoom)
                    .offset(panOffset)
                    .position(x: containerSize.width * 0.5, y: containerSize.height * 0.5)
                    .allowsHitTesting(false)

                    // Native multi-touch Direct Touchscreen Overlay (Tap, Double-Tap, Long-Press Right-Click, 1-Finger Drag,
                    // 2-Finger Anchored Pinch & Pan, 3-Finger Reset 1.0x, and Precision Optical Loupe)
                    DirectTouchScreenOverlay(
                        isDirectTouchEnabled: session.pointerMode == .directTouch,
                        isLoupePrecisionMode: session.isLoupePrecisionMode,
                        fittedRect: fittedRect,
                        effectiveZoom: effectiveZoom,
                        panOffset: panOffset,
                        containerSize: containerSize,
                        onTapClick: { nx, ny in
                            session.sendDirectTouch(nx: nx, ny: ny, button: .left, action: .click)
                        },
                        onRightClick: { nx, ny in
                            session.sendDirectTouch(nx: nx, ny: ny, button: .right, action: .click)
                        },
                        onDragStart: { nx, ny in
                            session.sendDirectTouch(nx: nx, ny: ny, button: .left, action: .down)
                        },
                        onDragMove: { nx, ny in
                            session.sendDirectTouchMove(nx: nx, ny: ny)
                        },
                        onDragEnd: { nx, ny in
                            session.sendDirectTouch(nx: nx, ny: ny, button: .left, action: .up)
                        },
                        onScrollDelta: { dx, dy in
                            session.sendScroll(dx: dx, dy: dy)
                        },
                        onPinchAnchoredChanged: { ratio, centroid in
                            let nextState = ZoomViewportMath.anchoredZoom(
                                currentZoom: session.zoomScale,
                                currentPan: manualPanOffset,
                                scaleRatio: ratio,
                                anchorInContainer: centroid,
                                containerSize: containerSize,
                                fittedSize: fittedRect.size,
                                minZoom: 1.0,
                                maxZoom: 3.5
                            )
                            session.zoomScale = nextState.zoom
                            manualPanOffset = nextState.panOffset
                        },
                        onPanOffsetDelta: { delta in
                            let proposed = CGSize(
                                width: manualPanOffset.width + delta.width,
                                height: manualPanOffset.height + delta.height
                            )
                            manualPanOffset = ZoomViewportMath.clampPan(
                                proposed,
                                fittedSize: fittedRect.size,
                                zoom: effectiveZoom
                            )
                        },
                        onThreeFingerTap: {
                            if session.zoomScale > 1.02 {
                                withAnimation(.spring(response: 0.30, dampingFraction: 0.84)) {
                                    session.zoomScale = 1.0
                                    manualPanOffset = .zero
                                }
                            }
                        },
                        onLoupeUpdate: { active, fingerPt, normPt in
                            stage.loupeActive = active
                            stage.loupeFingerPoint = fingerPt
                            stage.loupeNormalizedPoint = normPt
                        }
                    )
                    .frame(width: containerSize.width, height: containerSize.height)

                    // Precision Optical Magnifier Loupe (zero buttons — pure visual optical aid!)
                    if stage.loupeActive {
                        opticalPrecisionLoupe(
                            frameImage: stage.currentFrameImage,
                            fingerPoint: stage.loupeFingerPoint,
                            normPoint: stage.loupeNormalizedPoint,
                            fittedSize: fittedRect.size,
                            containerSize: containerSize,
                            topSafeMargin: max(12, topCameraInset)
                        )
                        .allowsHitTesting(false)
                    }
                } else {
                    VStack(spacing: 10) {
                        ProgressView()
                            .tint(LapDuoTheme.emerald)
                        Text("正在同步高清远程桌面画面...")
                            .font(.system(size: 13, weight: .medium, design: .monospaced))
                            .foregroundStyle(LapDuoTheme.textSecondary)
                    }
                }
            }
        }
    }

    // MARK: - 100% Unobstructed Remote Terminal Stage

    private var terminalCanvas: some View {
        ScrollViewReader { proxy in
            ScrollView(.vertical, showsIndicators: false) {
                LazyVStack(alignment: .leading, spacing: 3) {
                    ForEach(Array(session.terminalLines.enumerated()), id: \.offset) { idx, line in
                        HStack(spacing: 0) {
                            Text(line.isEmpty ? " " : line)
                                .font(.system(size: 12.5, weight: .regular, design: .monospaced))
                                .foregroundStyle(line.hasPrefix("PS ") ? LapDuoTheme.amber : LapDuoTheme.textPrimary)
                                .textSelection(.enabled)

                            if idx == session.terminalLines.count - 1 {
                                Rectangle()
                                    .fill(LapDuoTheme.amber)
                                    .frame(width: 7, height: 14)
                                    .padding(.leading, 2)
                            }
                        }
                        .id(idx)
                    }
                }
                .padding(.top, max(10, topCameraInset))
                .padding(.horizontal, 12)
                .padding(.bottom, 12)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .background(Color(red: 0.03, green: 0.04, blue: 0.06))
            .onChange(of: session.terminalLines.count) { _, newCount in
                if newCount > 0 {
                    withAnimation(.easeOut(duration: 0.12)) {
                        proxy.scrollTo(newCount - 1, anchor: .bottom)
                    }
                }
            }
        }
    }

    private static func aspectFitRect(content: CGSize, in container: CGSize) -> CGRect {
        guard content.width > 0, content.height > 0, container.width > 0, container.height > 0 else {
            return CGRect(origin: .zero, size: container)
        }
        let scale = min(container.width / content.width, container.height / content.height)
        let w = content.width * scale
        let h = content.height * scale
        return CGRect(
            x: (container.width - w) * 0.5,
            y: (container.height - h) * 0.5,
            width: w,
            height: h
        )
    }

    @ViewBuilder
    private func opticalPrecisionLoupe(
        frameImage: UIImage?,
        fingerPoint: CGPoint,
        normPoint: CGPoint,
        fittedSize: CGSize,
        containerSize: CGSize,
        topSafeMargin: CGFloat
    ) -> some View {
        let diameter: CGFloat = 116
        let magnification: CGFloat = 2.4
        let loupeW = max(240, fittedSize.width * magnification)
        let loupeH = max(160, fittedSize.height * magnification)
        let center = ZoomViewportMath.loupeCenter(
            forFinger: fingerPoint,
            containerSize: containerSize,
            loupeDiameter: diameter,
            topSafeMargin: topSafeMargin
        )

        ZStack {
            Circle()
                .fill(Color(red: 0.06, green: 0.065, blue: 0.08))

            if let img = frameImage {
                Image(uiImage: img)
                    .resizable()
                    .interpolation(.high)
                    .frame(width: loupeW, height: loupeH)
                    .offset(
                        x: (0.5 - normPoint.x) * loupeW,
                        y: (0.5 - normPoint.y) * loupeH
                    )
            } else {
                Text(String(format: "%.0f, %.0f", normPoint.x * stage.remoteScreenSize.width, normPoint.y * stage.remoteScreenSize.height))
                    .font(.system(size: 11, weight: .semibold, design: .monospaced))
                    .foregroundStyle(LapDuoTheme.emerald)
            }

            // Emerald precision crosshair
            Rectangle()
                .fill(LapDuoTheme.emerald.opacity(0.92))
                .frame(width: 18, height: 1.2)
            Rectangle()
                .fill(LapDuoTheme.emerald.opacity(0.92))
                .frame(width: 1.2, height: 18)
            Circle()
                .stroke(Color.black.opacity(0.55), lineWidth: 1.6)
                .frame(width: 7, height: 7)
            Circle()
                .fill(LapDuoTheme.emerald)
                .frame(width: 4, height: 4)
        }
        .frame(width: diameter, height: diameter)
        .clipShape(Circle())
        .overlay(
            Circle()
                .strokeBorder(
                    LinearGradient(
                        colors: [Color.white.opacity(0.75), LapDuoTheme.emerald.opacity(0.85)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    lineWidth: 2.0
                )
        )
        .shadow(color: Color.black.opacity(0.55), radius: 14, x: 0, y: 6)
        .position(center)
    }
}

private struct RemoteCursorVectorShape: Shape {
    func path(in rect: CGRect) -> Path {
        var p = Path()
        p.move(to: .zero)
        p.addLine(to: CGPoint(x: 0, y: rect.height * 0.82))
        p.addLine(to: CGPoint(x: rect.width * 0.30, y: rect.height * 0.64))
        p.addLine(to: CGPoint(x: rect.width * 0.52, y: rect.height))
        p.addLine(to: CGPoint(x: rect.width * 0.68, y: rect.height * 0.92))
        p.addLine(to: CGPoint(x: rect.width * 0.46, y: rect.height * 0.57))
        p.addLine(to: CGPoint(x: rect.width * 0.88, y: rect.height * 0.57))
        p.closeSubpath()
        return p
    }
}
