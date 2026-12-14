import SwiftUI
import UniformTypeIdentifiers
import SwiftLoadCore
#if canImport(AppKit)
import AppKit
#endif

private actor DropIngestor {
    private var claimed = Set<String>()

    func claim(_ value: String) -> Bool {
        guard !claimed.contains(value) else { return false }
        claimed.insert(value)
        return true
    }
}

private struct SearchFocusModifier: ViewModifier {
    var focused: FocusState<Bool>.Binding

    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(macOS 15.0, *) {
            content.searchFocused(focused)
        } else {
            content
        }
    }
}

struct RootView: View {
    @EnvironmentObject private var manager: DownloadManager
    @State private var sidebarSelection: String? = "all"
    @State private var selectedIDs = Set<UUID>()
    @State private var showingAddDownload = false
    @State private var showingBatchImport = false
    @State private var showingWebsiteCopy = false
    @State private var errorMessage: String?
    @State private var searchText = ""
    @State private var pendingTorrentURL: URL?
    @State private var streamingItem: DownloadItem?
    @State private var previewItem: DownloadItem?
    @State private var refreshLinkItem: DownloadItem?
    @State private var diskDeleteItem: DownloadItem?
    @State private var detailsVisible = true
    @State private var showingShortcuts = false
    @FocusState private var searchFocused: Bool
    @State private var keyMonitor: Any?
    @State private var commandObservers: [NSObjectProtocol] = []

    private static var dropContentTypes: [UTType] {
        var types: [UTType] = [.url, .fileURL, .html, .text, .plainText, .utf8PlainText]
        types += [
            UTType(mimeType: "text/uri-list"),
            UTType(mimeType: "text/html")
        ].compactMap { $0 }
        return types
    }

    private static var droppedTextTypeIdentifiers: [String] {
        [
            UTType(mimeType: "text/uri-list")?.identifier,
            UTType(mimeType: "text/html")?.identifier,
            "text/uri-list",
            "public.html",
            "text/html",
            UTType.utf8PlainText.identifier,
            UTType.plainText.identifier,
            UTType.text.identifier,
            "public.utf8-plain-text",
            "public.plain-text",
            "public.text"
        ].compactMap { $0 }
    }

