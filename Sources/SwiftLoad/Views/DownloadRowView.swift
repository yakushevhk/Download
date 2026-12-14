import SwiftUI
import SwiftLoadCore
import AppKit

struct DownloadRowView: View {
    @EnvironmentObject private var manager: DownloadManager
    let item: DownloadItem
    var compact: Bool = false
    var isSelected: Bool = false
    @State private var isHovering = false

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
                    Group {
                        if showsQuickActions {
                            quickActions
                        } else {
                            statusBadge
                        }
                    }
                    .frame(width: compact ? 82 : 92, alignment: .trailing)
                }

                ProgressView(value: item.progress)
                    .progressViewStyle(.linear)
                    .tint(statusColor)

                HStack(spacing: 12) {
                    Text("\(ByteFormat.string(item.downloadedBytes)) / \(ByteFormat.string(item.totalBytes))")
                    Text(ByteFormat.percent(item.progress))
                        .monospacedDigit()
                    if item.status.isActive || item.speedBytesPerSecond > 0 {
                        Text(ByteFormat.speed(item.speedBytesPerSecond))
                    }
                    if item.status.isActive {
                        Text("ETA \(ByteFormat.duration(item.etaSeconds))")
                    }
                    if !compact {
                        Text(item.category)
                    }
                    if item.url.scheme?.lowercased() == "magnet" || item.url.pathExtension.lowercased() == "torrent" {
                        Text("torrent")
                    } else if item.externalDownloadKind == .video || VideoPageDetector.isVideoPage(item.url, additionalDomains: manager.settings.additionalVideoDomains) {
                        Text("видео")
                    }
                    if let peers = item.externalPeerCount {
                        Text("пиры \(peers)")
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
        .onHover { isHovering = $0 }
    }

    private var showsQuickActions: Bool {
        (isHovering || isSelected) && hasQuickActions
    }

    private var hasQuickActions: Bool {
        item.status.canStart || item.status == .downloading || item.status == .failed || item.finalPath != nil
    }

    private var statusBadge: some View {
        Text(item.status.displayName)
            .font(.caption2.weight(.semibold))
            .foregroundStyle(statusColor)
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(statusColor.opacity(0.12), in: Capsule())
            .overlay(Capsule().stroke(statusColor.opacity(0.16), lineWidth: 1))
    }

    private var quickActions: some View {
        HStack(spacing: 4) {
            if item.status.canStart && item.status != .failed {
                quickActionButton(systemImage: "play.fill", help: "Старт/продолжить") {
                    Task { await manager.startDownload(id: item.id) }
                }
            }
            if item.status == .downloading {
                quickActionButton(systemImage: "pause.fill", help: "Пауза") {
                    manager.pauseDownload(id: item.id)
                }
            }
            if item.status == .failed {
                quickActionButton(systemImage: "arrow.clockwise", help: "Повторить") {
                    Task { await manager.startDownload(id: item.id) }
                }
            }
            if let finalPath = item.finalPath, item.status == .completed {
                quickActionButton(systemImage: "folder", help: "Показать в Finder") {
                    NSWorkspace.shared.activateFileViewerSelecting([finalPath])
                }
            }
        }
        .padding(.horizontal, 5)
        .padding(.vertical, 3)
        .background(.regularMaterial, in: Capsule())
        .overlay(Capsule().stroke(Color.primary.opacity(0.08), lineWidth: 1))
    }

    private func quickActionButton(systemImage: String, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: compact ? 9 : 10, weight: .semibold))
                .frame(width: compact ? 20 : 22, height: compact ? 18 : 20)
        }
        .buttonStyle(.plain)
        .foregroundStyle(.primary)
        .help(help)
        .accessibilityLabel(help)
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
