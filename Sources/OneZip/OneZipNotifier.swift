import Foundation
import UserNotifications

final class OneZipNotifier {
    static let shared = OneZipNotifier()

    private init() {}

    func requestAuthorization(
        completion: ((Bool) -> Void)? = nil
    ) {
        guard UserDefaults.standard.object(forKey: "notifyAfterOperation") as? Bool ?? true,
              Bundle.main.bundleIdentifier != nil else {
            completion?(false)
            return
        }
        UNUserNotificationCenter.current().requestAuthorization(
            options: [.alert, .sound]
        ) { granted, _ in
            DispatchQueue.main.async {
                completion?(granted)
            }
        }
    }

    func operationCompleted(title: String, message: String) {
        guard UserDefaults.standard.object(forKey: "notifyAfterOperation") as? Bool ?? true,
              Bundle.main.bundleIdentifier != nil else {
            return
        }
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = message
        content.sound = .default
        let request = UNNotificationRequest(
            identifier: UUID().uuidString,
            content: content,
            trigger: nil
        )
        UNUserNotificationCenter.current().add(request)
    }
}
