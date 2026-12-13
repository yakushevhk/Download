import Foundation
#if canImport(UserNotifications)
import UserNotifications
#endif

#if canImport(UserNotifications)
private final class SwiftLoadNotificationDelegate: NSObject, UNUserNotificationCenterDelegate {
    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification, withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .sound, .list])
    }
}
#endif

public enum DownloadNotifier {
    #if canImport(UserNotifications)
    private static let delegate = SwiftLoadNotificationDelegate()
    #endif

    public static func notifyCompletion(fileName: String, errorMessage: String? = nil) {
        #if canImport(UserNotifications)
        guard Bundle.main.bundleURL.pathExtension == "app" else { return }
        let center = UNUserNotificationCenter.current()
        center.delegate = delegate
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
            content.threadIdentifier = "swiftload-downloads"
            if #available(macOS 12.0, *) {
                content.interruptionLevel = .timeSensitive
            }
            let request = UNNotificationRequest(
                identifier: "swiftload-\(UUID().uuidString)",
                content: content,
                trigger: nil
            )
            center.add(request)
        }
        #endif
    }
}
