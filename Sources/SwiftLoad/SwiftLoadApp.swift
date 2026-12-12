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
                Button("Пауза для всех") { downloadManager.pauseAll() }
                Button("Возобновить все") { downloadManager.resumeAll() }
            }
        }

        MenuBarExtra("SwiftLoad", systemImage: "arrow.down.circle") {
            MenuBarContentView()
                .environmentObject(downloadManager)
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
}
