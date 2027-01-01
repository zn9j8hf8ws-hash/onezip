import Foundation

/// K10：统一多语言入口。词条以简体中文原文为 key，表来自 App 包内
/// `Resources/Localization/strings.json`；简体直接返回 key，英文等非简体查表。
public final class OneZipLocalization: @unchecked Sendable {
    public static let shared = OneZipLocalization()

    private let lock = NSLock()
    private var tables: [String: [String: String]] = [:]
    private var loaded = false

    public var languageCode: String {
        let stored = UserDefaults.standard.string(forKey: "appLanguage") ?? "system"
        if stored != "system" { return stored }
        let preferred = Locale.preferredLanguages.first ?? "en"
        // 只保留简体中文与英文；港台繁体系统语言同样落到简体。
        return preferred.hasPrefix("zh") ? "zh-Hans" : "en"
    }

    public func string(_ key: String) -> String {
        let code = languageCode
        if code == "zh-Hans" { return key }
        lock.lock()
        if !loaded { loadLocked() }
        let table = tables[code]
        lock.unlock()
        if let value = table?[key], !value.isEmpty { return value }
        if let dynamic = Self.dynamicTranslation(key, code: code) { return dynamic }
        return key
    }

    /// 动态文案模板回退（文件名、数量等），用于已是最终字符串、无法用 % 占位符查表的场合。
    private static func dynamicTranslation(_ text: String, code: String) -> String? {
        guard code == "en" else { return nil }
        let rules: [(String, String)] = [
            ("^“(.+)”已在另一个窗口中打开。$", "“$1” is already open in another window."),
            ("^“(.+)”已在另一个 Mini 窗口中打开。$", "“$1” is already open in another Mini window."),
            ("^请输入“(.+)”的密码。$", "Enter the password for “$1”."),
            ("^请输入“(.+)”的密码。可跳过此压缩包并继续批量处理。$", "Enter the password for “$1”. You can skip this archive and continue the batch."),
            ("^“(.+)”已安装，是否替换现有字体？$", "“$1” is already installed. Replace the existing font?"),
            ("^当前目录中已经有“(.+)”。$", "“$1” already exists in the current folder."),
            ("^同一文件夹中已有“(.+)”。$", "“$1” already exists in the same folder."),
            ("^移除“(.+)”的密码保护？$", "Remove password protection from “$1”?"),
            ("^删除压缩包中的 (\\d+) 个项目？$", "Delete $1 items from the archive?"),
            ("^“(.+)”将从压缩包中删除。$", "“$1” will be deleted from the archive."),
            ("^正在删除 (\\d+) 个项目$", "Deleting $1 items"),
            ("^正在检查 (.+)$", "Testing $1"),
            ("^已跳过 (\\d+) 个外部符号链接。$", "Skipped $1 external symbolic links."),
            ("^已安全重命名 (\\d+) 个包含不可见控制字符的项目。$", "Safely renamed $1 items containing invisible control characters."),
            ("^已过滤 (\\d+) 个系统辅助或无关项目。$", "Filtered $1 auxiliary or unrelated items."),
            ("^已过滤 (\\d+) 个辅助项目$", "Filtered $1 auxiliary items"),
            ("^“(.+)”已全部解压成功。要把原压缩包移入废纸篓吗？$", "“$1” was extracted successfully. Move the original archive to the Trash?"),
            ("^“(.+)”仍有活动任务或未保存修改，已保留原压缩包。$", "“$1” still has active tasks or unsaved changes; the original archive was kept."),
            ("^“(.+)”移入废纸篓失败。$", "Failed to move “$1” to the Trash."),
            ("^成功 (\\d+) 个，失败 (\\d+) 个，跳过 (\\d+) 个。?$", "Succeeded: $1, failed: $2, skipped: $3."),
            ("^已创建 (\\d+) 个压缩包$", "Created $1 archives"),
            ("^已完成 (\\d+)/(\\d+) 项$", "Completed $1/$2 items"),
            ("^成功 (\\d+) 个，失败 (\\d+) 个；已成功的压缩包已保留。$", "Succeeded: $1, failed: $2; successful archives were kept."),
            ("^最多可连续打开 (\\d+) 层嵌套压缩包，请先提取或返回上一层。$", "You can open up to $1 nested archive levels. Extract this archive or go back first."),
            ("^正在添加 (\\d+) 个项目$", "Adding $1 items"),
            ("^正在准备安装 (.+)$", "Preparing to install $1"),
            ("^替换“(.+)”？$", "Replace “$1”?"),
            ("^“(.+)”没有可验证的签名。请只安装来自可信来源的应用。仍要继续吗？$", "“$1” has no verifiable signature. Install apps from trusted sources only. Continue anyway?"),
            ("^正在安装 (.+)$", "Installing $1"),
            ("^安装 (.+)$", "Install $1"),
            ("^“(.+)”已安装到“应用程序”。$", "“$1” was installed to Applications."),
            ("^无法安装“(.+)”。$", "Cannot install “$1”."),
            ("^安装软件包“(.+)”？$", "Install package “$1”?"),
            ("^软件包“(.+)”已安装。$", "Package “$1” was installed."),
            ("^“(.+)”挂载失败，可能已损坏或格式不受支持。$", "Failed to mount “$1”; it may be damaged or unsupported."),
            ("^挂载“(.+)”前需要同意磁盘映像中的许可协议。是否同意并继续挂载？$", "The disk image license must be accepted before mounting “$1”. Agree and continue?"),
            ("^文件超过预览上限（(.+)），未生成预览。$", "File exceeds the preview limit ($1); preview was not generated."),
            ("^无法生成预览：(.+)$", "Cannot generate preview: $1"),
            ("^有 (\\d+) 个待创建项目尚未写入压缩包。$", "$1 items are pending creation and not yet written to the archive."),
            ("^该 ZIP 使用非 UTF-8 文件名编码（(.+)）。?$", "This ZIP uses a non-UTF-8 file name encoding ($1)."),
            ("^已解压 (\\d+) 个分组$", "Extracted $1 groups"),
            ("^跳过未解压分组：(.+)$", "Skipped groups: $1"),
            ("^分组 (.+)$", "Group $1"),
            ("^压缩包“(.+)”中的分组“(.+)”需要密码。$", "Group “$2” in “$1” requires a password."),
            ("^缺少分卷：(.+)$", "Missing volumes: $1"),
            ("^当前处于搜索状态，添加/替换只会作用于当前目录“(.+)”，其他文件夹中的同名项目不会被替换。是否继续？$", "Search is active; adding/replacing affects only the current folder “$1”. Same-named items in other folders will not be replaced. Continue?"),
            ("^修改 (.+) 可能破坏数字签名$", "Modifying $1 may break its digital signature"),
            ("^保存后原签名可能失效，(.+)。是否继续？$", "Saving may invalidate the original signature; $1. Continue?"),
            ("^准备：(.+)$", "Preparing: $1"),
            ("^启动引擎：(.+)$", "Starting engine: $1"),
            ("^检验 (.+)$", "Test $1"),
            ("^“(.+)”已被其他程序改动。继续保存会覆盖外部修改。$", "“$1” was changed by another app. Saving will overwrite external changes."),
            ("^“(.+)”已被其他程序改动。请选择如何处理外部编辑的“(.+)”。$", "“$1” was changed by another app. Choose how to handle the externally edited “$2”."),
            ("^解压至少需要 (.+)，请释放磁盘空间后重试。$", "Extraction needs at least $1. Free up disk space and try again."),
            ("^目标位置剩余空间：(.+)$", "Free space at destination: $1"),
            ("^源项目：已移入废纸篓 (\\d+) 项$", "Source items: moved $1 to the Trash"),
            ("^解压没有生效，压缩包中的“(.+)”仍然存在。$", "Extraction had no effect; “$1” still exists in the archive."),
            ("^删除没有生效，压缩包中的“(.+)”仍然存在。$", "Deletion had no effect; “$1” still exists in the archive."),
            ("^重命名没有生效，压缩包目录可能已发生变化。$", "Rename had no effect; the archive directory may have changed."),
            ("^原始目录包含 (\\d+) 项，只成功解析 (\\d+) 项。$", "The raw directory has $1 entries, but only $2 were parsed."),
            ("^该 ZIP 使用非 UTF-8 文件名编码（(.+)）；编辑保存时可能重新编码文件名。$", "This ZIP uses a non-UTF-8 file name encoding ($1); saving edits may re-encode file names."),
            ("^文件超过预览上限（(.+)），不会走快速预览。可右键“打开”或在解压后用其他应用查看。$", "File exceeds the preview limit ($1), so Quick Look will not be used. Right-click “Open” or use another app after extraction."),
            ("^失败：(.+) — (.+)$", "Failed: $1 — $2"),
            ("^跳过：(.+) — (.+)$", "Skipped: $1 — $2"),
            ("^OneZip 正在执行 (\\d+) 项任务$", "OneZip is running $1 tasks"),
            ("^所选 (\\d+) 个项目将移入新文件夹。$", "$1 selected items will be moved into a new folder."),
            ("^“(.+)”生成的新名称无效。$", "The new name generated from “$1” is invalid."),
            ("^“(.+)”生成的新路径不安全。$", "The new path generated from “$1” is unsafe."),
            ("^重命名后存在重复路径：“(.+)”。$", "Duplicate path after renaming: “$1”."),
            ("^文件名无效：(.+)$", "Invalid file name: $1"),
            ("^“(.+)”已不存在，压缩包内容可能已经变化。$", "“$1” no longer exists; the archive contents may have changed."),
            ("^“(.+)”同时被识别为文件和文件夹。$", "“$1” is recognized as both a file and a folder."),
            ("^“(.+)”的目录结构发生冲突。$", "Directory structure conflict for “$1”."),
            ("^7zz 执行失败，退出码 (\\d+)。$", "7zz failed with exit code $1."),
            ("^请选择如何处理“(.+)”。?$", "Choose how to handle “$1”."),
            ("^(.+)（外部编辑副本）(\\..+)?$", "$1 (external edit copy)$2"),
            ("(?s)^成功解压的 (\\d+) 个压缩包：\\n(.+)\\n\\n要全部移入废纸篓吗？失败或跳过的压缩包会保留。$", "$1 archives extracted successfully:\n$2\n\nMove all to the Trash? Failed or skipped archives will be kept."),
            ("(?s)^格式：(.+)\\n文件数量：(\\d+)\\n预计大小：(.+)\\n密码：(.+)\\n目标剩余空间：(.+)\\n危险路径：(.+)\\n外部符号链接：(.+)\\n异常显示名称：(.+)\\n\\n目标位置：(.+)$", "Format: $1\nItems: $2\nEstimated size: $3\nPassword: $4\nFree space at destination: $5\nUnsafe paths: $6\nExternal symlinks: $7\nUnusual display names: $8\n\nDestination: $9"),
            ("(?s)^写入压缩包失败：(.+)\\n未保存内容已保留在：(.+)\\n可稍后重试或手动恢复。$", "Failed to write archive: $1\nUnsaved content was preserved at: $2\nYou can retry later or recover it manually."),
            ("^无法(.+)$", "Cannot $1"),
            ("^正在(.+)$", "Running: $1"),
            ("^解压 (.+)$", "Extracting $1"),
            ("^(.+) 压缩包$", "$1 archive"),
            ("^是（(\\d+) 项）$", "Yes ($1 items)"),
            ("^(.+) 压缩包 · (\\d+) 个项目$", "$1 archive · $2 items"),
            ("^(.+)失败$", "$1 failed"),
            ("^(.+)：已移走$", "$1: moved"),
            ("^(.+)：被替换$", "$1: replaced"),
            ("^(.+)：已变化$", "$1: changed"),
            ("^(.+)：无权限或无法移入废纸篓$", "$1: no permission or cannot move to Trash"),
            ("^已有 (\\d+) 个同名项目$", "$1 items with duplicate names"),
            ("^写入压缩包失败：(.+)$", "Failed to write archive: $1"),
            ("^命令执行失败：(.+)$", "Command failed: $1"),
            ("^共 (\\d+) 项$", "$1 items"),
            ("^共 (\\d+) 个文件$", "$1 files"),
            ("^今天 (.+)$", "Today $1"),
            ("^(\\d+) × (\\d+) 像素$", "$1 × $2 pixels"),
            ("^当前文件夹 · (.+)$", "Current folder · $1"),
            ("^已选 (\\d+) 项 · 当前文件夹共 (\\d+) 项(.*)$", "Selected: $1 · $2 items in this folder$3"),
            ("^解压所选 \\((\\d+)\\)$", "Extract selected ($1)"),
            ("^主题色 (.+)$", "Theme color $1"),
            ("^压缩比异常：展开后约是压缩包的 (\\d+) 倍，可能是压缩炸弹，请确认目标磁盘容量充足。$", "Suspicious compression ratio: expanded size is about $1× the archive, which may be a zip bomb. Make sure the destination disk has enough space."),
            ("^有 (\\d+) 个项目未单独落盘：它们与包内其他条目同名（大小写或字形不同），只能保留其中一个。$", "$1 items were not written separately: they share a name (differing only in case or normalization) with other entries, so only one could be kept."),
            ("^压缩包中没有找到“(.+)”，无法重新打开包内版本。$", "“$1” was not found in the archive; cannot restore the in-archive version."),
            ("^无法重新打开包内版本$", "Cannot restore the in-archive version"),
            ("^复制到「(.+)」$", "Copy to “$1”"),
            ("^移入「(.+)」$", "Move to “$1”")
        ]
        for (pattern, replacement) in rules {
            guard let regex = try? NSRegularExpression(pattern: pattern) else { continue }
            let range = NSRange(text.startIndex..., in: text)
            guard regex.firstMatch(in: text, options: [], range: range) != nil else { continue }
            let result = regex.stringByReplacingMatches(in: text, options: [], range: range, withTemplate: replacement)
            return result
        }
        return nil
    }

