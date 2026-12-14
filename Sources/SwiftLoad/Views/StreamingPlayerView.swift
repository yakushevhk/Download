import AVKit
import SwiftUI
import SwiftLoadCore
#if canImport(AppKit)
import AppKit
#endif

#if canImport(AppKit)
struct AppKitVideoPlayer: NSViewRepresentable {
    let player: AVPlayer

    func makeNSView(context: Context) -> AVPlayerView {
        let view = AVPlayerView()
        view.player = player
        view.controlsStyle = .default
        view.showsFullScreenToggleButton = true
        return view
    }

    func updateNSView(_ nsView: AVPlayerView, context: Context) {
        if nsView.player !== player {
            nsView.player = player
        }
    }
}
#endif

@MainActor
final class SubtitlePlaybackController: ObservableObject {
    @Published private(set) var cues: [SubtitleCue] = []
    @Published private(set) var currentText: String?

    private weak var player: AVPlayer?
    private var timeObserver: Any?

    func attach(to player: AVPlayer) {
        detach()
        self.player = player
        timeObserver = player.addPeriodicTimeObserver(forInterval: CMTime(seconds: 0.25, preferredTimescale: 20), queue: .main) { [weak self] time in
            Task { @MainActor in
                self?.update(time: time.seconds)
            }
        }
    }

    func setCues(_ cues: [SubtitleCue]) {
        self.cues = cues
        if let player {
            update(time: player.currentTime().seconds)
        }
    }

    func detach() {
        if let timeObserver, let player {
            player.removeTimeObserver(timeObserver)
        }
        timeObserver = nil
        player = nil
        currentText = nil
    }

    private func update(time: TimeInterval) {
        guard time.isFinite else { return }
        currentText = cues.first(where: { $0.contains(time: time) })?.text
    }
}

struct StreamingPlayerView: View {
    @EnvironmentObject private var manager: DownloadManager
    @Environment(\.dismiss) private var dismiss

    let item: DownloadItem

    @StateObject private var subtitles = SubtitlePlaybackController()
    @State private var player: AVPlayer?
    @State private var streamURL: URL?
    @State private var errorMessage: String?
    @State private var isResolving = false
    @State private var resolutionTask: Task<Void, Never>?
    @State private var playbackStallSince: Date?
    @State private var lastRecoveryAt = Date.distantPast
    @State private var mediaDurationSeconds: Double?
    @State private var mediaDurationTask: Task<Void, Never>?

    private let retryTimer = Timer.publish(every: 2, on: .main, in: .common).autoconnect()

    private var liveItem: DownloadItem {
        manager.downloads.first(where: { $0.id == item.id }) ?? item
    }

