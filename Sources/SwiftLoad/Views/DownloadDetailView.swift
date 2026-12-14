import SwiftUI
import SwiftLoadCore
import AppKit

struct DownloadDetailView: View {
    @EnvironmentObject private var manager: DownloadManager
    let item: DownloadItem
    var onStream: (() -> Void)? = nil
    var onPreview: (() -> Void)? = nil
    var onRefreshLink: (() -> Void)? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            header
            TabView {
                overviewTab
                    .tabItem { Label("Обзор", systemImage: "info.circle") }
                SegmentMapDetailView(item: item)
                    .tabItem { Label("Карта", systemImage: "square.grid.3x3.fill") }
                TorrentFilesDetailView(item: item)
                    .tabItem { Label("Файлы", systemImage: "folder") }
                ExternalLogDetailView(item: item)
                    .tabItem { Label("Лог", systemImage: "terminal") }
            }
        }
        .padding(.vertical, 8)
    }

    private var header: some View {
        ViewThatFits {
            HStack(spacing: 10) {
                headerTitle
                Spacer()
                actionButtons
            }
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 10) {
                    headerTitle
                    Spacer()
                }
                HStack(spacing: 10) {
                    Spacer()
                    actionButtons
                }
            }
        }
    }

    private var headerTitle: some View {
        HStack(spacing: 10) {
            Text("Детали загрузки")
                .font(.headline)
            Text(item.fileName)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
                .layoutPriority(-1)
        }
    }

    @ViewBuilder
    private var actionButtons: some View {
        if let onPreview {
            Button("Превью", action: onPreview)
                .controlSize(.small)
        }
        if let onRefreshLink, canRefreshLink {
            Button("Ссылка", action: onRefreshLink)
                .controlSize(.small)
                .help("Заменить или обновить ссылку, сохранив докачку при совпадении размера")
        }
        if manager.canStream(item), let onStream {
            Button("Смотреть", action: onStream)
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
        }
        if let path = item.finalPath {
            Button {
                NSWorkspace.shared.activateFileViewerSelecting([path])
            } label: {
                Image(systemName: "finder")
            }
            .controlSize(.small)
            .help("Показать в Finder")
        }
    }

    private var overviewTab: some View {
        HStack(alignment: .top, spacing: 18) {
            FileTypeThumbnailView(item: item, size: 62)
                .padding(.top, 4)

            VStack(alignment: .leading, spacing: 7) {
                Grid(horizontalSpacing: 18, verticalSpacing: 5) {
                    GridRow {
                        detailCell("Статус", item.status.displayName)
                        detailCell("Размер", ByteFormat.string(item.totalBytes))
                        detailCell("Скачано", ByteFormat.string(item.downloadedBytes))
                        detailCell("Прогресс", ByteFormat.percent(item.progress))
                    }
                    GridRow {
                        detailCell("Приоритет", item.priority.displayName)
                        detailCell("Категория", item.category)
                        detailCell("Лимит", item.speedLimitBytesPerSecond.map { ByteFormat.speed(Double($0)) } ?? "Общий")
                        detailCell("Пиры", item.externalPeerCount.map(String.init) ?? "—")
                    }
                    GridRow {
                        detailCell("Создана", DateFormat.short(item.createdAt))
                        detailCell("Обновлена", DateFormat.short(item.updatedAt))
                        if item.status.isActive || item.speedBytesPerSecond > 0 {
                            detailCell("Скорость", ByteFormat.speed(item.speedBytesPerSecond))
                        }
                        if item.status.isActive {
                            detailCell("ETA", ByteFormat.duration(item.etaSeconds))
                        }
                    }
                }

                detailLine("URL", item.url.absoluteString)
                detailLine("Папка", item.destinationDirectory.path)
                if let finalPath = item.finalPath {
                    detailLine("Итог", finalPath.path)
                }
                if let contentType = item.contentType {
                    detailLine("MIME", contentType)
                }
                if let checksum = item.checksumSHA256 {
                    detailLine("SHA-256", checksum)
                }
                if let error = item.errorMessage, item.status == .failed {
                    Label(error, systemImage: "exclamationmark.triangle")
                        .font(.caption)
                        .foregroundStyle(.red)
                        .lineLimit(2)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            VStack(alignment: .leading, spacing: 6) {
                Text("Скорость")
                    .font(.caption.weight(.semibold))
                SpeedGraphView(samples: manager.speedHistories[item.id] ?? [], height: 58)
                Text("Частей: \(item.segments.count), сегментный размер/карта во вкладке «Карта»")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if item.finalPath != nil {
                    Divider()
                    HashVerificationView(item: item)
                }
            }
            .frame(width: 245)
        }
        .padding(.horizontal, 8)
        .padding(.top, 4)
    }

    private var canRefreshLink: Bool {
        guard item.status.canStart || item.status == .canceled else { return false }
        return ["http", "https"].contains(item.url.scheme?.lowercased() ?? "")
    }

    private func detailCell(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(label.uppercased())
                .font(.system(size: 8, weight: .bold))
                .foregroundStyle(.tertiary)
            Text(value)
                .font(.caption.weight(.medium))
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func detailLine(_ label: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(label + ":")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                .frame(width: 48, alignment: .leading)
            Text(value)
                .font(.caption)
                .lineLimit(1)
                .truncationMode(.middle)
                .textSelection(.enabled)
        }
    }
}

struct RefreshLinkView: View {
    @EnvironmentObject private var manager: DownloadManager
    @Environment(\.dismiss) private var dismiss
    let item: DownloadItem

    @State private var urlText = ""
    @State private var isWorking = false
    @State private var errorMessage: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Обновить ссылку")
                    .font(.headline)
                Text(item.fileName)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(item.url.absoluteString)
                    .font(.caption.monospaced())
                    .foregroundStyle(.tertiary)
                    .lineLimit(2)
                    .truncationMode(.middle)
                    .textSelection(.enabled)
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("Новая ссылка на тот же файл")
                    .font(.caption.weight(.semibold))
                TextField("https://…", text: $urlText)
                    .textFieldStyle(.roundedBorder)
                    .font(.body.monospaced())
                Text("Если размер совпадает и сервер поддерживает Range, уже скачанные части сохранятся. При другом размере загрузка начнётся заново.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if let errorMessage {
                Label(errorMessage, systemImage: "exclamationmark.triangle")
                    .font(.caption)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack {
                Button("Вставить") {
                    if let text = NSPasteboard.general.string(forType: .string),
                       let url = ClipboardURLParser.downloadableURLs(in: text).first {
                        urlText = url
                    }
                }
                .disabled(isWorking)
                Spacer()
                Button("Отмена") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Обновить") { replaceURL() }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                    .disabled(isWorking || !isValid)
            }
        }
        .padding(18)
        .frame(width: 560)
        .onAppear {
            if let text = NSPasteboard.general.string(forType: .string),
               let url = ClipboardURLParser.downloadableURLs(in: text).first {
                urlText = url
            }
        }
    }

    private var isValid: Bool {
        let scheme = URL(string: urlText.trimmingCharacters(in: .whitespacesAndNewlines))?.scheme?.lowercased() ?? ""
        return URLHelpers.isDownloadableURL(urlText) && ["http", "https"].contains(scheme)
    }

    private func replaceURL() {
        isWorking = true
        errorMessage = nil
        Task {
            do {
                try await manager.replaceDownloadURL(id: item.id, urlString: urlText)
                await MainActor.run {
                    isWorking = false
                    dismiss()
                }
            } catch {
                await MainActor.run {
                    isWorking = false
                    errorMessage = error.localizedDescription
                }
            }
        }
    }
}

