import SwiftUI
import SwiftLoadCore

struct TorrentFilePickerView: View {
    @EnvironmentObject private var manager: DownloadManager
    @Environment(\.dismiss) private var dismiss

    let sourceURL: URL
    @State private var metadata: TorrentMetadata?
    @State private var selectedIndices = Set<Int>()
    @State private var errorMessage: String?
    @State private var isAdding = false
    @State private var speedLimitKB = 0

    private var selectedBytes: Int64 {
        guard let metadata else { return 0 }
        return metadata.files.enumerated().reduce(0) { partial, pair in
            selectedIndices.contains(pair.offset) ? partial + pair.element.size : partial
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            if let metadata {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(alignment: .top) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(metadata.name)
                                .font(.headline)
                                .lineLimit(1)
                            Text("\(metadata.files.count) файлов · всего \(ByteFormat.string(metadata.totalSize))")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("Все") { selectedIndices = Set(metadata.files.indices) }
                        Button("Ничего") { selectedIndices.removeAll() }
                    }
                    .padding(.horizontal)
                    .padding(.top)

                    List {
                        ForEach(Array(metadata.files.enumerated()), id: \.offset) { index, file in
                            Toggle(isOn: binding(for: index)) {
                                HStack {
                                    VStack(alignment: .leading) {
                                        Text(file.path)
                                            .lineLimit(1)
                                            .truncationMode(.middle)
                                        Text(ByteFormat.string(file.size))
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                }
                            }
                            .toggleStyle(.checkbox)
                        }
                    }
                    .frame(minHeight: 250)
                }
            } else {
                VStack(spacing: 12) {
                    ProgressView()
                    Text(errorMessage ?? "Читаю torrent-файл…")
                        .foregroundStyle(errorMessage == nil ? Color.secondary : Color.red)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }

            Divider()
            HStack {
                Text("Выбрано: \(ByteFormat.string(selectedBytes))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Picker("Лимит", selection: $speedLimitKB) {
                    Text("Без лимита").tag(0)
                    ForEach([256, 512, 1024, 2048, 5120, 10240], id: \.self) { value in
                        Text("\(value) КБ/с").tag(value)
                    }
                }
                .pickerStyle(.menu)
                .frame(width: 150)
                Button("Отмена") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Добавить torrent") { add() }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                    .disabled(isAdding || metadata == nil || selectedIndices.isEmpty)
            }
            .padding()
        }
        .frame(width: 620, height: 430)
        .onAppear(perform: load)
    }

    private func binding(for index: Int) -> Binding<Bool> {
        Binding(
            get: { selectedIndices.contains(index) },
            set: { isSelected in
                if isSelected {
                    selectedIndices.insert(index)
                } else {
                    selectedIndices.remove(index)
                }
            }
        )
    }

    private func load() {
        do {
            let parsed = try TorrentMetadataParser.parse(fileAt: sourceURL)
            metadata = parsed
            selectedIndices = Set(parsed.files.indices)
        } catch {
            errorMessage = "Не удалось прочитать torrent-файл"
        }
    }

    private func add() {
        guard metadata != nil else { return }
        isAdding = true
        Task {
            do {
                _ = try await manager.addTorrentFile(
                    at: sourceURL,
                    selectedFileIndices: Array(selectedIndices),
                    speedLimitBytesPerSecond: speedLimitKB > 0 ? Int64(speedLimitKB * 1024) : nil,
                    startImmediately: true
                )
                await MainActor.run { dismiss() }
            } catch {
                await MainActor.run {
                    errorMessage = error.localizedDescription
                    isAdding = false
                }
            }
        }
    }
}
