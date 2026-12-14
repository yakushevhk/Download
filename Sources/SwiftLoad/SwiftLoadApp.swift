import SwiftUI
import SwiftLoadCore

@main
struct SwiftLoadApp: App {
    @StateObject private var downloadManager: DownloadManager

    init() {
        _downloadManager = StateObject(wrappedValue: DownloadManager())
    }

    var body: some Scene {
        WindowGroup("SwiftLoad", id: "main") {
            RootView()
                .environmentObject(downloadManager)
                .frame(minWidth: 900, minHeight: 580)
        }
        .defaultSize(width: 1120, height: 720)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("Новая загрузка…") {
                    NotificationCenter.default.post(name: .swiftLoadAddDownload, object: nil)
                }
                .keyboardShortcut("n", modifiers: .command)
            }
            CommandMenu("Загрузки") {
                Button("Вставить ссылку и скачать") {
                    NotificationCenter.default.post(name: .swiftLoadPasteDownload, object: nil)
                }
                .keyboardShortcut("v", modifiers: [.command, .option])
                Button("Пакетное добавление ссылок…") {
                    NotificationCenter.default.post(name: .swiftLoadBatchImport, object: nil)
                }
                .keyboardShortcut("n", modifiers: [.command, .shift])
                Button("Добавить torrent-файл…") {
                    NotificationCenter.default.post(name: .swiftLoadAddTorrent, object: nil)
                }
                .keyboardShortcut("t", modifiers: .command)
                Button("Скачать сайт…") {
                    NotificationCenter.default.post(name: .swiftLoadWebsiteCopy, object: nil)
                }
                .keyboardShortcut("w", modifiers: [.command, .shift])
                Divider()
                Button("Старт выбранных") {
                    NotificationCenter.default.post(name: .swiftLoadStartSelected, object: nil)
                }
                .keyboardShortcut("r", modifiers: .command)
                Button("Пауза выбранных") {
                    NotificationCenter.default.post(name: .swiftLoadPauseSelected, object: nil)
                }
                .keyboardShortcut("p", modifiers: .command)
                Button("Повторить выбранные") {
                    NotificationCenter.default.post(name: .swiftLoadRestartSelected, object: nil)
                }
                .keyboardShortcut("r", modifiers: [.command, .shift])
                Button("Отменить выбранные") {
                    NotificationCenter.default.post(name: .swiftLoadCancelSelected, object: nil)
                }
                .keyboardShortcut("x", modifiers: [.command, .option])
                Button("Удалить выбранные") {
                    NotificationCenter.default.post(name: .swiftLoadRemoveSelected, object: nil)
                }
                Divider()
                Button("Пауза для всех") { downloadManager.pauseAll() }
                    .keyboardShortcut("p", modifiers: [.command, .option])
                Button("Возобновить все") { downloadManager.resumeAll() }
                    .keyboardShortcut("r", modifiers: [.command, .option])
                Divider()
                Button("Открыть выбранный файл") {
                    NotificationCenter.default.post(name: .swiftLoadOpenSelected, object: nil)
                }
                .keyboardShortcut("o", modifiers: .command)
                Button("Показать в Finder") {
                    NotificationCenter.default.post(name: .swiftLoadRevealSelected, object: nil)
                }
                .keyboardShortcut("f", modifiers: [.command, .shift])
                Button("Копировать URL") {
                    NotificationCenter.default.post(name: .swiftLoadCopySelectedURL, object: nil)
                }
                .keyboardShortcut("c", modifiers: [.command, .shift])
                Button("Обновить ссылку…") {
                    NotificationCenter.default.post(name: .swiftLoadRefreshLinkSelected, object: nil)
                }
                .keyboardShortcut("l", modifiers: .command)
                Button("Превью файла") {
                    NotificationCenter.default.post(name: .swiftLoadPreviewSelected, object: nil)
                }
                Button("Показать/скрыть детали") {
                    NotificationCenter.default.post(name: .swiftLoadToggleDetails, object: nil)
                }
                .keyboardShortcut("i", modifiers: .command)
                Button("Поиск") {
                    NotificationCenter.default.post(name: .swiftLoadFocusSearch, object: nil)
                }
                .keyboardShortcut("f", modifiers: .command)
                Button("Выбрать все") {
                    NotificationCenter.default.post(name: .swiftLoadSelectAll, object: nil)
                }
            }
            CommandGroup(replacing: .help) {
                Button("Сочетания клавиш") {
                    NotificationCenter.default.post(name: .swiftLoadShowShortcuts, object: nil)
                }
                .keyboardShortcut("/", modifiers: .command)
            }
        }

        MenuBarExtra {
            MenuBarContentView()
                .environmentObject(downloadManager)
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "arrow.down.circle")
                if downloadManager.settings.showMenuBarSpeed, downloadManager.totalSpeedBytesPerSecond > 0 {
                    Text(ByteFormat.speed(downloadManager.totalSpeedBytesPerSecond))
                        .font(.caption.monospacedDigit())
                }
            }
        }
        .menuBarExtraStyle(.window)

        Settings {
            SettingsView()
                .environmentObject(downloadManager)
                .frame(width: 700, height: 520)
        }
    }
}

extension Notification.Name {
    static let swiftLoadAddDownload = Notification.Name("SwiftLoadAddDownload")
    static let swiftLoadPasteDownload = Notification.Name("SwiftLoadPasteDownload")
    static let swiftLoadBatchImport = Notification.Name("SwiftLoadBatchImport")
    static let swiftLoadAddTorrent = Notification.Name("SwiftLoadAddTorrent")
    static let swiftLoadWebsiteCopy = Notification.Name("SwiftLoadWebsiteCopy")
    static let swiftLoadStartSelected = Notification.Name("SwiftLoadStartSelected")
    static let swiftLoadPauseSelected = Notification.Name("SwiftLoadPauseSelected")
    static let swiftLoadRestartSelected = Notification.Name("SwiftLoadRestartSelected")
    static let swiftLoadCancelSelected = Notification.Name("SwiftLoadCancelSelected")
    static let swiftLoadRemoveSelected = Notification.Name("SwiftLoadRemoveSelected")
    static let swiftLoadOpenSelected = Notification.Name("SwiftLoadOpenSelected")
    static let swiftLoadRevealSelected = Notification.Name("SwiftLoadRevealSelected")
    static let swiftLoadCopySelectedURL = Notification.Name("SwiftLoadCopySelectedURL")
    static let swiftLoadRefreshLinkSelected = Notification.Name("SwiftLoadRefreshLinkSelected")
    static let swiftLoadPreviewSelected = Notification.Name("SwiftLoadPreviewSelected")
    static let swiftLoadToggleDetails = Notification.Name("SwiftLoadToggleDetails")
    static let swiftLoadSelectAll = Notification.Name("SwiftLoadSelectAll")
    static let swiftLoadShowShortcuts = Notification.Name("SwiftLoadShowShortcuts")
    static let swiftLoadFocusSearch = Notification.Name("SwiftLoadFocusSearch")
}
