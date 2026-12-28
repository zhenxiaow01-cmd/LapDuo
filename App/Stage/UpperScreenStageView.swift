import LapDuoCore
import SwiftUI

/// Upper Half of iPhone Duo in Half-Fold Laptop Mode:
/// Strictly 100% unobstructed remote PC desktop (120fps Hardware WebRTC HEVC engine + LDF1 seamless fallback) or live terminal.
/// ZERO floating toolbars, ZERO status badges, ZERO overlay chrome — all controls live on the lower deck!
struct UpperScreenStageView: View {
    @ObservedObject var session: RemoteSessionClient
    let topCameraInset: CGFloat

    @GestureState private var pinchMagnification: CGFloat = 1.0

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
    }

    // MARK: - 100% Unobstructed Dual-Engine Remote Desktop Stage

    private var desktopCanvas: some View {
        GeometryReader { geo in
            let containerSize = geo.size
            let effectiveZoom = min(4.0, max(1.0, session.zoomScale * pinchMagnification))
            let fittedRect = Self.aspectFitRect(content: session.remoteScreenSize, in: containerSize)

            let panOffset: CGSize = {
                guard effectiveZoom > 1.02 else { return .zero }
                let maxPanX = (fittedRect.width * (effectiveZoom - 1.0)) * 0.5
                let maxPanY = (fittedRect.height * (effectiveZoom - 1.0)) * 0.5
                let normOffsetX = 0.5 - session.cursorNormalized.x
                let normOffsetY = 0.5 - session.cursorNormalized.y
                return CGSize(
                    width: max(-maxPanX, min(maxPanX, normOffsetX * fittedRect.width * (effectiveZoom - 1.0))),
                    height: max(-maxPanY, min(maxPanY, normOffsetY * fittedRect.height * (effectiveZoom - 1.0)))
                )
            }()

            ZStack {
                if session.currentFrameImage != nil || session.activeHEVCURL != nil {
                    ZStack(alignment: .topLeading) {
                        // Base layer: LDF1 fallback frame (instant first frame while WebRTC negotiates, or 5G Relay active)
                        if let frame = session.currentFrameImage, !session.isHEVCPlaying {
                            Image(uiImage: frame)
                                .resizable()
                                .interpolation(.high)
                                .frame(width: fittedRect.width, height: fittedRect.height)
                        }

                        // Turbo layer: TailRemote 60-120fps Hardware WebRTC HEVC/H.264 stream
                        if let hevcURL = session.activeHEVCURL {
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
                            .opacity(session.isHEVCPlaying ? 1.0 : 0.01)
                        }

                        // Proportional vector cursor overlay (ONLY when LDF1/LDF2 fallback is active;
                        // hidden when TailRemote HEVC is playing because DXGI stream already contains the real OS cursor).
                        // Counter-scaled against pinch zoom so zooming to 2x-4x never bloats the pointer.
                        if !session.isHEVCPlaying {
                            let rawCursorH = fittedRect.height * (22.0 / max(480.0, session.remoteScreenSize.height))
                            let cursorH = min(12.5, max(8.5, rawCursorH)) / effectiveZoom
                            let cursorW = cursorH * 0.65
                            let strokeW = max(0.55, 0.9 / effectiveZoom)

                            RemoteCursorVectorShape()
                                .fill(Color.white)
                                .overlay(
                                    RemoteCursorVectorShape()
                                        .stroke(Color.black, lineWidth: strokeW)
                                )
                                .frame(width: cursorW, height: cursorH)
                                .shadow(color: Color.black.opacity(0.45), radius: max(0.8, 1.5 / effectiveZoom), x: 0.5, y: 1.0)
                                .offset(
                                    x: session.cursorNormalized.x * fittedRect.width,
                                    y: session.cursorNormalized.y * fittedRect.height
                                )
                                .allowsHitTesting(false)
                        }
                    }
                    .frame(width: fittedRect.width, height: fittedRect.height)
                    .scaleEffect(effectiveZoom)
                    .offset(panOffset)
                    .position(x: containerSize.width * 0.5, y: containerSize.height * 0.5)
                    .contentShape(Rectangle())
                    .gesture(directTouchAndZoomGesture(fittedRect: fittedRect, effectiveZoom: effectiveZoom, panOffset: panOffset, containerSize: containerSize))
                } else {
                    VStack(spacing: 10) {
                        ProgressView()
                            .tint(LapDuoTheme.amber)
                        Text("正在同步高刷远程桌面画面...")
                            .font(.system(size: 13, weight: .medium, design: .monospaced))
                            .foregroundStyle(LapDuoTheme.textSecondary)
                    }
                }
            }
        }
    }

    private func directTouchAndZoomGesture(
        fittedRect: CGRect,
        effectiveZoom: CGFloat,
        panOffset: CGSize,
        containerSize: CGSize
    ) -> some Gesture {
        let pinch = MagnificationGesture()
            .updating($pinchMagnification) { value, state, _ in
                state = value
            }
            .onEnded { value in
                session.zoomScale = min(4.0, max(1.0, session.zoomScale * value))
            }

        let directTap = SpatialTapGesture()
            .onEnded { event in
                guard session.pointerMode == .directTouch else { return }
                let center = CGPoint(x: containerSize.width * 0.5 + panOffset.width, y: containerSize.height * 0.5 + panOffset.height)
                let scaledW = fittedRect.width * effectiveZoom
                let scaledH = fittedRect.height * effectiveZoom
                guard scaledW > 1, scaledH > 1 else { return }

                let nx = (event.location.x - (center.x - scaledW * 0.5)) / scaledW
                let ny = (event.location.y - (center.y - scaledH * 0.5)) / scaledH
                if (0.0...1.0).contains(nx) && (0.0...1.0).contains(ny) {
                    TapticEngineManager.shared.trackpadPressDown()
                    session.sendDirectTouch(nx: Double(nx), ny: Double(ny), button: .left, action: .click)
                }
            }

        return SimultaneousGesture(pinch, directTap)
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
