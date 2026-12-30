import LapDuoCore
import PhotosUI
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// AirDrop-Style File / Photo Transfer & Bidirectional Clipboard Sheet (`LapDuo 3.0`):
/// - Pick one or more Photos from iPhone Photos -> compresses smartly -> sends directly to Windows `LapDuo_Inbox`
///   and automatically puts the image onto the Windows clipboard (`Ctrl+V` ready in WeChat / Chrome!).
/// - Pick PDF / Excel / Word / ZIP from iOS Files -> sends directly to Windows & puts `CF_HDROP` on clipboard.
/// - Push iPhone clipboard (text or image) -> Windows, or Pull Windows clipboard (text or screenshot!) -> iPhone.
struct QuickTransferSheet: View {
    @ObservedObject var session: RemoteSessionClient
    @ObservedObject var settings: LapDuoSettingsStore
    @Environment(\.dismiss) private var dismiss

    @State private var selectedPhotoItems: [PhotosPickerItem] = []
    @State private var showFileImporter = false
    @State private var autoWriteWindowsClipboard = true
    @State private var localNotice: String?

    var body: some View {
        NavigationStack {
            ZStack {
                LapDuoTheme.canvasBg.ignoresSafeArea()

                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        // 1. Live Transfer Progress Banner
                        if let label = session.activeTransferLabel {
                            VStack(alignment: .leading, spacing: 8) {
                                HStack {
                                    Image(systemName: "arrow.up.circle.fill")
                                        .foregroundStyle(LapDuoTheme.emerald)
                                    Text(label)
                                        .font(.system(size: 13, weight: .semibold))
                                        .foregroundStyle(LapDuoTheme.textPrimary)
                                        .lineLimit(1)
                                    Spacer()
                                    Text("\(Int((session.activeTransferProgress * 100).rounded()))%")
                                        .font(.system(size: 12, weight: .bold, design: .monospaced))
                                        .foregroundStyle(LapDuoTheme.emerald)
                                }
                                ProgressView(value: session.activeTransferProgress)
                                    .tint(LapDuoTheme.emerald)
                            }
                            .padding(14)
                            .background(
                                RoundedRectangle(cornerRadius: 14, style: .continuous)
                                    .fill(LapDuoTheme.surface)
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                                            .strokeBorder(LapDuoTheme.emerald.opacity(0.45), lineWidth: 1)
                                    )
                            )
                        }

                        if let notice = localNotice {
                            HStack(spacing: 8) {
                                Image(systemName: "checkmark.circle.fill")
                                    .foregroundStyle(LapDuoTheme.emerald)
                                Text(notice)
                                    .font(.system(size: 12.5, weight: .medium))
                                    .foregroundStyle(LapDuoTheme.textPrimary)
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 9)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .fill(LapDuoTheme.emerald.opacity(0.14))
                            )
                        }

                        // 2. Send to Windows PC (Photos + Files)
                        Text("隔空直传到电脑（传完直接 Ctrl+V 粘贴）")
                            .font(.system(size: 12, weight: .bold))
                            .foregroundStyle(LapDuoTheme.textSecondary)

                        HStack(spacing: 10) {
                            PhotosPicker(
                                selection: $selectedPhotoItems,
                                maxSelectionCount: 5,
                                matching: .images
                            ) {
                                transferTile(
                                    icon: "photo.on.rectangle.angled",
                                    title: "发手机相册图片",
                                    subtitle: "自动写入电脑剪贴板",
                                    accent: LapDuoTheme.emerald
                                )
                            }
                            .buttonStyle(.plain)

                            Button {
                                TapticEngineManager.shared.mechKeyPress(isModifier: false)
                                showFileImporter = true
                            } label: {
                                transferTile(
                                    icon: "doc.badge.arrow.up.fill",
                                    title: "发文档 / PDF",
                                    subtitle: "存入桌面 LapDuo_Inbox",
                                    accent: LapDuoTheme.cyan
                                )
                            }
                            .buttonStyle(.plain)
                        }

                        Toggle(isOn: $autoWriteWindowsClipboard) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("收到后自动写入 Windows 剪贴板")
                                    .font(.system(size: 13.5, weight: .semibold))
                                    .foregroundStyle(LapDuoTheme.textPrimary)
                                Text("开启后在电脑微信/浏览器里直接按 Ctrl+V 即可发出")
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(LapDuoTheme.textSecondary)
                            }
                        }
                        .tint(LapDuoTheme.emerald)
                        .padding(12)
                        .background(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .fill(LapDuoTheme.surface)
                        )

                        // 3. Bidirectional Clipboard Sync
                        Text("手机 ↔ 电脑 双向剪贴板")
                            .font(.system(size: 12, weight: .bold))
                            .foregroundStyle(LapDuoTheme.textSecondary)
                            .padding(.top, 4)

                        HStack(spacing: 10) {
                            Button {
                                TapticEngineManager.shared.mechKeyPress(isModifier: false)
                                sendPhoneClipboard()
                            } label: {
                                HStack(spacing: 6) {
                                    Image(systemName: "arrow.up.doc.on.clipboard")
                                        .font(.system(size: 13, weight: .semibold))
                                    Text("推手机剪贴板 → 电脑")
                                        .font(.system(size: 12.5, weight: .semibold))
                                }
                                .foregroundStyle(Color.black)
                                .frame(maxWidth: .infinity)
                                .frame(height: 42)
                                .background(
                                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                                        .fill(LapDuoTheme.emerald)
                                )
                            }
                            .buttonStyle(.plain)

                            Button {
                                TapticEngineManager.shared.mechKeyPress(isModifier: false)
                                session.pullClipboardFromHost()
                                localNotice = "正在拉取电脑剪贴板（文字/截图）..."
                            } label: {
                                HStack(spacing: 6) {
                                    Image(systemName: "arrow.down.doc.on.clipboard")
                                        .font(.system(size: 13, weight: .semibold))
                                    Text("拉电脑剪贴板 → 手机")
                                        .font(.system(size: 12.5, weight: .semibold))
                                }
                                .foregroundStyle(LapDuoTheme.textPrimary)
                                .frame(maxWidth: .infinity)
                                .frame(height: 42)
                                .background(
                                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                                        .fill(LapDuoTheme.surfaceElevated)
                                        .overlay(
                                            RoundedRectangle(cornerRadius: 11, style: .continuous)
                                                .strokeBorder(LapDuoTheme.borderSubtle, lineWidth: 1)
                                        )
                                )
                            }
                            .buttonStyle(.plain)
                        }

                        Toggle(isOn: $settings.autoSyncClipboardOnForeground) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("切回 App 自动同步手机剪贴板")
                                    .font(.system(size: 13.5, weight: .semibold))
                                    .foregroundStyle(LapDuoTheme.textPrimary)
                                Text("在手机复制话术/单号后切回 LapDuo 自动写入电脑")
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(LapDuoTheme.textSecondary)
                            }
                        }
                        .tint(LapDuoTheme.emerald)
                        .padding(12)
                        .background(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .fill(LapDuoTheme.surface)
                        )

                        // 4. Preview of Pulled PC Clipboard Screenshot (if any)
                        if let pulledImg = session.pulledClipboardImage {
                            VStack(alignment: .leading, spacing: 8) {
                                HStack {
                                    Text("已拉取的电脑剪贴板截图（已写入 iPhone 剪贴板）")
                                        .font(.system(size: 12, weight: .semibold))
                                        .foregroundStyle(LapDuoTheme.emerald)
                                    Spacer()
                                    Button("清除") {
                                        session.pulledClipboardImage = nil
                                    }
                                    .font(.system(size: 11.5, weight: .semibold))
                                    .foregroundStyle(LapDuoTheme.textSecondary)
                                }
                                Image(uiImage: pulledImg)
                                    .resizable()
                                    .aspectRatio(contentMode: .fit)
                                    .frame(maxHeight: 210)
                                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                                    .frame(maxWidth: .infinity)
                            }
                            .padding(12)
                            .background(
                                RoundedRectangle(cornerRadius: 12, style: .continuous)
                                    .fill(LapDuoTheme.surface)
                            )
                        }

                        if !session.lastCompletedTransferNote.isEmpty {
                            Text("最近传输：\(session.lastCompletedTransferNote)")
                                .font(.system(size: 11.5, design: .monospaced))
                                .foregroundStyle(LapDuoTheme.textMuted)
                                .padding(.top, 2)
                        }
                    }
                    .padding(16)
                }
            }
            .navigationTitle("隔空传图 / 文件与剪贴板")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") { dismiss() }
                        .foregroundStyle(LapDuoTheme.emerald)
                }
            }
        }
        .preferredColorScheme(.dark)
        .onChange(of: selectedPhotoItems) { _, items in
            guard !items.isEmpty else { return }
            let picked = items
            selectedPhotoItems = []
            Task { @MainActor in
                await uploadSelectedPhotos(picked)
            }
        }
        .fileImporter(
            isPresented: $showFileImporter,
            allowedContentTypes: [.item],
            allowsMultipleSelection: false
        ) { result in
            switch result {
            case .success(let urls):
                guard let url = urls.first else { return }
                uploadSelectedFile(url: url)
            case .failure(let err):
                localNotice = "文件选择取消或失败：\(err.localizedDescription)"
            }
        }
    }

    private func transferTile(icon: String, title: String, subtitle: String, accent: Color) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            ZStack {
                Circle()
                    .fill(accent.opacity(0.18))
                    .frame(width: 36, height: 36)
                Image(systemName: icon)
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(accent)
            }
            Text(title)
                .font(.system(size: 14, weight: .bold))
                .foregroundStyle(LapDuoTheme.textPrimary)
            Text(subtitle)
                .font(.system(size: 11.5))
                .foregroundStyle(LapDuoTheme.textSecondary)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(LapDuoTheme.surface)
                .overlay(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .strokeBorder(accent.opacity(0.32), lineWidth: 1)
                )
        )
    }

    private func sendPhoneClipboard() {
        if let img = UIPasteboard.general.image, let jpeg = Self.prepareTransferJPEG(from: img) {
            let name = "clipboard_\(Int(Date().timeIntervalSince1970)).jpg"
            localNotice = "正在传输手机剪贴板图片..."
            session.sendFileData(
                fileName: name,
                mimeType: "image/jpeg",
                data: jpeg,
                autoClipboard: autoWriteWindowsClipboard
            )
            return
        }
        if let text = UIPasteboard.general.string, !text.isEmpty {
            session.pushLocalClipboardToHost()
            localNotice = "已将手机文本剪贴板写入电脑"
            return
        }
        localNotice = "手机剪贴板当前为空"
    }

    private func uploadSelectedPhotos(_ items: [PhotosPickerItem]) async {
        for (idx, item) in items.enumerated() {
            guard let raw = try? await item.loadTransferable(type: Data.self) else { continue }
            let uploadData: Data
            let fileName: String
            let mime: String
            if let uiImg = UIImage(data: raw), let optimized = Self.prepareTransferJPEG(from: uiImg) {
                uploadData = optimized
                fileName = "photo_\(Int(Date().timeIntervalSince1970))_\(idx + 1).jpg"
                mime = "image/jpeg"
            } else {
                uploadData = raw
                fileName = "photo_\(Int(Date().timeIntervalSince1970))_\(idx + 1).png"
                mime = "image/png"
            }
            localNotice = "正在发送第 \(idx + 1)/\(items.count) 张图片..."
            await session.sendFileDataAsync(
                fileName: fileName,
                mimeType: mime,
                data: uploadData,
                autoClipboard: autoWriteWindowsClipboard
            )
        }
        localNotice = "图片已全部发送至电脑（Ctrl+V 可直接粘贴）"
    }

    private func uploadSelectedFile(url: URL) {
        let accessed = url.startAccessingSecurityScopedResource()
        defer {
            if accessed { url.stopAccessingSecurityScopedResource() }
        }
        do {
            let data = try Data(contentsOf: url)
            if data.count > 24 * 1024 * 1024 {
                localNotice = "文件超过 24MB 限制，请压缩后传输"
                return
            }
            let mime = UTType(filenameExtension: url.pathExtension)?.preferredMIMEType ?? "application/octet-stream"
            localNotice = "正在发送 \(url.lastPathComponent)..."
            session.sendFileData(
                fileName: url.lastPathComponent,
                mimeType: mime,
                data: data,
                autoClipboard: autoWriteWindowsClipboard
            )
        } catch {
            localNotice = "读取文件失败：\(error.localizedDescription)"
        }
    }

    private static func prepareTransferJPEG(from image: UIImage) -> Data? {
        let maxSide: CGFloat = 2048
        let size = image.size
        let longest = max(size.width, size.height)
        if longest <= maxSide {
            return image.jpegData(compressionQuality: 0.88)
        }
        let scale = maxSide / longest
        let target = CGSize(width: floor(size.width * scale), height: floor(size.height * scale))
        let renderer = UIGraphicsImageRenderer(size: target)
        let resized = renderer.image { _ in
            image.draw(in: CGRect(origin: .zero, size: target))
        }
        return resized.jpegData(compressionQuality: 0.86)
    }
}
