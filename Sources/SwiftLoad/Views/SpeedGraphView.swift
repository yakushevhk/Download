import SwiftUI
import SwiftLoadCore

struct SpeedGraphView: View {
    let samples: [SpeedSample]
    var height: CGFloat = 54
    @State private var hoverLocation: CGPoint?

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
                    if let hoverLocation, let hover = hoverSample(at: hoverLocation.x, in: geometry.size) {
                        Rectangle()
                            .fill(Color.white.opacity(0.72))
                            .frame(width: 1)
                            .position(x: hover.point.x, y: geometry.size.height / 2)
                        Circle()
                            .fill(Color.blue)
                            .overlay(Circle().stroke(Color.white, lineWidth: 1))
                            .frame(width: 8, height: 8)
                            .position(hover.point)
                        hoverTooltip(hover.sample, compact: geometry.size.height < 44)
                            .position(
                                x: min(max(hover.point.x, 48), max(48, geometry.size.width - 48)),
                                y: max(15, hover.point.y - 20)
                            )
                    }
                }
                .contentShape(Rectangle())
                .onContinuousHover(coordinateSpace: .local) { phase in
                    switch phase {
                    case .active(let location):
                        hoverLocation = location
                    case .ended:
                        hoverLocation = nil
                    }
                }
            }
            .frame(height: height)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("График скорости")
        .accessibilityValue(ByteFormat.speed(samples.last?.bytesPerSecond ?? 0))
    }

    private func hoverTooltip(_ sample: SpeedSample, compact: Bool) -> some View {
        VStack(spacing: 1) {
            Text(ByteFormat.speed(sample.bytesPerSecond))
                .font(.system(size: 10, weight: .semibold).monospacedDigit())
            if !compact {
                Text(sample.date.formatted(date: .omitted, time: .standard))
                    .font(.system(size: 8))
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 3)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 5))
        .overlay(RoundedRectangle(cornerRadius: 5).stroke(Color.primary.opacity(0.08), lineWidth: 1))
        .shadow(color: .black.opacity(0.12), radius: 3, y: 1)
    }

    private func hoverSample(at x: CGFloat, in size: CGSize) -> (sample: SpeedSample, point: CGPoint)? {
        let points = points(in: size)
        guard !points.isEmpty else { return nil }
        let index = points.indices.min { lhs, rhs in
            abs(points[lhs].x - x) < abs(points[rhs].x - x)
        } ?? 0
        return (samples[index], points[index])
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
