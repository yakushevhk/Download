import SwiftUI
import SwiftLoadCore

struct SpeedGraphView: View {
    let samples: [SpeedSample]
    var height: CGFloat = 54

    private var peak: Double {
        max(1, samples.map(\.bytesPerSecond).max() ?? 0)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text("Скорость")
                    .font(.caption.weight(.semibold))
                Spacer()
                Text(ByteFormat.speed(samples.last?.bytesPerSecond ?? 0))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.blue)
                Text("пик \(ByteFormat.speed(peak))")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            GeometryReader { geometry in
                ZStack(alignment: .bottomLeading) {
                    RoundedRectangle(cornerRadius: 5)
                        .fill(Color.secondary.opacity(0.08))
                    graphPath(in: geometry.size)
                        .fill(LinearGradient(colors: [.blue.opacity(0.28), .blue.opacity(0.03)], startPoint: .top, endPoint: .bottom))
                    graphLine(in: geometry.size)
                        .stroke(Color.blue, lineWidth: 1.6)
                }
            }
            .frame(height: height)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("График скорости")
        .accessibilityValue(ByteFormat.speed(samples.last?.bytesPerSecond ?? 0))
    }

    private func points(in size: CGSize) -> [CGPoint] {
        guard samples.count > 1, size.width > 0, size.height > 0 else { return [] }
        return samples.enumerated().map { index, sample in
            let x = CGFloat(index) / CGFloat(max(1, samples.count - 1)) * size.width
            let y = size.height - CGFloat(sample.bytesPerSecond / peak) * (size.height - 2) - 1
            return CGPoint(x: x, y: y)
        }
    }

    private func graphLine(in size: CGSize) -> Path {
        var path = Path()
        let points = points(in: size)
        guard let first = points.first else { return path }
        path.move(to: first)
        for point in points.dropFirst() {
            path.addLine(to: point)
        }
        return path
    }

    private func graphPath(in size: CGSize) -> Path {
        var path = graphLine(in: size)
        guard !path.isEmpty else { return path }
        path.addLine(to: CGPoint(x: size.width, y: size.height))
        path.addLine(to: CGPoint(x: 0, y: size.height))
        path.closeSubpath()
        return path
    }
}

struct StatisticsSummaryView: View {
    @EnvironmentObject private var manager: DownloadManager

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Label("Статистика", systemImage: "chart.line.uptrend.xyaxis")
                    .font(.caption.weight(.semibold))
                Spacer()
                Button("Сброс") { manager.resetStatistics() }
                    .buttonStyle(.borderless)
                    .font(.caption2)
            }
            statLine("Скачано", ByteFormat.string(manager.statistics.totalBytesDownloaded))
            statLine("Завершено", "\(manager.statistics.completedDownloads)")
            statLine("Ошибок", "\(manager.statistics.failedDownloads)")
            statLine("Сейчас", ByteFormat.speed(manager.totalSpeedBytesPerSecond))
        }
        .padding(10)
        .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
        .padding(.horizontal, 10)
        .padding(.bottom, 8)
    }

    private func statLine(_ label: String, _ value: String) -> some View {
        HStack {
            Text(label)
                .foregroundStyle(.secondary)
            Spacer()
            Text(value)
                .monospacedDigit()
        }
        .font(.caption)
    }
}
