import SwiftUI
import SwiftLoadCore

struct DownloadRowView: View {
    let item: DownloadItem
    var compact: Bool = false

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: statusIcon)
                .font(.title2)
                .foregroundStyle(statusColor)
                .frame(width: 28)

            VStack(alignment: .leading, spacing: compact ? 2 : 5) {
                HStack(alignment: .firstTextBaseline) {
                    Text(item.fileName)
                        .font(.headline)
                        .lineLimit(1)
                    Spacer()
                    Text(item.status.displayName)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(statusColor)
                }

                ProgressView(value: item.progress)
                    .progressViewStyle(.linear)
                    .tint(statusColor)

                HStack(spacing: 12) {
                    Text("\(ByteFormat.string(item.downloadedBytes)) / \(ByteFormat.string(item.totalBytes))")
                    Text(ByteFormat.speed(item.speedBytesPerSecond))
                    Text("ETA \(ByteFormat.duration(item.etaSeconds))")
                    if !compact {
                        Text(item.category)
                    }
                    if item.url.scheme?.lowercased() == "magnet" || item.url.pathExtension.lowercased() == "torrent" {
                        Text("torrent")
                    } else if VideoPageDetector.isVideoPage(item.url) {
                        Text("видео")
                    }
                    if let peers = item.externalPeerCount {
                        Text("peers \(peers)")
                    }
                    if item.priority != .normal {
                        Text(item.priority.displayName)
                    }
                    Spacer()
                    if !compact {
                        Text(item.url.host ?? item.url.absoluteString)
                            .lineLimit(1)
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)

                if let errorMessage = item.errorMessage, item.status == .failed {
                    Text(errorMessage)
                        .font(.caption)
                        .foregroundStyle(.red)
                        .lineLimit(1)
                }
            }
        }
        .padding(.vertical, compact ? 2 : 6)
    }

    private var statusIcon: String {
        switch item.status {
        case .waiting: return "clock"
        case .scheduled: return "calendar.badge.clock"
        case .downloading: return "arrow.down.circle.fill"
        case .paused: return "pause.circle.fill"
        case .merging: return "squareshape.split.3x3"
        case .verifying: return "checkmark.shield"
        case .completed: return "checkmark.circle.fill"
        case .failed: return "exclamationmark.triangle.fill"
        case .canceled: return "xmark.circle.fill"
        }
    }

    private var statusColor: Color {
        switch item.status {
        case .downloading: return .blue
        case .paused, .waiting, .scheduled: return .orange
        case .merging, .verifying: return .purple
        case .completed: return .green
        case .failed, .canceled: return .red
        }
    }
}

struct DownloadDetailView: View {
    @EnvironmentObject private var manager: DownloadManager
    let item: DownloadItem
    var onStream: (() -> Void)? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Детали")
                    .font(.headline)
                Spacer()
                if manager.canStream(item), let onStream {
                    Button("Смотреть", action: onStream)
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                }
                if let contentType = item.contentType {
                    Text(contentType)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            HStack(alignment: .top, spacing: 24) {
                VStack(alignment: .leading, spacing: 4) {
                    detailLine("URL", item.url.absoluteString)
                    detailLine("Папка", item.destinationDirectory.path)
                    if let finalPath = item.finalPath {
                        detailLine("Файл", finalPath.path)
                    }
                    detailLine("Лимит", item.speedLimitBytesPerSecond.map { ByteFormat.speed(Double($0)) } ?? "Общий")
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                VStack(alignment: .leading, spacing: 4) {
                    Text("Сегменты: \(item.segments.count)")
                        .font(.caption.weight(.semibold))
                    if item.segments.isEmpty {
                        Text("Сегменты появятся после анализа файла")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else {
                        ScrollView {
                            VStack(spacing: 4) {
                                ForEach(item.segments, id: \.index) { segment in
                                    HStack {
                                        Text("#\(segment.index + 1)")
                                            .font(.caption.monospacedDigit())
                                        ProgressView(value: segment.progress)
                                            .frame(width: 110)
                                        Text("\(ByteFormat.string(segment.downloaded))")
                                            .font(.caption.monospacedDigit())
                                            .foregroundStyle(.secondary)
                                    }
                                }
                            }
                        }
                    }
                }
                .frame(width: 260)

                VStack(alignment: .leading, spacing: 6) {
                    SpeedGraphView(samples: manager.speedHistories[item.id] ?? [], height: 44)
                    if let metadata = torrentMetadata {
                        Text("Torrent: \(item.torrentSelectedFileIndices?.count ?? metadata.files.count)/\(metadata.files.count) файлов, \(ByteFormat.string(metadata.size(forFileIndices: item.torrentSelectedFileIndices)))")
                            .font(.caption.weight(.semibold))
                        ForEach(Array(metadata.files.prefix(4)), id: \.path) { file in
                            HStack {
                                Text(file.path)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                Spacer()
                                Text(ByteFormat.string(file.size))
                            }
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                        }
                        if metadata.files.count > 4 {
                            Text("и ещё \(metadata.files.count - 4)")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                .frame(width: 280)
            }
        }
        .padding(.vertical, 8)
    }

    private var torrentMetadata: TorrentMetadata? {
        guard item.url.isFileURL, item.url.pathExtension.lowercased() == "torrent" else { return nil }
        return try? TorrentMetadataParser.parse(fileAt: item.url)
    }

    private func detailLine(_ label: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(label + ":")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            Text(value)
                .font(.caption)
                .lineLimit(1)
                .truncationMode(.middle)
                .textSelection(.enabled)
        }
    }
}
