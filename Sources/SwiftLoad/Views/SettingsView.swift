import SwiftUI
import SwiftLoadCore
#if canImport(AppKit)
import AppKit
#endif

struct SettingsView: View {
    @EnvironmentObject private var manager: DownloadManager
    @State private var categoriesText = ""
    @State private var installingTool: ExternalToolInstaller.Tool?
    @State private var installMessage: String?
    @State private var apiCheckMessage: String?
    @State private var customTrackersText = ""
    @State private var additionalVideoDomainsText = ""
    @State private var trackerUpdateMessage: String?
    @State private var isUpdatingTrackers = false
    @State private var showingNetworkDiagnostics = false

    private var speedLimitMB: Binding<Double> {
        Binding(
            get: { Double(manager.settings.globalSpeedLimitBytesPerSecond) / 1024.0 / 1024.0 },
            set: { manager.settings.globalSpeedLimitBytesPerSecond = Int64(max(0, $0) * 1024 * 1024) }
        )
    }

    var body: some View {
        TabView {
            generalTab
                .tabItem { Label("Основные", systemImage: "gear") }
            networkTab
                .tabItem { Label("Сеть", systemImage: "network") }
            appearanceTab
                .tabItem { Label("Вид", systemImage: "paintbrush") }
            scheduleTab
                .tabItem { Label("Расписание", systemImage: "calendar") }
            integrationTab
                .tabItem { Label("Интеграции", systemImage: "puzzlepiece.extension") }
        }
        .padding()
        .onAppear {
            categoriesText = manager.settings.categories.joined(separator: ", ")
            customTrackersText = manager.settings.torrentNetwork.customTrackers.joined(separator: "\n")
            additionalVideoDomainsText = manager.settings.additionalVideoDomains.joined(separator: ", ")
        }
        .onChange(of: additionalVideoDomainsText) { _, newValue in
            manager.settings.additionalVideoDomains = VideoPageDetector.parseAdditionalDomains(newValue)
        }
        .sheet(isPresented: $showingNetworkDiagnostics) {
            NetworkDiagnosticsView()
                .environmentObject(manager)
        }
    }

