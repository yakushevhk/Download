import SwiftUI
import UniformTypeIdentifiers
import SwiftLoadCore
#if canImport(AppKit)
import AppKit
#endif

struct RootView: View {
    @EnvironmentObject private var manager: DownloadManager
    @State private var sidebarSelection: String? = "all"
    @State private var selectedIDs = Set<UUID>()
    @State private var showingAddDownload = false
    @State private var showingWebsiteCopy = false
    @State private var errorMessage: String?

    private var filteredDownloads: [DownloadItem] {
        switch sidebarSelection ?? "all" {
        case "all":
            return manager.downloads
        case "active":
            return manager.downloads.filter { !$0.isFinished }
        case "completed":
            return manager.downloads.filter { $0.status == .completed }
        case "failed":
            return manager.downloads.filter { $0.status == .failed }
        case let key where key.hasPrefix("category:"):
            let category = String(key.dropFirst("category:".count))
            return manager.downloads.filter { $0.category == category }
        default:
            return manager.downloads
        }
    }

    private var selectedItems: [DownloadItem] {
        manager.downloads.filter { selectedIDs.contains($0.id) }
    }

    var body: some View {
        NavigationSplitView {
            List(selection: $sidebarSelection) {
                Section("Загрузки") {
                    sidebarRow("Все", systemImage: "tray.full", key: "all", count: manager.downloads.count)
                    sidebarRow("Активные", systemImage: "arrow.down.circle", key: "active", count: manager.downloads.filter { !$0.isFinished }.count)
                    sidebarRow("Завершённые", systemImage: "checkmark.circle", key: "completed", count: manager.downloads.filter { $0.status == .completed }.count)
                    sidebarRow("Ошибки", systemImage: "exclamationmark.triangle", key: "failed", count: manager.downloads.filter { $0.status == .failed }.count)
                }
                Section("Категории") {
                    ForEach(manager.settings.categories, id: \.self) { category in
                        sidebarRow(category, systemImage: icon(for: category), key: "category:\(category)", count: manager.downloads.filter { $0.category == category }.count)
                    }
                }
            }
            .listStyle(.sidebar)
            .frame(minWidth: 210)
        } detail: {
            VStack(spacing: 0) {
                if let clipboardURL = manager.clipboardCandidate {
                    clipboardBanner(clipboardURL)
                }
                downloadsList
                if let selected = filteredDownloads.first(where: { selectedIDs.contains($0.id) }) {
                    Divider()
                    DownloadDetailView(item: selected)
                        .frame(height: 170)
                        .padding(.horizontal)
                }
            }
            .toolbar { toolbarContent }
            .sheet(isPresented: $showingAddDownload) {
                AddDownloadView()
                    .environmentObject(manager)
            }
            .sheet(isPresented: $showingWebsiteCopy) {
                WebsiteCopyView()
                    .environmentObject(manager)
            }
            .alert("Ошибка", isPresented: Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })) {
                Button("OK") { errorMessage = nil }
            } message: {
                Text(errorMessage ?? "")
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .swiftLoadAddDownload)) { _ in
            showingAddDownload = true
        }
        .onDrop(of: [.text, .url], isTargeted: nil) { providers in
            handleDrop(providers)
            return true
        }
    }

    private func sidebarRow(_ title: String, systemImage: String, key: String, count: Int) -> some View {
        HStack {
            Label(title, systemImage: systemImage)
            Spacer()
            Text("\(count)")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .tag(key)
    }

    private func icon(for category: String) -> String {
        switch category {
        case "Видео": return "film"
        case "Музыка": return "music.note"
        case "Программы": return "app"
        case "Документы": return "doc.text"
        case "Архивы": return "archivebox"
        default: return "folder"
        }
    }

    private var downloadsList: some View {
        Group {
            if filteredDownloads.isEmpty {
                ContentUnavailableView {
                    Label("Нет загрузок", systemImage: "arrow.down.doc")
                } description: {
                    Text("Нажмите + или перетащите ссылку в окно.")
                } actions: {
                    Button("Добавить загрузку") { showingAddDownload = true }
                }
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(filteredDownloads) { item in
                            DownloadRowView(item: item)
                                .frame(maxWidth: .infinity, minHeight: 58, alignment: .leading)
                                .padding(.horizontal, 12)
                                .background(selectedIDs.contains(item.id) ? Color.accentColor.opacity(0.22) : Color.clear)
                                .contentShape(Rectangle())
                                .onTapGesture {
                                    if NSEvent.modifierFlags.contains(.command) {
                                        if selectedIDs.contains(item.id) {
                                            selectedIDs.remove(item.id)
                                        } else {
                                            selectedIDs.insert(item.id)
                                        }
                                    } else {
                                        selectedIDs = [item.id]
                                    }
                                }
                                .contextMenu { contextMenu(for: item) }
                            Divider()
                                .padding(.leading, 52)
                        }
                    }
                    .padding(.vertical, 4)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        ToolbarItemGroup(placement: .primaryAction) {
            Menu {
                Button("Новая загрузка…") { showingAddDownload = true }
                Button("Скачать сайт…") { showingWebsiteCopy = true }
                Divider()
                Button("Экспортировать список…") { exportList() }
                Button("Импортировать список…") { importList() }
            } label: {
                Label("Добавить", systemImage: "plus")
            }
            .keyboardShortcut("n", modifiers: .command)

            Button {
                resumeSelected()
            } label: {
                Label("Старт", systemImage: "play.fill")
            }
            .disabled(!selectedItems.contains { $0.status.canStart })

            Button {
                selectedItems.forEach { manager.pauseDownload(id: $0.id) }
            } label: {
                Label("Пауза", systemImage: "pause.fill")
            }
            .disabled(!selectedItems.contains { $0.status == .downloading })

            Button {
                selectedItems.forEach { manager.cancelDownload(id: $0.id) }
            } label: {
                Label("Отмена", systemImage: "xmark.circle")
            }
            .disabled(selectedItems.isEmpty)

            Button(role: .destructive) {
                selectedItems.forEach { manager.removeDownload(id: $0.id) }
                selectedIDs.removeAll()
            } label: {
                Label("Удалить", systemImage: "trash")
            }
            .disabled(selectedItems.isEmpty)
        }
    }

    @ViewBuilder
    private func contextMenu(for item: DownloadItem) -> some View {
        if item.status.canStart {
            Button("Старт") { Task { await manager.startDownload(id: item.id) } }
        }
        if item.status == .downloading {
            Button("Пауза") { manager.pauseDownload(id: item.id) }
        }
        if item.status == .failed {
            Button("Повторить") { Task { await manager.startDownload(id: item.id) } }
            Button("Начать заново") { manager.restartDownload(id: item.id) }
        }
        if let finalPath = item.finalPath {
            Button("Показать в Finder") {
                NSWorkspace.shared.activateFileViewerSelecting([finalPath])
            }
            Button("Открыть") {
                NSWorkspace.shared.open(finalPath)
            }
        }
        Divider()
        Menu("Приоритет") {
            ForEach(DownloadPriority.allCases, id: \.self) { priority in
                Button(priority.displayName) { manager.setPriority(priority, for: item.id) }
            }
        }
        Menu("Категория") {
            ForEach(manager.settings.categories, id: \.self) { category in
                Button(category) { manager.setCategory(category, for: item.id) }
            }
        }
        Divider()
        Button("Копировать URL") {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(item.url.absoluteString, forType: .string)
        }
        Button("Удалить из списка", role: .destructive) { manager.removeDownload(id: item.id) }
    }

    private func resumeSelected() {
        for item in selectedItems where item.status.canStart {
            Task { await manager.startDownload(id: item.id) }
        }
    }

    private func exportList() {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "swiftload-downloads.json"
        panel.allowedContentTypes = [.json]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try manager.exportState(to: url)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func importList() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            _ = try manager.importState(from: url)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func handleDrop(_ providers: [NSItemProvider]) {
        for provider in providers {
            _ = provider.loadObject(ofClass: String.self) { object, _ in
                guard let text = object else { return }
                let urls = text
                    .components(separatedBy: .newlines)
                    .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                    .filter { URLHelpers.isDownloadableURL($0) }
                guard !urls.isEmpty else { return }
                Task { @MainActor in
                    for url in urls {
                        _ = try? await manager.addDownload(urlString: url, startImmediately: true)
                    }
                }
            }
        }
    }

    private func clipboardBanner(_ url: URL) -> some View {
        HStack(spacing: 12) {
            Image(systemName: "doc.on.clipboard")
            VStack(alignment: .leading, spacing: 2) {
                Text("Ссылка в буфере обмена")
                    .font(.headline)
                Text(url.absoluteString)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer()
            Button("Не сейчас") { manager.dismissClipboardCandidate() }
            Button("Скачать") { manager.acceptClipboardCandidate() }
                .buttonStyle(.borderedProminent)
        }
        .padding(10)
        .background(.blue.opacity(0.12))
    }
}
