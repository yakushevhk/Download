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
                }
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
        }
        .padding(12)
        .frame(width: 300)
    }
}