    private var generalTab: some View {
        Form {
            Section("Папки и категории") {
                HStack {
                    VStack(alignment: .leading) {
                        Text("Папка загрузок")
                        Text(manager.settings.downloadDirectory.path)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    Spacer()
                    Button("Выбрать…") { chooseDownloadDirectory() }
                }
                Toggle("Раскладывать по категориям", isOn: $manager.settings.useCategorySubfolders)
                Toggle("Определять категорию по типу файла", isOn: $manager.settings.autoCategorizeDownloads)
                TextField("Категории через запятую", text: $categoriesText, onCommit: saveCategories)
                    .textFieldStyle(.roundedBorder)
            }

            Section("Поведение") {
                Stepper("Одновременных загрузок: \(manager.settings.maxConcurrentDownloads)", value: $manager.settings.maxConcurrentDownloads, in: 1...10)
                Stepper("Частей по умолчанию: \(manager.settings.defaultParts)", value: $manager.settings.defaultParts, in: 1...manager.settings.maximumParts)
                Stepper("Максимум частей: \(manager.settings.maximumParts)", value: $manager.settings.maximumParts, in: 1...64)
                Toggle("Не давать Mac уснуть во время загрузок", isOn: $manager.settings.preventSleepWhileDownloading)
                Toggle("Показывать уведомления о завершении", isOn: $manager.settings.showNotifications)
                Picker("После завершения", selection: $manager.settings.completionAction) {
                    ForEach(CompletionAction.allCases, id: \.self) { action in
                        Text(action.displayName).tag(action)
                    }
                }
                Toggle("Следить за буфером обмена", isOn: $manager.settings.monitorClipboard)
                Toggle("Автоматически добавлять ссылки из буфера", isOn: $manager.settings.autoAddClipboardDownloads)
                    .disabled(!manager.settings.monitorClipboard)
            }
        }
        .formStyle(.grouped)
    }

    private var networkTab: some View {
        Form {
            Section("Скорость") {
                HStack {
                    Text("Глобальный лимит")
                    Spacer()
                    Text(manager.settings.globalSpeedLimitBytesPerSecond == 0 ? "Без лимита" : ByteFormat.speed(Double(manager.settings.globalSpeedLimitBytesPerSecond)))
                        .foregroundStyle(.secondary)
                }
                Slider(value: speedLimitMB, in: 0...100, step: 1)
                Text("0 — без ограничения. Ограничение применяется ко всем активным сегментам суммарно.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("Прокси") {
                Toggle("Использовать прокси", isOn: $manager.settings.proxy.isEnabled)
                Picker("Тип", selection: $manager.settings.proxy.type) {
                    ForEach(ProxyType.allCases, id: \.self) { type in
                        Text(type.displayName).tag(type)
                    }
                }
                .disabled(!manager.settings.proxy.isEnabled)
                TextField("Хост", text: $manager.settings.proxy.host)
                    .disabled(!manager.settings.proxy.isEnabled)
                Stepper("Порт: \(String(manager.settings.proxy.port))", value: $manager.settings.proxy.port, in: 1...65535)
                    .disabled(!manager.settings.proxy.isEnabled)
                Text("Прокси применяется к HTTP-загрузкам, видео, FTP и torrent-трафику, который поддерживает прокси.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("HTTP") {
                Stepper("Автоматических повторов сети: \(manager.settings.maxNetworkRetries)", value: $manager.settings.maxNetworkRetries, in: 0...20)
                Text("0 — сразу считать временный сбой ошибкой; части файла всё равно сохраняются для ручной докачки.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                TextField("User-Agent", text: $manager.settings.httpUserAgent)
                    .textFieldStyle(.roundedBorder)
                HStack {
                    Button("SwiftLoad") { manager.settings.httpUserAgent = NetworkClientIdentity.defaultUserAgent }
                    Button("Chrome") { manager.settings.httpUserAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36" }
                    Button("Firefox") { manager.settings.httpUserAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10.15; rv:133.0) Gecko/20100101 Firefox/133.0" }
                }
                .controlSize(.small)
                Text("User-Agent используется для HTTP/HTTPS probe и сегментов, а также передаётся в yt-dlp, curl и aria2.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text("Менеджер автоматически определяет поддержку Range-запросов, докачку, имя файла из Content-Disposition и размер файла.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Section("Torrent-сеть") {
                Toggle("Автоматически обновлять tracker list раз в день", isOn: $manager.settings.torrentNetwork.autoUpdateTrackers)
                HStack {
                    Button(isUpdatingTrackers ? "Обновляю…" : "Обновить трекеры сейчас") { updateTrackersNow() }
                        .disabled(isUpdatingTrackers)
                    if let updated = TorrentTrackerList.cacheUpdatedAt() {
                        Text("Кеш: \(updated.formatted(date: .abbreviated, time: .shortened))")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                if let trackerUpdateMessage {
                    Text(trackerUpdateMessage)
                        .font(.caption)
                        .foregroundStyle(trackerUpdateMessage.hasPrefix("OK") ? .green : .red)
                }
                Text("Свои трекеры, по одному на строку")
                    .font(.caption.weight(.semibold))
                TextEditor(text: $customTrackersText)
                    .font(.caption.monospaced())
                    .frame(height: 72)
                    .border(Color.secondary.opacity(0.25))
                Button("Сохранить свои трекеры", action: saveCustomTrackers)
                    .controlSize(.small)
                Stepper("TCP-порт: \(manager.settings.torrentNetwork.torrentPort == 0 ? "случайный" : String(manager.settings.torrentNetwork.torrentPort))", value: $manager.settings.torrentNetwork.torrentPort, in: 0...65535)
                Stepper("DHT-порт: \(manager.settings.torrentNetwork.dhtPort == 0 ? "случайный" : String(manager.settings.torrentNetwork.dhtPort))", value: $manager.settings.torrentNetwork.dhtPort, in: 0...65535)
                Stepper("Максимум пиров: \(manager.settings.torrentNetwork.maxConnections)", value: $manager.settings.torrentNetwork.maxConnections, in: 10...500)
                Toggle("Проброс порта UPnP", isOn: $manager.settings.torrentNetwork.enableUPnP)
                Toggle("Проброс порта NAT-PMP", isOn: $manager.settings.torrentNetwork.enableNATpmp)
                Text("Порты применяются к новым torrent-загрузкам. UPnP/NAT-PMP выполняет WebTorrent; доступность зависит от роутера.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }


            Section("Диагностика") {
                Button("Диагностика сети") { showingNetworkDiagnostics = true }
                Text("Проверяет интернет, tracker list и примерную скорость загрузки.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

        }
        .formStyle(.grouped)
    }

    private var appearanceTab: some View {
        Form {
            Section("Тема") {
                Picker("Оформление", selection: $manager.settings.appearance) {
                    ForEach(AppearanceMode.allCases, id: \.self) { mode in
                        Text(mode.displayName).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
                Text("Светлая или тёмная тема применяется к главному окну, настройкам и меню-бару без перезапуска.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("Список загрузок") {
                Toggle("Компактные строки", isOn: $manager.settings.compactRows)
                Toggle("Показывать скорость в меню-баре", isOn: $manager.settings.showMenuBarSpeed)
            }
        }
        .formStyle(.grouped)
    }

    private var scheduleTab: some View {
        Form {
            Section("Планировщик") {
                Toggle("Использовать расписание", isOn: $manager.settings.schedule.isEnabled)
                Toggle("Ставить на паузу вне окна", isOn: $manager.settings.schedule.pauseOutsideWindow)
                    .disabled(!manager.settings.schedule.isEnabled)

                Stepper("Начало: \(timeString(manager.settings.schedule.startHour, manager.settings.schedule.startMinute))", value: hourBinding(\.startHour), in: 0...23)
                Stepper("Минуты начала: \(manager.settings.schedule.startMinute)", value: minuteBinding(\.startMinute), in: 0...59)
                Stepper("Конец: \(timeString(manager.settings.schedule.endHour, manager.settings.schedule.endMinute))", value: hourBinding(\.endHour), in: 0...23)
                Stepper("Минуты конца: \(manager.settings.schedule.endMinute)", value: minuteBinding(\.endMinute), in: 0...59)

                Text("Окно может переходить через полночь, например 02:00–07:00 или 23:00–06:00.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }

    private var integrationTab: some View {
        Form {
            Section("Локальный API для браузерного расширения") {
                Toggle("Включить локальный API", isOn: $manager.settings.remoteControlEnabled)
                Stepper("Порт: \(String(manager.settings.remoteControlPort))", value: $manager.settings.remoteControlPort, in: 1024...65535)
                Text("POST http://127.0.0.1:\(String(manager.settings.remoteControlPort))/downloads")
                    .font(.caption.monospaced())
                    .textSelection(.enabled)
                Text("Тело: {\"url\":\"https://example.com/file.zip\",\"fileName\":\"file.zip\",\"category\":\"Прочее\",\"parts\":4}")
                    .font(.caption.monospaced())
                    .textSelection(.enabled)
            }

            Section("Torrent и видео") {
                Stepper("Раздавать torrent после загрузки: \(manager.settings.torrentSeedMinutes) мин", value: $manager.settings.torrentSeedMinutes, in: 0...1440)
                Toggle("Приоритет начала файлов для потокового предпросмотра", isOn: $manager.settings.torrentSequentialDownload)
                Picker("Формат видео", selection: $manager.settings.videoFormat) {
                    ForEach(VideoDownloadFormat.allCases, id: \.self) { format in
                        Text(format.displayName).tag(format)
                    }
                }
                Toggle("Скачивать субтитры к видео", isOn: $manager.settings.videoWriteSubtitles)
                Toggle("Скачивать обложку к видео", isOn: $manager.settings.videoWriteThumbnail)
                TextField("Доп. видео-домены через запятую", text: $additionalVideoDomainsText, onCommit: saveAdditionalVideoDomains)
                    .textFieldStyle(.roundedBorder)
                Text("Встроено более 100 популярных доменов: YouTube, Vimeo, TikTok, Twitch, Reddit, X/Twitter, Instagram, Facebook, VK, OK, RuTube, Dzen, Bilibili, SoundCloud и другие. Здесь можно добавить редкие сайты или PeerTube-инстансы, например videos.example.org.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text("0 минут — не раздавать после завершения. Для объединения видео и аудио нужен ffmpeg.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("Внешние загрузчики") {
                toolRow(.node, description: "WebTorrent cinema-режим и потоковое воспроизведение torrent")
                toolRow(.aria2, description: "Резервный magnet/torrent-загрузчик")
                toolRow(.ytDlp, description: "Видео с YouTube, Vimeo, TikTok и других сайтов")
                if let installMessage {
                    Text(installMessage)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(3)
                }
            }

            Section("Проверка") {
                Button("Проверить API") { checkRemoteAPI() }
                if let apiCheckMessage {
                    Text(apiCheckMessage)
                        .font(.caption)
                        .foregroundStyle(apiCheckMessage.hasPrefix("OK") ? .green : .red)
                }
                Text("Сервер слушает только loopback-интерфейс и не доступен извне.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }

    private func toolRow(_ tool: ExternalToolInstaller.Tool, description: String) -> some View {
        HStack {
            VStack(alignment: .leading) {
                Text(tool.displayName)
                Text(description)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            if installingTool == tool {
                ProgressView().scaleEffect(0.7)
            } else if ExternalToolInstaller.isInstalled(tool) {
                Label("Установлен", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green)
                    .font(.caption)
            } else {
                Button("Установить") { install(tool) }
            }
        }
    }

    private func install(_ tool: ExternalToolInstaller.Tool) {
        installingTool = tool
        installMessage = nil
        Task {
            do {
                _ = try await ExternalToolInstaller.install(tool)
                await MainActor.run {
                    installingTool = nil
                    installMessage = "\(tool.displayName) установлен"
                }
            } catch {
                await MainActor.run {
                    installingTool = nil
                    installMessage = error.localizedDescription
                }
            }
        }
    }

    private func saveCustomTrackers() {
        manager.settings.torrentNetwork.customTrackers = TorrentTrackerList.parseTrackerList(customTrackersText)
        trackerUpdateMessage = "OK: свои трекеры сохранены"
    }

    private func saveAdditionalVideoDomains() {
        manager.settings.additionalVideoDomains = VideoPageDetector.parseAdditionalDomains(additionalVideoDomainsText)
    }

    private func updateTrackersNow() {
        isUpdatingTrackers = true
        trackerUpdateMessage = nil
        let torrentNetwork = manager.settings.torrentNetwork
        Task {
            do {
                let date = try await TorrentTrackerList.refreshNow(settings: torrentNetwork)
                await MainActor.run {
                    isUpdatingTrackers = false
                    trackerUpdateMessage = "OK: tracker list обновлён \(date.formatted(date: .abbreviated, time: .shortened))"
                }
            } catch {
                await MainActor.run {
                    isUpdatingTrackers = false
                    trackerUpdateMessage = error.localizedDescription
                }
            }
        }
    }

    private func chooseDownloadDirectory() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.directoryURL = manager.settings.downloadDirectory
        if panel.runModal() == .OK, let url = panel.url {
            manager.settings.downloadDirectory = url
        }
    }

    private func saveCategories() {
        let categories = categoriesText
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        if !categories.isEmpty {
            manager.settings.categories = Array(NSOrderedSet(array: categories)) as? [String] ?? categories
        }
    }

    private func hourBinding(_ keyPath: WritableKeyPath<ScheduleSettings, Int>) -> Binding<Int> {
        Binding(
            get: { manager.settings.schedule[keyPath: keyPath] },
            set: { manager.settings.schedule[keyPath: keyPath] = $0 }
        )
    }

    private func minuteBinding(_ keyPath: WritableKeyPath<ScheduleSettings, Int>) -> Binding<Int> {
        hourBinding(keyPath)
    }

    private func timeString(_ hour: Int, _ minute: Int) -> String {
        String(format: "%02d:%02d", hour, minute)
    }

    private func checkRemoteAPI() {
        guard let url = URL(string: "http://127.0.0.1:\(manager.settings.remoteControlPort)/ping") else { return }
        apiCheckMessage = "Проверка…"
        Task {
            do {
                let (_, response) = try await URLSession.shared.data(from: url)
                let code = (response as? HTTPURLResponse)?.statusCode ?? 0
                await MainActor.run {
                    apiCheckMessage = (200...299).contains(code) ? "OK: API отвечает (HTTP \(code))" : "Ошибка: HTTP \(code)"
                }
            } catch {
                await MainActor.run {
                    apiCheckMessage = "Ошибка: \(error.localizedDescription)"
                }
            }
        }
    }
}
