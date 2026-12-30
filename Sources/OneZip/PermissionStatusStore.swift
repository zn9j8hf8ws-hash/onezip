import AppKit
import Foundation
import SwiftUI
import UserNotifications

enum ExtensionPermissionState: Equatable, Sendable {
    case unknown
    case enabled
    case disabled
}

struct OneZipPermissionStatus: Equatable, Sendable {
    var finderSync: ExtensionPermissionState = .unknown
    var quickLook: ExtensionPermissionState = .unknown
    var thumbnail: ExtensionPermissionState = .unknown
    var notification: UNAuthorizationStatus = .notDetermined
    var notificationOptedOut = false

    var isComplete: Bool {
        guard finderSync == .enabled,
              quickLook == .enabled,
              thumbnail == .enabled else {
            return false
        }
        if notificationOptedOut {
            return true
        }
        return notification == .authorized || notification == .provisional
    }
}

@MainActor
final class PermissionStatusStore: ObservableObject {
    static let shared = PermissionStatusStore()

    @Published private(set) var status = OneZipPermissionStatus()
    @Published private(set) var hasLoaded = false

    private var activationObserver: NSObjectProtocol?

    private init() {
        activationObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                await self?.refresh()
            }
        }
    }

    /// 无 bundle 标识时 UserNotifications 框架会断言失败并 abort，返回当前已知状态即可。
    private static func queryNotificationStatus() async -> UNAuthorizationStatus {
        guard Bundle.main.bundleIdentifier != nil else {
            return .notDetermined
        }
        return await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
    }

    func refresh() async {
        let extensionState = await Self.queryExtensionState()
        // 非 .app 包（命令行/CI 直接跑二进制）调用 UNUserNotificationCenter.current() 会抛
        // NSInternalInconsistencyException 直接终止进程，这里先确认 bundle 身份存在再查询。
        let notificationState = await Self.queryNotificationStatus()
        let legacyNotificationDisabled = UserDefaults.standard
            .object(forKey: "notifyAfterOperation") as? Bool == false
        let optedOut = UserDefaults.standard.bool(
            forKey: "permissionNotificationOptedOut"
        ) || legacyNotificationDisabled

        status = OneZipPermissionStatus(
            finderSync: extensionState.finderSync,
            quickLook: extensionState.quickLook,
            thumbnail: extensionState.thumbnail,
            notification: notificationState,
            notificationOptedOut: optedOut
        )
        hasLoaded = true
    }

    func allowNotifications() {
        UserDefaults.standard.set(true, forKey: "notifyAfterOperation")
        UserDefaults.standard.set(false, forKey: "permissionNotificationOptedOut")
        OneZipNotifier.shared.requestAuthorization { [weak self] _ in
            Task { @MainActor in
                await self?.refresh()
            }
        }
    }

    func optOutOfNotifications() {
        UserDefaults.standard.set(false, forKey: "notifyAfterOperation")
        UserDefaults.standard.set(true, forKey: "permissionNotificationOptedOut")
        Task {
            await refresh()
        }
    }

    func openFinderSettings() {
        Self.openSettings(
            candidates: [
                "x-apple.systempreferences:com.apple.preference.extensions?FinderExtensions",
                "x-apple.systempreferences:com.apple.settings.PrivacySecurityExtensions"
            ]
        )
    }

    func openQuickLookSettings() {
        Self.openSettings(
            candidates: [
                "x-apple.systempreferences:com.apple.preference.extensions?QuickLookPreviews",
                "x-apple.systempreferences:com.apple.settings.PrivacySecurityExtensions"
            ]
        )
    }

    func openNotificationSettings() {
        Self.openSettings(
            candidates: [
                "x-apple.systempreferences:com.apple.preference.notifications"
            ]
        )
    }

    private static func openSettings(candidates: [String]) {
        for candidate in candidates {
            if let url = URL(string: candidate), NSWorkspace.shared.open(url) {
                return
            }
        }
        if let url = URL(string: "x-apple.systempreferences:") {
            NSWorkspace.shared.open(url)
        }
    }

    private static func queryExtensionState() async -> (
        finderSync: ExtensionPermissionState,
        quickLook: ExtensionPermissionState,
        thumbnail: ExtensionPermissionState
    ) {
        let output = await Task.detached(priority: .utility) {
            runPlugInKit()
        }.value
        return (
            finderSync: state(
                for: "local.liu.onezip.FinderSync",
                in: output
            ),
            quickLook: state(
                for: "local.liu.onezip.QuickLook",
                in: output
            ),
            thumbnail: state(
                for: "local.liu.onezip.Thumbnail",
                in: output
            )
        )
    }

    private nonisolated static func runPlugInKit() -> String {
        let process = Process()
        let output = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/pluginkit")
        process.arguments = ["-m", "-A", "-D"]
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
            let data = output.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            return String(decoding: data, as: UTF8.self)
        } catch {
            return ""
        }
    }

    private static func state(
        for identifier: String,
        in output: String
    ) -> ExtensionPermissionState {
        guard !output.isEmpty else { return .unknown }
        let lines = output.split(separator: "\n")
        if lines.contains(where: {
            $0.hasPrefix("+") && $0.contains(identifier)
        }) {
            return .enabled
        }
        if lines.contains(where: {
            $0.contains(identifier)
        }) {
            return .disabled
        }
        return .disabled
    }
}

