import SwiftUI
import SwiftLoadCore
#if canImport(AppKit)
import AppKit
#endif

struct MenuBarContentView: View {
    @EnvironmentObject private var manager: DownloadManager
    @Environment(\.openWindow) private var openWindow

    private var activeCount: Int {
        manager.downloads.filter { $0.status.isActive || $0.status == .waiting || $0.status == .scheduled }.count
    }

    private var totalSpeed: Double {
        let total = manager.downloads.filter { $0.status == .downloading }.reduce(0) { $0 + $1.speedBytesPerSecond }
        let limit = manager.settings.globalSpeedLimitBytesPerSecond
        return limit > 0 ? min(total, Double(limit)) : total
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Image(systemName: "arrow.down.circle.fill")
                    .font(.title)
                    .foregroundStyle(.blue)
                VStack(alignment: .leading) {
                    Text("SwiftLoad")
                        .font(.headline)
                    Text(activeCount == 0 ? "Нет активных загрузок" : "Активных/в очереди: \(activeCount)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    if manager.settings.showMenuBarSpeed, totalSpeed > 0 {
                        Text(ByteFormat.speed(totalSpeed))
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.blue)
                    }
                }
            }

            SpeedGraphView(samples: manager.speedHistory, height: 36)

            HStack {
                Text("Всего скачано")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                Spacer()
                Text(ByteFormat.string(manager.statistics.totalBytesDownloaded))
                    .font(.caption2.monospacedDigit())
            }

            if let current = manager.downloads.first(where: { $0.status == .downloading }) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(current.fileName)
                        .font(.caption.weight(.medium))
                        .lineLimit(1)
                    ProgressView(value: current.progress)
                    HStack {
                        Text(ByteFormat.speed(current.speedBytesPerSecond))
                        Spacer()
                        Text(ByteFormat.duration(current.etaSeconds))
                    }
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                }
            }

            Divider()
            HStack {
                Button("Открыть") {
                    if let window = NSApp.windows.first(where: { $0.title == "SwiftLoad" }) {
                        window.makeKeyAndOrderFront(nil)
                    } else {
                        openWindow(id: "main")
                    }
                    NSApp.activate(ignoringOtherApps: true)
                }
                Spacer()
                Button("Пауза всех") { manager.pauseAll() }
                Button("Старт всех") { manager.resumeAll() }
            }
            HStack {
                Spacer()
                Button("Выйти") { NSApp.terminate(nil) }
                    .keyboardShortcut("q", modifiers: .command)
            }
        }
        .padding(12)
        .frame(width: 300)
    }
}
