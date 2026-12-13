import SwiftUI
import SwiftLoadCore

struct DownloadRowView: View {
    let item: DownloadItem
    var compact: Bool = false

    var body: some View {
        HStack(spacing: 12) {
            ZStack(alignment: .bottomTrailing) {
                FileTypeThumbnailView(item: item, size: compact ? 28 : 38)
                Image(systemName: statusIcon)
                    .font(.system(size: compact ? 9 : 11, weight: .bold))
                    .foregroundStyle(.white)
                    .padding(3)
                    .background(statusColor, in: Circle())
                    .offset(x: 3, y: 3)
            }
            .frame(width: compact ? 32 : 42)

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
