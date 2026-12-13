import SwiftUI
import SwiftLoadCore

struct NetworkDiagnosticsView: View {
    @EnvironmentObject private var manager: DownloadManager
    @Environment(\.dismiss) private var dismiss

    @State private var report: NetworkDiagnosticReport?
    @State private var isRunning = false
    @State private var task: Task<Void, Never>?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("Диагностика сети")
                    .font(.title2.bold())
                Spacer()
                if isRunning { ProgressView().controlSize(.small) }
            }

            if let report {
                GroupBox("Состояние") {
                    VStack(alignment: .leading, spacing: 6) {
                        Label(report.internetReachable ? "Интернет доступен" : "Интернет недоступен", systemImage: report.internetReachable ? "checkmark.circle.fill" : "xmark.circle.fill")
                            .foregroundStyle(report.internetReachable ? .green : .red)
                        if let speed = report.measuredBytesPerSecond {
                            Text("Скорость загрузки: \(ByteFormat.speed(speed))")
                        }
                        Text("Активные загрузки: \(report.activeDownloads ?? 0) · соединения: \(report.activeConnections ?? 0) · torrent peers: \(report.torrentPeers ?? 0)")
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }

                List(report.checks, id: \.name) { check in
                    HStack(alignment: .firstTextBaseline) {
                        Image(systemName: check.success ? "checkmark.circle.fill" : "xmark.circle.fill")
                            .foregroundStyle(check.success ? .green : .red)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(check.name)
                                .font(.headline)
                            Text(check.detail)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(2)
                        }
                        Spacer()
                        Text("\(check.durationMilliseconds) ms")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }
                .frame(minHeight: 150)
            } else {
                ContentUnavailableView("Диагностика ещё не запущена", systemImage: "network", description: Text("Проверит интернет, tracker list и примерную скорость загрузки."))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }

            HStack {
                Spacer()
                Button("Закрыть") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(isRunning ? "Проверяю…" : "Проверить снова") { run() }
                    .buttonStyle(.borderedProminent)
                    .disabled(isRunning)
            }
        }
        .padding(18)
        .frame(width: 560, height: 430)
        .onAppear(perform: run)
        .onDisappear { task?.cancel() }
    }

    private func run() {
        guard !isRunning else { return }
        isRunning = true
        task?.cancel()
        task = Task {
            let settings = await manager.settings
            let activeDownloads = await manager.downloads.filter { $0.status.isActive }.count
            let peers = await manager.downloads.compactMap(\.externalPeerCount).reduce(0, +)
            let connections = await MainActor.run { () -> Int in
                manager.downloads.reduce(0) { partial, item in
                    partial + (item.status == .downloading ? max(1, item.segments.count) : 0)
                }
            }
            let result = await NetworkDiagnostics.run(
                settings: settings,
                activeDownloads: activeDownloads,
                activeConnections: connections,
                torrentPeers: peers,
                includeSpeedTest: true
            )
            guard !Task.isCancelled else { return }
            await MainActor.run {
                report = result
                isRunning = false
            }
        }
    }
}