struct SegmentMapDetailView: View {
    @EnvironmentObject private var manager: DownloadManager
    let item: DownloadItem
    @State private var selectedSegmentIndex: Int?
    @State private var selectedPieceIndex: Int?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Карта скачивания")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                Text("\(completedBytes) / \(ByteFormat.string(item.totalBytes))")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 8)

            if item.segments.isEmpty {
                externalProgressMap
                if let pieceMap = manager.torrentPieceMaps[item.id], !pieceMap.isEmpty {
                    PieceMapView(pieces: pieceMap, selectedIndex: $selectedPieceIndex)
                        .frame(height: 34)
                        .padding(.horizontal, 8)
                    Text("Карта pieces torrent: \(Int((pieceMap.reduce(0, +) / Double(pieceMap.count)) * 100))% verified, \(pieceMap.count) усреднённых блоков")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 8)
                    if let selectedPieceIndex, pieceMap.indices.contains(selectedPieceIndex) {
                        Text("Выбран блок #\(selectedPieceIndex + 1): \(ByteFormat.percent(pieceMap[selectedPieceIndex])) verified")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.blue)
                            .padding(.horizontal, 8)
                    }
                }
                Text(itemUsesExternalDownloader ? "Для torrent/video/FTP показывается агрегированный прогресс; файловая карта во вкладке «Файлы»." : "Сегментная карта появится после анализа HTTP-файла.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 8)
            } else {
                SegmentMapView(segments: item.segments, selectedIndex: $selectedSegmentIndex)
                    .frame(height: 26)
                    .padding(.horizontal, 8)
                legend
                if let selectedSegmentIndex,
                   let segment = item.segments.first(where: { $0.index == selectedSegmentIndex }) {
                    segmentRow(segment)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(Color.blue.opacity(0.08), in: RoundedRectangle(cornerRadius: 7))
                        .padding(.horizontal, 8)
                }
                ScrollView {
                    LazyVStack(spacing: 4) {
                        ForEach(item.segments, id: \.index) { segment in
                            segmentRow(segment)
                        }
                    }
                    .padding(.horizontal, 8)
                }
            }
        }
        .padding(.top, 4)
    }

    private var itemUsesExternalDownloader: Bool {
        item.url.scheme?.lowercased() == "magnet" || item.url.pathExtension.lowercased() == "torrent" || item.url.scheme?.lowercased() == "ftp" || item.externalDownloadKind == .video || VideoPageDetector.isVideoPage(item.url, additionalDomains: manager.settings.additionalVideoDomains)
    }

    private var completedBytes: String {
        ByteFormat.string(item.downloadedBytes)
    }

    private var externalProgressMap: some View {
        GeometryReader { geometry in
            ZStack(alignment: .leading) {
                RoundedRectangle(cornerRadius: 5)
                    .fill(Color.gray.opacity(0.22))
                RoundedRectangle(cornerRadius: 5)
                    .fill(item.status == .completed ? Color.green : Color.blue)
                    .frame(width: geometry.size.width * item.progress)
            }
        }
        .frame(height: 26)
        .padding(.horizontal, 8)
    }

    private var legend: some View {
        HStack(spacing: 14) {
            legendItem(color: .green, label: "завершено")
            legendItem(color: .blue, label: "качается/частично")
            legendItem(color: .gray.opacity(0.35), label: "не скачано")
        }
        .font(.caption2)
        .foregroundStyle(.secondary)
        .padding(.horizontal, 8)
    }

    private func legendItem(color: Color, label: String) -> some View {
        HStack(spacing: 4) {
            RoundedRectangle(cornerRadius: 2)
                .fill(color)
                .frame(width: 14, height: 8)
            Text(label)
        }
    }

    private func segmentRow(_ segment: SegmentProgress) -> some View {
        HStack(spacing: 8) {
            Text("#\(segment.index + 1)")
                .font(.caption.monospacedDigit().weight(.semibold))
                .frame(width: 34, alignment: .leading)
            ProgressView(value: segment.progress)
                .tint(segment.isComplete ? .green : .blue)
            Text(ByteFormat.percent(segment.progress))
                .font(.caption.monospacedDigit())
                .frame(width: 48, alignment: .trailing)
            Text("\(ByteFormat.string(segment.downloaded)) / \(ByteFormat.string(segment.end - segment.start))")
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
                .frame(width: 142, alignment: .trailing)
            Text(segment.fileName)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
        }
    }
}

