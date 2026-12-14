import SwiftUI
import SwiftLoadCore

struct AddDownloadView: View {
    @EnvironmentObject private var manager: DownloadManager
    @Environment(\.dismiss) private var dismiss

    @State private var urlText = ""
    @State private var fileName = ""
    @State private var category = "Прочее"
    @State private var parts = 4
    @State private var priority: DownloadPriority = .normal
    @State private var startImmediately = true
    @State private var referrer = ""
    @State private var checksum = ""
    @State private var headersText = ""
    @State private var perDownloadLimitKB = 0
    @State private var isAdding = false
    @State private var errorMessage: String?
    @State private var probeMessage: String?

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section("Ссылки — по одной на строку или шаблоны [001-100]") {
                    TextEditor(text: $urlText)
                        .font(.body.monospaced())
                        .frame(height: 86)
                        .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.secondary.opacity(0.25)))
                    TextField("Имя файла (необязательно, только для одной ссылки)", text: $fileName)
                    TextField("Referer (необязательно)", text: $referrer)
                    TextField("SHA-256 для проверки (необязательно)", text: $checksum)
                    if !checksum.isEmpty && !isChecksumValid {
                        Text("SHA-256 должен содержать 64 шестнадцатеричных символа")
                            .font(.caption)
                            .foregroundStyle(.red)
                    }
                    Text("HTTP-заголовки, по одному на строку: Имя: значение. Для закрытых видео-сайтов можно передать Cookie — они тоже уходят в yt-dlp.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    TextEditor(text: $headersText)
                        .font(.caption.monospaced())
                        .frame(height: 52)
                        .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.secondary.opacity(0.25)))
                }

                Section("Параметры") {
                    Picker("Категория", selection: $category) {
                        ForEach(manager.settings.categories, id: \.self) { category in
                            Text(category).tag(category)
                        }
                    }
                    Stepper("Частей: \(parts)", value: $parts, in: 1...manager.settings.maximumParts)
                    Picker("Лимит скорости", selection: $perDownloadLimitKB) {
                        Text("Общий").tag(0)
                        ForEach([256, 512, 1024, 2048, 5120, 10240], id: \.self) { value in
                            Text("\(value) КБ/с").tag(value)
                        }
                    }
                    Picker("Приоритет", selection: $priority) {
                        ForEach(DownloadPriority.allCases, id: \.self) { priority in
                            Text(priority.displayName).tag(priority)
                        }
                    }
                    Toggle("Начать сразу", isOn: $startImmediately)
                }
            }
            .formStyle(.grouped)

            HStack {
                Text("валидных ссылок: \(validURLs.count)")
                    .font(.caption)
                    .foregroundStyle(validURLs.isEmpty ? Color.secondary : Color.green)
                if let probeMessage {
                    Text(probeMessage)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer()
            }
            .padding(.horizontal)
            .padding(.top, 4)

            if let errorMessage {
                Text(errorMessage)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .padding(.horizontal)
            }

            HStack {
                Button("Отмена") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Spacer()
                Button("Проверить") { probe() }
                    .disabled(isAdding || validURLs.isEmpty)
                Button(validURLs.count > 1 ? "Добавить \(validURLs.count)" : "Добавить") { add() }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                    .disabled(isAdding || validURLs.isEmpty || !isChecksumValid)
            }
            .padding()
        }
        .frame(width: 560, height: 540)
        .onAppear {
            category = manager.settings.categories.last ?? "Прочее"
            parts = manager.settings.defaultParts
        }
    }

    private var validURLs: [String] {
        urlText
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .flatMap { BatchURLExpander.expand($0) }
            .filter { URLHelpers.isDownloadableURL($0) }
    }

    private var isChecksumValid: Bool {
        checksum.isEmpty || (checksum.count == 64 && checksum.allSatisfy(\.isHexDigit))
    }

    private var customHeaders: [String: String] {
        headersText
            .components(separatedBy: .newlines)
            .reduce(into: [:]) { result, line in
                guard let colon = line.firstIndex(of: ":") else { return }
                let key = String(line[..<colon]).trimmingCharacters(in: .whitespaces)
                let value = String(line[line.index(after: colon)...]).trimmingCharacters(in: .whitespaces)
                if !key.isEmpty && !value.isEmpty {
                    result[key] = value
                }
            }
    }

    private func add() {
        isAdding = true
        errorMessage = nil
        Task {
            do {
                for url in validURLs {
                    _ = try await manager.addDownload(
                        urlString: url,
                        fileName: validURLs.count == 1 ? fileName : nil,
                        category: category,
                        parts: parts,
                        priority: priority,
                        startImmediately: startImmediately,
                        referrer: URL(string: referrer),
                        headers: customHeaders,
                        checksumSHA256: checksum.isEmpty ? nil : checksum,
                        speedLimitBytesPerSecond: perDownloadLimitKB > 0 ? Int64(perDownloadLimitKB * 1024) : nil
                    )
                }
                await MainActor.run {
                    isAdding = false
                    dismiss()
                }
            } catch {
                await MainActor.run {
                    isAdding = false
                    errorMessage = error.localizedDescription
                }
            }
        }
    }

    private func probe() {
        isAdding = true
        errorMessage = nil
        probeMessage = nil
        Task {
            do {
                guard let first = validURLs.first, let url = URL(string: first) else {
                    throw DownloadManagerError.invalidURL
                }
                var probeHeaders = customHeaders
                if let referrerURL = URL(string: referrer) {
                    probeHeaders["Referer"] = referrerURL.absoluteString
                }
                let probe = try await URLProber.probe(url: url, headers: probeHeaders, proxy: manager.settings.proxy)
                await MainActor.run {
                    fileName = probe.suggestedFileName
                    let size = probe.totalBytes.map { ByteFormat.string($0) } ?? "размер неизвестен"
                    let range = probe.supportsRanges ? "докачка/части поддерживаются" : "один поток"
                    probeMessage = "\(size) · \(range)"
                    errorMessage = nil
                    isAdding = false
                }
            } catch {
                await MainActor.run {
                    errorMessage = error.localizedDescription
                    isAdding = false
                }
            }
        }
    }
}
