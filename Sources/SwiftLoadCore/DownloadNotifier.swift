import Foundation
#if canImport(UserNotifications)
import UserNotifications
#endif

public enum DownloadNotifier {
    public static func notifyCompletion(fileName: String, errorMessage: String? = nil) {
        #if canImport(UserNotifications)
        guard Bundle.main.bundleURL.pathExtension == "app" else { return }
        let center = UNUserNotificationCenter.current()
        center.requestAuthorization(options: [.alert, .sound]) { granted, _ in
            guard granted else { return }
            let content = UNMutableNotificationContent()
            if let errorMessage, !errorMessage.isEmpty {
                content.title = "Загрузка не завершена"
                content.body = "\(fileName): \(errorMessage)"
            } else {
                content.title = "Загрузка завершена"
                content.body = fileName
            }
            content.sound = .default
            let request = UNNotificationRequest(
                identifier: "swiftload-\(UUID().uuidString)",
                content: content,
                trigger: UNTimeIntervalNotificationTrigger(timeInterval: 0.2, repeats: false)
            )
            center.add(request)
        }
        #endif
    }
}
