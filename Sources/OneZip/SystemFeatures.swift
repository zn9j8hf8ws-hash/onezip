import AppKit
import OneZipCore
import SwiftUI
import ServiceManagement

@MainActor
final class LanguageManager: ObservableObject {
    static let shared = LanguageManager()
    @Published var code: String = UserDefaults.standard.string(forKey: "appLanguage") ?? "system"

    func string(_ key: String) -> String {
        if key == "welcome" { return title("欢迎使用 OneZip", "歡迎使用 OneZip", "Welcome to OneZip") }
        if key == "intro" { return title("一个顺手的压缩、解压与压缩包管理工具。", "一個順手的壓縮、解壓與壓縮包管理工具。", "A fast archive compressor, extractor and manager.") }
        if key == "next" { return title("下一步", "下一步", "Next") }
        if key == "back" { return title("上一步", "上一步", "Back") }
        if key == "skip" { return title("跳过引导", "略過引導", "Skip") }
        if key == "done" { return title("完成并开始使用", "完成並開始使用", "Done") }
        if key == "restart" { return title("切换语言后需重启 OneZip 生效。", "切換語言後需重新啟動 OneZip 生效。", "Restart OneZip to apply the language change.") }
        return L(key)
    }

    /// 已收口为“简体中文 + 英文”两套；繁体参数保留位仅为不打断既有调用方，不再返回繁中。
    func title(_ zhHans: String, _: String, _ en: String) -> String {
        let resolved: String
        if code == "system" {
            let preferred = Locale.preferredLanguages.first ?? "en"
            resolved = preferred.hasPrefix("zh") ? "zh-Hans" : "en"
        } else {
            resolved = code == "en" ? "en" : "zh-Hans"
        }
        return resolved == "en" ? en : zhHans
    }
}

struct OnboardingView: View {
    @ObservedObject var language = LanguageManager.shared
    let onClose: () -> Void
    @State private var step = 0
    private let total = 7

    private var steps: [(String, String, String, String)] {
        [
            ("archivebox", "欢迎使用 OneZip", "欢迎使用 OneZip", "Welcome to OneZip"),
            ("menubar", "Mini 悬浮小窗：把压缩包拖到菜单栏图标附近，快速查看与解压。", "Mini 懸浮小窗：把壓縮包拖到選單列圖示附近，快速查看與解壓。", "Mini window: drop archives near the menu bar icon for quick preview and extraction."),
            ("arrow.down.doc", "压缩 / 解压：右键文件或拖入窗口，选择格式即可创建；双击压缩包即可浏览与解压。", "壓縮 / 解壓：右鍵檔案或拖入視窗建立壓縮包；雙擊壓縮包即可瀏覽與解壓。", "Compress or extract: use context menus or drag files into the window."),
            ("link", "文件关联：在设置 → 格式关联里选择希望由 OneZip 打开的文件类型。", "檔案關聯：在設定 → 格式關聯裡選擇由 OneZip 開啟的檔案類型。", "File associations: choose formats in Settings → Associations."),
            ("folder.badge.gearshape", "访达与权限：按提示开启完全磁盘访问、访达扩展和通知权限。", "訪達與權限：依提示開啟完整磁碟存取、訪達擴充與通知權限。", "Finder & permissions: enable Full Disk Access, Finder extension and notifications."),
            ("power", "登录启动：可选开机自动启动，并支持空闲时自动退出。", "登入啟動：可選開機自動啟動，並支援閒置時自動退出。", "Launch at login: optionally start at login and auto-quit when idle."),
            ("checkmark.circle", "准备完成！随时可在 设置 → 高级 → 新手引导 重新打开本向导。", "準備完成！隨時可在 設定 → 進階 → 新手引導 重新開啟本向導。", "All set! You can reopen this guide from Settings → Advanced.")
        ]
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 14) {
                Image(systemName: steps[step].0).font(.system(size: 34)).foregroundStyle(.tint)
                Text(step == 0 ? language.string("welcome") : language.title(steps[step].1, steps[step].2, steps[step].3))
                    .font(.title2.bold())
            }
            Text("\(step + 1) / \(total)").font(.caption).foregroundStyle(.secondary)
            HStack {
                if step > 0 { Button(language.string("back")) { step -= 1 } }
                Spacer()
                Button(language.string("skip")) { finish() }
                Button(step == total - 1 ? language.string("done") : language.string("next")) {
                    if step == total - 1 { finish() } else { step += 1 }
                }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(24)
        .frame(width: 520)
    }

    private func finish() {
        UserDefaults.standard.set(true, forKey: "onboardingCompleted")
        onClose()
    }
}

enum SystemFeatures {
    static let onboardingKey = "onboardingCompleted"
    static var onboardingWindow: NSWindow?
    static var idleTimer: Timer?

