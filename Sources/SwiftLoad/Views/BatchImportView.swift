import SwiftUI
import SwiftLoadCore

struct BatchImportView: View {
    @EnvironmentObject private var manager: DownloadManager
    @Environment(\.dismiss) private var dismiss

    @State private var text = ""
    @State private var isImporting = false
    @State private var resultMessage: String?

    private var urls: [String] {
        text
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    private var validURLs: [String] {
        urls.filter { URLHelpers.isDownloadableURL($0) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Пакетное добавление ссылок")
                .font(.title2.bold())
            Text("По одной ссылке на строку: HTTP/HTTPS/FTP, magnet и страницы видео-сайтов.")
                .font(.callout)
                .foregroundStyle(.secondary)

            TextEditor(text: $text)
                .font(.system(.body, design: .monospaced))
                .frame(minHeight: 190)
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(.quaternary))

            HStack {
                Text("строк: \(urls.count) · валидных: \(validURLs.count)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                if let resultMessage {
                    Text(resultMessage)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            HStack {
                Spacer()
                Button("Отмена") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(isImporting ? "Импортирую…" : "Импортировать") {
                    importLinks()
                }
                .buttonStyle(.borderedProminent)
                .disabled(validURLs.isEmpty || isImporting)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(18)
        .frame(width: 590, height: 350)
    }

    private func importLinks() {
        guard !isImporting else { return }
        isImporting = true
        resultMessage = nil
        let candidates = validURLs
        Task {
            var added = 0
            var duplicates = 0
            var failed = 0
            for link in candidates {
                do {
                    if manager.downloads.contains(where: { $0.url.absoluteString == link }) {
                        duplicates += 1
                    } else {
                        _ = try await manager.addDownload(urlString: link, startImmediately: true)
                        added += 1
                    }
                } catch {
                    failed += 1
                }
            }
            await MainActor.run {
                isImporting = false
                if failed == 0 {
                    dismiss()
                } else {
                    resultMessage = "добавлено \(added), дублей \(duplicates), ошибок \(failed)"
                }
            }
        }
    }
}