    private var filteredDownloads: [DownloadItem] {
        switch sidebarSelection ?? "all" {
        case "all":
            return manager.downloads
        case "active":
            return manager.downloads.filter { !$0.isFinished }
        case "queued":
            return manager.downloads.filter { $0.status == .waiting || $0.status == .scheduled }
        case "paused":
            return manager.downloads.filter { $0.status == .paused }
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

    private var visibleDownloads: [DownloadItem] {
        var result = filteredDownloads
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        if !query.isEmpty {
            result = result.filter {
                $0.fileName.localizedCaseInsensitiveContains(query) ||
                $0.url.absoluteString.localizedCaseInsensitiveContains(query) ||
                $0.category.localizedCaseInsensitiveContains(query)
            }
        }
        let ascending = manager.settings.sortAscending
        return result.sorted { lhs, rhs in
            switch manager.settings.sortOrder {
            case .created:
                return ascending ? lhs.createdAt < rhs.createdAt : lhs.createdAt > rhs.createdAt
            case .name:
                return ascending ? lhs.fileName.localizedCaseInsensitiveCompare(rhs.fileName) == .orderedAscending : lhs.fileName.localizedCaseInsensitiveCompare(rhs.fileName) == .orderedDescending
            case .size:
                return ascending ? (lhs.totalBytes ?? -1) < (rhs.totalBytes ?? -1) : (lhs.totalBytes ?? -1) > (rhs.totalBytes ?? -1)
            case .progress:
                return ascending ? lhs.progress < rhs.progress : lhs.progress > rhs.progress
            case .status:
                return ascending ? lhs.status.rawValue < rhs.status.rawValue : lhs.status.rawValue > rhs.status.rawValue
            case .priority:
                return ascending ? lhs.priority < rhs.priority : lhs.priority > rhs.priority
            }
        }
    }

    private var selectedItems: [DownloadItem] {
        manager.downloads.filter { selectedIDs.contains($0.id) }
    }

    var body: some View {
        NavigationSplitView {
            VStack(spacing: 0) {
                List(selection: $sidebarSelection) {
                Section("Загрузки") {
                    sidebarRow("Все", systemImage: "tray.full", key: "all", count: manager.downloads.count)
                    sidebarRow("Незавершённые", systemImage: "arrow.down.circle", key: "active", count: manager.downloads.filter { !$0.isFinished }.count)
                    sidebarRow("В очереди", systemImage: "clock", key: "queued", count: manager.downloads.filter { $0.status == .waiting || $0.status == .scheduled }.count)
                    sidebarRow("Пауза", systemImage: "pause.circle", key: "paused", count: manager.downloads.filter { $0.status == .paused }.count)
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
                StatisticsSummaryView()
                    .environmentObject(manager)
            }
            .frame(minWidth: 210)
        } detail: {
            VStack(spacing: 0) {
                if let clipboardURL = manager.clipboardCandidate {
                    clipboardBanner(clipboardURL)
                }
                activeTransferBanner
                downloadsList
                statusBar
                if detailsVisible, let selected = visibleDownloads.first(where: { selectedIDs.contains($0.id) }) {
                    Divider()
                    DownloadDetailView(item: selected, onStream: { streamingItem = selected }, onPreview: { previewItem = selected }, onRefreshLink: { refreshLinkItem = selected })
                        .frame(height: 318)
                        .padding(.horizontal)
                }
            }
            .toolbar { toolbarContent }
            .searchable(text: $searchText, placement: .toolbar, prompt: "Поиск по имени, URL или категории")
            .modifier(SearchFocusModifier(focused: $searchFocused))
            .sheet(isPresented: $showingAddDownload) {
                AddDownloadView()
                    .environmentObject(manager)
            }
            .sheet(isPresented: $showingBatchImport) {
                BatchImportView()
                    .environmentObject(manager)
            }
            .sheet(isPresented: $showingWebsiteCopy) {
                WebsiteCopyView()
                    .environmentObject(manager)
            }
            .sheet(item: $streamingItem) { item in
                StreamingPlayerView(item: item)
                    .environmentObject(manager)
            }
            .sheet(item: $previewItem) { item in
                FilePreviewView(item: item)
                    .environmentObject(manager)
            }
            .sheet(item: $refreshLinkItem) { item in
                RefreshLinkView(item: item)
                    .environmentObject(manager)
            }
            .sheet(isPresented: $showingShortcuts) {
                ShortcutsHelpView()
            }
            .sheet(isPresented: Binding(get: { pendingTorrentURL != nil }, set: { if !$0 { pendingTorrentURL = nil } })) {
                if let pendingTorrentURL {
                    TorrentFilePickerView(sourceURL: pendingTorrentURL)
                        .environmentObject(manager)
                }
            }
            .alert("Ошибка", isPresented: Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })) {
                Button("OK") { errorMessage = nil }
            } message: {
                Text(errorMessage ?? "")
            }
            .confirmationDialog("Удалить файл с диска?", isPresented: Binding(get: { diskDeleteItem != nil }, set: { if !$0 { diskDeleteItem = nil } })) {
                if let item = diskDeleteItem {
                    Button("Удалить файл и запись", role: .destructive) {
                        manager.removeDownload(id: item.id, deleteFile: true)
                        selectedIDs.remove(item.id)
                        diskDeleteItem = nil
                    }
                }
                Button("Отмена", role: .cancel) { diskDeleteItem = nil }
            } message: {
                if let item = diskDeleteItem {
                    Text("«\(item.fileName)» будет удалён вместе с файлом на диске. Это действие нельзя отменить.")
                }
            }
        }
        .onAppear {
            installCommandObservers()
            installKeyboardMonitor()
        }
        .onDisappear {
            removeCommandObservers()
            removeKeyboardMonitor()
        }
        .onDrop(of: Self.dropContentTypes, isTargeted: nil) { providers in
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

    private var activeTransferItems: [DownloadItem] {
        manager.downloads.filter { $0.status.isActive }
    }

    private var activeTransferProgress: Double {
        let items = activeTransferItems
        let sized = items.filter { ($0.totalBytes ?? 0) > 0 }
        guard !sized.isEmpty else {
            guard !items.isEmpty else { return 0 }
            return items.reduce(0) { $0 + $1.progress } / Double(items.count)
        }
        let total = sized.reduce(Int64(0)) { $0 + ($1.totalBytes ?? 0) }
        let downloaded = sized.reduce(Int64(0)) { $0 + min($1.downloadedBytes, $1.totalBytes ?? $1.downloadedBytes) }
        guard total > 0 else { return 0 }
        return min(1, Double(downloaded) / Double(total))
    }

    private var activeTransferRemainingBytes: Int64? {
        let sized = activeTransferItems.filter { ($0.totalBytes ?? 0) > 0 }
        guard !sized.isEmpty else { return nil }
        let total = sized.reduce(Int64(0)) { $0 + ($1.totalBytes ?? 0) }
        let downloaded = sized.reduce(Int64(0)) { $0 + min($1.downloadedBytes, $1.totalBytes ?? $1.downloadedBytes) }
        return max(0, total - downloaded)
    }

    private var activeTransferBanner: some View {
        Group {
            if !activeTransferItems.isEmpty {
                HStack(spacing: 12) {
                    ZStack {
                        Circle()
                            .stroke(Color.secondary.opacity(0.18), lineWidth: 4)
                        Circle()
                            .trim(from: 0, to: CGFloat(activeTransferProgress))
                            .stroke(Color.blue, style: StrokeStyle(lineWidth: 4, lineCap: .round))
                            .rotationEffect(.degrees(-90))
                        Text(ByteFormat.percent(activeTransferProgress))
                            .font(.system(size: 9, weight: .semibold).monospacedDigit())
                    }
                    .frame(width: 38, height: 38)

                    VStack(alignment: .leading, spacing: 2) {
                        Text("Активная передача")
                            .font(.caption.weight(.semibold))
                        Text("Активно: \(activeTransferItems.count) · \(ByteFormat.speed(manager.totalSpeedBytesPerSecond))")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    if let remaining = activeTransferRemainingBytes {
                        VStack(alignment: .trailing, spacing: 2) {
                            Text("Осталось")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                            Text(ByteFormat.string(remaining))
                                .font(.caption.monospacedDigit().weight(.medium))
                        }
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 7)
                .background(.bar)
                .overlay(alignment: .bottom) {
                    Divider()
                }
            }
        }
    }

    private var statusBar: some View {
        let selectedBytes = selectedItems.reduce(Int64(0)) { $0 + $1.downloadedBytes }
        let freeBytes = URLHelpers.freeDiskSpaceBytes(at: manager.settings.downloadDirectory)
        return HStack(spacing: 12) {
            Text("Показано: \(visibleDownloads.count)/\(manager.downloads.count)")
            if !selectedItems.isEmpty {
                Text("Выбрано: \(selectedItems.count) · \(ByteFormat.string(selectedBytes))")
            }
            Spacer()
            Text("Скорость: \(ByteFormat.speed(manager.totalSpeedBytesPerSecond))")
            Text("Свободно: \(ByteFormat.string(freeBytes))")
        }
        .font(.caption2)
        .foregroundStyle(.secondary)
        .padding(.horizontal, 12)
        .padding(.vertical, 4)
        .background(.bar)
    }

    private var downloadsList: some View {
        Group {
            if visibleDownloads.isEmpty {
                if manager.downloads.isEmpty {
                    ContentUnavailableView {
                        Label("Нет загрузок", systemImage: "arrow.down.doc")
                    } description: {
                        Text("Нажмите +, ⌘V с готовой ссылкой или перетащите ссылку в окно.")
                    } actions: {
                        Button("Добавить загрузку") { showingAddDownload = true }
                    }
                } else {
                    ContentUnavailableView {
                        Label("Ничего не найдено", systemImage: "magnifyingglass")
                    } description: {
                        Text("Попробуйте изменить поисковый запрос или выбрать другой фильтр.")
                    } actions: {
                        if !searchText.isEmpty {
                            Button("Сбросить поиск") {
                                searchText = ""
                                releaseSearchFocus()
                            }
                        }
                        Button("Показать все") {
                            sidebarSelection = "all"
                            searchText = ""
                            releaseSearchFocus()
                        }
                    }
                }
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(visibleDownloads) { item in
                            DownloadRowView(item: item, compact: manager.settings.compactRows, isSelected: selectedIDs.contains(item.id))
                                .id("\(item.id.uuidString)-\(manager.settings.compactRows)")
                                .frame(maxWidth: .infinity, minHeight: manager.settings.compactRows ? 38 : 58, alignment: .leading)
                                .padding(.horizontal, 12)
                                .background(selectedIDs.contains(item.id) ? Color.accentColor.opacity(0.22) : Color.clear)
                                .contentShape(Rectangle())
                                .onTapGesture(count: 2) {
                                    releaseSearchFocus()
                                    selectedIDs = [item.id]
                                    if manager.canStream(item) {
                                        streamingItem = item
                                    } else {
                                        previewItem = item
                                    }
                                }
                                .onTapGesture {
                                    releaseSearchFocus()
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
                    .keyboardShortcut("n", modifiers: .command)
                Button("Вставить ссылку и скачать") { pasteClipboardDownloads(showErrors: true) }
                    .keyboardShortcut("v", modifiers: [.command, .option])
                Button("Добавить torrent-файл…") { chooseTorrentFile() }
                Button("Пакетное добавление ссылок…") { showingBatchImport = true }
                Button("Скачать сайт…") { showingWebsiteCopy = true }
                Divider()
                Button("Экспортировать список…") { exportList() }
                Button("Импортировать список…") { importList() }
            } label: {
                Label("Добавить", systemImage: "plus")
            }

            Menu {
                Menu("Сортировка") {
                    ForEach(DownloadSortOrder.allCases, id: \.self) { order in
                        Button {
                            manager.settings.sortOrder = order
                        } label: {
                            if manager.settings.sortOrder == order {
                                Label(order.displayName, systemImage: "checkmark")
                            } else {
                                Text(order.displayName)
                            }
                        }
                    }
                    Divider()
                    Button(manager.settings.sortAscending ? "Сначала большие/новые" : "Сначала маленькие/старые") {
                        manager.settings.sortAscending.toggle()
                    }
                }
                Divider()
                Button("Старт всех") { manager.resumeAll() }
                Button("Пауза всех") { manager.pauseAll() }
                Divider()
                Button("Очистить завершённые") { manager.clearFinished(statuses: [.completed]) }
                Button("Очистить ошибки и отменённые") { manager.clearFinished(statuses: [.failed, .canceled]) }
            } label: {
                Label("Список", systemImage: "ellipsis.circle")
            }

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

    private func canRefreshLink(_ item: DownloadItem) -> Bool {
        guard item.status.canStart || item.status == .canceled else { return false }
        return ["http", "https"].contains(item.url.scheme?.lowercased() ?? "")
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
        if canRefreshLink(item) {
            Button("Обновить ссылку…") { refreshLinkItem = item }
        }
        if manager.canStream(item) {
            Button("Смотреть поток") { streamingItem = item }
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
        Menu("Лимит скорости") {
            Button("Без лимита") { manager.setSpeedLimit(bytesPerSecond: nil, for: item.id) }
            ForEach([256, 512, 1024, 2048, 5120, 10240], id: \.self) { kbytes in
                Button("\(kbytes) КБ/с") { manager.setSpeedLimit(bytesPerSecond: Int64(kbytes * 1024), for: item.id) }
            }
        }
        Divider()
        Button("Копировать URL") {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(item.url.absoluteString, forType: .string)
        }
        if let finalPath = item.finalPath {
            Button("Копировать путь к файлу") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(finalPath.path, forType: .string)
            }
        }
        Button("Удалить из списка", role: .destructive) { manager.removeDownload(id: item.id) }
        if item.finalPath != nil {
            Button("Удалить из списка и с диска…", role: .destructive) { diskDeleteItem = item }
        }
    }

    private func resumeSelected() {
        for item in selectedItems where item.status.canStart {
            Task { await manager.startDownload(id: item.id) }
        }
    }

    private var firstSelectedItem: DownloadItem? {
        visibleDownloads.first { selectedIDs.contains($0.id) } ?? selectedItems.first
    }

    private func openSelectedFile() {
        guard let path = firstSelectedItem?.finalPath else { return }
        NSWorkspace.shared.open(path)
    }

    private func revealSelectedFile() {
        guard let path = firstSelectedItem?.finalPath else { return }
        NSWorkspace.shared.activateFileViewerSelecting([path])
    }

    private func copySelectedURL() {
        guard let item = firstSelectedItem else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(item.url.absoluteString, forType: .string)
    }

    private func refreshSelectedLink() {
        guard let item = firstSelectedItem, canRefreshLink(item) else { return }
        refreshLinkItem = item
    }

    private func previewSelectedFile() {
        guard let item = firstSelectedItem else { return }
        previewItem = item
    }

    private func clipboardDownloadURLs() -> [String] {
        var textParts: [String] = []
        if let string = NSPasteboard.general.string(forType: .string) {
            textParts.append(string)
        }
        if let url = NSPasteboard.general.string(forType: .URL) {
            textParts.append(url)
        }
        return ClipboardURLParser.downloadableURLs(in: textParts.joined(separator: "\n"))
    }

    private func pasteClipboardDownloads(showErrors: Bool) {
        let urls = clipboardDownloadURLs()
        guard !urls.isEmpty else {
            if showErrors { errorMessage = "В буфере обмена нет ссылки, которую можно скачать." }
            return
        }
        Task { @MainActor in
            var failures: [String] = []
            for url in urls {
                do {
                    _ = try await manager.addDownload(urlString: url, startImmediately: true)
                } catch {
                    failures.append(error.localizedDescription)
                }
            }
            if !failures.isEmpty {
                errorMessage = failures.joined(separator: "\n")
            }
        }
    }

    private func installCommandObservers() {
        guard commandObservers.isEmpty else { return }
        let center = NotificationCenter.default
        let handlers: [(Notification.Name, () -> Void)] = [
            (.swiftLoadAddDownload, { showingAddDownload = true }),
            (.swiftLoadPasteDownload, { pasteClipboardDownloads(showErrors: true) }),
            (.swiftLoadBatchImport, { showingBatchImport = true }),
            (.swiftLoadAddTorrent, { chooseTorrentFile() }),
            (.swiftLoadWebsiteCopy, { showingWebsiteCopy = true }),
            (.swiftLoadStartSelected, { resumeSelected() }),
            (.swiftLoadPauseSelected, { selectedItems.forEach { manager.pauseDownload(id: $0.id) } }),
            (.swiftLoadRestartSelected, { selectedItems.forEach { manager.restartDownload(id: $0.id) } }),
            (.swiftLoadCancelSelected, { selectedItems.forEach { manager.cancelDownload(id: $0.id) } }),
            (.swiftLoadRemoveSelected, {
                selectedItems.forEach { manager.removeDownload(id: $0.id) }
                selectedIDs.removeAll()
            }),
            (.swiftLoadOpenSelected, { openSelectedFile() }),
            (.swiftLoadRevealSelected, { revealSelectedFile() }),
            (.swiftLoadCopySelectedURL, { copySelectedURL() }),
            (.swiftLoadRefreshLinkSelected, { refreshSelectedLink() }),
            (.swiftLoadPreviewSelected, { previewSelectedFile() }),
            (.swiftLoadToggleDetails, { detailsVisible.toggle() }),
            (.swiftLoadSelectAll, { selectedIDs = Set(visibleDownloads.map(\.id)) }),
            (.swiftLoadShowShortcuts, { showingShortcuts = true }),
            (.swiftLoadFocusSearch, { focusSearch() })
        ]
        for (name, handler) in handlers {
            commandObservers.append(center.addObserver(forName: name, object: nil, queue: .main) { _ in
                handler()
            })
        }
    }

    private func removeCommandObservers() {
        for observer in commandObservers {
            NotificationCenter.default.removeObserver(observer)
        }
        commandObservers.removeAll()
    }

    private func installKeyboardMonitor() {
        guard keyMonitor == nil else { return }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            if NSApp.keyWindow?.isSheet == true { return event }
            let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
            if event.keyCode == 53, flags.isEmpty, searchFocused {
                if searchText.isEmpty {
                    releaseSearchFocus()
                } else {
                    searchText = ""
                }
                return nil
            }
            guard !event.isARepeat, !Self.isEditingText else { return event }
            if flags == .command {
                switch event.keyCode {
                case 0 where !visibleDownloads.isEmpty:
                    selectedIDs = Set(visibleDownloads.map(\.id))
                    return nil
                case 51 where !selectedItems.isEmpty:
                    selectedItems.forEach { manager.removeDownload(id: $0.id) }
                    selectedIDs.removeAll()
                    return nil
                case 9 where !clipboardDownloadURLs().isEmpty:
                    pasteClipboardDownloads(showErrors: false)
                    return nil
                default:
                    break
                }
            }

            if flags.isEmpty || flags == .shift {
                switch event.keyCode {
                case 125:
                    moveSelection(delta: 1, extending: flags.contains(.shift))
                    return nil
                case 126:
                    moveSelection(delta: -1, extending: flags.contains(.shift))
                    return nil
                case 36, 76:
                    if flags.isEmpty, firstSelectedItem?.finalPath != nil {
                        openSelectedFile()
                        return nil
                    }
                case 49:
                    if flags.isEmpty, firstSelectedItem != nil {
                        previewSelectedFile()
                        return nil
                    }
                case 53:
                    if flags.isEmpty, !selectedIDs.isEmpty {
                        selectedIDs.removeAll()
                        return nil
                    }
                default:
                    break
                }
            }
            return event
        }
    }

    private func removeKeyboardMonitor() {
        if let keyMonitor {
            NSEvent.removeMonitor(keyMonitor)
            self.keyMonitor = nil
        }
    }

    private static var isEditingText: Bool {
        guard let responder = NSApp.keyWindow?.firstResponder else { return false }
        if let textView = responder as? NSTextView { return textView.isEditable }
        return responder is NSTextField || responder is NSSearchField
    }

    private func focusSearch() {
        searchFocused = true
        DispatchQueue.main.async {
            guard let window = NSApp.keyWindow,
                  let searchField = Self.findSearchField(in: window.contentView) else { return }
            window.makeFirstResponder(searchField)
        }
    }

    private func releaseSearchFocus() {
        searchFocused = false
        if Self.isEditingText {
            NSApp.keyWindow?.makeFirstResponder(nil)
        }
    }

    private static func findSearchField(in view: NSView?) -> NSSearchField? {
        guard let view else { return nil }
        if let searchField = view as? NSSearchField { return searchField }
        for subview in view.subviews {
            if let found = findSearchField(in: subview) { return found }
        }
        return nil
    }

    private func moveSelection(delta: Int, extending: Bool) {
        guard !visibleDownloads.isEmpty else { return }
        let currentIndex = visibleDownloads.firstIndex { selectedIDs.contains($0.id) }
        let nextIndex = min(max((currentIndex ?? (delta > 0 ? -1 : 0)) + delta, 0), visibleDownloads.count - 1)
        let id = visibleDownloads[nextIndex].id
        if extending {
            selectedIDs.insert(id)
        } else {
            selectedIDs = [id]
        }
    }

    private func chooseTorrentFile() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = UTType(filenameExtension: "torrent").map { [$0] } ?? [.data]
        panel.allowsMultipleSelection = true
        guard panel.runModal() == .OK else { return }
        var urls = panel.urls
        if pendingTorrentURL == nil, let first = urls.first {
            pendingTorrentURL = first
            urls.removeFirst()
        }
        for url in urls {
            Task {
                do {
                    _ = try await manager.addTorrentFile(at: url)
                } catch {
                    errorMessage = error.localizedDescription
                }
            }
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
        let alert = NSAlert()
        alert.messageText = "Как импортировать список?"
        alert.informativeText = "Объединение пропускает загрузки с уже существующими URL. Замена восстанавливает список, настройки и статистику полностью."
        alert.addButton(withTitle: "Объединить")
        alert.addButton(withTitle: "Заменить всё")
        alert.addButton(withTitle: "Отмена")
        let response = alert.runModal()
        guard response != .alertThirdButtonReturn else { return }
        do {
            _ = try manager.importState(from: url, replaceExisting: response == .alertSecondButtonReturn)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func handleDrop(_ providers: [NSItemProvider]) {
        let ingestor = DropIngestor()
        for provider in providers {
            loadDroppedURL(from: provider, ingestor: ingestor)
            loadDroppedText(from: provider, ingestor: ingestor)
        }
    }

    private func loadDroppedURL(from provider: NSItemProvider, ingestor: DropIngestor) {
        let identifiers = [UTType.url.identifier, UTType.fileURL.identifier]
        guard let identifier = identifiers.first(where: { provider.hasItemConformingToTypeIdentifier($0) }) else { return }
        provider.loadItem(forTypeIdentifier: identifier, options: nil) { item, _ in
            let url: URL?
            switch item {
            case let value as URL:
                url = value
            case let value as String:
                url = URL(string: value)
            case let value as Data:
                url = URL(string: String(decoding: value, as: UTF8.self))
            default:
                url = nil
            }
            guard let url else { return }
            Task { @MainActor in
                await handleDroppedURL(url, ingestor: ingestor)
            }
        }
    }

    private func loadDroppedText(from provider: NSItemProvider, ingestor: DropIngestor) {
        let identifiers = Self.droppedTextTypeIdentifiers
        var candidates: [String] = []
        for identifier in identifiers + provider.registeredTypeIdentifiers where !candidates.contains(identifier) {
            if identifiers.contains(identifier) {
                guard provider.hasItemConformingToTypeIdentifier(identifier) else { continue }
            }
            candidates.append(identifier)
        }
        for identifier in candidates {
            provider.loadItem(forTypeIdentifier: identifier, options: nil) { item, _ in
                if item == nil {
                    provider.loadDataRepresentation(forTypeIdentifier: identifier) { data, _ in
                        if let data {
                            processDroppedRepresentation(data, ingestor: ingestor)
                        }
                    }
                    return
                }
                processDroppedRepresentation(item, ingestor: ingestor)
            }
        }
    }

    private func processDroppedRepresentation(_ item: Any?, ingestor: DropIngestor) {
        let text: String?
        switch item {
        case let value as String:
            text = value
        case let value as Data:
            text = String(data: value, encoding: .utf8) ?? String(data: value, encoding: .utf16)
        case let value as NSAttributedString:
            text = value.string
        case let value as URL:
            text = value.absoluteString
        default:
            text = nil
        }
        guard let text else { return }
        let urls = DroppedURLParser.downloadableURLs(in: text)
        guard !urls.isEmpty else { return }
        Task { @MainActor in
            for url in urls {
                await addDroppedDownload(url, ingestor: ingestor)
            }
        }
    }

    @MainActor
    private func handleDroppedURL(_ url: URL, ingestor: DropIngestor) async {
        if url.isFileURL, url.pathExtension.lowercased() == "torrent" {
            guard await ingestor.claim(url.standardizedFileURL.path) else { return }
            if pendingTorrentURL == nil {
                pendingTorrentURL = url
            } else {
                do {
                    _ = try await manager.addTorrentFile(at: url)
                } catch {
                    errorMessage = error.localizedDescription
                }
            }
            return
        }

        let candidate = url.absoluteString
        guard URLHelpers.isDownloadableURL(candidate) else { return }
        await addDroppedDownload(candidate, ingestor: ingestor)
    }

    @MainActor
    private func addDroppedDownload(_ url: String, ingestor: DropIngestor) async {
        guard await ingestor.claim(url) else { return }
        _ = try? await manager.addDownload(urlString: url, startImmediately: true)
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
