import SwiftUI
import SwiftLoadCore
import AppKit
import AVFoundation
import PDFKit
import UniformTypeIdentifiers
#if canImport(QuickLookThumbnailing)
import QuickLookThumbnailing
#endif

enum FilePreviewImageLoader {
    private static let cache = NSCache<NSString, NSImage>()

    static func image(for url: URL?, fallbackName: String) async -> NSImage? {
        guard let url else { return icon(forTypeOf: fallbackName) }
        let key = NSString(string: url.path)
        if let cached = cache.object(forKey: key) { return cached }
        let specialized = await Task.detached(priority: .userInitiated) {
            loadSpecializedType(for: url)
        }.value
        if let specialized {
            cache.setObject(specialized, forKey: key)
            return specialized
        }
        if let quickLook = await quickLookImage(for: url) {
            cache.setObject(quickLook, forKey: key)
            return quickLook
        }
        let loaded = fallbackIcon(for: url)
        if let loaded { cache.setObject(loaded, forKey: key) }
        return loaded
    }

    private static func loadSpecializedType(for url: URL) -> NSImage? {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory), !isDirectory.boolValue else {
            return nil
        }

        let ext = url.pathExtension.lowercased()
        let type = UTType(filenameExtension: ext)
        if type?.conforms(to: .image) == true, let image = NSImage(contentsOf: url) {
            return image
        }
        if type?.conforms(to: .audiovisualContent) == true || type?.conforms(to: .movie) == true {
            let asset = AVAsset(url: url)
            let generator = AVAssetImageGenerator(asset: asset)
            generator.appliesPreferredTrackTransform = true
            generator.maximumSize = CGSize(width: 640, height: 640)
            if let cgImage = try? generator.copyCGImage(at: .zero, actualTime: nil) {
                return NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height))
            }
        }
        if type?.conforms(to: .pdf) == true,
           let page = PDFDocument(url: url)?.page(at: 0) {
            return page.thumbnail(of: NSSize(width: 480, height: 480), for: .cropBox)
        }
        return nil
    }

    private static func quickLookImage(for url: URL) async -> NSImage? {
        #if canImport(QuickLookThumbnailing)
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory), !isDirectory.boolValue else {
            return nil
        }
        let request = QLThumbnailGenerator.Request(
            fileAt: url,
            size: CGSize(width: 640, height: 640),
            scale: 2,
            representationTypes: [.thumbnail, .icon]
        )
        return await withCheckedContinuation { continuation in
            QLThumbnailGenerator.shared.generateBestRepresentation(for: request) { representation, _ in
                continuation.resume(returning: representation?.nsImage)
            }
        }
        #else
        return nil
        #endif
    }

    private static func fallbackIcon(for url: URL) -> NSImage? {
        var isDirectory: ObjCBool = false
        if FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) {
            return NSWorkspace.shared.icon(forFile: url.path)
        }
        return icon(forTypeOf: url.lastPathComponent)
    }

    static func icon(forTypeOf fileName: String) -> NSImage? {
        let ext = URL(fileURLWithPath: fileName).pathExtension
        guard !ext.isEmpty, let type = UTType(filenameExtension: ext) else { return nil }
        return NSWorkspace.shared.icon(for: type)
    }
}

struct FileTypeThumbnailView: View {
    let item: DownloadItem
    var size: CGFloat = 34
    @State private var image: NSImage?

    var body: some View {
        ZStack {
            if let image {
                Image(nsImage: image)
                    .resizable()
                    .scaledToFill()
            } else {
                Image(systemName: fallbackSymbol)
                    .font(.system(size: size * 0.48))
                    .foregroundStyle(.secondary)
            }
        }
        .frame(width: size, height: size)
        .background(.quaternary.opacity(0.55))
        .clipShape(RoundedRectangle(cornerRadius: size * 0.18, style: .continuous))
        .task(id: item.finalPath?.path ?? item.fileName) {
            image = await FilePreviewImageLoader.image(for: previewFileURL(for: item), fallbackName: item.fileName)
        }
    }

    private var fallbackSymbol: String {
        let ext = (item.fileName as NSString).pathExtension.lowercased()
        if ["mp4", "mkv", "avi", "mov", "webm", "m4v"].contains(ext) { return "film" }
        if ["mp3", "flac", "m4a", "aac", "wav", "ogg", "opus"].contains(ext) { return "music.note" }
        if ["zip", "rar", "7z", "tar", "gz", "xz", "bz2", "iso"].contains(ext) { return "archivebox" }
        if ["pdf"].contains(ext) { return "doc.richtext" }
        if ["doc", "docx", "xls", "xlsx", "ppt", "pptx", "txt", "rtf", "epub"].contains(ext) { return "doc.text" }
        if ["jpg", "jpeg", "png", "gif", "webp", "heic", "tiff", "bmp"].contains(ext) { return "photo" }
        return "arrow.down.doc"
    }
}