    @MainActor
    static func showOnboarding() {
        if let window = onboardingWindow { window.makeKeyAndOrderFront(nil); return }
        let view = OnboardingView {
            SystemFeatures.onboardingWindow?.close()
            SystemFeatures.onboardingWindow = nil
        }
        let hosting = NSHostingController(rootView: view)
        let window = NSWindow(contentViewController: hosting)
        window.title = "OneZip"
        window.styleMask = [.titled, .closable]
        window.isReleasedWhenClosed = false
        window.center()
        onboardingWindow = window
        window.makeKeyAndOrderFront(nil)
    }

    @MainActor
    static func start() {
        if !UserDefaults.standard.bool(forKey: onboardingKey) {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { showOnboarding() }
        }
        scheduleIdleTimer()
        UpdateChecker.shared.startAutomaticChecks()
        NotificationCenter.default.addObserver(forName: UserDefaults.didChangeNotification, object: nil, queue: .main) { _ in
            Task { @MainActor in scheduleIdleTimer() }
        }
    }

    /// K10：把业务语言写入系统 AppleLanguages，并显示重启确认；重启后 SwiftUI 字面量通过
    /// en.lproj 自动生效，动态文案通过 L() 查表生效。
    @MainActor
    static func applyLanguagePreference(_ code: String) {
        UserDefaults.standard.set(code, forKey: "appLanguage")
        if code == "system" {
            UserDefaults.standard.removeObject(forKey: "AppleLanguages")
        } else {
            UserDefaults.standard.set([code], forKey: "AppleLanguages")
        }
        OneZipLocalization.shared.reload()
    }

    @MainActor
    static func promptRestartForLanguage(_ code: String) {
        let message: String
        let restartTitle: String
        let laterTitle: String
        switch code {
        case "en":
            message = "Restart OneZip to apply the language change."
            restartTitle = "Restart Now"
            laterTitle = "Later"
        default:
            message = "重新启动 OneZip 后应用语言更改。"
            restartTitle = "立即重新启动"
            laterTitle = "稍后"
        }
        let alert = NSAlert()
        alert.messageText = message
        alert.addButton(withTitle: restartTitle)
        alert.addButton(withTitle: laterTitle)
        if alert.runModal() == .alertFirstButtonReturn {
            let bundleURL = Bundle.main.bundleURL
            if bundleURL.pathExtension == "app" {
                let process = Process()
                process.executableURL = URL(fileURLWithPath: "/usr/bin/open")
                process.arguments = ["-n", bundleURL.path]
                try? process.run()
            }
            NSApp.terminate(nil)
        }
    }

    static var launchAtLoginEnabled: Bool {
        SMAppService.mainApp.status == .enabled
    }

    @MainActor
    static func setLaunchAtLogin(_ enabled: Bool) -> String? {
        do {
            if enabled { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            return nil
        } catch {
            return "设置登录项失败：\(error.localizedDescription)。请在 系统设置 → 通用 → 登录项 中手动允许 OneZip。"
        }
    }

    @MainActor
    static func scheduleIdleTimer() {
        idleTimer?.invalidate()
        idleTimer = nil
        let enabled = UserDefaults.standard.bool(forKey: "idleExitEnabled")
        let minutes = UserDefaults.standard.integer(forKey: "idleExitMinutes")
        guard enabled, minutes > 0 else { return }
        idleTimer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { _ in
            Task { @MainActor in
                guard ProgressCenter.shared.activeCount == 0 else { return }
                let idle = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: .null)
                if idle >= Double(minutes * 60) {
                    NSApp.terminate(nil)
                }
            }
        }
    }

    static var appVersionText: String {
        let v = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?"
        let b = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "?"
        return "\(v) (\(b))"
    }

    static let projectURL = URL(string: "https://github.com/zn9j8hf8ws-hash/onezip")!

    @MainActor
    static func showUpdateOverview() {
        let alert = NSAlert()
        alert.messageText = "OneZip \(appVersionText)"
        alert.informativeText = "当前为本地构建版本。自动更新（Sparkle）尚未接入更新服务器，请前往 GitHub Releases 手动查看是否有新版本。"
        alert.addButton(withTitle: "打开发布页")
        alert.addButton(withTitle: "好")
        if alert.runModal() == .alertFirstButtonReturn {
            NSWorkspace.shared.open(projectURL.appendingPathComponent("releases"))
        }
    }

    @MainActor
    static func reportProblem() {
        let summary = OneZipDiagnostics.summary()
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(summary, forType: .string)
        let alert = NSAlert()
        alert.messageText = "已复制诊断摘要"
        alert.informativeText = "诊断摘要已复制到剪贴板（不含密码和文件内容）。接下来将打开 GitHub Issues 页面，请粘贴摘要并描述问题。"
        alert.addButton(withTitle: "打开 Issues")
        alert.addButton(withTitle: "取消")
        if alert.runModal() == .alertFirstButtonReturn {
            NSWorkspace.shared.open(projectURL.appendingPathComponent("issues/new"))
        }
    }
}

extension Notification.Name {
    static let oneZipShowOnboarding = Notification.Name("oneZipShowOnboarding")
}