    public func reload() {
        lock.lock()
        loaded = false
        tables = [:]
        lock.unlock()
    }

    private func loadLocked() {
        loaded = true
        var candidates: [URL?] = [
            Bundle.main.url(forResource: "strings", withExtension: "json", subdirectory: "Localization"),
            Bundle.main.url(forResource: "strings", withExtension: "json"),
            Bundle(for: OneZipLocalization.self).url(forResource: "strings", withExtension: "json", subdirectory: "Localization")
        ]
        // QuickLook / Finder 扩展位于 OneZip.app/Contents/PlugIns 内，回退到宿主 App 的资源目录。
        var ancestor = Bundle.main.bundleURL
        for _ in 0..<6 {
            ancestor = ancestor.deletingLastPathComponent()
            candidates.append(ancestor.appendingPathComponent("Resources/Localization/strings.json"))
            candidates.append(ancestor.appendingPathComponent("Contents/Resources/Localization/strings.json"))
        }
        for candidate in candidates {
            guard let url = candidate,
                  let data = try? Data(contentsOf: url),
                  let decoded = try? JSONDecoder().decode([String: [String: String]].self, from: data) else {
                continue
            }
            tables = decoded
            return
        }
    }
}

/// 供动态拼出的状态/提示/错误文案调用；静态 SwiftUI 字面量由各语言 lproj 自动本地化。
public func L(_ key: String) -> String {
    OneZipLocalization.shared.string(key)
}

/// 格式化动态文案：key 为带 %lld / %@ 占位符的简体原文，翻译表须保留占位符。
public func LF(_ key: String, _ args: CVarArg...) -> String {
    String(format: L(key), locale: Locale(identifier: "en_US_POSIX"), arguments: args)
}
