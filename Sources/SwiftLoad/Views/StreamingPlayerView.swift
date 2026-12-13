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

struct StreamingPlayerView: View {
    @EnvironmentObject private var manager: DownloadManager
    @Environment(\.dismiss) private var dismiss

    let item: DownloadItem

    @State private var player: AVPlayer?
    @State private var streamURL: URL?
    @State private var errorMessage: String?
    @State private var isResolving = false
    @State private var resolutionTask: Task<Void, Never>?

    private let retryTimer = Timer.publish(every: 2, on: .main, in: .common).autoconnect()

    var body: some View {
        VStack(spacing: 0) {
            if let player {
                #if canImport(AppKit)
                AppKitVideoPlayer(player: player)
                    .frame(minWidth: 640, minHeight: 380)
                    .background(Color.black)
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
        }
        .onDisappear {
            resolutionTask?.cancel()
            player?.pause()
        }
    }

    private func prepareStream(force: Bool = false) {
        if let localURL = manager.streamingURL(for: item.id) {
            resolutionTask?.cancel()
            isResolving = false
            streamURL = localURL
            errorMessage = nil
            if player == nil {
                let newPlayer = AVPlayer(url: localURL)
                newPlayer.automaticallyWaitsToMinimizeStalling = true
                player = newPlayer
                newPlayer.play()
            }
            return
        }

        guard !isResolving || force else { return }
        guard VideoPageDetector.isVideoPage(item.url) else { return }
        isResolving = true
        errorMessage = nil
        resolutionTask?.cancel()
        resolutionTask = Task {
            do {
                let remoteURL = try await VideoStreamResolver.resolve(url: item.url, proxy: manager.settings.proxy)
                guard !Task.isCancelled else { return }
                await MainActor.run {
                    streamURL = remoteURL
                    errorMessage = nil
                    isResolving = false
                    if player == nil {
                        let newPlayer = AVPlayer(url: remoteURL)
                        newPlayer.automaticallyWaitsToMinimizeStalling = true
                        player = newPlayer
                        newPlayer.play()
                    }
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
