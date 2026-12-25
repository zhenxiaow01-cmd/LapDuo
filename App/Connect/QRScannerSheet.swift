import AVFoundation
import LapDuoCore
import SwiftUI
import UIKit

/// Native camera QR scanner for 1-second pairing with the Windows `lapduo_host.py` dashboard QR code.
struct QRScannerSheet: View {
    var onScanned: (HostPairingPayload) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var manualLink = ""
    @State private var errorHint: String?

    var body: some View {
        NavigationStack {
            ZStack {
                LapDuoTheme.canvasBg.ignoresSafeArea()

                VStack(spacing: 16) {
                    ZStack {
                        QRCameraPreviewRepresentable { raw in
                            if let parsed = HostPairingPayload.parse(qrString: raw) {
                                TapticEngineManager.shared.aiMacroFire()
                                onScanned(parsed)
                                dismiss()
                            }
                        }
                        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))

                        RoundedRectangle(cornerRadius: 18, style: .continuous)
                            .strokeBorder(LapDuoTheme.amber.opacity(0.85), lineWidth: 2)

                        VStack {
                            Spacer()
                            Text("对准电脑端 LapDuo Host 窗口上的配对二维码")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(Color.white)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 6)
                                .background(Capsule().fill(Color.black.opacity(0.68)))
                                .padding(.bottom, 14)
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .frame(height: 300)

                    VStack(alignment: .leading, spacing: 8) {
                        Text("或粘贴配对链接 (lapduo://pair?...)")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(LapDuoTheme.textSecondary)

                        HStack(spacing: 8) {
                            TextField("lapduo://pair?host=192.168.1.8&port=9480&pin=...", text: $manualLink)
                                .font(.system(size: 12.5, design: .monospaced))
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                                .padding(.horizontal, 10)
                                .frame(height: 38)
                                .background(
                                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                                        .fill(LapDuoTheme.surface)
                                )

                            Button {
                                if let clip = UIPasteboard.general.string {
                                    manualLink = clip
                                }
                                if let payload = HostPairingPayload.parse(qrString: manualLink) {
                                    TapticEngineManager.shared.aiMacroFire()
                                    onScanned(payload)
                                    dismiss()
                                } else {
                                    errorHint = "未识别到有效的 lapduo:// 配对链接"
                                }
                            } label: {
                                Text("解析连接")
                                    .font(.system(size: 12.5, weight: .bold))
                                    .foregroundStyle(Color.black)
                                    .padding(.horizontal, 12)
                                    .frame(height: 38)
                                    .background(
                                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                                            .fill(LapDuoTheme.amber)
                                    )
                            }
                            .buttonStyle(.plain)
                        }

                        if let err = errorHint {
                            Text(err)
                                .font(.system(size: 12))
                                .foregroundStyle(LapDuoTheme.crimson)
                        }
                    }

                    Spacer()
                }
                .padding(18)
            }
            .navigationTitle("扫码秒连 Windows 被控端")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("关闭") { dismiss() }
                        .foregroundStyle(LapDuoTheme.amber)
                }
            }
        }
        .preferredColorScheme(.dark)
    }
}

private struct QRCameraPreviewRepresentable: UIViewControllerRepresentable {
    var onCodeFound: (String) -> Void

    func makeUIViewController(context: Context) -> QRCameraViewController {
        let vc = QRCameraViewController()
        vc.onCodeFound = onCodeFound
        return vc
    }

    func updateUIViewController(_ uiViewController: QRCameraViewController, context: Context) {
        uiViewController.onCodeFound = onCodeFound
    }
}

private final class QRCameraViewController: UIViewController, AVCaptureMetadataOutputObjectsDelegate {
    var onCodeFound: ((String) -> Void)?
    private let captureSession = AVCaptureSession()
    private var previewLayer: AVCaptureVideoPreviewLayer?
    private var didEmit = false

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = UIColor(red: 0.06, green: 0.07, blue: 0.09, alpha: 1)

        guard let videoDevice = AVCaptureDevice.default(for: .video),
              let videoInput = try? AVCaptureDeviceInput(device: videoDevice),
              captureSession.canAddInput(videoInput) else {
            return
        }
        captureSession.addInput(videoInput)

        let metadataOutput = AVCaptureMetadataOutput()
        guard captureSession.canAddOutput(metadataOutput) else { return }
        captureSession.addOutput(metadataOutput)
        metadataOutput.setMetadataObjectsDelegate(self, queue: .main)
        if metadataOutput.availableMetadataObjectTypes.contains(.qr) {
            metadataOutput.metadataObjectTypes = [.qr]
        }

        let layer = AVCaptureVideoPreviewLayer(session: captureSession)
        layer.videoGravity = .resizeAspectFill
        layer.frame = view.layer.bounds
        view.layer.addSublayer(layer)
        previewLayer = layer

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            self?.captureSession.startRunning()
        }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        previewLayer?.frame = view.bounds
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        if captureSession.isRunning {
            DispatchQueue.global(qos: .background).async { [weak self] in
                self?.captureSession.stopRunning()
            }
        }
    }

    func metadataOutput(_ output: AVCaptureMetadataOutput, didOutput metadataObjects: [AVMetadataObject], from connection: AVCaptureConnection) {
        guard !didEmit,
              let readable = metadataObjects.first as? AVMetadataMachineReadableCodeObject,
              let stringValue = readable.stringValue else {
            return
        }
        didEmit = true
        onCodeFound?(stringValue)
    }
}