struct PieceMapView: View {
    let pieces: [Double]
    @Binding var selectedIndex: Int?

    var body: some View {
        HStack(spacing: 1) {
            ForEach(Array(pieces.enumerated()), id: \.offset) { index, progress in
                GeometryReader { geometry in
                    ZStack(alignment: .leading) {
                        Rectangle()
                            .fill(Color.gray.opacity(0.22))
                        Rectangle()
                            .fill(progress >= 1 ? Color.green : Color.blue)
                            .frame(width: geometry.size.width * min(1, max(0, progress)))
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 1.5))
                .overlay {
                    if selectedIndex == index {
                        RoundedRectangle(cornerRadius: 1.5)
                            .stroke(Color.white, lineWidth: 1.2)
                            .shadow(color: .black.opacity(0.3), radius: 1)
                    }
                }
                .contentShape(Rectangle())
                .onTapGesture {
                    selectedIndex = selectedIndex == index ? nil : index
                }
                .help("Блок #\(index + 1): \(ByteFormat.percent(progress)) verified. Нажмите для деталей.")
            }
        }
    }
}

struct SegmentMapView: View {
    let segments: [SegmentProgress]
    @Binding var selectedIndex: Int?

    var body: some View {
        HStack(spacing: 1) {
            ForEach(segments, id: \.index) { segment in
                GeometryReader { geometry in
                    ZStack(alignment: .leading) {
                        Rectangle()
                            .fill(Color.gray.opacity(0.22))
                        Rectangle()
                            .fill(segment.isComplete ? Color.green : Color.blue)
                            .frame(width: geometry.size.width * segment.progress)
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 2))
                .overlay {
                    if selectedIndex == segment.index {
                        RoundedRectangle(cornerRadius: 2)
                            .stroke(Color.white, lineWidth: 1.3)
                            .shadow(color: .black.opacity(0.3), radius: 1)
                    }
                }
                .contentShape(Rectangle())
                .onTapGesture {
                    selectedIndex = selectedIndex == segment.index ? nil : segment.index
                }
                .help("Сегмент #\(segment.index + 1): \(ByteFormat.percent(segment.progress)), \(ByteFormat.string(segment.downloaded)) / \(ByteFormat.string(segment.end - segment.start)). Нажмите для деталей.")
            }
        }
    }
}

