import SwiftUI
import SwiftLoadCore
#if canImport(AppKit)
import AppKit
#endif

struct WebsiteCopyView: View {
    @EnvironmentObject private var manager: DownloadManager
    @Environment(\.dismiss) private var dismiss

    @State private var urlText = ""
    @State private var depth = 1
    @State private var maxPages = 100
    @State private var includeExternalAssets = true
    @State private var destination: URL?
    @State private var isRunning = false
    @State private var result: WebsiteCopyResult?
    @State private var errorMessage: String?

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section("Сайт") {
                    TextField("https://example.com/", text: $urlText)
                        .textFieldStyle(.roundedBorder)
                    Stepper("Глубина: \(depth)", value: $depth, in: 0...5)
                    Stepper("Максимум страниц: \(maxPages)", value: $maxPages, in: 1...1000)
                    Toggle("Скачивать внешние ассеты", isOn: $includeExternalAssets)
                }

                Section("Папка") {
                    HStack {
                        Text(destination?.path ?? manager.settings.downloadDirectory.appendingPathComponent("Сайты", isDirectory: true).path)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Spacer()
                        Button("Выбрать…") { chooseDestination() }
                    }
                }

                if let result {
                    Section("Результат") {
                        Text("Страниц: \(result.pages.count), ассетов: \(result.assets.count), ошибок: \(result.errors.count)")
                        Button("Показать в Finder") {
                            NSWorkspace.shared.activateFileViewerSelecting([result.rootDirectory])
                        }
                    }
                }

                if let errorMessage {
                    Section("Ошибка") {
                        Text(errorMessage)
                            .foregroundStyle(.red)
                    }
                }
            }
            .formStyle(.grouped)

            HStack {
                Button("Закрыть") { dismiss() }
                Spacer()
                if isRunning { ProgressView().scaleEffect(0.8) }
                Button("Скачать сайт") { copyWebsite() }
                    .buttonStyle(.borderedProminent)
                    .disabled(isRunning || !URLHelpers.isDownloadableURL(urlText))
            }
            .padding()
        }
        .frame(width: 620, height: 500)
    }

    private func chooseDestination() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        if panel.runModal() == .OK {
            destination = panel.url
        }
    }

    private func copyWebsite() {
        guard let url = URL(string: urlText.trimmingCharacters(in: .whitespacesAndNewlines)) else { return }
        isRunning = true
        errorMessage = nil
        result = nil
        let target = destination ?? manager.settings.downloadDirectory.appendingPathComponent("Сайты", isDirectory: true).appendingPathComponent(url.host ?? "site", isDirectory: true)
        Task {
            do {
                let copyResult = try await WebsiteCopier.copy(
                    rootURL: url,
                    destination: target,
                    options: WebsiteCopyOptions(maxDepth: depth, maxPages: maxPages, includeExternalAssets: includeExternalAssets)
                )
                await MainActor.run {
                    result = copyResult
                    isRunning = false
                }
            } catch {
                await MainActor.run {
                    errorMessage = error.localizedDescription
                    isRunning = false
                }
            }
        }
    }
}