func previewFileURL(for item: DownloadItem) -> URL? {
    guard let finalPath = item.finalPath else { return nil }
    var isDirectory: ObjCBool = false
    guard FileManager.default.fileExists(atPath: finalPath.path, isDirectory: &isDirectory), isDirectory.boolValue else {
        return finalPath
    }
    if let contents = try? FileManager.default.contentsOfDirectory(at: finalPath, includingPropertiesForKeys: [.fileSizeKey], options: [.skipsHiddenFiles]) {
        let media = contents
            .filter {
                let ext = $0.pathExtension.lowercased()
                return ["mp4", "m4v", "mov", "mkv", "avi", "webm", "jpg", "jpeg", "png", "gif", "webp", "heic", "pdf"].contains(ext)
            }
            .sorted {
                let left = (try? $0.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
                let right = (try? $1.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
                return left > right
            }
        return media.first ?? contents.first
    }
    return finalPath
}

struct HashVerificationView: View {
    let item: DownloadItem
    @State private var isRunning = false
    @State private var digest: String?
    @State private var errorMessage: String?

    private var regularFileURL: URL? {
        guard let finalPath = item.finalPath else { return nil }
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: finalPath.path, isDirectory: &isDirectory), !isDirectory.boolValue else { return nil }
        return finalPath
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Button {
                    calculate()
                } label: {
                    if isRunning {
                        ProgressView()
                            .controlSize(.small)
                    } else {
                        Text(item.checksumSHA256 == nil ? "Посчитать SHA-256" : "Проверить SHA-256")
                    }
                }
                .controlSize(.small)
                .disabled(isRunning || regularFileURL == nil)

                if let digest {
                    Button {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(digest, forType: .string)
                    } label: {
                        Image(systemName: "doc.on.doc")
                    }
                    .controlSize(.small)
                    .help("Скопировать SHA-256")
                }
            }

            if let digest {
                Text(digest)
                    .font(.caption2.monospaced())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .textSelection(.enabled)
                if let expected = item.checksumSHA256?.lowercased(), !expected.isEmpty {
                    Label(
                        digest.lowercased() == expected ? "Контрольная сумма совпадает" : "Контрольная сумма НЕ совпадает",
                        systemImage: digest.lowercased() == expected ? "checkmark.seal.fill" : "xmark.seal.fill"
                    )
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(digest.lowercased() == expected ? .green : .red)
                }
            } else if let errorMessage {
                Text(errorMessage)
                    .font(.caption2)
                    .foregroundStyle(.red)
                    .lineLimit(2)
            } else if regularFileURL == nil {
                Text("SHA-256 доступен для одиночного файла после завершения.")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func calculate() {
        guard let fileURL = regularFileURL else { return }
        isRunning = true
        digest = nil
        errorMessage = nil
        Task {
            do {
                let calculated = try await Task.detached(priority: .utility) {
                    try URLHelpers.sha256(fileAt: fileURL)
                }.value
                await MainActor.run {
                    digest = calculated
                    isRunning = false
                }
            } catch {
                await MainActor.run {
                    errorMessage = error.localizedDescription
                    isRunning = false
                }
            }
        }
    }
}

struct FilePreviewView: View {
    @Environment(\.dismiss) private var dismiss
    let item: DownloadItem
    @State private var image: NSImage?

    private var previewURL: URL? { previewFileURL(for: item) }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack {
                Label(item.fileName, systemImage: "eye")
                    .font(.title2.weight(.semibold))
                    .lineLimit(1)
                Spacer()
                Text(item.status.displayName)
                    .foregroundStyle(.secondary)
                Button {
                    dismiss()
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.title3)
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .keyboardShortcut(.cancelAction)
                .help("Закрыть")
            }

            if let previewURL {
                HStack(alignment: .top, spacing: 20) {
                    ZStack {
                        if let image {
                            Image(nsImage: image)
                                .resizable()
                                .scaledToFit()
                        } else {
                            ProgressView()
                        }
                    }
                    .frame(width: 300, height: 240)
                    .background(.black.opacity(0.06))
                    .clipShape(RoundedRectangle(cornerRadius: 12))

                    VStack(alignment: .leading, spacing: 8) {
                        info("Тип", typeDescription(for: previewURL))
                        info("Размер", ByteFormat.string(URLHelpers.recursiveFileSize(at: previewURL)))
                        if let dates = try? previewURL.resourceValues(forKeys: [.creationDateKey, .contentModificationDateKey]) {
                            if let created = dates.creationDate {
                                info("Создан", DateFormat.short(created))
                            }
                            if let modified = dates.contentModificationDate {
                                info("Изменён", DateFormat.short(modified))
                            }
                        }
                        info("Скачано", ByteFormat.string(item.downloadedBytes))
                        info("Скорость", ByteFormat.speed(item.speedBytesPerSecond))
                        info("Путь", previewURL.path)
                        if let checksum = item.checksumSHA256 {
                            info("SHA-256 ожидается", checksum)
                        }
                        HashVerificationView(item: item)
                            .padding(.top, 2)
                        HStack(spacing: 10) {
                            Button("Открыть") { NSWorkspace.shared.open(previewURL) }
                                .buttonStyle(.borderedProminent)
                            Button("Показать в Finder") { NSWorkspace.shared.activateFileViewerSelecting([previewURL]) }
                            Button("Копировать путь") {
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.setString(previewURL.path, forType: .string)
                            }
                        }
                        .padding(.top, 8)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            } else {
                ContentUnavailableView {
                    Label("Файл ещё не готов", systemImage: "clock")
                } description: {
                    Text("Превью появится после создания итогового файла или каталога.")
                }
                .frame(maxWidth: .infinity, minHeight: 240)
            }
        }
        .padding(22)
        .frame(minWidth: 720, minHeight: 360)
        .task(id: previewURL?.path) {
            image = await FilePreviewImageLoader.image(for: previewURL, fallbackName: item.fileName)
        }
        .onExitCommand {
            dismiss()
        }
    }

    private func info(_ label: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(label + ":")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                .frame(width: 122, alignment: .leading)
            Text(value)
                .font(.callout)
                .textSelection(.enabled)
                .lineLimit(2)
        }
    }

    private func typeDescription(for url: URL) -> String {
        let ext = url.pathExtension.lowercased()
        if let type = UTType(filenameExtension: ext) {
            return type.localizedDescription ?? ext.uppercased()
        }
        return ext.isEmpty ? "Файл/каталог" : ext.uppercased()
    }
}