private struct DisplayTorrentFile: Identifiable {
    let id: Int
    let path: String
    let size: Int64
    let downloaded: Int64
    let selected: Bool

    var progress: Double {
        guard size > 0 else { return 0 }
        return min(1, Double(downloaded) / Double(size))
    }
}

struct TorrentFilesDetailView: View {
    @EnvironmentObject private var manager: DownloadManager
    let item: DownloadItem

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Файлы загрузки")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                Text(summary)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 8)

            if isTorrent {
                Text(item.status.isActive ? "Выбор файлов можно менять после паузы; активная загрузка не перестраивается." : "Нажимайте на кружок, чтобы включить или исключить файл до старта/на паузе.")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 8)
            }

            if files.isEmpty {
                ContentUnavailableView {
                    Label("Нет файловой структуры", systemImage: "doc.questionmark")
                } description: {
                    Text("Для magnet-ссылок файлы появятся после получения metadata; для обычных HTTP-загрузок показывается итоговый файл.")
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 4) {
                        ForEach(files) { file in
                            fileRow(file)
                        }
                    }
                    .padding(.horizontal, 8)
                }
            }
        }
        .padding(.top, 4)
    }

    private var files: [DisplayTorrentFile] {
        let runtime = manager.torrentFileProgress[item.id] ?? []
        if !runtime.isEmpty {
            return runtime.map { progress in
                DisplayTorrentFile(
                    id: progress.index,
                    path: progress.path ?? metadata?.files[safe: progress.index]?.path ?? "Файл \(progress.index + 1)",
                    size: progress.total,
                    downloaded: progress.downloaded,
                    selected: item.torrentSelectedFileIndices?.contains(progress.index) ?? true
                )
            }
        }
        if let metadata {
            return metadata.files.enumerated().map { index, file in
                DisplayTorrentFile(
                    id: index,
                    path: file.path,
                    size: file.size,
                    downloaded: item.status == .completed ? file.size : 0,
                    selected: item.torrentSelectedFileIndices?.contains(index) ?? true
                )
            }
        }
        if let finalPath = item.finalPath {
            return [DisplayTorrentFile(id: 0, path: finalPath.lastPathComponent, size: item.totalBytes ?? item.downloadedBytes, downloaded: item.downloadedBytes, selected: true)]
        }
        return []
    }

    private var isTorrent: Bool {
        item.url.scheme?.lowercased() == "magnet" || item.url.pathExtension.lowercased() == "torrent"
    }

    private var metadata: TorrentMetadata? {
        guard item.url.isFileURL, item.url.pathExtension.lowercased() == "torrent" else { return nil }
        return try? TorrentMetadataParser.parse(fileAt: item.url)
    }

    private var summary: String {
        let selected = files.filter(\.selected)
        return "\(selected.count)/\(files.count) файлов · \(ByteFormat.string(selected.reduce(0) { $0 + $1.downloaded })) / \(ByteFormat.string(selected.reduce(0) { $0 + $1.size }))"
    }

    private func fileRow(_ file: DisplayTorrentFile) -> some View {
        HStack(spacing: 8) {
            Button {
                manager.toggleTorrentFileSelection(index: file.id, for: item.id)
            } label: {
                Image(systemName: file.selected ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(file.selected ? Color.green : Color.secondary)
                    .frame(width: 18)
            }
            .buttonStyle(.plain)
            .disabled(!isTorrent || item.status.isActive || item.status == .completed)
            .help(isTorrent && !item.status.isActive && item.status != .completed ? "Выбрать/исключить файл из загрузки" : "Выбор файлов меняется только для torrent до старта или на паузе")
            VStack(alignment: .leading, spacing: 2) {
                Text(file.path)
                    .font(.caption.weight(.medium))
                    .lineLimit(1)
                    .truncationMode(.middle)
                HStack(spacing: 8) {
                    ProgressView(value: file.progress)
                        .tint(file.progress >= 1 ? .green : .blue)
                    Text(ByteFormat.percent(file.progress))
                        .font(.caption2.monospacedDigit())
                        .frame(width: 40, alignment: .trailing)
                }
            }
            Text("\(ByteFormat.string(file.downloaded)) / \(ByteFormat.string(file.size))")
                .font(.caption2.monospacedDigit())
                .foregroundStyle(.secondary)
                .frame(width: 135, alignment: .trailing)
            if let url = existingFileURL(for: file) {
                Button {
                    NSWorkspace.shared.open(url)
                } label: {
                    Image(systemName: "arrow.up.forward.app")
                }
                .controlSize(.mini)
                .help("Открыть файл")
                Button {
                    NSWorkspace.shared.activateFileViewerSelecting([url])
                } label: {
                    Image(systemName: "finder")
                }
                .controlSize(.mini)
                .help("Показать файл")
            }
        }
        .padding(.vertical, 2)
        .contextMenu {
            if let url = existingFileURL(for: file) {
                Button("Открыть файл") { NSWorkspace.shared.open(url) }
                Button("Показать в Finder") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
                Button("Копировать путь") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(url.path, forType: .string)
                }
            }
        }
    }

    private func existingFileURL(for file: DisplayTorrentFile) -> URL? {
        guard let root = item.finalPath ?? manager.externalFinalPath(for: item.id) else { return nil }
        let relative = file.path.replacingOccurrences(of: "\\", with: "/")
        var candidates = [root.appendingPathComponent(relative)]
        let parts = relative.split(separator: "/").map(String.init)
        if parts.count > 1 {
            candidates.append(root.appendingPathComponent(parts.dropFirst().joined(separator: "/")))
        }
        if let last = parts.last {
            candidates.append(root.appendingPathComponent(last))
        }
        return candidates.first { FileManager.default.fileExists(atPath: $0.path) }
    }
}

struct ExternalLogDetailView: View {
    @EnvironmentObject private var manager: DownloadManager
    let item: DownloadItem

    var body: some View {
        let log = manager.externalOutputLog(for: item.id)
        VStack(alignment: .trailing, spacing: 6) {
            if !log.isEmpty {
                Button {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(log, forType: .string)
                } label: {
                    Label("Копировать лог", systemImage: "doc.on.doc")
                }
                .controlSize(.small)
                .padding(.horizontal, 8)
            }
            ScrollView {
                Text(log.isEmpty ? "Лог внешнего загрузчика появится для torrent/video/FTP задач во время работы." : log)
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(log.isEmpty ? .secondary : .primary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .textSelection(.enabled)
                    .padding(8)
            }
            .background(Color.black.opacity(0.04))
            .clipShape(RoundedRectangle(cornerRadius: 8))
            .padding(.horizontal, 8)
            .padding(.bottom, 8)
        }
    }
}

private extension Array {
    subscript(safe index: Int) -> Element? {
        indices.contains(index) ? self[index] : nil
    }
}