    var body: some View {
        VStack(spacing: 0) {
            if let player {
                #if canImport(AppKit)
                AppKitVideoPlayer(player: player)
                    .frame(minWidth: 640, minHeight: 380)
                    .background(Color.black)
                    .overlay(alignment: .bottom) {
                        if let currentSubtitle = subtitles.currentText {
                            Text(currentSubtitle)
                                .font(.title3.weight(.semibold))
                                .multilineTextAlignment(.center)
                                .foregroundStyle(.white)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 6)
                                .background(.black.opacity(0.58), in: RoundedRectangle(cornerRadius: 8))
                                .padding(.bottom, 54)
                                .allowsHitTesting(false)
                        }
                    }
                #endif
            } else {
                VStack(spacing: 12) {
                    ProgressView()
                    Text(errorMessage ?? "Готовлю поток…")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                    if errorMessage != nil {
                        Button("Повторить") { prepareStream(force: true) }
                    }
                }
                .frame(minWidth: 640, minHeight: 380)
                .padding()
            }

            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.fileName)
                        .font(.headline)
                        .lineLimit(1)
                    Text(streamURL?.absoluteString ?? "Поток ещё не готов")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .textSelection(.enabled)
                    if let cinemaStatus {
                        Text(cinemaStatus)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    if let bitrateHint {
                        Text(bitrateHint)
                            .font(.caption2)
                            .foregroundStyle(.orange)
                            .lineLimit(1)
                    }
                }
                Spacer()
                if let streamURL {
                    Button("Копировать URL") {
                        #if canImport(AppKit)
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(streamURL.absoluteString, forType: .string)
                        #endif
                    }
                    Button("Открыть внешне") {
                        #if canImport(AppKit)
                        NSWorkspace.shared.open(streamURL)
                        #endif
                    }
                }
                Button("Закрыть") { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }
            .padding(10)
            .background(.bar)
        }
        .frame(minWidth: 660, minHeight: 440)
        .onAppear { prepareStream() }
        .onReceive(retryTimer) { _ in
            if player == nil {
                prepareStream()
            }
            if subtitles.cues.isEmpty {
                loadSubtitles()
            }
            recoverStalledPlaybackIfNeeded()
        }
        .onDisappear {
            resolutionTask?.cancel()
            mediaDurationTask?.cancel()
            subtitles.detach()
            player?.pause()
        }
    }

    private var cinemaStatus: String? {
        var parts: [String] = []
        if let peers = liveItem.externalPeerCount {
            parts.append("пиры: \(peers)")
        }
        if let downloaded = liveItem.externalPlaybackDownloadedBytes,
           let total = liveItem.externalPlaybackTotalBytes,
           total > 0 {
            parts.append("видео-буфер \(ByteFormat.string(downloaded)) / \(ByteFormat.string(total))")
        }
        if liveItem.status == .downloading, liveItem.speedBytesPerSecond > 0 {
            parts.append(ByteFormat.speed(liveItem.speedBytesPerSecond))
        }
        guard !parts.isEmpty else { return nil }
        return parts.joined(separator: " · ")
    }

    private var bitrateHint: String? {
        guard let total = liveItem.externalPlaybackTotalBytes,
              total > 0,
              let mediaDurationSeconds,
              mediaDurationSeconds > 0 else { return nil }
        let averageBitrate = Double(total) / mediaDurationSeconds
        let configuredLimit = liveItem.speedLimitBytesPerSecond ?? (manager.settings.globalSpeedLimitBytesPerSecond > 0 ? manager.settings.globalSpeedLimitBytesPerSecond : nil)
        guard let configuredLimit,
              configuredLimit > 0,
              Double(configuredLimit) < averageBitrate * 1.25 else { return nil }
        return "битрейт ~\(ByteFormat.speed(averageBitrate)) · комфортно от \(ByteFormat.speed(averageBitrate * 1.25))"
    }

    private func startPlayer(with url: URL) {
        guard player == nil else { return }
        let newPlayer = AVPlayer(url: url)
        newPlayer.automaticallyWaitsToMinimizeStalling = true
        subtitles.attach(to: newPlayer)
        player = newPlayer
        playbackStallSince = nil
        mediaDurationTask?.cancel()
        mediaDurationTask = Task { @MainActor in
            for _ in 0..<40 {
                if Task.isCancelled { return }
                if let asset = newPlayer.currentItem?.asset,
                   let duration = try? await asset.load(.duration) {
                    let seconds = duration.seconds
                    if seconds.isFinite, seconds > 0 {
                        mediaDurationSeconds = seconds
                        return
                    }
                }
                do {
                    try await Task.sleep(nanoseconds: 250_000_000)
                } catch {
                    return
                }
            }
        }
        loadSubtitles()
        newPlayer.play()
    }

    private func loadSubtitles() {
        guard subtitles.cues.isEmpty else { return }
        let current = liveItem
        guard let videoURL = manager.playbackFileURL(for: current),
              let subtitleURL = SubtitleFinder.subtitleURL(forVideo: videoURL),
              let cues = try? SubtitleParser.parse(fileAt: subtitleURL),
              !cues.isEmpty else { return }
        subtitles.setCues(cues)
    }

    private func recoverStalledPlaybackIfNeeded() {
        guard let player else {
            playbackStallSince = nil
            return
        }
        guard player.timeControlStatus == .waitingToPlayAtSpecifiedRate else {
            playbackStallSince = nil
            return
        }
        let now = Date()
        if playbackStallSince == nil {
            playbackStallSince = now
            return
        }
        guard now.timeIntervalSince(playbackStallSince ?? now) > 10,
              now.timeIntervalSince(lastRecoveryAt) > 20 else { return }
        lastRecoveryAt = now
        playbackStallSince = now
        player.pause()
        player.play()
    }

    private func prepareStream(force: Bool = false) {
        if let localURL = manager.streamingURL(for: item.id) {
            resolutionTask?.cancel()
            isResolving = false
            streamURL = localURL
            errorMessage = nil
            startPlayer(with: localURL)
            return
        }

        guard !isResolving || force else { return }
        if ["http", "https"].contains(item.url.scheme?.lowercased()),
           DownloadManager.isMediaFileExtension(item.url.pathExtension) {
            streamURL = item.url
            errorMessage = nil
            isResolving = false
            startPlayer(with: item.url)
            return
        }
        guard item.externalDownloadKind == .video || VideoPageDetector.isVideoPage(item.url, additionalDomains: manager.settings.additionalVideoDomains) else {
            errorMessage = "Поток для этого файла пока недоступен."
            return
        }
        isResolving = true
        errorMessage = nil
        resolutionTask?.cancel()
        resolutionTask = Task {
            do {
                let remoteURL = try await VideoStreamResolver.resolve(url: item.url, proxy: manager.settings.proxy, userAgent: manager.settings.httpUserAgent, customHeaders: item.customHeaders)
                guard !Task.isCancelled else { return }
                await MainActor.run {
                    streamURL = remoteURL
                    errorMessage = nil
                    isResolving = false
                    startPlayer(with: remoteURL)
                }
            } catch {
                guard !Task.isCancelled else { return }
                await MainActor.run {
                    errorMessage = error.localizedDescription
                    isResolving = false
                }
            }
        }
    }
}
