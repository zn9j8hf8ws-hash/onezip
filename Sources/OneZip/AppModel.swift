import AppKit
import CoreText
import CryptoKit
import Darwin
import Foundation
import OneZipCore
import PDFKit
import QuickLookThumbnailing
import UniformTypeIdentifiers

enum OneZipWindowMetrics {
    static let minimumWidth: CGFloat = 700
    static let minimumHeight: CGFloat = 580
    static let inspectorAutoHideWidth: CGFloat = 720
    static let inspectorAutoRestoreWidth: CGFloat = 740
}

enum BrowserViewMode: String, CaseIterable, Identifiable {
    case icons
    case list
    case columns

    var id: String { rawValue }

    var title: String {
        switch self {
        case .icons: return "图标"
        case .list: return "列表"
        case .columns: return "分栏"
        }
    }

    var systemImage: String {
        switch self {
        case .icons: return "square.grid.2x2"
        case .list: return "list.bullet"
        case .columns: return "rectangle.split.3x1"
        }
    }
}

enum ArchiveSortField: String, CaseIterable, Identifiable {
    case name
    case size
    case modified

    var id: String { rawValue }

    var title: String {
        switch self {
        case .name: return "名称"
        case .size: return "大小"
        case .modified: return "修改时间"
        }
    }
}

struct OperationState {
    var title = ""
    var detail: String?
    var progress: Double?
    var isRunning = false
}

struct AppAlert: Identifiable {
    let id = UUID()
    let title: String
    let message: String
    var details: String? = nil
    var confirmTitle = "确定"
    var confirmAction: (() -> Void)? = nil
    var secondaryTitle: String? = nil
    var secondaryAction: (() -> Void)? = nil

    init(
        title: String,
        message: String,
        details: String? = nil,
        confirmTitle: String = "确定",
        confirmAction: (() -> Void)? = nil,
        secondaryTitle: String? = nil,
        secondaryAction: (() -> Void)? = nil
    ) {
        self.title = L(title)
        self.message = L(message)
        self.details = details.map { detailsText in
            detailsText
                .split(separator: "\n", omittingEmptySubsequences: false)
                .map { L(String($0)) }
                .joined(separator: "\n")
        }
        self.confirmTitle = L(confirmTitle)
        self.confirmAction = confirmAction
        self.secondaryTitle = secondaryTitle.map { L($0) }
        self.secondaryAction = secondaryAction
    }
}

struct PackagingDraft: Identifiable {
    let id = UUID()
    let sources: [URL]
    var preferPerItem: Bool = false
    var presetID: UUID? = nil
    var promptPresetSelection: Bool = false
}

private struct PerItemPackagingJob {
    var sources: [URL]
    let settings: PackagingSettings
    let password: String?
    let excludePatterns: [String]
    let windowsNameActions: [String: String]
    let presetName: String
}

private struct PerItemPackagingOutcome {
    let succeeded: [URL]
    let failures: [(source: URL, reason: String)]
    let sourceNotes: [String]
    let cancelledCount: Int
}

struct BatchRenameDraft: Identifiable {
    let id = UUID()
    let selectedPaths: Set<String>
}

private struct PerItemResult {
    let index: Int
    let source: URL
    let succeeded: URL?
    let note: String?
    let failureReason: String?
    var cancelled: Bool = false
}

/// 逐项压缩运行中的子任务句柄，支持单独取消某一项。
private final class PerItemRunningTasksBox: @unchecked Sendable {
    private let lock = NSLock()
    private var tasks: [Int: Task<Void, Never>] = [:]
    private var cancelled: Set<Int> = []

    func set(index: Int, task: Task<Void, Never>) {
        lock.lock()
        let alreadyCancelled = cancelled.contains(index)
        tasks[index] = task
        lock.unlock()
        if alreadyCancelled { task.cancel() }
    }

    func remove(index: Int) {
        lock.lock()
        tasks[index] = nil
        lock.unlock()
    }

    func cancel(index: Int) {
        lock.lock()
        cancelled.insert(index)
        let task = tasks[index]
        lock.unlock()
        task?.cancel()
    }

    func cancelAll() {
        lock.lock()
        cancelled.formUnion(tasks.keys)
        let all = Array(tasks.values)
        lock.unlock()
        for task in all { task.cancel() }
    }

    func isCancelled(index: Int) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return cancelled.contains(index)
    }
}

/// 合并并行逐项压缩进度，保证总进度只增不减。
private final class PerItemProgressTracker: @unchecked Sendable {
    private let total: Int
    private let lock = NSLock()
    private var values: [Int: Double] = [:]
    private var completed: Set<Int> = []
    private var lastReported = 0.0

    init(total: Int) {
        self.total = max(1, total)
    }

    func update(index: Int, value: Double) -> Double {
        lock.lock()
        defer { lock.unlock() }
        values[index] = max(0, min(1, value))
        return recalculateLocked()
    }

    @discardableResult
    func markCompleted(index: Int) -> Double {
        lock.lock()
        defer { lock.unlock() }
        values[index] = 1
        completed.insert(index)
        return recalculateLocked()
    }

    func snapshot() -> (progress: Double, completed: Int) {
        lock.lock()
        defer { lock.unlock() }
        return (lastReported, completed.count)
    }

    private func recalculateLocked() -> Double {
        let sum = values.values.reduce(0, +)
        let value = max(lastReported, min(1, sum / Double(total)))
        lastReported = value
        return value
    }
}

private enum ArchiveClipboardMode {
    case copy
    case cut
}

private struct ArchiveClipboardState {
    let mode: ArchiveClipboardMode
    let archiveURL: URL
    let paths: [String]
    let pasteboardChangeCount: Int
}

struct HoverPreviewData {
    let title: String
    let path: String
    let image: NSImage?
    let text: String?
    let mediaURL: URL?
    let mediaKind: PreviewMediaKind?
    let message: String?
    let isReadOnlyPreview: Bool
    let isEncryptedPreview: Bool
    let isIndexing: Bool

    init(
        title: String,
        path: String,
        image: NSImage? = nil,
        text: String? = nil,
        mediaURL: URL? = nil,
        mediaKind: PreviewMediaKind? = nil,
        message: String? = nil,
        isReadOnlyPreview: Bool = true,
        isEncryptedPreview: Bool = false,
        isIndexing: Bool = false
    ) {
        self.title = title
        self.path = path
        self.image = image
        self.text = text
        self.mediaURL = mediaURL
        self.mediaKind = mediaKind
        self.message = message
        self.isReadOnlyPreview = isReadOnlyPreview
        self.isEncryptedPreview = isEncryptedPreview
        self.isIndexing = isIndexing
    }
}

private enum ExternalDropConflictChoice {
    case keepBoth
    case replace
    case skip
    case cancel
}

private struct ThumbnailResult: @unchecked Sendable {
    let image: NSImage?
}

private struct ThumbnailProcessingResult: @unchecked Sendable {
    let image: NSImage?
    let wroteDiskCache: Bool
}

enum FlowActionKind {
    case openFile
    case openDirectory
    case preview
    case quickExtract
    case extractTo
    case revealInFinder
    case enterArchive
    case installFont
    case openApplication
    case installApplication
    case extractSelection
    case extractAll
}

struct FlowActionDescriptor {
    let title: String
    let systemImage: String
    let kind: FlowActionKind
}

private struct VisibleEntriesCacheKey: Equatable {
    let archivePath: String
    let currentPath: String
    let searchText: String
    let sortField: ArchiveSortField
    let sortAscending: Bool
    let entryCount: Int
    let showsAuxiliaryFiles: Bool
}

private struct ListRowsCacheKey: Equatable {
    let visible: VisibleEntriesCacheKey
    let expandedFolders: Set<String>
}

/// 列表视图树形展开的一行。
struct ArchiveListRow: Identifiable, Equatable {
    let entry: ArchiveEntry
    let depth: Int
    let isExpanded: Bool
    var id: String { entry.id }
}

/// 顶部统计栏里的项目、文件夹、文件数量。
struct ArchiveItemSummary: Equatable {
    var total = 0
    var folders = 0
    var files = 0

    static func make(from entries: [ArchiveEntry]) -> ArchiveItemSummary {
        var summary = ArchiveItemSummary()
        summary.add(entries)
        return summary
    }

    mutating func add(_ entries: [ArchiveEntry]) {
        for entry in entries {
            total += 1
            if entry.isDirectory {
                folders += 1
            } else {
                files += 1
            }
        }
    }

    var localizedText: String {
        LF("%lld 个项目 · %lld 个文件夹 · %lld 个文件", total, folders, files)
    }
}

/// 检查器里的压缩包状态徽标。
enum ArchiveEditStatus: Equatable {
    case editable
    case autoWriteBack
    case readOnly
    case pendingCreation

    var title: String {
        switch self {
        case .editable: return "可编辑"
        case .autoWriteBack: return "自动回写"
        case .readOnly: return "只读"
        case .pendingCreation: return "待创建"
        }
    }

    var systemImage: String {
        switch self {
        case .editable: return "pencil.circle.fill"
        case .autoWriteBack: return "arrow.triangle.2.circlepath.circle.fill"
        case .readOnly: return "lock.circle.fill"
        case .pendingCreation: return "plus.circle.fill"
        }
    }
}

/// 系统辅助项目识别（浏览时按设置隐藏）。
enum ArchiveAuxiliaryItemFilter {
    static func isAuxiliary(_ entry: ArchiveEntry) -> Bool {
        let components = entry.path.split(separator: "/").map(String.init)
        if components.contains("__MACOSX") { return true }
        if let name = components.last {
            if name == ".DS_Store" || name == "Thumbs.db" || name == "desktop.ini" {
                return true
            }
            if name.hasPrefix("._") { return true }
            if name == "Icon\r" { return true }
        }
        return false
    }
}

struct PathSnapshot {
    let path: String
    let searchText: String
    let selection: Set<String>
    var scrollPoint: NSPoint = .zero
}

@MainActor
final class AppModel: ObservableObject {
    static let shared = AppModel()

    weak var hostWindow: NSWindow?

    @Published var archive: ArchiveContents? {
        didSet {
            // A14/J11：流式索引期间只把新到的条目增量并入索引，避免每批都全量重建字典造成主线程卡顿。
            if isIndexing,
               let new = archive,
               let old = oldValue,
               new.url == old.url,
               new.entries.count > old.entries.count,
               new.entries.first?.id == old.entries.first?.id,
               new.entries[old.entries.count - 1].id == old.entries.last?.id {
                appendEntriesToIndex(Array(new.entries[old.entries.count...]))
                visibleEntriesCache = nil
                listRowsCache = nil
            } else {
                rebuildArchiveIndex()
            }
        }
    }
    @Published var archiveHistory: [ArchiveContents] = []
    @Published var currentPath = "" {
        didSet {
            if !suppressDirectoryPersistence {
                rememberCurrentDirectory()
            }
        }
    }
    @Published var pathBackStack: [PathSnapshot] = []
    @Published var pathForwardStack: [PathSnapshot] = []
    @Published var scrollRequestToken = UUID()
    /// 当前浏览器内容视图的滚动偏移（各视图 coordinator 实时写回）。
    var currentScrollPoint: NSPoint = .zero
    /// 最近一次前进/后退要恢复的滚动偏移。
    var restoredScrollPoint: NSPoint = .zero
    /// 键盘扩选锚点与焦点（Shift 扩选从锚点到焦点形成连续范围）。
    private var selectionAnchorID: String?
    private var selectionFocusID: String?
    @Published var isIndexing = false
    @Published var indexedEntryCount = 0
    /// A14：当前正在后台流式索引的归档路径与已读条目（主线程访问）。
    private var activeIndexingArchiveURL: URL?
    private var partialIndexEntries: [ArchiveEntry] = []
    private var lastPublishedIndexCount = 0
    @Published var pendingCreatePaths: Set<String> = []
    /// I7：尚未落盘的待创建压缩包草稿（来源项目在内存中收集，保存时才写出文件）。
    @Published var isDraftArchive = false
    @Published var draftSources: [URL] = []
    /// 草稿内每个条目对应的原始磁盘来源（重命名/移动/复制后仍指向原文件，保存时再物化）。
    private var draftEntrySources: [String: URL] = [:]
    private var draftStagingDirectory: URL?
    @Published var isArchiveFullyIndexed = true
    @Published var expandedFolders: Set<String> = []
    @Published var isInspectorVisible: Bool {
        didSet {
            guard !isApplyingAutomaticInspectorVisibility else { return }
            inspectorPreferredVisible = isInspectorVisible
            UserDefaults.standard.set(isInspectorVisible, forKey: "showInspector")
        }
    }

    /// 用户真实偏好（不因窗口变窄自动收起而改写）。
    private(set) var inspectorPreferredVisible = true
    private var isApplyingAutomaticInspectorVisibility = false

    /// 窗口变窄/变宽时只调整当前显示状态，不改写用户偏好。
    func setInspectorAutoVisible(_ visible: Bool) {
        guard isInspectorVisible != visible else { return }
        isApplyingAutomaticInspectorVisibility = true
        isInspectorVisible = visible
        isApplyingAutomaticInspectorVisibility = false
    }

    /// 用户主动显示/隐藏详情；窄窗口点“显示详情”时先把窗口扩到可显示详情的宽度。
    func requestInspectorVisibility(_ visible: Bool) {
        if visible,
           let window = hostWindow ?? NSApp.keyWindow,
           window.frame.width < OneZipWindowMetrics.inspectorAutoRestoreWidth {
            var frame = window.frame
            frame.size.width = OneZipWindowMetrics.inspectorAutoRestoreWidth
            window.setFrame(frame, display: true)
        }
        isInspectorVisible = visible
    }
    @Published var editHighlightPaths: Set<String> = []
    @Published var externalEditBadgePaths: Set<String> = []
    private var editUndoStack: [URL] = []
    private var editRedoStack: [URL] = []

    private struct DraftEditSnapshot {
        let entries: [ArchiveEntry]
        let sources: [String: URL]
        let selection: Set<String>
        let currentPath: String
    }
    private var draftUndoStack: [DraftEditSnapshot] = []
    private var draftRedoStack: [DraftEditSnapshot] = []
    private var externalEditSessions: [String: ExternalEditSession] = [:]

    @Published var selection: Set<String> = [] {
        didSet {
            schedulePreviewPreparation()
            if selection.count == 1, let only = selection.first {
                selectionAnchorID = only
                selectionFocusID = only
            } else if selection.isEmpty {
                selectionAnchorID = nil
                selectionFocusID = nil
            }
        }
    }
    @Published var searchText = ""
    @Published var viewMode: BrowserViewMode {
        didSet {
            UserDefaults.standard.set(
                viewMode.rawValue,
                forKey: "defaultMainView"
            )
        }
    }
    @Published var sortField: ArchiveSortField = .name
    @Published var sortAscending = true
    @Published var recentArchives: [URL] = []
    @Published var isLoading = false
    @Published var isPreparingPreview = false
    @Published var activeDragPreparations = 0
    @Published var operation = OperationState()
    @Published var alert: AppAlert?
    @Published var packagingDraft: PackagingDraft?
    @Published var batchRenameDraft: BatchRenameDraft?
    @Published var diskImageBrowser: DiskImageBrowserModel?
    private var pendingExtractionPanel = false
    private var extractionPanelCancelled = false
    private weak var activeExtractionPanel: NSOpenPanel?
    private var hoverPreviewCache: [String: HoverPreviewData] = [:]
    private var previewFileCache: [String: URL] = [:]
    private let thumbnailMemoryCache = NSCache<NSString, NSImage>()
    private var thumbnailTasks: [String: Task<ThumbnailResult, Never>] = [:]
    private let thumbnailLimiter = ThumbnailLimiter(limit: 3)
    private let previewExtractionLimiter = ThumbnailLimiter(limit: 3)
    private let dragLimiter = ThumbnailLimiter(limit: 1)
    private var entriesByParent: [String: [ArchiveEntry]] = [:]
    private var entriesByPath: [String: ArchiveEntry] = [:]
    private var visibleEntriesCache: (key: VisibleEntriesCacheKey, entries: [ArchiveEntry])?
    private var listRowsCache: (key: ListRowsCacheKey, rows: [ArchiveListRow])?
    private var archiveClipboard: ArchiveClipboardState?
    private(set) var activeInternalDrag: ArchiveDragPayload?
    private var pendingArrivalAnimationPaths: [String: Set<String>] = [:]
    private var activeDragStagingPaths: Set<String> = []
    private static var activeDragStagingPathsAll: Set<String> = []
    private var sendStagingCleanupTimer: Timer?
    private let sendStagingTTL: TimeInterval = 60 * 60
    private let sendStagingLRUGrace: TimeInterval = 5 * 60
    private let sendStagingLimit: Int64 = 2 * 1024 * 1024 * 1024
    private var suppressDirectoryPersistence = false
    private var directoryPersistenceTask: Task<Void, Never>?
    private var inlineAnchorProviders: [UUID: @MainActor (InlineEditKind) -> InlineEditAnchor?] = [:]

    let engine = ArchiveEngine.shared
    private var progressTaskIDs: [UUID] = []
    private var previewTask: Task<Void, Never>?
    private var previewPreparationTask: Task<Void, Never>?
    @Published private var sessionPassword: String?
    private var sessionPasswordArchivePath: String?
    var isCurrentArchiveLocked: Bool {
        archive?.isEncrypted == true && sessionPassword == nil
    }
    private let fileManager = FileManager.default
    private var cacheWriteCount = 0
    private var sharingPicker: NSSharingServicePicker?

    private var cacheRoot: URL {
        fileManager.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("OneZip", isDirectory: true)
    }

    private var editSnapshotDirectory: URL {
        cacheRoot.appendingPathComponent("EditHistory", isDirectory: true)
    }

    private var sendStagingRoot: URL {
        cacheRoot.appendingPathComponent("SendStaging", isDirectory: true)
    }

    private var pendingDragStagingRoot: URL {
        cacheRoot.appendingPathComponent("DragStagingTemp", isDirectory: true)
    }

    private func makeEditSnapshotURL(fileExtension: String) -> URL {
        try? fileManager.createDirectory(
            at: editSnapshotDirectory,
            withIntermediateDirectories: true
        )
        return editSnapshotDirectory.appendingPathComponent(
            ".onezip-undo-\(UUID().uuidString).\(fileExtension)"
        )
    }

    private func cleanupEditHistorySnapshots() {
        for url in editUndoStack {
            try? fileManager.removeItem(at: url)
        }
        for url in editRedoStack {
            try? fileManager.removeItem(at: url)
        }
        editUndoStack.removeAll()
        editRedoStack.removeAll()
    }

    init() {
        viewMode = .icons
        let storedInspectorVisible = UserDefaults.standard.object(forKey: "showInspector") as? Bool ?? true
        inspectorPreferredVisible = storedInspectorVisible
        isInspectorVisible = storedInspectorVisible
        let configuredSort = UserDefaults.standard.string(forKey: "archiveSortField")
        sortField = ArchiveSortField(rawValue: configuredSort ?? "") ?? .name
        sortAscending = UserDefaults.standard.object(forKey: "archiveSortAscending") as? Bool ?? true
        recentArchives = Self.loadRecentArchives()
        thumbnailMemoryCache.countLimit = 300
        thumbnailMemoryCache.totalCostLimit = 64 * 1024 * 1024
        try? FileManager.default.createDirectory(
            at: cacheRoot,
            withIntermediateDirectories: true
        )
        try? FileManager.default.setAttributes(
            [.posixPermissions: 0o700],
            ofItemAtPath: cacheRoot.path
        )
        removeTemporaryDirectories()
        trimCaches()
        cleanupSendStagingIfNeeded()
        let timer = Timer(timeInterval: 60, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.cleanupSendStagingIfNeeded()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        sendStagingCleanupTimer = timer
    }

    var searchActive: Bool {
        !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var isBusy: Bool {
        isLoading || operation.isRunning
    }

    var canGoBackArchive: Bool {
        !archiveHistory.isEmpty
    }

    var canGoUp: Bool {
        !currentPath.isEmpty
    }

    var canGoBackPath: Bool {
        !pathBackStack.isEmpty
    }

    var canGoForwardPath: Bool {
        !pathForwardStack.isEmpty
    }

    var selectedEntries: [ArchiveEntry] {
        guard archive != nil else { return [] }
        return selection.compactMap { entriesByPath[$0] }
    }

    var canEditCurrentArchive: Bool {
        if isDraftArchive { return true }
        guard let archive, archiveHistory.isEmpty, !archive.isRecovered else { return false }
        return [
            "zip", "zipx", "7z", "tar", "jar", "war", "apk"
        ].contains(archive.url.pathExtension.lowercased())
    }

    var canRenameSelectedEntry: Bool {
        canEditCurrentArchive && selectedEntries.count == 1
    }

    var canRenameArchiveEntries: Bool {
        canEditCurrentArchive && !isDraftArchive
    }

    var archiveEditStatusText: String {
        if isDraftArchive { return L("待创建") }
        guard let archive else { return L("只读") }
        if !canEditCurrentArchive {
            if let reason = archiveReadOnlyReason {
                return LF("只读（%@）", reason)
            }
            return L("只读")
        }
        let ext = archive.url.pathExtension.lowercased()
        let externalSuffix = externalEditBadgePaths.isEmpty ? "" : L(" · 外部编辑已回写")
        if ext == "jar" || ext == "war" || ext == "apk" {
            return L("可编辑 · 自动回写（保存后可能破坏签名）") + externalSuffix
        }
        return L("可编辑 · 自动回写") + externalSuffix
    }

    var archiveReadOnlyReason: String? {
        if isDraftArchive {
            return L("草稿压缩包尚未写入磁盘，请点击“保存待创建压缩包…”选择位置后生成文件。")
        }
        guard let archive, !canEditCurrentArchive else { return nil }
        if archive.isRecovered {
            return L("ZIP 目录信息受损，当前为只读恢复视图，不会修改原包。")
        }
        if !archiveHistory.isEmpty {
            return L("嵌套压缩包为临时副本，不能直接修改。")
        }
        return LF("%@ 格式不支持直接编辑。", archive.formatName)
    }

    var archiveSpecialFormatNotice: String? {
        guard let archive else { return nil }
        let ext = archive.url.pathExtension.lowercased()
        if ext == "zip" && archive.legacyEncoding != nil {
            return "该 ZIP 使用非 UTF-8 文件名编码（\(archive.legacyEncoding ?? "")）；编辑保存时可能重新编码文件名。"
        }
        if ext == "tar" {
            return "TAR 为顺序归档格式，每次编辑会整体重建压缩包；大文件编辑会较慢。"
        }
        if ext == "zip", Self.zipHasTrailingData(archive.url) {
            return "ZIP 末尾含附加数据（如自解压模块/数字签名）；OneZip 原位保存可能无法保留尾部附加数据，建议先备份原包。"
        }
        return nil
    }

    static func zipHasTrailingData(_ url: URL) -> Bool {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? handle.close() }
        guard let size = try? handle.seekToEnd(), size > 22 else { return false }
        let tailLength = min(size, 66_000)
        do {
            try handle.seek(toOffset: size - tailLength)
            guard let tail = try handle.read(upToCount: Int(tailLength)) else { return false }
            let bytes = [UInt8](tail)
            var index = bytes.count - 22
            while index >= 0 {
                if bytes[index] == 0x50, bytes[index+1] == 0x4B, bytes[index+2] == 0x05, bytes[index+3] == 0x06 {
                    let commentLength = Int(bytes[index+20]) | (Int(bytes[index+21]) << 8)
                    return index + 22 + commentLength < bytes.count
                }
                index -= 1
            }
        } catch { return false }
        return false
    }

    var canUndoArchiveEdit: Bool {
        if isDraftArchive { return !draftUndoStack.isEmpty && !isBusy }
        return !editUndoStack.isEmpty && !isBusy
    }

    var canRedoArchiveEdit: Bool {
        if isDraftArchive { return !draftRedoStack.isEmpty && !isBusy }
        return !editRedoStack.isEmpty && !isBusy
    }
    var hasArchiveEditHighlight: Bool { !editHighlightPaths.isEmpty }

    func isEditHighlighted(_ path: String) -> Bool {
        editHighlightPaths.contains(path)
    }

    var canPasteIntoArchive: Bool {
        guard canEditCurrentArchive, !isBusy else { return false }
        if let archiveClipboard,
           archiveClipboard.pasteboardChangeCount == NSPasteboard.general.changeCount {
            return true
        }
        return !externalPasteboardFileURLs().isEmpty
    }

    var primaryFlowAction: FlowActionDescriptor? {
        let entries = selectedEntries
        if entries.count > 1 {
            return FlowActionDescriptor(
                title: "解压所选",
                systemImage: "arrow.down.doc",
                kind: .extractSelection
            )
        }
        guard let entry = entries.first else { return nil }
        if entry.isDirectory {
            if entry.path.lowercased().hasSuffix(".app") {
                return FlowActionDescriptor(
                    title: "安装应用",
                    systemImage: "square.and.arrow.down",
                    kind: .installApplication
                )
            }
            return FlowActionDescriptor(
                title: "打开",
                systemImage: "folder",
                kind: .openDirectory
            )
        }
        if ["ttf", "otf", "ttc"].contains(entry.fileExtension) {
            return FlowActionDescriptor(
                title: "安装字体",
                systemImage: "textformat",
                kind: .installFont
            )
        }
        if entry.isNestedArchive {
            return FlowActionDescriptor(
                title: "进入压缩包",
                systemImage: "archivebox",
                kind: .enterArchive
            )
        }
        return FlowActionDescriptor(
            title: "打开文件",
            systemImage: "arrow.up.forward.app",
            kind: .openFile
        )
    }

    /// 备选 Flow 动作（F9）：随选中项变化，供底栏/Mini 的备选展开与右键“快速操作”使用。
    var alternateFlowActions: [FlowActionDescriptor] {
        let entries = selectedEntries
        guard let entry = entries.first else {
            return [
                FlowActionDescriptor(
                    title: "全部解压",
                    systemImage: "arrow.down.to.line.compact",
                    kind: .extractAll
                ),
                FlowActionDescriptor(
                    title: "全部解压到…",
                    systemImage: "folder.badge.plus",
                    kind: .extractTo
                )
            ]
        }
        if entries.count > 1 {
            return [
                FlowActionDescriptor(
                    title: "解压所选到…",
                    systemImage: "folder.badge.plus",
                    kind: .extractTo
                ),
                FlowActionDescriptor(
                    title: "快速解压所选",
                    systemImage: "arrow.down.to.line.compact",
                    kind: .quickExtract
                )
            ]
        }
        if entry.isDirectory {
            var actions: [FlowActionDescriptor] = []
            if entry.path.lowercased().hasSuffix(".app") {
                actions.append(
                    FlowActionDescriptor(
                        title: "打开应用",
                        systemImage: "play.circle",
                        kind: .openApplication
                    )
                )
            } else {
                actions.append(
                    FlowActionDescriptor(
                        title: "在访达中显示",
                        systemImage: "folder",
                        kind: .revealInFinder
                    )
                )
            }
            actions.append(
                FlowActionDescriptor(
                    title: "快速解压",
                    systemImage: "arrow.down.to.line.compact",
                    kind: .quickExtract
                )
            )
            actions.append(
                FlowActionDescriptor(
                    title: "解压到…",
                    systemImage: "folder.badge.plus",
                    kind: .extractTo
                )
            )
            return actions
        }
        if ["ttf", "otf", "ttc"].contains(entry.fileExtension) {
            return [
                FlowActionDescriptor(
                    title: "快速查看",
                    systemImage: "eye",
                    kind: .preview
                ),
                FlowActionDescriptor(
                    title: "在访达中显示",
                    systemImage: "folder",
                    kind: .revealInFinder
                ),
                FlowActionDescriptor(
                    title: "解压到…",
                    systemImage: "folder.badge.plus",
                    kind: .extractTo
                )
            ]
        }
        if entry.isNestedArchive {
            return [
                FlowActionDescriptor(
                    title: "快速解压",
                    systemImage: "arrow.down.to.line.compact",
                    kind: .quickExtract
                ),
                FlowActionDescriptor(
                    title: "解压到…",
                    systemImage: "folder.badge.plus",
                    kind: .extractTo
                ),
                FlowActionDescriptor(
                    title: "快速查看",
                    systemImage: "eye",
                    kind: .preview
                ),
                FlowActionDescriptor(
                    title: "在访达中显示",
                    systemImage: "folder",
                    kind: .revealInFinder
                )
            ]
        }
        return [
            FlowActionDescriptor(
                title: "快速查看",
                systemImage: "eye",
                kind: .preview
            ),
            FlowActionDescriptor(
                title: "快速解压",
                systemImage: "arrow.down.to.line.compact",
                kind: .quickExtract
            ),
            FlowActionDescriptor(
                title: "解压到…",
                systemImage: "folder.badge.plus",
                kind: .extractTo
            ),
            FlowActionDescriptor(
                title: "在访达中显示",
                systemImage: "folder",
                kind: .revealInFinder
            )
        ]
    }

    var showsAuxiliaryFiles: Bool {
        UserDefaults.standard.bool(forKey: "showAuxiliaryFiles")
    }

    private var currentSourceEntries: [ArchiveEntry] {
        guard let archive else { return [] }
        if searchActive && !isIndexing {
            let query = searchText.folding(
                options: [.caseInsensitive, .diacriticInsensitive],
                locale: .current
            )
            return archive.entries.filter {
                $0.path.folding(
                    options: [.caseInsensitive, .diacriticInsensitive],
                    locale: .current
                ).contains(query)
            }
        }
        return entriesByParent[currentPath] ?? []
    }

    private func sortedEntries(_ source: [ArchiveEntry]) -> [ArchiveEntry] {
        source.sorted { left, right in
            if left.isDirectory != right.isDirectory {
                return sortAscending ? left.isDirectory : right.isDirectory
            }
            let comparison: ComparisonResult
            switch sortField {
            case .name:
                comparison = left.name.localizedStandardCompare(right.name)
            case .size:
                comparison = left.size == right.size
                    ? left.name.localizedStandardCompare(right.name)
                    : (left.size < right.size ? .orderedAscending : .orderedDescending)
            case .modified:
                let leftDate = left.modified ?? .distantPast
                let rightDate = right.modified ?? .distantPast
                comparison = leftDate == rightDate
                    ? left.name.localizedStandardCompare(right.name)
                    : (leftDate < rightDate ? .orderedAscending : .orderedDescending)
            }
            return sortAscending
                ? comparison == .orderedAscending
                : comparison == .orderedDescending
        }
    }

    var hiddenAuxiliaryCount: Int {
        guard !showsAuxiliaryFiles else { return 0 }
        return currentSourceEntries.filter(ArchiveAuxiliaryItemFilter.isAuxiliary).count
    }

    var visibleEntries: [ArchiveEntry] {
        guard let archive else { return [] }
        let showsAuxiliary = showsAuxiliaryFiles
        let key = VisibleEntriesCacheKey(
            archivePath: archive.url.path,
            currentPath: currentPath,
            searchText: searchText,
            sortField: sortField,
            sortAscending: sortAscending,
            entryCount: archive.entries.count,
            showsAuxiliaryFiles: showsAuxiliary
        )
        if let visibleEntriesCache, visibleEntriesCache.key == key {
            return visibleEntriesCache.entries
        }

        let source = currentSourceEntries.filter {
            showsAuxiliary || !ArchiveAuxiliaryItemFilter.isAuxiliary($0)
        }
        let sorted = sortedEntries(source)
        visibleEntriesCache = (key, sorted)
        return sorted
    }

    /// 当前文件夹的统计（图标/列表视图顶部展示）。
    var currentDirectorySummary: ArchiveItemSummary {
        ArchiveItemSummary.make(from: visibleEntries)
    }

    /// 分栏视图顶部统计：把当前已经打开的每一栏（从根到 currentPath）加起来。
    var columnViewSummary: ArchiveItemSummary {
        guard let archive else { return ArchiveItemSummary() }
        if searchActive {
            let query = searchText.folding(
                options: [.caseInsensitive, .diacriticInsensitive],
                locale: .current
            )
            return ArchiveItemSummary.make(from: archive.entries.filter {
                $0.path.folding(
                    options: [.caseInsensitive, .diacriticInsensitive],
                    locale: .current
                ).contains(query)
            })
        }
        var prefixes = [""]
        if !currentPath.isEmpty {
            var accumulated = ""
            for component in currentPath.split(
                separator: "/",
                omittingEmptySubsequences: true
            ) {
                let piece = String(component)
                accumulated = accumulated.isEmpty ? piece : accumulated + "/" + piece
                guard entriesByPath[accumulated]?.isDirectory == true else { break }
                prefixes.append(accumulated)
            }
        }
        var summary = ArchiveItemSummary()
        for prefix in prefixes {
            summary.add(entriesByParent[prefix] ?? [])
        }
        return summary
    }

    /// 列表视图的行：展开的文件夹会把自己的子项目（递归）插在后面。
    var listRows: [ArchiveListRow] {
        guard let archive else { return [] }
        let showsAuxiliary = showsAuxiliaryFiles
        let key = ListRowsCacheKey(
            visible: VisibleEntriesCacheKey(
                archivePath: archive.url.path,
                currentPath: currentPath,
                searchText: searchText,
                sortField: sortField,
                sortAscending: sortAscending,
                entryCount: archive.entries.count,
                showsAuxiliaryFiles: showsAuxiliary
            ),
            expandedFolders: expandedFolders
        )
        if let listRowsCache, listRowsCache.key == key {
            return listRowsCache.rows
        }
        let top = visibleEntries
        let rows: [ArchiveListRow]
        if searchActive {
            rows = top.map { ArchiveListRow(entry: $0, depth: 0, isExpanded: false) }
        } else {
            var built: [ArchiveListRow] = []
            func append(_ entries: [ArchiveEntry], depth: Int) {
                for entry in entries {
                    let expanded = entry.isDirectory && expandedFolders.contains(entry.path)
                    built.append(
                        ArchiveListRow(entry: entry, depth: depth, isExpanded: expanded)
                    )
                    if expanded, let children = entriesByParent[entry.path], !children.isEmpty {
                        let filtered = showsAuxiliary
                            ? children
                            : children.filter { !ArchiveAuxiliaryItemFilter.isAuxiliary($0) }
                        append(sortedEntries(filtered), depth: depth + 1)
                    }
                }
            }
            append(top, depth: 0)
            rows = built
        }
        listRowsCache = (key, rows)
        return rows
    }

    func hasChildren(of path: String) -> Bool {
        guard let children = entriesByParent[path] else { return false }
        if showsAuxiliaryFiles { return !children.isEmpty }
        return children.contains { !ArchiveAuxiliaryItemFilter.isAuxiliary($0) }
    }

    func toggleFolderExpansion(_ path: String) {
        if expandedFolders.contains(path) {
            expandedFolders.remove(path)
            let prefix = path + "/"
            expandedFolders = expandedFolders.filter { !$0.hasPrefix(prefix) }
        } else {
            expandedFolders.insert(path)
        }
    }

    private func filteredListChildren(of path: String) -> [ArchiveEntry] {
        let children = entriesByParent[path] ?? []
        return showsAuxiliaryFiles
            ? children
            : children.filter { !ArchiveAuxiliaryItemFilter.isAuxiliary($0) }
    }

    private func expandableListFolderPaths() -> Set<String> {
        guard !searchActive else { return [] }
        var paths = Set<String>()
        func visit(_ entries: [ArchiveEntry]) {
            for entry in entries where entry.isDirectory {
                let children = filteredListChildren(of: entry.path)
                guard !children.isEmpty else { continue }
                paths.insert(entry.path)
                visit(children)
            }
        }
        visit(visibleEntries)
        return paths
    }

    var hasExpandableListFolders: Bool {
        guard !searchActive else { return false }
        return !expandableListFolderPaths().isEmpty
    }

    var areAllListFoldersExpanded: Bool {
        guard !searchActive else { return false }
        let expandable = expandableListFolderPaths()
        return !expandable.isEmpty && expandable.isSubset(of: expandedFolders)
    }

    func toggleAllListFolders() {
        guard !searchActive else { return }
        let expandable = expandableListFolderPaths()
        guard !expandable.isEmpty else { return }
        if expandable.isSubset(of: expandedFolders) {
            expandedFolders.subtract(expandable)
        } else {
            expandedFolders.formUnion(expandable)
        }
    }

    var archiveEditStatus: ArchiveEditStatus {
        if isDraftArchive { return .pendingCreation }
        if !pendingCreatePaths.isEmpty { return .pendingCreation }
        guard archive != nil else { return .pendingCreation }
        if !canEditCurrentArchive { return .readOnly }
        return .editable
    }

    var archiveEditStatusDetail: String {
        if isDraftArchive {
            return LF("草稿中有 %lld 个待创建项目，尚未写入磁盘；点击“保存待创建压缩包…”选择位置后才会生成文件。", archive?.entries.count ?? 0)
        }
        guard archive != nil else {
            return "尚未创建压缩包，当前为待创建状态。"
        }
        switch archiveEditStatus {
        case .editable:
            return "修改会保存到原压缩包。"
        case .autoWriteBack:
            return "外部编辑保存后会自动写回压缩包。"
        case .readOnly:
            return archiveReadOnlyReason ?? "当前压缩包不能直接修改。"
        case .pendingCreation:
            return pendingCreatePaths.isEmpty
                ? "尚未创建压缩包，当前为待创建状态。"
                : "有 \(pendingCreatePaths.count) 个待创建项目尚未写入压缩包。"
        }
    }

    var currentDisplayName: String {
        if isDraftArchive { return "待创建压缩包" }
        guard let archive else { return "OneZip" }
        if currentPath.isEmpty {
            return archive.url.lastPathComponent
        }
        return (currentPath as NSString).lastPathComponent
    }

    var breadcrumbSegments: [(title: String, path: String)] {
        guard let archive else { return [] }
        var result = [(archive.url.lastPathComponent, "")]
        guard !currentPath.isEmpty else { return result }
        var accumulated = ""
        for component in currentPath.split(separator: "/") {
            accumulated = accumulated.isEmpty
                ? String(component)
                : accumulated + "/" + String(component)
            result.append((String(component), accumulated))
        }
        return result
    }

    var statusText: String {
        guard archive != nil else { return "" }
        let hidden = hiddenAuxiliaryCount
        let hiddenSuffix = hidden > 0 ? LF(" · 已隐藏 %lld 个辅助项目", hidden) : ""
        if isIndexing {
            return LF("正在后台建立文件索引 · 已索引 %lld 项（完成前暂不能搜索/预览/拖出）", indexedEntryCount)
        }
        if !selection.isEmpty {
            return LF("已选 %lld 项 · 当前 %lld 个项目%@", selection.count, visibleEntries.count, hiddenSuffix)
        }
        if searchActive {
            return LF("%lld 个搜索结果%@", visibleEntries.count, hiddenSuffix)
        }
        let count = visibleEntries.count
        if visibleEntries.contains(where: { !$0.isDirectory && !$0.hasKnownSize }) {
            return LF("%lld 个项目 · 大小未知%@", count, hiddenSuffix)
        }
        let size = visibleEntries.reduce(Int64(0)) {
            $0.saturatedAdding($1.isDirectory ? 0 : $1.size)
        }
        let sizeText = ByteCountFormatter.string(fromByteCount: size, countStyle: .file)
        return LF("%lld 个项目 · %@%@", count, sizeText, hiddenSuffix)
    }

    func handleOpenURLs(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        let archives = urls.filter { url in
            let ext = url.pathExtension.lowercased()
            if (ext == "dmg" || ext == "iso") && DiskImageManager.shared.isDiskImage(url) { return false }
            return ArchiveFormat.archiveExtensions.contains(ext)
        }
        if let first = archives.first {
            let configured = UserDefaults.standard.bool(forKey: "directExtractOnOpen")
            let directExtract = configured != NSEvent.modifierFlags.contains(.shift)
            Task { await openArchive(first, autoExtract: directExtract) }
        } else if urls.count == 1, DiskImageManager.shared.isDiskImage(urls[0]) {
            openDiskImage(urls[0])
        } else {
            beginPackaging(with: urls)
        }
    }

    func chooseArchive() {
        let panel = NSOpenPanel()
        panel.title = "打开压缩包"
        panel.prompt = "打开"
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.allowedContentTypes = ArchiveFormat.archiveExtensions.compactMap {
            UTType(filenameExtension: $0)
        }
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task { await openArchive(url) }
    }

    func chooseArchiveInNewWindow() {
        let panel = NSOpenPanel()
        panel.title = "在新窗口中打开压缩包"
        panel.prompt = "打开"
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.allowedContentTypes = ArchiveFormat.archiveExtensions.compactMap {
            UTType(filenameExtension: $0)
        }
        guard panel.runModal() == .OK, let url = panel.url else { return }
        ArchiveWindowManager.shared.openInNewWindow(url: url)
    }

    func toggleAuxiliaryFilesVisibility() {
        let newValue = !showsAuxiliaryFiles
        UserDefaults.standard.set(newValue, forKey: "showAuxiliaryFiles")
        visibleEntriesCache = nil
        objectWillChange.send()
    }

    func chooseArchivesForBatchExtraction() {
        let panel = NSOpenPanel()
        panel.title = "批量解压压缩包"
        panel.prompt = "解压"
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.allowedContentTypes = ArchiveFormat.archiveExtensions.compactMap {
            UTType(filenameExtension: $0)
        }
        guard panel.runModal() == .OK else { return }
        quickExtractArchives(panel.urls)
    }

    func quickExtractArchives(_ urls: [URL], destinationParent: URL? = nil) {
        guard !urls.isEmpty else { return }
        let parent: URL
        if let destinationParent {
            parent = destinationParent
            try? fileManager.createDirectory(at: parent, withIntermediateDirectories: true)
        } else if urls.count > 1 {
            let base = urls[0].deletingLastPathComponent()
            parent = OutputPathResolver.uniqueDirectory(
                named: "\(L("批量解压"))_\(Self.batchTimestamp())",
                in: base
            )
            try? fileManager.createDirectory(at: parent, withIntermediateDirectories: true)
        } else {
            parent = defaultExtractionParent(for: urls[0])
        }
        operation = OperationState(title: "正在批量解压", isRunning: true)
        let state = BatchExtractionState(count: urls.count, batchRoot: urls.count > 1 ? parent : nil)
        for url in urls {
            let destinationParent = (urls.count > 1 || destinationParent != nil)
                ? parent
                : defaultExtractionParent(for: url)
            let taskID = ProgressCenter.shared.enqueue(
                title: url.lastPathComponent,
                work: { [weak self] report in
                    guard let self else { return }
                    self.operation = OperationState(
                        title: "正在批量解压",
                        detail: url.lastPathComponent,
                        isRunning: true
                    )
                    report(0, "准备")
                    let missing = SplitVolumeResolver.missingVolumes(for: url)
                    if !missing.isEmpty {
                        throw ArchiveError.archiveChanged(
                            "缺少分卷：\(missing.map(\.lastPathComponent).joined(separator: "、"))"
                        )
                    }
                    var password: String?
                    var triedSavedPassword = false
                    var contents: ArchiveContents?
                    for attempt in 0..<3 {
                        do {
                            contents = try await self.engine.list(
                                archiveURL: url,
                                password: password
                            )
                            break
                        } catch let error as ArchiveError {
                            guard (error == .passwordRequired || error == .wrongPassword),
                                  attempt < 2 else {
                                throw error
                            }
                            if !triedSavedPassword {
                                triedSavedPassword = true
                                if let saved = await self.savedPassword(for: url) {
                                    password = saved
                                    continue
                                }
                                if let shared = state.matchingPassword(forName: url.lastPathComponent) {
                                    password = shared
                                    continue
                                }
                            }
                            guard
                                  let entered = PasswordPrompt.request(
                                      title: error == .wrongPassword ? "密码错误" : "需要密码",
                                      message: "请输入“\(url.lastPathComponent)”的密码。可跳过此压缩包并继续批量处理。",
                                      allowSkip: true,
                                      preferredName: url.lastPathComponent
                                  ) else {
                                throw ArchiveError.cancelled
                            }
                            password = entered
                        }
                    }
                    guard let contents else {
                        throw ArchiveError.failed("无法读取压缩包。")
                    }
                    report(0.02, "计算总量")
                    report(0.03, "启动引擎")
                    do {
                        let outcome = try await self.extractStaged(
                            archive: contents,
                            selectedPaths: [],
                            excludedPaths: [],
                            password: password,
                            destinationParent: destinationParent,
                            progress: { progress, detail in
                                report(progress, detail ?? url.lastPathComponent)
                            }
                        )
                        self.rememberPassword(password, for: url)
                        if let password, !password.isEmpty {
                            state.rememberPassword(password)
                        }
                        state.recordSuccess(
                            url: url,
                            destination: outcome.url,
                            detail: outcome.filtered > 0 ? "已过滤 \(outcome.filtered) 个辅助项目" : nil
                        )
                    } catch let error as ArchiveError {
                        guard contents.encryptedCount > 1,
                              error == .wrongPassword || error == .passwordRequired else {
                            throw error
                        }
                        let partial = try await self.extractGroupedPasswords(
                            archive: contents,
                            destinationParent: destinationParent,
                            knownPasswords: state.knownPasswords(),
                            onPasswordFound: { state.rememberPassword($0) },
                            progress: { progress, detail in
                                report(progress, detail ?? url.lastPathComponent)
                            }
                        )
                        state.recordSuccess(
                            url: url,
                            destination: partial.url,
                            detail: partial.note
                        )
                    }
                    self.rememberArchive(url)
                    report(1, "清理")
                },
                completion: { [weak self] id, result in
                    guard let self else { return }
                    switch result {
                    case .success:
                        break
                    case .failure(let error):
                        if error is CancellationError
                            || (error as? ArchiveError) == .cancelled {
                            state.recordSkipped(url: url, reason: "已取消或跳过")
                        } else {
                            state.recordFailure(url: url, reason: error.localizedDescription)
                        }
                    }
                    if state.finishOne() {
                        self.finishBatchExtraction(state)
                    }
                }
            )
            progressTaskIDs.append(taskID)
        }
    }

    private static func batchTimestamp() -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd_HHmm"
        return formatter.string(from: Date())
    }

    private func defaultExtractionParent(for url: URL) -> URL {
        let raw = UserDefaults.standard.string(forKey: "defaultExtractionLocation")
        let legacyDownloads = UserDefaults.standard.bool(forKey: "extractToDownloads")
        let mode = ExtractionLocation(rawValue: raw ?? "")
            ?? (legacyDownloads ? .downloads : .archiveFolder)
        switch mode {
        case .archiveFolder:
            return url.deletingLastPathComponent()
        case .downloads:
            return fileManager.urls(for: .downloadsDirectory, in: .userDomainMask)[0]
        case .custom:
            let path = UserDefaults.standard.string(forKey: "customExtractionDirectory") ?? ""
            if !path.isEmpty, fileManager.fileExists(atPath: path) {
                return URL(fileURLWithPath: path, isDirectory: true)
            }
            return url.deletingLastPathComponent()
        }
    }

    /// 多密码压缩包：按顶层级分组询问密码，取消即跳过该组，已解压组保留。
    private func extractGroupedPasswords(
        archive: ArchiveContents,
        destinationParent: URL,
        knownPasswords: [String] = [],
        onPasswordFound: ((String) -> Void)? = nil,
        progress: @escaping ArchiveEngine.ProgressHandler
    ) async throws -> (url: URL, note: String) {
        let groups = PasswordGroupPlanner.groups(for: archive.entries, encryptedOnly: archive.encryptedCount > 0)
        let staging = fileManager.temporaryDirectory
            .appendingPathComponent("OneZipGroup-\(UUID().uuidString)", isDirectory: true)
        try fileManager.createDirectory(at: staging, withIntermediateDirectories: true)
        defer { try? fileManager.removeItem(at: staging) }
        var succeededGroups = 0
        var skippedGroups: [String] = []
        var lastPassword: String?
        for (index, group) in groups.enumerated() {
            progress(Double(index) / Double(max(1, groups.count)), "分组 \(group.name)")
            var candidates: [String] = []
            if let lastPassword { candidates.append(lastPassword) }
            for known in knownPasswords where !candidates.contains(known) { candidates.append(known) }
            var groupPassword: String? = candidates.first
            var done = false
            var candidateIndex = 0
            for attempt in 0..<4 {
                if attempt == 0, let first = candidates.first {
                    groupPassword = first
                    candidateIndex = 1
                } else if candidateIndex < candidates.count {
                    groupPassword = candidates[candidateIndex]
                    candidateIndex += 1
                } else {
                    guard let entered = PasswordPrompt.request(
                        title: attempt > 0 ? "密码错误" : "需要密码",
                        message: "压缩包“\(archive.url.lastPathComponent)”中的分组“\(group.name)”需要密码。",
                        allowSkip: true,
                        preferredName: archive.url.lastPathComponent
                    ) else {
                        skippedGroups.append(group.name)
                        break
                    }
                    groupPassword = entered
                }
                do {
                    try await engine.extract(
                        ExtractionRequest(
                            archiveURL: archive.url,
                            destinationURL: staging,
                            selectedPaths: group.paths,
                            legacyEncoding: archive.legacyEncoding,
                            password: groupPassword
                        )
                    )
                    lastPassword = groupPassword
                    if let groupPassword { onPasswordFound?(groupPassword) }
                    succeededGroups += 1
                    done = true
                    break
                } catch let error as ArchiveError {
                    guard error == .wrongPassword || error == .passwordRequired else { throw error }
                    if attempt < 2 { continue }
                }
            }
            _ = done
        }
        guard succeededGroups > 0 else {
            throw ArchiveError.failed("没有分组使用正确密码完成解压。")
        }
        let final = try ExtractionOrganizer.apply(
            staging: staging,
            archiveBaseName: archive.url.deletingPathExtension().lastPathComponent,
            destinationParent: destinationParent
        )
        var notes = ["已解压 \(succeededGroups) 个分组"]
        if !skippedGroups.isEmpty {
            notes.append("跳过未解压分组：\(skippedGroups.joined(separator: "、"))（已解压结果已保留，原包保留）")
        }
        return (final, notes.joined(separator: "；"))
    }

    private func finishBatchExtraction(_ state: BatchExtractionState) {
        progressTaskIDs = []
        operation = OperationState()
        let succeeded = state.succeededURLs
        let failures = state.failureDetails
        let skipped = state.skippedDetails
        let notes = state.successNotes
        if !succeeded.isEmpty {
            OneZipNotifier.shared.operationCompleted(
                title: "批量解压完成",
                message: "成功 \(succeeded.count) 个，失败 \(failures.count) 个，跳过 \(skipped.count) 个"
            )
        }
        if UserDefaults.standard.object(forKey: "revealAfterExtract") as? Bool ?? true {
            if !succeeded.isEmpty {
                NSWorkspace.shared.activateFileViewerSelecting(succeeded)
            }
        }
        var detailLines: [String] = []
        detailLines.append(contentsOf: failures.map { "失败：\($0.name) — \($0.reason)" })
        detailLines.append(contentsOf: skipped.map { "跳过：\($0.name) — \($0.reason)" })
        detailLines.append(contentsOf: notes)
        let message = "成功 \(succeeded.count) 个，失败 \(failures.count) 个，跳过 \(skipped.count) 个。"
        if !detailLines.isEmpty {
            alert = AppAlert(
                title: "批量解压结果",
                message: message,
                details: detailLines.joined(separator: "\n")
            )
        }
        handleBatchPostExtraction(state.succeededArchives)
    }

    private func handleBatchPostExtraction(_ archives: [URL]) {
        guard !archives.isEmpty else { return }
        let action = ExtractionPreferences.postExtractAction
        switch action {
        case .keep:
            return
        case .ask:
            let alert = NSAlert()
            alert.alertStyle = .informational
            alert.messageText = "批量解压完成"
            alert.informativeText = "成功解压的 \(archives.count) 个压缩包：\n\(archives.map(\.lastPathComponent).joined(separator: "、"))\n\n要全部移入废纸篓吗？失败或跳过的压缩包会保留。"
            alert.addButton(withTitle: "保留")
            alert.addButton(withTitle: "移入废纸篓")
            guard alert.runModal() == .alertSecondButtonReturn else { return }
            for url in archives { trashArchiveAfterExtraction(url) }
        case .trash:
            for url in archives { trashArchiveAfterExtraction(url) }
        }
    }

    /// 等待 iCloud 等云端占位文件下载到本地；超时或取消时给出明确提示，交给普通错误处理。
    private func ensureCloudFileAvailable(
        _ url: URL,
        timeout: TimeInterval = 120
    ) async throws {
        guard url.isFileURL else { return }
        let keys: Set<URLResourceKey> = [
            .isUbiquitousItemKey,
            .ubiquitousItemDownloadingStatusKey
        ]
        guard let values = try? url.resourceValues(forKeys: keys),
              values.isUbiquitousItem == true else { return }
        if values.ubiquitousItemDownloadingStatus == .current,
           fileManager.fileExists(atPath: url.path) {
            return
        }
        try? fileManager.startDownloadingUbiquitousItem(at: url)
        var waited: TimeInterval = 0
        while waited < timeout {
            try Task.checkCancellation()
            let current = try? url.resourceValues(forKeys: keys)
            if current?.ubiquitousItemDownloadingStatus == .current,
               fileManager.fileExists(atPath: url.path) {
                return
            }
            try await Task.sleep(nanoseconds: 500_000_000)
            waited += 0.5
        }
        throw ArchiveError.failed(
            LF("云端文件“%@”尚未下载到本地，请先在访达中完成下载后重试。", url.lastPathComponent)
        )
    }

    func openArchive(
        _ url: URL,
        autoExtract: Bool = false
    ) async {
        cancelPendingExtractionPanel()
        if let existing = WindowRegistry.shared.modelShowing(
            archivePath: url.standardizedFileURL.path
        ), existing !== self {
            ArchiveWindowManager.shared.focus(existing)
            existing.alert = AppAlert(
                title: "已在另一个窗口打开",
                message: "“\(url.lastPathComponent)”已在另一个窗口中打开。"
            )
            return
        }
        if let miniExisting = MiniWindowController.shared.modelShowing(
            archivePath: url.standardizedFileURL.path
        ), miniExisting !== self {
            MiniWindowController.shared.focus(
                model: miniExisting,
                alert: AppAlert(
                    title: "已在 Mini 窗口打开",
                    message: "“\(url.lastPathComponent)”已在另一个 Mini 窗口中打开。"
                )
            )
            return
        }
        do {
            try await ensureCloudFileAvailable(url)
        } catch {
            alert = AppAlert(title: "无法打开云端文件", message: error.localizedDescription)
            return
        }
        isLoading = true
        isDraftArchive = false
        draftUndoStack.removeAll()
        draftRedoStack.removeAll()
        draftSources = []
        pendingCreatePaths = []
        isIndexing = true
        isArchiveFullyIndexed = false
        indexedEntryCount = 0
        selection = []
        searchText = ""
        suppressDirectoryPersistence = true
        currentPath = ""
        suppressDirectoryPersistence = false
        pathBackStack = []
        pathForwardStack = []
        expandedFolders = []
        operation = OperationState()

        var password: String?
        var triedSavedPassword = false
        var lastError: Error?
        activeIndexingArchiveURL = url
        partialIndexEntries = []
        lastPublishedIndexCount = 0
        for attempt in 0..<3 {
            do {
                if attempt > 0 {
                    partialIndexEntries = []
                    lastPublishedIndexCount = 0
                    archive = nil
                    indexedEntryCount = 0
                    isIndexing = true
                    isArchiveFullyIndexed = false
                }
                let contents = try await engine.listStreaming(
                    archiveURL: url,
                    password: password
                ) { [weak self] batch in
                    Task { @MainActor in
                        guard let self, self.activeIndexingArchiveURL == url, self.isIndexing else { return }
                        self.partialIndexEntries.append(contentsOf: batch)
                        self.indexedEntryCount = self.partialIndexEntries.count
                        let shouldPublish = self.archive == nil
                            || self.archive?.url != url
                            || self.indexedEntryCount - self.lastPublishedIndexCount >= 300
                        guard shouldPublish else { return }
                        self.lastPublishedIndexCount = self.indexedEntryCount
                        self.archive = ArchiveContents(
                            url: url,
                            entries: self.partialIndexEntries,
                            formatName: "正在建立索引…"
                        )
                        if !autoExtract {
                            self.showMainWindow()
                        }
                    }
                }
                activeIndexingArchiveURL = nil
                indexedEntryCount = contents.entries.count
                isIndexing = false
                isArchiveFullyIndexed = true
                if password == nil,
                   contents.isEncrypted,
                   let saved = await savedPassword(for: url) {
                    password = saved
                }
                archive = contents.withComment(ArchiveCommentReader.read(from: url))
                archiveHistory = []
                let savedPath = Self.savedDirectory(for: url)
                currentPath = savedPath.flatMap { path in
                    contents.entries.contains {
                        $0.isDirectory && $0.path == path
                    } ? path : nil
                } ?? ""
                hoverPreviewCache = [:]
                previewFileCache = [:]
                sessionPassword = password
                sessionPasswordArchivePath = url.standardizedFileURL.path
                rememberPassword(password, for: url)
                rememberArchive(url)
                OneZipDiagnostics.log(
                    "archive",
                    "opened format=\(contents.formatName) entries=\(contents.entries.count)"
                )
                isLoading = false
                applyDefaultView()
                if autoExtract {
                    extractAll(autoExtract: true)
                } else {
                    showMainWindow()
                }
                return
            } catch let error as ArchiveError {
                activeIndexingArchiveURL = nil
                isIndexing = false
                isArchiveFullyIndexed = false
                lastError = error
                guard error == .passwordRequired || error == .wrongPassword else {
                    break
                }
                guard attempt < 2 else {
                    break
                }
                if !triedSavedPassword {
                    triedSavedPassword = true
                    password = sessionPasswordArchivePath == url.standardizedFileURL.path
                        ? sessionPassword
                        : await savedPassword(for: url)
                    if password == nil,
                       UserDefaults.standard.object(forKey: "passwordBookAutoUnlock") as? Bool ?? true,
                       !PackagingPasswordBookStore.shared.isLocked {
                        password = PackagingPasswordBookStore.shared.password(matchingArchiveName: url.lastPathComponent)
                    }
                    if password != nil {
                        continue
                    }
                }
                guard
                      let entered = PasswordPrompt.request(
                        title: error == .wrongPassword ? "密码错误" : "需要密码",
                        message: "请输入“\(url.lastPathComponent)”的密码。",
                        preferredName: url.lastPathComponent
                      ) else {
                    break
                }
                password = entered
            } catch {
                activeIndexingArchiveURL = nil
                isIndexing = false
                isArchiveFullyIndexed = false
                lastError = error
                break
            }
        }

        activeIndexingArchiveURL = nil
        isLoading = false
        if autoExtract {
            showMainWindow()
        }
        present(error: lastError ?? ArchiveError.unsupportedFormat)
    }

    func closeArchive(showWindow: Bool = true) {
        cancelPendingExtractionPanel()
        isDraftArchive = false
        draftSources = []
        pendingCreatePaths = []
        archive = nil
        archiveHistory = []
        expandedFolders = []
        suppressDirectoryPersistence = true
        currentPath = ""
        suppressDirectoryPersistence = false
        pathBackStack = []
        pathForwardStack = []
        selection = []
        searchText = ""
        sessionPassword = nil
        sessionPasswordArchivePath = nil
        hoverPreviewCache = [:]
        previewFileCache = [:]
        if showWindow {
            showMainWindow()
        }
    }

    func enter(_ entry: ArchiveEntry) {
        if entry.isDirectory {
            navigate(to: entry.path)
            selection = []
            searchText = ""
            return
        }
        if entry.isNestedArchive {
            openNestedArchive(entry)
            return
        }
        preview(entry)
    }

    func performPrimaryFlowAction() {
        guard let action = primaryFlowAction else { return }
        performFlowAction(action.kind, for: selectedEntries.first)
    }

    func performFlowAction(_ kind: FlowActionKind, for entry: ArchiveEntry? = nil) {
        let target = entry ?? selectedEntries.first
        switch kind {
        case .extractAll:
            extractAll()
        case .extractSelection:
            extractSelection()
        case .extractTo:
            if let target {
                selection = [target.id]
            }
            extractToChosenDirectory(selectionOnly: true)
        case .openDirectory:
            if let target {
                enter(target)
            }
        case .openFile:
            if let target {
                openEntryExternally(target)
            }
        case .preview:
            if let target {
                preview(target)
            }
        case .quickExtract:
            guard let archive else { return }
            if let target {
                extract(paths: [target.path], archive: archive)
            } else {
                extractAll()
            }
        case .revealInFinder:
            if let target {
                revealTemporaryFile(for: target)
            }
        case .enterArchive:
            if let target {
                openNestedArchive(target)
            }
        case .installFont:
            if let target {
                installFont(target)
            }
        case .openApplication:
            if let target {
                openArchivedApplication(target)
            }
        case .installApplication:
            if let target {
                installApplication(target)
            }
        }
    }

    func revealSelectedEntryInFolder() {
        guard let entry = selectedEntries.first else { return }
        searchText = ""
        currentPath = entry.parentPath
        selection = [entry.id]
        requestScrollToSelection()
    }

    func keyboardMoveSelection(delta: Int, extend: Bool) {
        guard archive != nil else { return }
        let visible = visibleEntries
        guard !visible.isEmpty else { return }
        let focusIndex: Int
        if let focusID = selectionFocusID, let idx = visible.firstIndex(where: { $0.id == focusID }) {
            focusIndex = idx
        } else if let firstSelected = visible.firstIndex(where: { selection.contains($0.id) }) {
            focusIndex = firstSelected
        } else {
            focusIndex = delta > 0 ? -1 : visible.count
        }
        let nextIndex = min(max(focusIndex + delta, 0), visible.count - 1)
        moveSelectionFocus(to: nextIndex, extend: extend, visible: visible)
        requestScrollToSelection()
    }

    func keyboardJumpSelection(delta: Int?, to index: Int?, extend: Bool) {
        guard archive != nil else { return }
        let visible = visibleEntries
        guard !visible.isEmpty else { return }
        let focusIndex: Int
        if let focusID = selectionFocusID, let idx = visible.firstIndex(where: { $0.id == focusID }) {
            focusIndex = idx
        } else if let firstSelected = visible.firstIndex(where: { selection.contains($0.id) }) {
            focusIndex = firstSelected
        } else {
            focusIndex = 0
        }
        let target = index ?? min(max(focusIndex + (delta ?? 0), 0), visible.count - 1)
        moveSelectionFocus(to: min(max(target, 0), visible.count - 1), extend: extend, visible: visible)
        requestScrollToSelection()
    }

    private func moveSelectionFocus(to nextIndex: Int, extend: Bool, visible: [ArchiveEntry]) {
        let next = visible[nextIndex]
        if extend {
            let anchorIndex: Int
            if let anchorID = selectionAnchorID, let idx = visible.firstIndex(where: { $0.id == anchorID }) {
                anchorIndex = idx
            } else if let focusID = selectionFocusID, let idx = visible.firstIndex(where: { $0.id == focusID }) {
                anchorIndex = idx
                selectionAnchorID = focusID
            } else {
                anchorIndex = nextIndex
                selectionAnchorID = next.id
            }
            let lower = min(anchorIndex, nextIndex)
            let upper = max(anchorIndex, nextIndex)
            selection = Set(visible[lower...upper].map(\.id))
        } else {
            selectionAnchorID = next.id
            selection = [next.id]
        }
        selectionFocusID = next.id
    }

    /// 单击/多选后重置锚点和焦点。
    func noteSelectionInteraction(anchor id: String?) {
        if let id, selection.contains(id) {
            selectionAnchorID = id
            selectionFocusID = id
        } else {
            selectionAnchorID = nil
            selectionFocusID = nil
        }
    }

    func reveal(_ entry: ArchiveEntry) {
        currentPath = entry.isDirectory ? entry.path : entry.parentPath
        selection = [entry.id]
        searchText = ""
    }

    private func currentPathSnapshot() -> PathSnapshot {
        PathSnapshot(path: currentPath, searchText: searchText, selection: selection, scrollPoint: currentScrollPoint)
    }

    private func restore(_ snapshot: PathSnapshot) {
        currentPath = snapshot.path
        searchText = snapshot.searchText
        let validIDs = Set((archive?.entries ?? []).map(\.id))
        selection = snapshot.selection.intersection(validIDs)
        selectionAnchorID = selectionFocusID
        restoredScrollPoint = snapshot.scrollPoint
        currentScrollPoint = snapshot.scrollPoint
        scrollRequestToken = UUID()
        NotificationCenter.default.post(name: .oneZipScrollToSelection, object: nil)
    }

    func locateEntryInFolder(_ entry: ArchiveEntry) {
        guard archive != nil else { return }
        pathBackStack.append(currentPathSnapshot())
        pathForwardStack = []
        searchText = ""
        currentPath = entry.isDirectory ? entry.path : entry.parentPath
        selection = [entry.id]
        selectionFocusID = entry.id
        requestScrollToSelection()
    }

    func requestScrollToSelection() {
        restoredScrollPoint = .zero
        scrollRequestToken = UUID()
        NotificationCenter.default.post(name: .oneZipScrollToSelection, object: nil)
    }

    func navigate(to path: String) {
        guard path != currentPath else {
            selection = []
            searchText = ""
            return
        }
        pathBackStack.append(currentPathSnapshot())
        pathForwardStack = []
        currentPath = path
        selection = []
        searchText = ""
    }

    func goUp() {
        guard canGoUp else { return }
        navigate(to: (currentPath as NSString).deletingLastPathComponent)
    }

    func goBackPath() {
        guard let previous = pathBackStack.popLast() else { return }
        pathForwardStack.append(currentPathSnapshot())
        restore(previous)
    }

    func goForwardPath() {
        guard let next = pathForwardStack.popLast() else { return }
        pathBackStack.append(currentPathSnapshot())
        restore(next)
    }

    func goBackArchive() {
        guard let previous = archiveHistory.popLast() else { return }
        archive = previous
        sessionPasswordArchivePath = previous.url.standardizedFileURL.path
        hoverPreviewCache = [:]
        previewFileCache = [:]
        currentPath = ""
        pathBackStack = []
        pathForwardStack = []
        selection = []
        searchText = ""
    }

    func setSort(field: ArchiveSortField) {
        let ascending = sortField == field ? !sortAscending : true
        setSort(field: field, ascending: ascending)
    }

    func setSort(field: ArchiveSortField, ascending: Bool) {
        sortField = field
        sortAscending = ascending
        UserDefaults.standard.set(field.rawValue, forKey: "archiveSortField")
        UserDefaults.standard.set(sortAscending, forKey: "archiveSortAscending")
    }

    func selectAllVisible() {
        guard archive != nil else { return }
        selection = Set(visibleEntries.map(\.id))
    }

    func clearRecentArchives() {
        if !recentArchives.isEmpty {
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = "清除最近打开记录？"
            alert.informativeText = "只会清除列表，不会删除压缩包文件。"
            alert.addButton(withTitle: "清除")
            alert.addButton(withTitle: "取消")
            guard alert.runModal() == .alertFirstButtonReturn else { return }
        }
        recentArchives = []
        UserDefaults.standard.removeObject(forKey: "recentArchivePaths")
    }

    func extractAll(autoExtract: Bool = false) {
        guard let archive else { return }
        guard !archive.entries.isEmpty else {
            alert = AppAlert(
                title: "压缩包为空",
                message: "这个压缩包中没有可解压的文件。"
            )
            return
        }
        extract(paths: [], archive: archive, autoExtract: autoExtract)
    }

    func extractSelection() {
        guard let archive else { return }
        let paths = selectedEntries.map(\.path)
        guard !paths.isEmpty else { return }
        extract(paths: paths, archive: archive)
    }

    func extractToChosenDirectory(selectionOnly: Bool) {
        guard let archive, !pendingExtractionPanel else { return }
        let paths = selectionOnly ? selectedEntries.map(\.path) : []
        if selectionOnly && paths.isEmpty { return }
        pendingExtractionPanel = true
        extractionPanelCancelled = false
        activeExtractionPanel?.cancel(nil)
        let panel = NSOpenPanel()
        activeExtractionPanel = panel
        panel.title = "选择解压位置"
        panel.prompt = "解压到此处"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        let finish: (NSApplication.ModalResponse) -> Void = { [weak self] response in
            guard let self else { return }
            self.pendingExtractionPanel = false
            self.activeExtractionPanel = nil
            guard response == .OK,
                  !self.extractionPanelCancelled,
                  let selectedDirectory = panel.url,
                  self.archive?.url == archive.url else { return }
            self.extract(paths: paths, archive: archive, destination: selectedDirectory)
        }
        if let window = hostWindow ?? NSApp.keyWindow {
            panel.beginSheetModal(for: window, completionHandler: finish)
        } else {
            panel.begin(completionHandler: finish)
        }
    }

    func cancelPendingExtractionPanel() {
        extractionPanelCancelled = true
        pendingExtractionPanel = false
        activeExtractionPanel?.cancel(nil)
        activeExtractionPanel = nil
    }

    func extractToCommonDirectory(_ path: String, selectionOnly: Bool) {
        guard let archive else { return }
        let paths = selectionOnly ? selectedEntries.map(\.path) : []
        let url = URL(fileURLWithPath: path, isDirectory: true)
        try? fileManager.createDirectory(at: url, withIntermediateDirectories: true)
        extract(paths: paths, archive: archive, destination: url)
    }

    /// 把当前压缩包中所选项目解压到临时目录，并打开“逐项创建压缩包”窗口。
    func beginPerItemPackagingForSelectedEntries() {
        guard let archive, !selection.isEmpty else { return }
        let paths = selectedEntries.map(\.path)
        let directory = cacheRoot
            .appendingPathComponent("PerItem-\(UUID().uuidString)", isDirectory: true)
        operation = OperationState(title: "正在准备逐项压缩", isRunning: true)
        let taskID = ProgressCenter.shared.enqueue(
            title: "正在准备逐项压缩",
            work: { [weak self] report in
                guard let self else { return }
                report(0, "准备")
                try self.fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
                report(nil, "启动引擎")
                try await self.engine.extract(
                    ExtractionRequest(
                        archiveURL: archive.url,
                        destinationURL: directory,
                        selectedPaths: paths,
                        legacyEncoding: archive.legacyEncoding,
                        password: self.sessionPassword
                    )
                )
                report(1, "清理")
            },
            completion: { [weak self] id, result in
                guard let self else { return }
                self.operation = OperationState()
                self.progressTaskIDs.removeAll { $0 == id }
                switch result {
                case .success:
                    do {
                        let items = try self.fileManager.contentsOfDirectory(
                            at: directory,
                            includingPropertiesForKeys: nil,
                            options: [.skipsHiddenFiles]
                        ).filter { !$0.lastPathComponent.hasPrefix(".") }
                        guard !items.isEmpty else {
                            self.alert = AppAlert(title: "无法逐项压缩", message: "所选项目解压后为空。")
                            return
                        }
                        self.packagingDraft = PackagingDraft(sources: items, preferPerItem: true)
                        self.showMainWindow()
                    } catch {
                        self.present(error: error)
                    }
                case .failure(let error):
                    if !(error is CancellationError) {
                        self.present(error: error)
                    }
                }
            }
        )
        progressTaskIDs.append(taskID)
    }

    func cancelOperation() {
        let ids = progressTaskIDs
        guard !ids.isEmpty else { return }
        for id in ids {
            ProgressCenter.shared.cancel(id: id)
        }
    }

    /// G9：统一判断某个条目当前是否允许预览，并给出明确原因（而不是静默空白）。
    private func previewBlockedReason(
        for entry: ArchiveEntry,
        in archive: ArchiveContents,
        checkKindAndSize: Bool = true
    ) -> (title: String, message: String)? {
        if isIndexing && !isArchiveFullyIndexed {
            return (
                "正在建立文件索引",
                "索引尚未完成，暂时不能预览。请稍候或等待状态栏显示已完成。"
            )
        }
        if archive.isEncrypted && sessionPassword == nil {
            return (
                "压缩包已加密",
                "预览前需要先解锁压缩包或输入密码。"
            )
        }
        guard checkKindAndSize else { return nil }
        let kind = PreviewSettings.kind(for: entry.fileExtension)
        if kind == .unsupported {
            return (
                "暂不支持预览",
                "此文件类型不支持快速预览，可右键“打开”或在解压后用其他应用查看。"
            )
        }
        if entry.size > PreviewSettings.limitBytes(for: kind) {
            return (
                "文件过大，未打开预览",
                "文件超过预览上限（\(PreviewSettings.limitTitle(for: kind))），不会走快速预览。可右键“打开”或在解压后用其他应用查看。"
            )
        }
        return nil
    }

    /// G9：只读恢复视图在空格预览、打开临时文件、在访达显示临时文件等入口统一提示。
    @discardableResult
    private func confirmRecoveryPreviewIfNeeded(for archive: ArchiveContents) -> Bool {
        guard archive.isRecovered else { return true }
        let notice = NSAlert()
        notice.messageText = "只读恢复视图"
        notice.informativeText = "当前压缩包目录受损，正在从本地文件头恢复。预览/打开的临时文件可能不完整，且仅可查看、不能修改。"
        notice.addButton(withTitle: "继续预览")
        notice.addButton(withTitle: "取消")
        return notice.runModal() == .alertFirstButtonReturn
    }

    private func presentPreviewBlocked(_ reason: (title: String, message: String)) {
        alert = AppAlert(title: reason.title, message: reason.message)
    }

    private func presentEncryptedUnlockPrompt(
        message: String = "此压缩包已加密，请先输入密码解锁后再继续。",
        completion: (() -> Void)? = nil
    ) {
        alert = AppAlert(
            title: "压缩包已加密",
            message: message,
            confirmTitle: "输入密码",
            confirmAction: { [weak self] in
                self?.unlockCurrentArchive(completion: completion)
            },
            secondaryTitle: "取消"
        )
    }

    private var isArchiveFullyLocked: Bool {
        archive?.isEncrypted == true && sessionPassword == nil
    }

    func unlockCurrentArchive(completion: (() -> Void)? = nil) {
        guard let archive, archive.isEncrypted, sessionPassword == nil else {
            completion?()
            return
        }
        Task { @MainActor [weak self] in
            guard let self else { return }
            guard await self.promptAndValidatePassword(for: archive) else { return }
            guard self.archive?.url == archive.url else { return }
            completion?()
        }
    }

    private func promptAndValidatePassword(for archive: ArchiveContents) async -> Bool {
        let message = "请输入“\(archive.url.lastPathComponent)”的密码。"
        var title = "需要密码"
        while true {
            guard let password = PasswordPrompt.request(
                title: title,
                message: message,
                preferredName: archive.url.lastPathComponent
            ) else {
                return false
            }
            guard await validateArchivePassword(password, for: archive) else {
                title = "密码错误"
                continue
            }
            sessionPassword = password
            sessionPasswordArchivePath = archive.url.standardizedFileURL.path
            rememberPassword(password, for: archive.url)
            return true
        }
    }

    /// 用小文件试解压验证密码，避免把错误密码当成已解锁状态保存下来。
    private func validateArchivePassword(
        _ password: String,
        for archive: ArchiveContents
    ) async -> Bool {
        let probeLimit: Int64 = 32 * 1024 * 1024
        let smallFiles = archive.entries.filter {
            !$0.isDirectory && $0.size > 0 && $0.size <= probeLimit
        }
        let encryptedFiles = smallFiles.filter(\.isEncrypted)
        let probe = (encryptedFiles.isEmpty ? smallFiles : encryptedFiles)
            .min { $0.size < $1.size }
        if let probe {
            let temp = fileManager.temporaryDirectory
                .appendingPathComponent("OneZipUnlock-\(UUID().uuidString)", isDirectory: true)
            try? fileManager.createDirectory(at: temp, withIntermediateDirectories: true)
            defer { try? fileManager.removeItem(at: temp) }
            do {
                try await engine.extract(
                    ExtractionRequest(
                        archiveURL: archive.url,
                        destinationURL: temp,
                        selectedPaths: [probe.path],
                        legacyEncoding: archive.legacyEncoding,
                        password: password
                    )
                )
                return true
            } catch let error as ArchiveError where error == .wrongPassword || error == .passwordRequired {
                return false
            } catch {
                // 非密码类错误不当作密码错误，交给后续实际操作反馈。
                return true
            }
        }
        do {
            _ = try await engine.list(archiveURL: archive.url, password: password)
            return true
        } catch let error as ArchiveError where error == .wrongPassword || error == .passwordRequired {
            return false
        } catch {
            return true
        }
    }

    func preview(_ entry: ArchiveEntry) {
        guard !entry.isDirectory, let archive else { return }
        if !(isIndexing && !isArchiveFullyIndexed), isArchiveFullyLocked {
            presentEncryptedUnlockPrompt { [weak self] in
                self?.preview(entry)
            }
            return
        }
        if let reason = previewBlockedReason(for: entry, in: archive) {
            presentPreviewBlocked(reason)
            return
        }
        guard confirmRecoveryPreviewIfNeeded(for: archive) else { return }
        if let cached = cachedPreviewURL(for: entry, archive: archive) {
            if !QuickLookCoordinator.shared.preview(url: cached) {
                alert = AppAlert(title: "无法打开快速预览", message: "系统快速预览不可用。可右键选择“在访达中显示临时文件”或“打开”。")
            }
            return
        }

        previewTask?.cancel()
        previewTask = Task {
            isPreparingPreview = true
            defer { isPreparingPreview = false }
            do {
                guard let url = try await preparePreviewFile(
                    entry: entry,
                    archive: archive,
                    allowPasswordPrompt: true
                ) else {
                    throw ArchiveError.failed("无法准备预览文件。")
                }
                if !QuickLookCoordinator.shared.preview(url: url) {
                    alert = AppAlert(title: "无法打开快速预览", message: "系统快速预览不可用。可右键选择“在访达中显示临时文件”或“打开”。")
                }
            } catch {
                present(error: error)
            }
        }
    }

    private func schedulePreviewPreparation() {
        previewPreparationTask?.cancel()
        guard let archive,
              let entry = selectedEntries.first,
              !entry.isDirectory,
              entry.size <= 20 * 1024 * 1024,
              isAutoPreviewCandidate(entry),
              !archive.isEncrypted || sessionPassword != nil else {
            return
        }
        previewPreparationTask = Task {
            try? await Task.sleep(nanoseconds: 150_000_000)
            guard !Task.isCancelled else { return }
            _ = try? await preparePreviewFile(
                entry: entry,
                archive: archive,
                allowPasswordPrompt: false
            )
        }
    }

    private func preparePreviewFile(
        entry: ArchiveEntry,
        archive: ArchiveContents,
        allowPasswordPrompt: Bool
    ) async throws -> URL? {
        if let cached = cachedPreviewURL(for: entry, archive: archive) {
            return cached
        }
        if !allowPasswordPrompt,
           archive.isEncrypted,
           sessionPassword == nil {
            return nil
        }

        let directory: URL
        if allowPasswordPrompt {
            directory = try await extractToCachePromptingIfNeeded(
                entry: entry,
                archive: archive,
                purpose: "Preview"
            )
        } else {
            directory = try await extractToCache(
                entry: entry,
                archive: archive,
                purpose: "Preview"
            )
        }
        guard let url = findExtractedItem(for: entry, in: directory) else {
            throw ArchiveError.failed("无法准备预览文件。")
        }
        previewFileCache[previewCacheKey(for: entry, archive: archive)] = url
        return url
    }

    private func cachedPreviewURL(
        for entry: ArchiveEntry,
        archive: ArchiveContents
    ) -> URL? {
        let key = previewCacheKey(for: entry, archive: archive)
        guard let cached = previewFileCache[key],
              fileManager.fileExists(atPath: cached.path) else {
            return nil
        }
        touchCacheFile(cached)
        return cached
    }

    private func previewCacheKey(
        for entry: ArchiveEntry,
        archive: ArchiveContents
    ) -> String {
        archive.url.path + "::" + entry.path
    }

    func revealTemporaryFile(for entry: ArchiveEntry) {
        guard !entry.isDirectory, let archive else { return }
        if !(isIndexing && !isArchiveFullyIndexed), isArchiveFullyLocked {
            presentEncryptedUnlockPrompt { [weak self] in
                self?.revealTemporaryFile(for: entry)
            }
            return
        }
        if let reason = previewBlockedReason(for: entry, in: archive, checkKindAndSize: false) {
            presentPreviewBlocked(reason)
            return
        }
        guard confirmRecoveryPreviewIfNeeded(for: archive) else { return }
        Task {
            do {
                let directory = try await extractToCachePromptingIfNeeded(
                    entry: entry,
                    archive: archive,
                    purpose: "Reveal"
                )
                if let url = findExtractedItem(for: entry, in: directory) {
                    NSWorkspace.shared.activateFileViewerSelecting([url])
                }
            } catch {
                present(error: error)
            }
        }
    }

    func installFont(_ entry: ArchiveEntry) {
        guard let archive else { return }
        Task {
            do {
                let directory = try await extractToCachePromptingIfNeeded(
                    entry: entry,
                    archive: archive,
                    purpose: "Font"
                )
                guard let fontURL = findExtractedItem(for: entry, in: directory) else {
                    throw ArchiveError.failed("无法准备字体文件。")
                }
                let descriptors = (CTFontManagerCreateFontDescriptorsFromURL(
                    fontURL as CFURL
                ) as? [CTFontDescriptor]) ?? []
                let availableNames = (CTFontManagerCopyAvailablePostScriptNames() as? Set<String>) ?? []
                let postScriptNames = descriptors.compactMap {
                    CTFontDescriptorCopyAttribute($0, kCTFontNameAttribute) as? String
                }
                if postScriptNames.contains(where: { availableNames.contains($0) }) {
                    let confirm = NSAlert()
                    confirm.alertStyle = .warning
                    confirm.messageText = "字体已安装"
                    confirm.informativeText = "“\(entry.displayName)”已安装，是否替换现有字体？"
                    confirm.addButton(withTitle: "替换")
                    confirm.addButton(withTitle: "取消")
                    guard confirm.runModal() == .alertFirstButtonReturn else { return }
                    CTFontManagerUnregisterFontDescriptors(
                        descriptors as CFArray,
                        .user,
                        nil
                    )
                }
                var error: Unmanaged<CFError>?
                let registered = CTFontManagerRegisterFontsForURL(
                    fontURL as CFURL,
                    .user,
                    &error
                )
                guard registered else {
                    throw error?.takeRetainedValue() as Error? ?? ArchiveError.failed("字体安装失败。")
                }
                alert = AppAlert(
                    title: "字体已安装",
                    message: entry.displayName
                )
            } catch {
                present(error: error)
            }
        }
    }

    func openArchivedApplication(_ entry: ArchiveEntry) {
        guard let archive else { return }
        Task {
            do {
                let directory = try await extractToCachePromptingIfNeeded(
                    entry: entry,
                    archive: archive,
                    purpose: "Application"
                )
                guard let appURL = findExtractedItem(for: entry, in: directory) else {
                    throw ArchiveError.failed("无法准备应用程序。")
                }
                guard NSWorkspace.shared.open(appURL) else {
                    throw ArchiveError.failed("无法打开应用程序。")
                }
            } catch {
                present(error: error)
            }
        }
    }

    func openEntryExternally(_ entry: ArchiveEntry) {
        guard !entry.isDirectory, let archive else { return }
        if !(isIndexing && !isArchiveFullyIndexed), isArchiveFullyLocked {
            presentEncryptedUnlockPrompt { [weak self] in
                self?.openEntryExternally(entry)
            }
            return
        }
        if let reason = previewBlockedReason(for: entry, in: archive, checkKindAndSize: false) {
            presentPreviewBlocked(reason)
            return
        }
        guard confirmRecoveryPreviewIfNeeded(for: archive) else { return }
        Task {
            do {
                let directory = try await extractToCachePromptingIfNeeded(
                    entry: entry,
                    archive: archive,
                    purpose: "Open"
                )
                guard let url = findExtractedItem(for: entry, in: directory) else {
                    throw ArchiveError.failed("无法准备要打开的文件。")
                }
                NSWorkspace.shared.open(url)
            } catch {
                present(error: error)
            }
        }
    }

    func installApplication(_ entry: ArchiveEntry) {
        installArchiveApplication(entry: entry)
    }

    func dragProvider(for entry: ArchiveEntry) -> NSItemProvider {
        guard !entry.isDirectory, let archive else {
            return NSItemProvider()
        }
        if let cached = cachedPreviewURL(for: entry, archive: archive),
           let provider = NSItemProvider(contentsOf: cached) {
            return provider
        }

        previewPreparationTask?.cancel()
        previewPreparationTask = Task {
            _ = try? await preparePreviewFile(
                entry: entry,
                archive: archive,
                allowPasswordPrompt: false
            )
        }
        alert = AppAlert(
            title: "文件正在准备",
            message: archive.isEncrypted && sessionPassword == nil
                ? "请先输入压缩包密码解锁后再拖动文件。"
                : "请稍等片刻后重新拖动。"
        )
        return NSItemProvider()
    }

    private func dragStagingKey(for entry: ArchiveEntry, archive: ArchiveContents) -> String {
        let raw = [
            archive.url.standardizedFileURL.path,
            entry.path,
            entry.isDirectory ? "directory" : "file",
            String(entry.size),
            String(entry.modified?.timeIntervalSince1970 ?? 0)
        ].joined(separator: "|")
        return SHA256.hash(data: Data(raw.utf8))
            .map { String(format: "%02x", $0) }
            .joined()
    }

    private func markDragStagingActive(_ directory: URL) {
        let path = directory.standardizedFileURL.path
        activeDragStagingPaths.insert(path)
        Self.activeDragStagingPathsAll.insert(path)
    }

    private func clearDragStagingActivePaths() {
        for path in activeDragStagingPaths {
            Self.activeDragStagingPathsAll.remove(path)
        }
        activeDragStagingPaths.removeAll()
    }

    func stagedDragURL(for entry: ArchiveEntry, archive: ArchiveContents) -> URL? {
        let directory = sendStagingRoot.appendingPathComponent(
            dragStagingKey(for: entry, archive: archive),
            isDirectory: true
        )
        if let contents = try? fileManager.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        ), let existing = contents.first {
            touchCacheFile(existing)
            touchCacheFile(directory)
            markDragStagingActive(directory)
            return existing
        }

        guard !(isIndexing && !isArchiveFullyIndexed) else {
            presentDragPreparationFailure(
                title: "文件正在准备",
                message: "请等压缩包内容加载完成后再拖动文件。"
            )
            return nil
        }
        guard !archive.isEncrypted || sessionPassword != nil else {
            presentEncryptedUnlockPrompt(message: "拖动前需要先输入密码解锁压缩包，解锁后请重新拖动文件。")
            return nil
        }
        cleanupSendStagingIfNeeded()

        let tempDirectory = pendingDragStagingRoot.appendingPathComponent(
            UUID().uuidString,
            isDirectory: true
        )
        do {
            try fileManager.createDirectory(at: tempDirectory, withIntermediateDirectories: true)
        } catch {
            OneZipDiagnostics.log("drag", "staging dir failed error=\(error.localizedDescription)")
            presentDragPreparationFailure(
                title: "无法准备拖拽文件",
                message: "无法创建临时暂存目录：\(error.localizedDescription)"
            )
            return nil
        }
        defer { try? fileManager.removeItem(at: tempDirectory) }

        activeDragPreparations += 1
        defer { activeDragPreparations = max(0, activeDragPreparations - 1) }
        OneZipDiagnostics.log("drag", "staging start")
        let request = ExtractionRequest(
            archiveURL: archive.url,
            destinationURL: tempDirectory,
            selectedPaths: [entry.path],
            legacyEncoding: archive.legacyEncoding,
            password: sessionPassword
        )
        if let error = ArchiveDragStagingExtractor.extract(request) {
            OneZipDiagnostics.log("drag", "staging failed error=\(error.localizedDescription)")
            reportDragPreparationFailure(error)
            return nil
        }
        guard let source = findExtractedItem(for: entry, in: tempDirectory) else {
            OneZipDiagnostics.log("drag", "staging missing item")
            presentDragPreparationFailure(
                title: "无法准备拖拽文件",
                message: "解压后没有找到要拖动的项目。"
            )
            return nil
        }
        do {
            if fileManager.fileExists(atPath: directory.path) {
                try fileManager.removeItem(at: directory)
            }
            try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
            let destination = directory.appendingPathComponent(source.lastPathComponent)
            try fileManager.moveItem(at: source, to: destination)
            touchCacheFile(destination)
            touchCacheFile(directory)
            markDragStagingActive(directory)
            OneZipDiagnostics.log("drag", "staging finish")
            return destination
        } catch {
            OneZipDiagnostics.log("drag", "staging move failed error=\(error.localizedDescription)")
            presentDragPreparationFailure(
                title: "无法准备拖拽文件",
                message: "无法写入临时暂存目录：\(error.localizedDescription)"
            )
            return nil
        }
    }

    private func presentDragPreparationFailure(title: String, message: String) {
        guard alert == nil else { return }
        alert = AppAlert(title: title, message: message)
    }

    private func reportDragPreparationFailure(_ error: Error) {
        if let archiveError = error as? ArchiveError {
            switch archiveError {
            case .cancelled:
                return
            case .passwordRequired:
                presentDragPreparationFailure(
                    title: "需要密码",
                    message: "请先输入压缩包密码解锁后再拖动文件。"
                )
            case .wrongPassword:
                presentDragPreparationFailure(
                    title: "密码错误",
                    message: "请重新输入压缩包密码后再拖动文件。"
                )
            default:
                presentDragPreparationFailure(
                    title: "无法准备拖拽文件",
                    message: archiveError.localizedDescription
                )
            }
        } else {
            presentDragPreparationFailure(
                title: "无法准备拖拽文件",
                message: error.localizedDescription
            )
        }
    }

    func cleanupSendStagingIfNeeded() {
        guard let directories = try? fileManager.contentsOfDirectory(
            at: sendStagingRoot,
            includingPropertiesForKeys: [.isDirectoryKey, .contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else { return }
        let now = Date()
        var records: [(url: URL, path: String, date: Date, size: Int64)] = []
        for directory in directories {
            guard (try? directory.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true else {
                continue
            }
            let path = directory.standardizedFileURL.path
            let isActive = Self.activeDragStagingPathsAll.contains(path)
            let date = (try? directory.resourceValues(forKeys: [.contentModificationDateKey]))?
                .contentModificationDate ?? .distantPast
            if !isActive, now.timeIntervalSince(date) > sendStagingTTL {
                try? fileManager.removeItem(at: directory)
                continue
            }
            let size = cacheFiles(in: directory).reduce(Int64(0)) {
                $0 + cacheFileSize($1)
            }
            records.append((directory, path, date, size))
        }
        var total = records.reduce(Int64(0)) { $0 + $1.size }
        guard total > sendStagingLimit else { return }
        let candidates = records.filter { record in
            !Self.activeDragStagingPathsAll.contains(record.path)
                && now.timeIntervalSince(record.date) >= sendStagingLRUGrace
        }.sorted { $0.date < $1.date }
        for record in candidates where total > sendStagingLimit {
            try? fileManager.removeItem(at: record.url)
            total -= record.size
        }
    }

    func writeDraggedEntry(
        _ entry: ArchiveEntry,
        from archive: ArchiveContents,
        to destination: URL
    ) async throws {
        await dragLimiter.acquire()
        activeDragPreparations += 1
        OneZipDiagnostics.log("drag", "start")
        do {
            let directory = try await extractToCachePromptingIfNeeded(
                entry: entry,
                archive: archive,
                purpose: "DragPromise"
            )
            guard let source = findExtractedItem(for: entry, in: directory) else {
                try? fileManager.removeItem(at: directory)
                throw ArchiveError.failed("无法准备拖拽文件。")
            }
            if fileManager.fileExists(atPath: destination.path) {
                try fileManager.removeItem(at: destination)
            }
            try fileManager.copyItem(at: source, to: destination)
            try? fileManager.removeItem(at: directory)
            activeDragPreparations = max(0, activeDragPreparations - 1)
            await dragLimiter.release()
            OneZipDiagnostics.log("drag", "finish")
        } catch {
            activeDragPreparations = max(0, activeDragPreparations - 1)
            await dragLimiter.release()
            OneZipDiagnostics.log("drag", "failed error=\(error.localizedDescription)")
            reportDragPreparationFailure(error)
            throw error
        }
    }

    func cancelPendingDragPreparations() {
        for name in ["Drag", "DragPromise"] {
            try? fileManager.removeItem(
                at: cacheRoot.appendingPathComponent(name, isDirectory: true)
            )
        }
        clearDragStagingActivePaths()
        activeDragPreparations = 0
        OneZipDiagnostics.log("drag", "cancelled")
    }

    private func arrivalAnimationKey(archivePath: String, directoryPath: String) -> String {
        archivePath + "\u{0}" + directoryPath
    }

    private func queueArrivalAnimation(
        archivePath: String,
        destinationPath: String,
        paths: [String]
    ) {
        guard !paths.isEmpty else { return }
        pendingArrivalAnimationPaths[
            arrivalAnimationKey(archivePath: archivePath, directoryPath: destinationPath),
            default: []
        ].formUnion(paths)
        objectWillChange.send()
    }

    func takePendingArrivalAnimationPaths(
        archivePath: String,
        directoryPath: String
    ) -> Set<String> {
        pendingArrivalAnimationPaths.removeValue(
            forKey: arrivalAnimationKey(archivePath: archivePath, directoryPath: directoryPath)
        ) ?? []
    }

    func beginInternalDrag(
        archive: ArchiveContents,
        paths: [String]
    ) {
        guard !(isIndexing && !isArchiveFullyIndexed) else {
            activeInternalDrag = nil
            return
        }
        activeInternalDrag = ArchiveDragPayload(
            archivePath: archive.url.standardizedFileURL.path,
            entryPaths: Array(Set(paths)).sorted()
        )
        OneZipDiagnostics.log(
            "drag",
            "beginInternal entries=\(activeInternalDrag?.entryPaths.count ?? 0)"
        )
    }

    func endInternalDrag() {
        activeInternalDrag = nil
        clearDragStagingActivePaths()
        OneZipDiagnostics.log("drag", "endInternal")
    }

    func copyPath(_ entry: ArchiveEntry) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(entry.path, forType: .string)
    }

    func copyResolvedPath(for entry: ArchiveEntry) {
        guard let archive else { return }
        Task {
            do {
                let directory = try await extractToCachePromptingIfNeeded(
                    entry: entry,
                    archive: archive,
                    purpose: "Path"
                )
                guard let url = findExtractedItem(for: entry, in: directory) else {
                    throw ArchiveError.fileNotFound
                }
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(url.path, forType: .string)
            } catch {
                present(error: error)
            }
        }
    }

    func hoverPreview(for entry: ArchiveEntry) async -> HoverPreviewData? {
        guard !entry.isDirectory, let archive else { return nil }
        let kind = PreviewSettings.kind(for: entry.fileExtension)
        let indexing = archive.entries.count > PreviewSettings.quickLookLimit
        if entry.isEncrypted && archive.isEncrypted && sessionPassword == nil {
            return HoverPreviewData(
                title: entry.displayName,
                path: entry.displayPath,
                message: "加密文件需要先输入密码解锁（按空格预览或点击预览按钮），解锁后才能悬浮预览。",
                isEncryptedPreview: true,
                isIndexing: indexing
            )
        }
        if kind == .unsupported {
            return HoverPreviewData(
                title: entry.displayName,
                path: entry.displayPath,
                message: "此文件暂不支持悬浮预览。",
                isIndexing: indexing
            )
        }
        let maxBytes = PreviewSettings.limitBytes(for: kind)
        if entry.size > maxBytes {
            return HoverPreviewData(
                title: entry.displayName,
                path: entry.displayPath,
                message: "文件超过预览上限（\(PreviewSettings.limitTitle(for: kind))），未生成预览。",
                isIndexing: indexing
            )
        }
        if let cached = hoverPreviewCache[entry.path] {
            return cached
        }
        do {
            guard let fileURL = try await preparePreviewFile(
                entry: entry,
                archive: archive,
                allowPasswordPrompt: false
            ) else {
                return HoverPreviewData(
                    title: entry.displayName,
                    path: entry.displayPath,
                    message: "无法准备预览文件。",
                    isIndexing: indexing
                )
            }

            var image: NSImage?
            var text: String?
            var mediaURL: URL?
            var mediaKind: PreviewMediaKind?
            var message: String?

            switch kind {
            case .image:
                image = NSImage(contentsOf: fileURL)
                if image == nil {
                    image = try? await generateThumbnail(for: fileURL)
                }
                if image == nil { message = "图片无法解码，暂时不能预览。" }
            case .video:
                mediaURL = fileURL
                mediaKind = .video
                image = try? await generateThumbnail(for: fileURL)
            case .audio:
                mediaURL = fileURL
                mediaKind = .audio
                image = try? await generateThumbnail(for: fileURL)
            case .text:
                if let handle = try? FileHandle(forReadingFrom: fileURL) {
                    let data = (try? handle.read(upToCount: 262_144)) ?? Data()
                    try? handle.close()
                    text = String(decoding: data, as: UTF8.self)
                } else {
                    message = "无法读取文本内容。"
                }
            case .document:
                if entry.fileExtension.lowercased() == "pdf" {
                    if let rendered = Self.renderPDFFirstPage(fileURL) ?? NSImage(contentsOf: fileURL) {
                        image = rendered
                    } else {
                        image = try? await generateThumbnail(for: fileURL)
                    }
                } else {
                    image = try? await generateThumbnail(for: fileURL)
                }
                if image == nil { message = "此文档格式暂不支持悬浮预览。" }
            case .unsupported:
                message = "此文件暂不支持悬浮预览。"
            }

            let data = HoverPreviewData(
                title: entry.displayName,
                path: entry.displayPath,
                image: image,
                text: text,
                mediaURL: mediaURL,
                mediaKind: mediaKind,
                message: message,
                isReadOnlyPreview: true,
                isEncryptedPreview: entry.isEncrypted,
                isIndexing: indexing
            )
            if hoverPreviewCache.count >= 60 {
                hoverPreviewCache.removeAll(keepingCapacity: true)
            }
            hoverPreviewCache[entry.path] = data
            return data
        } catch ArchiveError.cancelled {
            return nil
        } catch {
            return HoverPreviewData(
                title: entry.displayName,
                path: entry.displayPath,
                message: "无法生成预览：\(error.localizedDescription)",
                isEncryptedPreview: entry.isEncrypted,
                isIndexing: indexing
            )
        }
    }

    func imageThumbnail(for entry: ArchiveEntry) async -> NSImage? {
        guard entry.isImage, !entry.isDirectory, entry.size <= Int64(PreviewSettings.imageLimitMB) * 1024 * 1024,
              let archive else {
            return nil
        }
        let key = thumbnailCacheKey(for: entry, archive: archive)
        if let cached = thumbnailMemoryCache.object(forKey: key as NSString) {
            return cached
        }
        let diskURL = thumbnailDiskURL(for: key)
        if let task = thumbnailTasks[key] {
            return await task.value.image
        }

        let task = Task<ThumbnailResult, Never> { @MainActor [weak self] in
            guard let self else { return ThumbnailResult(image: nil) }
            // 缓存图从磁盘读取/解码放到后台，避免滚动时卡住主线程。
            let cached = await Task.detached(priority: .userInitiated) { () -> ThumbnailResult in
                guard let image = NSImage(contentsOf: diskURL) else {
                    return ThumbnailResult(image: nil)
                }
                return ThumbnailResult(image: image)
            }.value
            if let image = cached.image {
                self.touchCacheFile(diskURL)
                self.thumbnailMemoryCache.setObject(
                    image,
                    forKey: key as NSString,
                    cost: Int(image.size.width * image.size.height * 4)
                )
                return ThumbnailResult(image: image)
            }
            return ThumbnailResult(
                image: await self.loadImageThumbnail(
                    entry: entry,
                    archive: archive,
                    key: key
                )
            )
        }
        thumbnailTasks[key] = task
        let image = await task.value.image
        thumbnailTasks[key] = nil
        return image
    }

    func inspectorMetadata(for entry: ArchiveEntry) async -> EntryInspectorMetadata {
        if entry.isDirectory {
            let entries = archive?.entries ?? []
            return await EntryMetadataReader.folderMetadata(entry: entry, entries: entries)
        }
        guard let url = await prepareInspectorFileURL(for: entry) else {
            return EntryMetadataReader.emptyMetadata()
        }
        return await EntryMetadataReader.read(entry: entry, fileURL: url)
    }

    private func prepareInspectorFileURL(for entry: ArchiveEntry) async -> URL? {
        if let source = draftEntrySources[entry.path] {
            return source
        }
        guard let archive, !entry.isDirectory else { return nil }
        return try? await preparePreviewFile(
            entry: entry,
            archive: archive,
            allowPasswordPrompt: false
        )
    }

    // MARK: - I7 待创建压缩包草稿

    func beginNewDraftArchive() {
        if archive == nil, !isDraftArchive {
            beginDraftArchive()
        } else {
            ArchiveWindowManager.shared.openDraftWindow()
        }
    }

    func beginDraftArchive(with urls: [URL] = []) {
        guard !isBusy else {
            alert = AppAlert(title: "当前操作尚未完成", message: "请等待当前操作结束或先取消，再新建待创建压缩包。")
            return
        }
        cleanupDraftStaging()
        draftEntrySources = [:]
        archiveClipboard = nil
        draftUndoStack.removeAll()
        draftRedoStack.removeAll()
        isDraftArchive = true
        archiveHistory = []
        expandedFolders = []
        suppressDirectoryPersistence = true
        currentPath = ""
        suppressDirectoryPersistence = false
        pathBackStack = []
        pathForwardStack = []
        selection = []
        searchText = ""
        sessionPassword = nil
        hoverPreviewCache = [:]
        previewFileCache = [:]
        draftSources = normalizedDraftSources(urls)
        rebuildDraftArchive()
        showMainWindow()
    }

    private func normalizedDraftSources(_ urls: [URL]) -> [URL] {
        var seen: Set<String> = []
        var result: [URL] = []
        for url in urls {
            let normalized = url.standardizedFileURL
            guard fileManager.fileExists(atPath: normalized.path),
                  seen.insert(normalized.path).inserted else { continue }
            result.append(normalized)
        }
        return result
    }

    private func draftPlaceholderURL() -> URL {
        if let archive, archive.formatName == "ZIP（待创建）" {
            return archive.url
        }
        return fileManager.temporaryDirectory
            .appendingPathComponent("OneZip-Pending-\(UUID().uuidString).zip")
    }

    private func draftEntryCopy(_ entry: ArchiveEntry, path: String) -> ArchiveEntry {
        ArchiveEntry(
            path: path,
            isDirectory: entry.isDirectory,
            size: entry.size,
            hasKnownSize: entry.hasKnownSize,
            modified: entry.modified,
            isEncrypted: entry.isEncrypted,
            isSymbolicLink: entry.isSymbolicLink,
            linkTarget: entry.linkTarget,
            packedSize: entry.packedSize
        )
    }

    private func draftEntries(
        for source: URL,
        rootName: String,
        mapping: inout [String: URL]
    ) -> [ArchiveEntry] {
        var result: [ArchiveEntry] = []
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .fileSizeKey, .contentModificationDateKey]
        let values = try? source.resourceValues(forKeys: keys)
        let isDirectory = values?.isDirectory ?? false
        if !isDirectory {
            mapping[rootName] = source
            result.append(ArchiveEntry(
                path: rootName,
                isDirectory: false,
                size: Int64(values?.fileSize ?? 0),
                hasKnownSize: values?.fileSize != nil,
                modified: values?.contentModificationDate,
                isEncrypted: false
            ))
            return result
        }
        result.append(ArchiveEntry(
            path: rootName,
            isDirectory: true,
            size: 0,
            modified: values?.contentModificationDate,
            isEncrypted: false
        ))
        if let enumerator = fileManager.enumerator(at: source, includingPropertiesForKeys: Array(keys), options: []) {
            for case let child as URL in enumerator {
                let relative = child.path.replacingOccurrences(of: source.path + "/", with: "")
                guard !relative.isEmpty else { continue }
                let childValues = try? child.resourceValues(forKeys: keys)
                let childIsDirectory = childValues?.isDirectory ?? false
                let path = rootName + "/" + relative
                if !childIsDirectory { mapping[path] = child }
                result.append(ArchiveEntry(
                    path: path,
                    isDirectory: childIsDirectory,
                    size: Int64(childValues?.fileSize ?? 0),
                    hasKnownSize: !childIsDirectory && childValues?.fileSize != nil,
                    modified: childValues?.contentModificationDate,
                    isEncrypted: false
                ))
            }
        }
        return result
    }

    private func pushDraftUndoSnapshot() {
        guard isDraftArchive, let archive else { return }
        draftUndoStack.append(
            DraftEditSnapshot(
                entries: archive.entries,
                sources: draftEntrySources,
                selection: selection,
                currentPath: currentPath
            )
        )
        if draftUndoStack.count > 50 {
            draftUndoStack.removeFirst()
        }
        draftRedoStack.removeAll()
    }

    private func publishDraftEntries(_ entries: [ArchiveEntry], selecting paths: [String] = []) {
        let sorted = entries.sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
        pendingCreatePaths = Set(sorted.map(\.id))
        archive = ArchiveContents(
            url: draftPlaceholderURL(),
            entries: sorted,
            formatName: "ZIP（待创建）"
        )
        selection = Set(paths)
    }

    private func rebuildDraftArchive() {
        var mapping: [String: URL] = [:]
        var entries: [ArchiveEntry] = []
        for source in draftSources {
            entries += draftEntries(for: source, rootName: source.lastPathComponent, mapping: &mapping)
        }
        draftEntrySources = mapping
        publishDraftEntries(entries)
    }

    private func cleanupDraftStaging() {
        if let draftStagingDirectory {
            try? fileManager.removeItem(at: draftStagingDirectory)
        }
        draftStagingDirectory = nil
    }

    private func materializeDraftEntries() throws -> [URL] {
        cleanupDraftStaging()
        guard let archive, !archive.entries.isEmpty else {
            throw ArchiveError.failed(L("请先把文件或文件夹拖入窗口，或点击“添加文件到草稿…”，再保存待创建压缩包。"))
        }
        let root = fileManager.temporaryDirectory
            .appendingPathComponent("OneZip-Draft-\(UUID().uuidString)", isDirectory: true)
        do {
            try fileManager.createDirectory(at: root, withIntermediateDirectories: true)
            for entry in archive.entries where entry.isDirectory {
                try fileManager.createDirectory(
                    at: root.appendingPathComponent(entry.path),
                    withIntermediateDirectories: true
                )
            }
            for entry in archive.entries where !entry.isDirectory {
                guard let source = draftEntrySources[entry.path],
                      fileManager.fileExists(atPath: source.path) else {
                    throw ArchiveError.failed(
                        LF("草稿中的“%@”原文件已不在磁盘上，请重新添加。", entry.path)
                    )
                }
                let destination = root.appendingPathComponent(entry.path)
                try fileManager.createDirectory(
                    at: destination.deletingLastPathComponent(),
                    withIntermediateDirectories: true
                )
                if fileManager.fileExists(atPath: destination.path) {
                    try fileManager.removeItem(at: destination)
                }
                do {
                    try fileManager.linkItem(at: source, to: destination)
                } catch {
                    try fileManager.copyItem(at: source, to: destination)
                }
            }
            let children = try fileManager.contentsOfDirectory(
                at: root,
                includingPropertiesForKeys: nil,
                options: []
            )
            guard !children.isEmpty else {
                throw ArchiveError.failed(L("请先把文件或文件夹拖入窗口，或点击“添加文件到草稿…”，再保存待创建压缩包。"))
            }
            draftStagingDirectory = root
            return children.sorted {
                $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending
            }
        } catch {
            try? fileManager.removeItem(at: root)
            throw error
        }
    }

    func addFilesToDraft() {
        guard isDraftArchive else { return }
        let panel = NSOpenPanel()
        panel.title = "添加文件到待创建压缩包"
        panel.prompt = "添加"
        panel.allowsMultipleSelection = true
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        guard panel.runModal() == .OK else { return }
        appendDraftSources(panel.urls)
    }

    func appendDraftSources(_ urls: [URL]) {
        guard isDraftArchive else { return }
        let activeFileSources = Set(draftEntrySources.values.map { $0.standardizedFileURL.path })
        let activeRootNames = Set((archive?.entries ?? []).filter { $0.parentPath.isEmpty }.map(\.name))
        let additions = normalizedDraftSources(urls).filter { url in
            var isDirectory: ObjCBool = false
            guard fileManager.fileExists(atPath: url.path, isDirectory: &isDirectory) else { return false }
            if isDirectory.boolValue {
                return !activeRootNames.contains(url.lastPathComponent)
            }
            return !activeFileSources.contains(url.path)
        }
        guard !additions.isEmpty else { return }
        pushDraftUndoSnapshot()
        draftSources.append(contentsOf: additions)
        var entries = archive?.entries ?? []
        var reserved = Set(entries.filter { $0.parentPath.isEmpty }.map(\.name))
        var mapping = draftEntrySources
        var addedRoots: [String] = []
        for source in additions {
            let rootName = uniqueArchiveName(for: source.lastPathComponent, reserved: &reserved)
            addedRoots.append(rootName)
            entries += draftEntries(for: source, rootName: rootName, mapping: &mapping)
        }
        draftEntrySources = mapping
        publishDraftEntries(entries, selecting: addedRoots)
    }

    func saveDraftArchive() {
        guard isDraftArchive else { return }
        do {
            let stagedSources = try materializeDraftEntries()
            packagingDraft = PackagingDraft(sources: stagedSources)
            showMainWindow()
        } catch {
            alert = AppAlert(title: "无法保存待创建压缩包", message: error.localizedDescription)
        }
    }

    func beginPackaging(
        with sources: [URL]? = nil,
        preferPerItem: Bool = false,
        presetID: UUID? = nil,
        promptPresetSelection: Bool = false
    ) {
        if let sources, !sources.isEmpty {
            packagingDraft = PackagingDraft(
                sources: sources,
                preferPerItem: preferPerItem,
                presetID: presetID,
                promptPresetSelection: promptPresetSelection
            )
            showMainWindow()
            return
        }
        let panel = NSOpenPanel()
        panel.title = preferPerItem ? "选择要分别压缩的项目" : "选择要压缩的文件"
        panel.prompt = "添加"
        panel.allowsMultipleSelection = true
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        guard panel.runModal() == .OK else { return }
        packagingDraft = PackagingDraft(sources: panel.urls, preferPerItem: preferPerItem)
        showMainWindow()
    }

    /// 访达右键/服务菜单使用预设时直接开始压缩，不再弹出创建面板。
    /// 预设缺少固定密码或密码本中找不到密码时，才弹出密码输入框；取消则不创建。
    func createArchiveFromPreset(sources: [URL], preset: PackagingPreset, presetName: String? = nil) {
        guard !sources.isEmpty else { return }
        var finalSettings = preset.settings
        finalSettings.normalize()
        let presetStore = PackagingPresetStore.shared
        let password: String?
        switch finalSettings.passwordSource {
        case .none:
            password = nil
        case .fixed:
            let stored = PresetSecretStore.password(for: preset.id)
            if !stored.isEmpty {
                password = stored
            } else {
                password = PasswordPrompt.request(
                    title: "请输入固定密码",
                    message: LF("预设“%@”没有保存固定密码，或需要重新输入。", preset.name),
                    preferredName: sources.count == 1 ? sources[0].lastPathComponent : "新建压缩包",
                    requireConfirmation: false
                )
            }
        case .passwordBook:
            if let saved = PackagingPasswordBookStore.shared.password(named: finalSettings.passwordBookName) {
                password = saved
            } else {
                password = PasswordPrompt.request(
                    title: "请输入压缩包密码",
                    message: LF("密码本中没有找到“%@”，请输入密码。", finalSettings.passwordBookName),
                    preferredName: sources.count == 1 ? sources[0].lastPathComponent : "新建压缩包",
                    requireConfirmation: true
                )
            }
        case .ask:
            password = PasswordPrompt.request(
                title: "请输入压缩包密码",
                message: "密码仅用于本次创建的压缩包。",
                preferredName: sources.count == 1 ? sources[0].lastPathComponent : "新建压缩包",
                requireConfirmation: true
            )
        }
        if finalSettings.passwordSource != .none, password == nil {
            return
        }
        if finalSettings.format == .zip,
           (password ?? "").unicodeScalars.contains(where: { !$0.isASCII }) {
            alert = AppAlert(
                title: "ZIP 密码不支持中文或非 ASCII 字符",
                message: "请改用英文、数字或英文符号，或把预设格式切换为 7Z。"
            )
            return
        }
        let excludePatterns = presetStore.wildcardPatterns() + finalSettings.excludePatterns
        let resolvedPresetName = presetName ?? preset.name
        if finalSettings.packagingMode == .perItem {
            createArchivesPerItem(
                sources: sources,
                settings: finalSettings,
                password: password,
                excludePatterns: excludePatterns,
                windowsNameActions: [:],
                presetName: resolvedPresetName
            )
            return
        }
        let destination = PackagingSheet.computeOutputURL(
            sources: sources,
            settings: finalSettings,
            presetName: resolvedPresetName
        )
        let splitSize = finalSettings.resolvedSplitVolumeSize(sources: sources)
        createArchive(
            sources: sources,
            destination: destination,
            settings: finalSettings,
            password: password,
            splitVolumeSize: splitSize,
            excludePatterns: excludePatterns,
            windowsNameActions: [:],
            comment: finalSettings.comment.trimmingCharacters(in: .whitespacesAndNewlines),
            presetName: resolvedPresetName,
            sourceHandling: finalSettings.sourceHandling
        )
    }

    func addFilesToCurrentArchive(to targetPath: String? = nil) {
        if isDraftArchive {
            addFilesToDraft()
            return
        }
        guard archive != nil, canEditCurrentArchive else { return }
        let panel = NSOpenPanel()
        panel.title = "添加文件到压缩包"
        panel.prompt = "添加"
        panel.allowsMultipleSelection = true
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        guard panel.runModal() == .OK else { return }
        handleExternalDrop(panel.urls, to: targetPath)
    }

    private func addDraftFolder(path: String, recordUndo: Bool = true) -> Bool {
        guard let archive else { return false }
        if archive.entries.contains(where: { $0.path == path || $0.path.hasPrefix(path + "/") }) {
            alert = AppAlert(
                title: "文件夹已存在",
                message: "当前目录中已经有“\((path as NSString).lastPathComponent)”。"
            )
            return false
        }
        if recordUndo { pushDraftUndoSnapshot() }
        let entry = ArchiveEntry(
            path: path,
            isDirectory: true,
            size: 0,
            modified: Date(),
            isEncrypted: false
        )
        publishDraftEntries(archive.entries + [entry], selecting: [path])
        return true
    }

    private func deleteDraftPaths(_ paths: [String]) {
        guard let archive else { return }
        let doomed = Array(Set(paths))
        let remaining = archive.entries.filter { entry in
            !doomed.contains { entry.path == $0 || entry.path.hasPrefix($0 + "/") }
        }
        pushDraftUndoSnapshot()
        let remainingIDs = Set(remaining.map(\.id))
        draftEntrySources = draftEntrySources.filter { remainingIDs.contains($0.key) }
        if let hit = doomed.first(where: { currentPath == $0 || currentPath.hasPrefix($0 + "/") }) {
            currentPath = (hit as NSString).deletingLastPathComponent
        }
        publishDraftEntries(remaining)
    }

    private func renameDraftPath(from oldPath: String, to newPath: String) -> Bool {
        guard let archive else { return false }
        if archive.entries.contains(where: { $0.path == newPath || $0.path.hasPrefix(newPath + "/") }) {
            alert = AppAlert(
                title: "目标已存在",
                message: "当前目录中已经有“\((newPath as NSString).lastPathComponent)”。"
            )
            return false
        }
        pushDraftUndoSnapshot()
        var mapping = draftEntrySources
        var updated: [ArchiveEntry] = []
        for entry in archive.entries {
            if entry.path == oldPath || entry.path.hasPrefix(oldPath + "/") {
                let suffix = String(entry.path.dropFirst(oldPath.count))
                let target = newPath + suffix
                updated.append(draftEntryCopy(entry, path: target))
                if let source = mapping.removeValue(forKey: entry.path) {
                    mapping[target] = source
                }
            } else {
                updated.append(entry)
            }
        }
        draftEntrySources = mapping
        if currentPath == oldPath || currentPath.hasPrefix(oldPath + "/") {
            currentPath = newPath + String(currentPath.dropFirst(oldPath.count))
        }
        publishDraftEntries(updated, selecting: [newPath])
        return true
    }

    private func draftTransferEntries(
        paths: [String],
        destinationPath: String,
        names: [String],
        copy: Bool,
        recordUndo: Bool = true
    ) -> [String]? {
        guard let archive else { return nil }
        let roots = topLevelPaths(paths)
        guard roots.count == names.count else { return nil }
        for root in roots where root == destinationPath || destinationPath.hasPrefix(root + "/") {
            alert = AppAlert(
                title: "无法移动项目",
                message: "不能把文件夹移动到自身内部。"
            )
            return nil
        }
        let targetRoots = zip(roots, names).map { root, name in
            destinationPath.isEmpty ? name : destinationPath + "/" + name
        }
        if recordUndo { pushDraftUndoSnapshot() }
        var additions: [ArchiveEntry] = []
        var additionSources: [String: URL] = [:]
        for (root, targetRoot) in zip(roots, targetRoots) {
            let group = archive.entries.filter { $0.path == root || $0.path.hasPrefix(root + "/") }
            for entry in group {
                let suffix = String(entry.path.dropFirst(root.count))
                let target = targetRoot + suffix
                additions.append(draftEntryCopy(entry, path: target))
                if let source = draftEntrySources[entry.path] {
                    additionSources[target] = source
                }
            }
        }
        let kept = archive.entries.filter { entry in
            let isTarget = targetRoots.contains { entry.path == $0 || entry.path.hasPrefix($0 + "/") }
            let isSource = !copy && roots.contains { entry.path == $0 || entry.path.hasPrefix($0 + "/") }
            return !isTarget && !isSource
        }
        let keptIDs = Set(kept.map(\.id))
        var mapping = draftEntrySources.filter { keptIDs.contains($0.key) }
        for (path, source) in additionSources {
            mapping[path] = source
        }
        draftEntrySources = mapping
        publishDraftEntries(kept + additions, selecting: targetRoots)
        return targetRoots
    }

    func createFolder(in targetPath: String? = nil) {
        guard let archive, canEditCurrentArchive, !isBusy else { return }
        let destinationPath = targetPath ?? currentPath
        let anchor = inlineAnchor(for: .newFolder)
        InlineRenameController.shared.begin(
            initialText: "新建文件夹",
            anchor: anchor,
            skipUnchanged: false,
            validate: { [weak self] name in
                self?.inlineNewFolderError(name: name, in: destinationPath)
            },
            onCommit: { [weak self] name in
                self?.createFolder(named: name, in: destinationPath)
            }
        )
    }

    private func inlineNewFolderError(name: String, in destinationPath: String) -> String? {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "名称不能为空" }
        guard isValidEntryName(trimmed) else { return "名称不能包含 /、\\ 或控制字符" }
        let path = destinationPath.isEmpty ? trimmed : destinationPath + "/" + trimmed
        guard ArchivePathValidator.isSafe(path) else { return "名称包含不安全的路径" }
        if let archive {
            let key = ArchivePathValidator.collisionKey(path)
            if archive.entries.contains(where: {
                let candidate = ArchivePathValidator.collisionKey($0.path)
                return candidate == key || candidate.hasPrefix(key + "/")
            }) {
                return "当前目录中已有同名项目"
            }
        }
        return nil
    }

    func createFolder(named input: String, in targetPath: String? = nil) {
        guard let archive, canEditCurrentArchive, !isBusy else { return }
        let destinationPath = targetPath ?? currentPath
        let name = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard isValidEntryName(name) else {
            alert = AppAlert(
                title: "名称无效",
                message: "名称不能为空，也不能包含路径分隔符或控制字符。"
            )
            return
        }
        let path = destinationPath.isEmpty ? name : destinationPath + "/" + name
        if isDraftArchive {
            _ = addDraftFolder(path: path)
            return
        }
        let key = ArchivePathValidator.collisionKey(path)
        if archive.entries.contains(where: {
            let candidate = ArchivePathValidator.collisionKey($0.path)
            return candidate == key || candidate.hasPrefix(key + "/")
        }) {
            alert = AppAlert(
                title: "文件夹已存在",
                message: "当前目录中已经有“\(name)”。"
            )
            return
        }
        beginArchiveEdit(
            archive: archive,
            title: "正在新建文件夹",
            selectionAfterEdit: [path]
        ) { temporaryArchive, password in
            try await self.engine.createDirectory(
                in: temporaryArchive,
                path: path,
                password: password
            )
        }
    }

    func createFolderFromSelection() {
        guard let archive, canEditCurrentArchive, !isBusy, !selectedEntries.isEmpty else { return }
        guard let input = TextInputPrompt.request(
            title: "用所选项目新建文件夹",
            message: "所选 \(selectedEntries.count) 个项目将移入新文件夹。",
            initialValue: "新建文件夹"
        ) else { return }
        let name = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard isValidEntryName(name) else {
            alert = AppAlert(title: "名称无效", message: "名称不能为空，也不能包含路径分隔符或控制字符。")
            return
        }
        let folderPath = currentPath.isEmpty ? name : currentPath + "/" + name
        if archive.entries.contains(where: { $0.path == folderPath }) {
            alert = AppAlert(title: "文件夹已存在", message: "当前目录中已经有“\(name)”。")
            return
        }
        let roots = topLevelPaths(selectedEntries.map(\.path))
        if isDraftArchive {
            pushDraftUndoSnapshot()
            guard addDraftFolder(path: folderPath, recordUndo: false) else { return }
            let rootNames = roots.map { ($0 as NSString).lastPathComponent }
            _ = draftTransferEntries(
                paths: roots,
                destinationPath: folderPath,
                names: rootNames,
                copy: false,
                recordUndo: false
            )
            selection = [folderPath]
            return
        }
        let moving = roots.compactMap { path in archive.entries.first { $0.path == path } }
        if moving.count == roots.count, let first = moving.first {
            // 如果所选项目已在新建文件夹内的重名场景，交给冲突策略
            _ = first
        }
        beginArchiveEdit(
            archive: archive,
            title: "正在新建文件夹并移动项目",
            selectionAfterEdit: [folderPath]
        ) { temporaryArchive, password in
            try await self.engine.createDirectory(in: temporaryArchive, path: folderPath, password: password)
            if !roots.isEmpty {
                try await self.engine.moveEntries(
                    in: temporaryArchive,
                    paths: roots,
                    destinationPath: folderPath,
                    destinationNames: roots.compactMap { path in archive.entries.first { $0.path == path }?.name },
                    password: password
                )
            }
        }
    }

    func renameCurrentArchive() {
        guard let archive, !isBusy else { return }
        guard let input = TextInputPrompt.request(
            title: "重命名压缩包",
            message: "输入新的压缩包文件名（含扩展名）。",
            initialValue: archive.url.lastPathComponent
        ) else { return }
        let newName = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !newName.isEmpty, !newName.contains("/"), !newName.contains("\\") else {
            alert = AppAlert(title: "名称无效", message: "文件名不能为空，也不能包含路径分隔符。")
            return
        }
        let oldExt = archive.url.pathExtension.lowercased()
        let newExt = (newName as NSString).pathExtension.lowercased()
        guard !newExt.isEmpty, ArchiveFormat.archiveExtensions.contains(newExt) else {
            alert = AppAlert(title: "扩展名无效", message: "新文件名需要保留或改为受支持的压缩包扩展名。")
            return
        }
        if oldExt != newExt && !["zip", "zipx", "7z", "tar", "jar", "war"].contains(oldExt) {
            alert = AppAlert(title: "暂不支持直接改格式", message: "只有可编辑的 ZIP/7Z/TAR/JAR/WAR 可以改为其他扩展名；其他格式改名不会转换内容。")
            return
        }
        let destination = archive.url.deletingLastPathComponent().appendingPathComponent(newName)
        guard destination.standardizedFileURL != archive.url.standardizedFileURL else { return }
        guard !fileManager.fileExists(atPath: destination.path) else {
            alert = AppAlert(title: "目标已存在", message: "同一文件夹中已有“\(newName)”。")
            return
        }
        do {
            try fileManager.moveItem(at: archive.url, to: destination)
            if oldExt != newExt, let format = ArchiveFormat(rawValue: newExt) {
                _ = format
            }
            let updated = ArchiveContents(
                url: destination,
                entries: archive.entries,
                formatName: archive.formatName,
                legacyEncoding: archive.legacyEncoding,
                comment: archive.comment
            )
            self.archive = updated
            self.hoverPreviewCache = [:]
            self.previewFileCache = [:]
            OneZipDiagnostics.log("edit", "rename archive \(archive.url.lastPathComponent) -> \(newName)")
        } catch {
            alert = AppAlert(title: "重命名失败", message: error.localizedDescription)
        }
    }

    /// 移除 ZIP/7Z 压缩包密码：先安全暂存解压，再以无密码方式重建并原子替换。
    func removeArchivePassword() {
        guard let archive, !isBusy, archive.isEncrypted else { return }
        guard canEditCurrentArchive else {
            alert = AppAlert(
                title: "无法移除密码",
                message: archiveReadOnlyReason ?? "当前格式不支持重建或编辑。"
            )
            return
        }
        guard archive.url.pathExtension.lowercased() == "zip"
                || archive.url.pathExtension.lowercased() == "7z" else {
            alert = AppAlert(
                title: "暂不支持移除密码",
                message: "当前版本支持为 ZIP 和 7Z 压缩包移除密码；RAR 等格式需要其官方工具。"
            )
            return
        }
        let confirm = NSAlert()
        confirm.alertStyle = .warning
        confirm.messageText = "移除“\(archive.url.lastPathComponent)”的密码保护？"
        confirm.informativeText = "移除后压缩包内所有内容将不再受密码保护，任何能打开文件的人都能查看。此操作不能撤销。"
        confirm.addButton(withTitle: "移除密码")
        confirm.addButton(withTitle: "取消")
        guard confirm.runModal() == .alertFirstButtonReturn else { return }
        var password = sessionPassword
        if password == nil {
            password = PasswordPrompt.request(title: "需要当前密码", message: "请输入当前压缩包密码以重建无密码压缩包。")
        }
        guard let currentPassword = password else { return }
        let format: ArchiveFormat = archive.url.pathExtension.lowercased() == "zip" ? .zip : .sevenZip
        beginArchiveEdit(archive: archive, title: "正在移除压缩包密码") { temporaryArchive, _ in
            let fm = FileManager.default
            let staging = fm.temporaryDirectory
                .appendingPathComponent("OneZipRemovePassword-\(UUID().uuidString)", isDirectory: true)
            try fm.createDirectory(at: staging, withIntermediateDirectories: true)
            defer { try? fm.removeItem(at: staging) }
            try await self.engine.extract(
                ExtractionRequest(
                    archiveURL: archive.url,
                    destinationURL: staging,
                    legacyEncoding: archive.legacyEncoding,
                    password: currentPassword
                )
            )
            let children = try fm.contentsOfDirectory(
                at: staging,
                includingPropertiesForKeys: nil,
                options: [.skipsHiddenFiles]
            )
            guard !children.isEmpty || archive.entries.isEmpty else {
                throw ArchiveError.failed("暂存内容为空，已取消移除密码。")
            }
            if fm.fileExists(atPath: temporaryArchive.path) {
                try fm.removeItem(at: temporaryArchive)
            }
            try await self.engine.create(PackagingRequest(
                sources: children,
                destinationURL: temporaryArchive,
                format: format,
                password: nil,
                compressionLevel: .normal,
                filterAuxiliaryFiles: false,
                skipLowYieldCompression: true,
                reduceHighLevelMemory: true
            ))
        }
    }

    func deleteSelectedEntries() {
        deleteEntries(selectedEntries.map(\.path))
    }

    func deleteEntries(_ paths: [String], confirm: Bool = true) {
        guard let archive, !isBusy else { return }
        guard canEditCurrentArchive else {
            alert = AppAlert(
                title: "此压缩包为只读",
                message: archiveReadOnlyReason ?? "当前压缩包不能删除项目。"
            )
            return
        }
        let paths = Array(Set(paths)).sorted()
        guard !paths.isEmpty else { return }
        if confirm {
            let deletingEncrypted = archive.entries.contains { entry in
                entry.isEncrypted && paths.contains(where: { entry.path == $0 || entry.path.hasPrefix($0 + "/") })
            }
            let confirmation = NSAlert()
            confirmation.alertStyle = .warning
            confirmation.messageText = "删除压缩包中的 \(paths.count) 个项目？"
            var text = paths.count == 1
                ? "“\((paths[0] as NSString).lastPathComponent)”将从压缩包中删除。"
                : "所选项目将从压缩包中删除。"
            if deletingEncrypted {
                text += "\n\n注意：所选项目包含加密条目。删除后这些加密内容会被彻底移除；其他未删除项目的密码保护保持不变。此操作不会自动移除密码。"
            }
            if archive.isEncrypted {
                text += "\n\n这是加密压缩包，修改会使用当前已解锁密码重新写入。"
            }
            confirmation.informativeText = text
            confirmation.addButton(withTitle: deletingEncrypted ? "确认删除加密项目" : "删除")
            confirmation.addButton(withTitle: "取消")
            guard confirmation.runModal() == .alertFirstButtonReturn else { return }
        }

        if isDraftArchive {
            deleteDraftPaths(paths)
            return
        }

        beginArchiveEdit(
            archive: archive,
            title: "正在删除 \(paths.count) 个项目"
        ) { temporaryArchive, password in
            try await self.engine.removeEntries(
                from: temporaryArchive,
                paths: paths,
                password: password
            )
        }
    }

    func registerInlineAnchorProvider(
        _ token: UUID,
        _ provider: @escaping @MainActor (InlineEditKind) -> InlineEditAnchor?
    ) {
        inlineAnchorProviders[token] = provider
    }

    private func inlineAnchor(for kind: InlineEditKind) -> InlineEditAnchor {
        for provider in inlineAnchorProviders.values {
            if let anchor = provider(kind) {
                return anchor
            }
        }
        let window = NSApp.keyWindow ?? NSApp.mainWindow
        let content = window?.contentView ?? NSView()
        let local = NSRect(
            x: content.bounds.minX + 44,
            y: content.isFlipped ? content.bounds.minY + 48 : content.bounds.maxY - 26,
            width: 180,
            height: 22
        )
        return InlineEditAnchor(
            hostView: content,
            fieldRect: local,
            iconRect: nil,
            alignment: .left,
            fontSize: 13,
            textColor: .labelColor,
            prepare: nil
        )
    }

    private func inlineRenameError(for entry: ArchiveEntry, newName: String) -> String? {
        let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "名称不能为空" }
        guard isValidEntryName(trimmed) else { return "名称不能包含 /、\\ 或控制字符" }
        let newPath = entry.parentPath.isEmpty ? trimmed : entry.parentPath + "/" + trimmed
        guard ArchivePathValidator.isSafe(newPath) else { return "名称包含不安全的路径" }
        if let archive {
            let key = ArchivePathValidator.collisionKey(newPath)
            if archive.entries.contains(where: { other in
                guard other.path != entry.path, !other.path.hasPrefix(entry.path + "/") else {
                    return false
                }
                let candidate = ArchivePathValidator.collisionKey(other.path)
                return candidate == key || candidate.hasPrefix(key + "/")
            }) {
                return "当前目录中已有同名项目"
            }
        }
        return nil
    }

    func renameSelectedEntry() {
        guard canRenameSelectedEntry,
              archive != nil,
              let entry = selectedEntries.first else {
            return
        }
        let anchor = inlineAnchor(for: .rename)
        InlineRenameController.shared.begin(
            initialText: entry.name,
            anchor: anchor,
            skipUnchanged: true,
            validate: { [weak self] name in
                self?.inlineRenameError(for: entry, newName: name)
            },
            onCommit: { [weak self] name in
                self?.renameEntry(entry, to: name)
            }
        )
    }

    func renameEntry(_ entry: ArchiveEntry, to newName: String) {
        guard let archive, canEditCurrentArchive, !isBusy else { return }
        let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.contains("/"), !trimmed.contains("\\") else {
            alert = AppAlert(
                title: "名称无效",
                message: "名称不能为空，也不能包含路径分隔符。"
            )
            return
        }
        let newPath = entry.parentPath.isEmpty
            ? trimmed
            : entry.parentPath + "/" + trimmed
        guard ArchivePathValidator.isSafe(newPath) else {
            alert = AppAlert(title: "名称无效", message: "新名称包含不安全路径。")
            return
        }
        if isDraftArchive {
            _ = renameDraftPath(from: entry.path, to: newPath)
            return
        }

        beginArchiveEdit(
            archive: archive,
            title: "正在重命名项目",
            selectionAfterEdit: [newPath]
        ) { temporaryArchive, password in
            try await self.engine.renameEntry(
                in: temporaryArchive,
                from: entry.path,
                to: newPath,
                password: password
            )
        }
    }

    func copySelectedEntries() {
        guard canEditCurrentArchive,
              let archive,
              !selectedEntries.isEmpty else {
            return
        }
        storeArchiveClipboard(mode: .copy, archive: archive, paths: selectedEntries.map(\.path))
    }

    func cutSelectedEntries() {
        guard canEditCurrentArchive,
              let archive,
              !selectedEntries.isEmpty else {
            return
        }
        storeArchiveClipboard(mode: .cut, archive: archive, paths: selectedEntries.map(\.path))
    }

    func clearArchiveClipboard() {
        archiveClipboard = nil
    }

    func pasteIntoArchive(asMove: Bool = false, to targetPath: String? = nil) {
        guard let archive, canEditCurrentArchive, !isBusy else { return }
        let destinationPath = targetPath ?? currentPath
        if let state = archiveClipboard,
           state.pasteboardChangeCount == NSPasteboard.general.changeCount {
            guard state.archiveURL.standardizedFileURL == archive.url.standardizedFileURL else {
                alert = AppAlert(
                    title: "不支持跨压缩包粘贴",
                    message: "当前版本只支持在同一个压缩包内部剪切、复制和粘贴。"
                )
                return
            }
            transferArchiveEntries(
                state.paths,
                to: destinationPath,
                copy: asMove ? false : state.mode == .copy,
                archive: archive
            )
            return
        }
        let urls = externalPasteboardFileURLs()
        guard !urls.isEmpty else { return }
        if asMove {
            alert = AppAlert(
                title: "提示",
                message: "外部文件将以添加方式放入压缩包；为避免误删源文件，不会自动删除原位置文件。"
            )
        }
        handleExternalDrop(urls, to: destinationPath)
    }

    func moveClipboardIntoArchive() {
        pasteIntoArchive(asMove: true)
    }

    func beginBatchRename() {
        guard canRenameArchiveEntries, !selectedEntries.isEmpty, !isBusy else { return }
        batchRenameDraft = BatchRenameDraft(
            selectedPaths: Set(selectedEntries.map(\.path))
        )
    }

    func batchRenamePlan(_ rule: BatchRenameRule) -> BatchRenamePlan {
        guard let archive, let batchRenameDraft else {
            return BatchRenamePlan(items: [], errorMessage: "没有选择项目。")
        }
        return BatchRenamePlanner.makePlan(
            entries: archive.entries,
            selectedPaths: batchRenameDraft.selectedPaths,
            rule: rule
        )
    }

    func applyBatchRename(_ rule: BatchRenameRule) {
        guard let archive, let draft = batchRenameDraft else { return }
        let plan = BatchRenamePlanner.makePlan(
            entries: archive.entries,
            selectedPaths: draft.selectedPaths,
            rule: rule
        )
        guard plan.isValid else {
            alert = AppAlert(
                title: "无法批量重命名",
                message: plan.errorMessage ?? "重命名计划无效。"
            )
            return
        }
        let renames = plan.items.map {
            ArchiveRename(fromPath: $0.oldPath, toPath: $0.newPath)
        }
        batchRenameDraft = nil
        beginArchiveEdit(
            archive: archive,
            title: "正在批量重命名",
            selectionAfterEdit: plan.items.map(\.newPath)
        ) { temporaryArchive, password in
            try await self.engine.batchRename(
                in: temporaryArchive,
                renames: renames,
                password: password
            )
        }
    }

    func checkCurrentArchive() {
        guard let archive, !isBusy else { return }
        operation = OperationState(title: "正在检查压缩包", isRunning: true)
        let taskID = ProgressCenter.shared.enqueue(
            title: "正在检查 \(archive.url.lastPathComponent)",
            work: { [weak self] report in
                guard let self else { return }
                report(0, "准备")
                var password = archive.isEncrypted
                    && self.sessionPasswordArchivePath == archive.url.standardizedFileURL.path
                    ? self.sessionPassword
                    : nil
                var triedSavedPassword = false
                for attempt in 0..<3 {
                    do {
                        report(nil, "核对目录")
                        try await self.engine.testArchive(
                            archive.url,
                            password: password
                        )
                        report(1, "清理")
                        return
                    } catch let error as ArchiveError {
                        if (error == .passwordRequired || error == .wrongPassword),
                           attempt < 2 {
                            if !triedSavedPassword {
                                triedSavedPassword = true
                                password = await self.savedPassword(for: archive.url)
                                if password != nil {
                                    continue
                                }
                            }
                            guard
                           let entered = PasswordPrompt.request(
                               title: error == .wrongPassword ? "密码错误" : "需要密码",
                               message: "请输入“\(archive.url.lastPathComponent)”的密码。"
                           ) else {
                                throw error
                            }
                            password = entered
                            continue
                        }
                        throw error
                    }
                }
            },
            completion: { [weak self] id, result in
                guard let self else { return }
                self.operation = OperationState()
                self.progressTaskIDs.removeAll { $0 == id }
                switch result {
                case .success:
                    self.alert = AppAlert(
                        title: "压缩包完整",
                        message: "已通过格式、密码和 CRC 数据检查。"
                    )
                case .failure(let error):
                    if !(error is CancellationError) {
                        self.present(error: error)
                    }
                }
            }
        )
        progressTaskIDs.append(taskID)
    }

    func showInfo(for entry: ArchiveEntry) {
        let directory = entry.isDirectory ? L("是") : L("否")
        let size = entry.hasKnownSize
            ? ByteCountFormatter.string(fromByteCount: entry.size, countStyle: .file)
            : L("未知")
        let modified = entry.modified?.formatted(
            date: .abbreviated,
            time: .shortened
        ) ?? L("未知")
        let link = entry.isSymbolicLink
            ? LF("\n符号链接：%@", entry.linkTarget ?? L("未知"))
            : ""
        alert = AppAlert(
            title: entry.displayName,
            message: LF(
                "路径：%@\n文件夹：%@\n大小：%@\n修改时间：%@\n加密：%@%@",
                entry.displayPath,
                directory,
                size,
                modified,
                entry.isEncrypted ? L("是") : L("否"),
                link
            )
        )
    }

    func createArchive(
        sources: [URL],
        destination: URL,
        settings: PackagingSettings,
        password: String?,
        splitVolumeSize: Int64?,
        excludePatterns: [String],
        windowsNameActions: [String: String],
        comment: String,
        presetName: String,
        sourceHandling: PackagingSourceHandling
    ) {
        let wasDraftArchive = isDraftArchive
        packagingDraft = nil
        let resolvedDestination = OutputPathResolver.uniqueArchiveURL(preferredURL: destination)
        packagingDestinationHint = resolvedDestination
        let moveToTrash = sourceHandling == .trash
        // 源目录扫描放到后台，遇到大目录或网络盘时不冻结界面。
        operation = OperationState(title: "正在准备压缩", isRunning: true)
        Task { @MainActor [weak self] in
            let snapshots = await Task.detached(priority: .userInitiated) {
                PackagingSourceScanner.snapshots(sources)
            }.value
            guard let self else { return }
            let request = PackagingRequest(
                sources: sources,
                destinationURL: resolvedDestination,
                format: settings.format,
                password: settings.format.supportsEncryption && !(password ?? "").isEmpty ? password : nil,
                compressionLevel: settings.format == .tar ? .store : settings.compressionLevel,
                splitVolumeSize: settings.format.supportsSplitVolumes ? splitVolumeSize : nil,
                filterAuxiliaryFiles: settings.filterAuxiliaryFiles,
                windowsFriendlyNames: settings.windowsFriendlyNames || settings.filenameCheck == .fix,
                excludePatterns: excludePatterns,
                windowsNameActions: windowsNameActions,
                archiveComment: settings.format == .zip && !comment.isEmpty ? comment : nil,
                skipLowYieldCompression: true,
                reduceHighLevelMemory: true,
                sourceSnapshots: snapshots
            )
            self.runOperation(title: "正在创建压缩包") { [engine = self.engine] progress in
                try await engine.create(request, progress: progress)
            } completion: { [weak self] destination in
                self?.operation = OperationState()
                let visibleDestination = FileManager.default.fileExists(atPath: destination.path)
                    ? destination
                    : URL(fileURLWithPath: destination.path + ".001")
                if let createdPassword = request.password {
                    self?.rememberPassword(createdPassword, for: visibleDestination)
                }
                OneZipNotifier.shared.operationCompleted(
                    title: "创建完成",
                    message: visibleDestination.lastPathComponent
                )
                NSWorkspace.shared.activateFileViewerSelecting([visibleDestination])
                var details = visibleDestination.deletingLastPathComponent().path
                if let self {
                    let report = self.processSourcesAfterPackaging(
                        snapshots: snapshots,
                        moveToTrash: moveToTrash,
                        destination: visibleDestination
                    )
                    if !report.isEmpty {
                        details += "\n" + report
                    }
                }
                self?.alert = AppAlert(
                    title: "压缩包已创建",
                    message: visibleDestination.lastPathComponent,
                    details: details
                )
                if wasDraftArchive {
                    self?.cleanupDraftStaging()
                    self?.draftEntrySources = [:]
                    self?.isDraftArchive = false
                    self?.draftSources = []
                    self?.pendingCreatePaths = []
                    Task { @MainActor in
                        await self?.openArchive(visibleDestination)
                    }
                }
            }
        }
    }

    /// 为每个源项目分别创建一个压缩包；部分失败保留成功结果并可重试失败项。
    func createArchivesPerItem(
        sources: [URL],
        settings: PackagingSettings,
        password: String?,
        excludePatterns: [String],
        windowsNameActions: [String: String],
        presetName: String
    ) {
        packagingDraft = nil
        guard !sources.isEmpty else { return }
        let job = PerItemPackagingJob(
            sources: sources,
            settings: settings,
            password: password,
            excludePatterns: excludePatterns,
            windowsNameActions: windowsNameActions,
            presetName: presetName
        )
        lastPerItemJob = job
        lastPerItemFailedSources = []
        runPerItemPackagingJob(job)
    }

    private func retryLastPerItemFailures() {
        guard let job = lastPerItemJob, !lastPerItemFailedSources.isEmpty else { return }
        var retryJob = job
        retryJob.sources = lastPerItemFailedSources
        lastPerItemJob = retryJob
        lastPerItemFailedSources = []
        runPerItemPackagingJob(retryJob)
    }

    private func runPerItemPackagingJob(_ job: PerItemPackagingJob) {
        operation = OperationState(title: "正在逐项创建压缩包", isRunning: true)
        perItemReservedDestinations = []
        let total = job.sources.count
        let taskID = ProgressCenter.shared.enqueueWithSubtasks(
            title: "正在逐项创建压缩包",
            subtaskTitles: job.sources.map(\.lastPathComponent),
            work: { [weak self] report, group in
                guard let self else { return }
                let tracker = PerItemProgressTracker(total: total)
                let taskBox = PerItemRunningTasksBox()
                report(0, "准备：\(job.sources.first?.lastPathComponent ?? "")")
                var streamContinuation: AsyncStream<PerItemResult>.Continuation?
                let stream = AsyncStream<PerItemResult> { streamContinuation = $0 }
                guard let continuation = streamContinuation else { return }
                for index in 0..<total where index < group.ids.count {
                    let subtaskID = group.ids[index]
                    group.setCancelHandler(id: subtaskID) {
                        taskBox.cancel(index: index)
                    }
                }
                var results: [PerItemResult] = []
                var nextIndex = 0
                var runningIndices: Set<Int> = []
                var recorded = 0
                let parallelLimit = 4

                let launch: @MainActor (Int) -> Void = { index in
                    let source = job.sources[index]
                    let subtaskID = group.ids[index]
                    group.update(id: subtaskID, state: .running)
                    runningIndices.insert(index)
                    let task = Task { @MainActor [weak self] in
                        let result: PerItemResult
                        if let self {
                            do {
                                result = try await self.createPerItemArchive(
                                    index: index,
                                    source: source,
                                    job: job,
                                    tracker: tracker,
                                    report: report,
                                    onItemProgress: { value, detail in
                                        let clamped = max(0, min(1, value))
                                        Task { @MainActor in
                                            group.update(
                                                id: subtaskID,
                                                progress: clamped,
                                                detail: detail,
                                                state: .running
                                            )
                                        }
                                    }
                                )
                            } catch is CancellationError {
                                result = PerItemResult(
                                    index: index,
                                    source: source,
                                    succeeded: nil,
                                    note: nil,
                                    failureReason: nil,
                                    cancelled: true
                                )
                            } catch let error as ArchiveError where error == .cancelled {
                                result = PerItemResult(
                                    index: index,
                                    source: source,
                                    succeeded: nil,
                                    note: nil,
                                    failureReason: nil,
                                    cancelled: true
                                )
                            } catch {
                                result = PerItemResult(
                                    index: index,
                                    source: source,
                                    succeeded: nil,
                                    note: nil,
                                    failureReason: error.localizedDescription
                                )
                            }
                        } else {
                            result = PerItemResult(
                                index: index,
                                source: source,
                                succeeded: nil,
                                note: nil,
                                failureReason: "应用已关闭"
                            )
                        }
                        continuation.yield(result)
                    }
                    taskBox.set(index: index, task: task)
                }

                var iterator = stream.makeAsyncIterator()
                await withTaskCancellationHandler {
                    while recorded < total {
                        while !Task.isCancelled && nextIndex < total && runningIndices.count < parallelLimit {
                            let index = nextIndex
                            nextIndex += 1
                            if taskBox.isCancelled(index: index) {
                                recorded += 1
                                results.append(PerItemResult(
                                    index: index,
                                    source: job.sources[index],
                                    succeeded: nil,
                                    note: nil,
                                    failureReason: nil,
                                    cancelled: true
                                ))
                                if index < group.ids.count {
                                    group.update(id: group.ids[index], state: .cancelled)
                                }
                                continue
                            }
                            launch(index)
                        }
                        if Task.isCancelled {
                            while nextIndex < total {
                                let index = nextIndex
                                nextIndex += 1
                                recorded += 1
                                results.append(PerItemResult(
                                    index: index,
                                    source: job.sources[index],
                                    succeeded: nil,
                                    note: nil,
                                    failureReason: nil,
                                    cancelled: true
                                ))
                                if index < group.ids.count {
                                    group.update(id: group.ids[index], state: .cancelled)
                                }
                            }
                            taskBox.cancelAll()
                        }
                        guard recorded < total else { break }
                        guard let result = await iterator.next() else { break }
                        recorded += 1
                        runningIndices.remove(result.index)
                        taskBox.remove(index: result.index)
                        results.append(result)
                        let subtaskID = group.ids[result.index]
                        if result.cancelled {
                            group.update(id: subtaskID, state: .cancelled)
                        } else if result.succeeded != nil {
                            group.update(id: subtaskID, progress: 1, state: .succeeded)
                        } else {
                            group.update(
                                id: subtaskID,
                                state: .failed(result.failureReason ?? "")
                            )
                        }
                        let progress = tracker.markCompleted(index: result.index)
                        let snapshot = tracker.snapshot()
                        if !Task.isCancelled {
                            report(progress, "已完成 \(snapshot.completed)/\(max(1, total)) 项")
                        }
                    }
                    continuation.finish()
                } onCancel: {
                    taskBox.cancelAll()
                }
                if Task.isCancelled { throw CancellationError() }

                results.sort { $0.index < $1.index }
                var succeeded: [URL] = []
                var failures: [(source: URL, reason: String)] = []
                var sourceNotes: [String] = []
                var cancelledCount = 0
                for result in results {
                    if result.cancelled {
                        cancelledCount += 1
                        continue
                    }
                    if let destination = result.succeeded {
                        succeeded.append(destination)
                    }
                    if let note = result.note {
                        sourceNotes.append(note)
                    }
                    if let reason = result.failureReason {
                        failures.append((result.source, reason))
                    }
                }
                report(1, "清理")
                self.lastPerItemOutcome = PerItemPackagingOutcome(
                    succeeded: succeeded,
                    failures: failures,
                    sourceNotes: sourceNotes,
                    cancelledCount: cancelledCount
                )
                self.lastPerItemFailedSources = failures.map(\.source)
            },
            completion: { [weak self] id, result in
                guard let self else { return }
                self.operation = OperationState()
                self.progressTaskIDs.removeAll { $0 == id }
                switch result {
                case .success:
                    let outcome = self.lastPerItemOutcome
                    let succeeded = outcome?.succeeded ?? []
                    let failures = outcome?.failures ?? []
                    let notes = outcome?.sourceNotes ?? []
                    let cancelledCount = outcome?.cancelledCount ?? 0
                    if succeeded.isEmpty && failures.isEmpty && cancelledCount > 0 {
                        return
                    }
                    var detailsParts: [String] = []
                    if !failures.isEmpty {
                        detailsParts.append(
                            failures.map { "\($0.source.lastPathComponent)：\($0.reason)" }
                                .joined(separator: "\n")
                        )
                    }
                    if !notes.isEmpty {
                        detailsParts.append(notes.joined(separator: "\n"))
                    }
                    let details = detailsParts.joined(separator: "\n")
                    let title = failures.isEmpty
                        ? "已创建 \(succeeded.count) 个压缩包"
                        : "部分压缩包已创建"
                    let message = failures.isEmpty
                        ? "已为每个项目单独创建压缩包。"
                        : "成功 \(succeeded.count) 个，失败 \(failures.count) 个；已成功的压缩包已保留。"
                    self.alert = AppAlert(
                        title: title,
                        message: message,
                        details: details.isEmpty ? nil : details,
                        secondaryTitle: failures.isEmpty ? nil : "重试失败项",
                        secondaryAction: failures.isEmpty ? nil : { [weak self] in
                            self?.retryLastPerItemFailures()
                        }
                    )
                    if !succeeded.isEmpty {
                        NSWorkspace.shared.activateFileViewerSelecting(succeeded)
                    }
                    OneZipNotifier.shared.operationCompleted(title: title, message: message)
                case .failure(let error):
                    if !(error is CancellationError) {
                        self.present(error: error)
                    }
                }
            }
        )
        progressTaskIDs.append(taskID)
    }

    /// 为并行逐项压缩预留不冲突的输出路径，避免同名项目同时写出到同一个压缩包。
    private func reservePerItemDestination(preferredURL: URL) -> URL {
        let directory = preferredURL.deletingLastPathComponent()
        let baseName = preferredURL.deletingPathExtension().lastPathComponent
        let fileExtension = preferredURL.pathExtension
        var candidate = preferredURL
        var index = 2
        while fileManager.fileExists(atPath: candidate.path)
            || perItemReservedDestinations.contains(candidate.standardizedFileURL.path) {
            let name = fileExtension.isEmpty
                ? "\(baseName) \(index)"
                : "\(baseName) \(index).\(fileExtension)"
            candidate = directory.appendingPathComponent(name)
            index += 1
        }
        perItemReservedDestinations.insert(candidate.standardizedFileURL.path)
        return candidate
    }

    private func createPerItemArchive(
        index: Int,
        source: URL,
        job: PerItemPackagingJob,
        tracker: PerItemProgressTracker,
        report: @escaping ProgressCenter.Report,
        onItemProgress: (@Sendable (Double, String?) -> Void)? = nil
    ) async throws -> PerItemResult {
        if Task.isCancelled { throw CancellationError() }
        let snapshot = await Task.detached(priority: .userInitiated) {
            PackagingSourceScanner.snapshot(source)
        }.value
        let stem = PackagingSheet.renderBaseName(
            sources: [source],
            settings: job.settings,
            presetName: job.presetName
        )
        let directory: URL
        if job.settings.destinationMode == .custom,
           !job.settings.customDestinationPath.isEmpty {
            directory = URL(fileURLWithPath: job.settings.customDestinationPath, isDirectory: true)
        } else {
            directory = source.deletingLastPathComponent()
        }
        try? fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        let preferred = directory.appendingPathComponent(
            "\(stem).\(job.settings.format.fileExtension)"
        )
        let destination = reservePerItemDestination(preferredURL: preferred)
        let split: Int64?
        switch job.settings.splitMode {
        case .none:
            split = nil
        case .bySize:
            split = job.settings.splitSizeBytes
        case .byCount:
            split = PackagingSourceScanner.splitVolumeSize(
                totalBytes: snapshot.totalSize,
                count: job.settings.splitCount
            )
        }
        let comment = job.settings.comment.trimmingCharacters(in: .whitespacesAndNewlines)
        let request = PackagingRequest(
            sources: [source],
            destinationURL: destination,
            format: job.settings.format,
            password: job.settings.format.supportsEncryption && !(job.password ?? "").isEmpty ? job.password : nil,
            compressionLevel: job.settings.format == .tar ? .store : job.settings.compressionLevel,
            splitVolumeSize: job.settings.format.supportsSplitVolumes ? split : nil,
            filterAuxiliaryFiles: job.settings.filterAuxiliaryFiles,
            windowsFriendlyNames: job.settings.windowsFriendlyNames || job.settings.filenameCheck == .fix,
            excludePatterns: job.excludePatterns,
            windowsNameActions: job.windowsNameActions,
            archiveComment: job.settings.format == .zip && !comment.isEmpty ? comment : nil,
            skipLowYieldCompression: true,
            reduceHighLevelMemory: true
        )
        do {
            let startDetail = "正在压缩：\(source.lastPathComponent)"
            onItemProgress?(0, startDetail)
            report(
                tracker.update(index: index, value: 0),
                startDetail
            )
            try await engine.create(request, progress: { value, detail in
                let detailText = detail ?? source.lastPathComponent
                onItemProgress?(value, detailText)
                report(
                    tracker.update(index: index, value: value),
                    detailText
                )
            })
            var note: String?
            if job.settings.sourceHandling == .trash {
                let result = processSourcesAfterPackaging(
                    snapshots: [snapshot],
                    moveToTrash: true,
                    destination: destination
                )
                if result.contains("未处理") { note = result }
            }
            return PerItemResult(
                index: index,
                source: source,
                succeeded: destination,
                note: note,
                failureReason: nil
            )
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as ArchiveError where error == .cancelled {
            throw CancellationError()
        } catch {
            return PerItemResult(
                index: index,
                source: source,
                succeeded: nil,
                note: nil,
                failureReason: error.localizedDescription
            )
        }
    }

    /// 按原文件处理设置，把成功压缩的源项目移入废纸篓，并返回未处理项及原因。
    private func processSourcesAfterPackaging(
        snapshots: [PackagingSourceSnapshot],
        moveToTrash: Bool,
        destination: URL
    ) -> String {
        guard moveToTrash else { return "" }
        var moved = 0
        var notes: [String] = []
        for snapshot in snapshots {
            let source = snapshot.url
            let name = source.lastPathComponent
            if !fileManager.fileExists(atPath: source.path) {
                notes.append("\(name)：已移走")
                continue
            }
            if source.standardizedFileURL.path == destination.standardizedFileURL.path {
                notes.append("\(name)：被替换")
                continue
            }
            let current = PackagingSourceScanner.snapshot(source)
            if let old = snapshot.modified,
               let new = current.modified,
               abs(new.timeIntervalSince(old)) > 1.0 {
                notes.append("\(name)：已变化")
                continue
            }
            do {
                try fileManager.trashItem(at: source, resultingItemURL: nil)
                moved += 1
            } catch {
                notes.append("\(name)：无权限或无法移入废纸篓")
            }
        }
        if notes.isEmpty {
            return LF("源项目：已移入废纸篓 %lld 项", moved)
        }
        return LF(
            "源项目：已移入废纸篓 %lld 项；未处理：\n%@",
            moved,
            notes.joined(separator: "\n")
        )
    }

    func openNestedArchive(_ entry: ArchiveEntry) {
        guard let archive else { return }
        let maxNestedDepth = 10
        guard archiveHistory.count < maxNestedDepth else {
            alert = AppAlert(
                title: "嵌套层级已达上限",
                message: "最多可连续打开 \(maxNestedDepth) 层嵌套压缩包，请先提取或返回上一层。"
            )
            return
        }
        operation = OperationState(title: "正在打开嵌套压缩包", isRunning: true)
        let taskID = ProgressCenter.shared.enqueue(
            title: "正在打开嵌套压缩包",
            work: { [weak self] report in
                guard let self else { return }
                report(0, "准备")
                report(nil, "启动引擎")
                let directory = try await self.extractToCachePromptingIfNeeded(
                    entry: entry,
                    archive: archive,
                    purpose: "Nested"
                )
                guard let nestedURL = self.findExtractedItem(for: entry, in: directory) else {
                    throw ArchiveError.failed("无法准备嵌套压缩包。")
                }
                report(nil, "核对目录")
                let contents = try await self.engine.list(
                    archiveURL: nestedURL,
                    password: self.sessionPassword
                )
                report(1, "清理")
                self.archiveHistory.append(archive)
                self.archive = contents.withComment(
                    ArchiveCommentReader.read(from: nestedURL)
                )
                self.expandedFolders = []
                self.sessionPasswordArchivePath = nestedURL.standardizedFileURL.path
                self.hoverPreviewCache = [:]
                self.previewFileCache = [:]
                self.currentPath = ""
                self.pathBackStack = []
                self.pathForwardStack = []
                self.selection = []
                self.searchText = ""
            },
            completion: { [weak self] id, result in
                guard let self else { return }
                self.operation = OperationState()
                self.progressTaskIDs.removeAll { $0 == id }
                if case .failure(let error) = result,
                   !(error is CancellationError) {
                    self.present(error: error)
                }
            }
        )
        progressTaskIDs.append(taskID)
    }

    func showMainWindow() {
        if let window = hostWindow ?? NSApp.windows.first(where: {
            $0.identifier?.rawValue == "OneZip.MainWindow"
        }) ?? NSApp.windows.first(where: {
            $0.title == "OneZip" && $0.canBecomeKey
        }) {
            NSApp.activate(ignoringOtherApps: true)
            window.makeKeyAndOrderFront(nil)
            return
        }
        if self === AppModel.shared {
            ArchiveWindowManager.shared.showSharedMainWindow()
        }
    }

    func prepareForWindowClose() {
        cleanupEditHistorySnapshots()
        cancelPendingExtractionPanel()
        previewTask?.cancel()
        previewPreparationTask?.cancel()
        directoryPersistenceTask?.cancel()
        QuickLookCoordinator.shared.close()
    }

    func handleExternalDrop(_ urls: [URL], to targetPath: String? = nil) {
        guard !urls.isEmpty else { return }
        let destinationPath = targetPath ?? currentPath
        if isDraftArchive {
            appendDraftSources(urls)
            return
        }
        if searchActive, let archive, canEditCurrentArchive {
            let incomingNames = Set(urls.map(\.lastPathComponent).map { $0.precomposedStringWithCanonicalMapping.lowercased() })
            let matches = archive.entries.filter { incomingNames.contains($0.name.precomposedStringWithCanonicalMapping.lowercased()) }
            if Set(matches.map(\.path)).count > 1 || matches.contains(where: { $0.parentPath != currentPath }) {
                let alert = NSAlert()
                alert.alertStyle = .warning
                alert.messageText = "搜索结果中存在同名项目"
                alert.informativeText = "当前处于搜索状态，添加/替换只会作用于当前目录“\(currentPath.isEmpty ? "根目录" : currentPath)”，其他文件夹中的同名项目不会被替换。是否继续？"
                alert.addButton(withTitle: "继续添加到当前目录")
                alert.addButton(withTitle: "取消")
                guard alert.runModal() == .alertFirstButtonReturn else { return }
            }
        }
        guard !isBusy else {
            alert = AppAlert(
                title: "当前操作尚未完成",
                message: "请等待当前操作结束或先取消，再添加文件。"
            )
            return
        }
        guard let archive else {
            dropFiles(urls)
            return
        }
        guard canEditCurrentArchive else {
            alert = AppAlert(
                title: "此压缩包为只读",
                message: archiveHistory.isEmpty
                    ? "当前格式不支持直接添加文件。请先解压，再创建新的 ZIP、7Z 或 TAR 压缩包。"
                    : "嵌套压缩包中的临时副本不能修改。请先将它解压并单独打开。"
            )
            return
        }

        let normalizedArchiveURL = archive.url.standardizedFileURL
        var seenSources: Set<URL> = []
        let files = urls.filter { url in
            let normalized = url.standardizedFileURL
            return normalized != normalizedArchiveURL
                && seenSources.insert(normalized).inserted
                && fileManager.fileExists(atPath: url.path)
        }
        guard !files.isEmpty else {
            alert = AppAlert(
                title: "没有可添加的项目",
                message: "压缩包自身、重复项目或已不存在的文件不能添加。"
            )
            return
        }

        let existingNames = Set(
            archive.entries
                .filter { $0.parentPath == destinationPath }
                .map(\.name)
        )
        let conflictingNames = files
            .map(\.lastPathComponent)
            .filter(existingNames.contains)

        var acceptedFiles = files
        var reservedNames = existingNames
        if !conflictingNames.isEmpty {
            switch conflictChoice(for: conflictingNames) {
            case .cancel:
                return
            case .replace:
                reservedNames = []
                break
            case .skip:
                reservedNames = []
                acceptedFiles = files.filter {
                    !existingNames.contains($0.lastPathComponent)
                }
            case .keepBoth:
                break
            }
        }

        guard !acceptedFiles.isEmpty else {
            alert = AppAlert(
                title: "没有添加任何项目",
                message: "所有同名项目都已跳过。"
            )
            return
        }
        let destinationNames = acceptedFiles.map {
            uniqueArchiveName(
                for: $0.lastPathComponent,
                reserved: &reservedNames
            )
        }
        let filesToAdd = acceptedFiles
        let namesToAdd = destinationNames
        let addedPaths = filesToAdd.enumerated().map { index, _ in
            let name = namesToAdd[index]
            return destinationPath.isEmpty ? name : destinationPath + "/" + name
        }
        searchText = ""
        beginArchiveEdit(
            archive: archive,
            title: "正在添加 \(filesToAdd.count) 个项目",
            selectionAfterEdit: addedPaths
        ) { temporaryArchive, password in
            try await self.engine.addFiles(
                to: temporaryArchive,
                files: filesToAdd,
                destinationPath: destinationPath,
                destinationNames: namesToAdd,
                password: password
            )
        }
    }

    func dropFiles(_ urls: [URL]) {
        let archiveURL = urls.first {
            ArchiveFormat.archiveExtensions.contains($0.pathExtension.lowercased())
        }
        if let archiveURL {
            Task { await openArchive(archiveURL) }
        } else if !urls.isEmpty {
            beginPackaging(with: urls)
        }
    }

    private func storeArchiveClipboard(
        mode: ArchiveClipboardMode,
        archive: ArchiveContents,
        paths: [String]
    ) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        let marker = mode == .cut ? "cut" : "copy"
        pasteboard.setString(
            "OneZip \(marker): \(paths.count)",
            forType: NSPasteboard.PasteboardType("local.liu.onezip.archive-clipboard")
        )
        archiveClipboard = ArchiveClipboardState(
            mode: mode,
            archiveURL: archive.url,
            paths: Array(Set(paths)).sorted(),
            pasteboardChangeCount: pasteboard.changeCount
        )
    }

    private func externalPasteboardFileURLs() -> [URL] {
        NSPasteboard.general.readObjects(
            forClasses: [NSURL.self],
            options: [.urlReadingFileURLsOnly: true]
        ) as? [URL] ?? []
    }

    func transferArchiveEntries(
        _ paths: [String],
        to destinationPath: String,
        copy: Bool,
        archive: ArchiveContents,
        selectTransferredEntries: Bool = false,
        onSuccess: (() -> Void)? = nil
    ) {
        OneZipDiagnostics.log(
            "drag",
            "transfer paths=\(paths.count) destination=\(destinationPath.isEmpty ? "<root>" : destinationPath) copy=\(copy)"
        )
        guard canEditCurrentArchive,
              archive.url.standardizedFileURL == self.archive?.url.standardizedFileURL else {
            alert = AppAlert(
                title: "无法移动项目",
                message: "请先打开拖动项目所在的压缩包。"
            )
            return
        }
        let move = !copy
        let roots = topLevelPaths(paths)
        let entries = roots.compactMap { path in
            archive.entries.first { $0.path == path }
        }
        guard entries.count == roots.count, !entries.isEmpty else {
            alert = AppAlert(
                title: "剪贴板内容已失效",
                message: "原项目已经不存在，请重新复制。"
            )
            return
        }

        var accepted = entries
        if move {
            accepted = entries.filter {
                let destination = destinationPath.isEmpty
                    ? $0.name
                    : destinationPath + "/" + $0.name
                return !($0.parentPath == destinationPath && destination == $0.path)
            }
            if accepted.isEmpty {
                return
            }
        }

        let existingNames = Set(
            archive.entries
                .filter { $0.parentPath == destinationPath }
                .map(\.name)
        )
        let conflictingNames = accepted
            .map(\.name)
            .filter(existingNames.contains)
        var reserved = existingNames
        if !conflictingNames.isEmpty {
            switch conflictChoice(for: conflictingNames) {
            case .cancel:
                return
            case .replace:
                reserved = []
            case .skip:
                reserved = []
                accepted = accepted.filter {
                    !existingNames.contains($0.name)
                }
            case .keepBoth:
                break
            }
        }
        guard !accepted.isEmpty else {
            alert = AppAlert(
                title: "没有粘贴任何项目",
                message: "所有同名项目都已跳过。"
            )
            return
        }

        let names = accepted.map {
            uniqueArchiveName(for: $0.name, reserved: &reserved)
        }
        let acceptedPaths = accepted.map(\.path)
        let addedPaths = zip(accepted, names).map { entry, name in
            destinationPath.isEmpty ? name : destinationPath + "/" + name
        }
        let arrivalArchivePath = archive.url.standardizedFileURL.path
        let shouldAnimateArrival = move && destinationPath != currentPath
        searchText = ""
        let selectionAfterTransfer: [String]
        if selectTransferredEntries {
            selectionAfterTransfer = addedPaths
        } else if move, destinationPath != currentPath {
            selectionAfterTransfer = destinationPath.isEmpty
                ? []
                : [destinationPath]
        } else {
            selectionAfterTransfer = addedPaths
        }
        if isDraftArchive {
            guard draftTransferEntries(
                paths: acceptedPaths,
                destinationPath: destinationPath,
                names: names,
                copy: copy
            ) != nil else { return }
            selection = Set(selectionAfterTransfer)
            if move {
                archiveClipboard = nil
                if shouldAnimateArrival {
                    queueArrivalAnimation(
                        archivePath: arrivalArchivePath,
                        destinationPath: destinationPath,
                        paths: addedPaths
                    )
                }
            }
            onSuccess?()
            return
        }
        beginArchiveEdit(
            archive: archive,
            title: move ? "正在移动项目" : "正在粘贴项目",
            selectionAfterEdit: selectionAfterTransfer,
            onSuccess: { [weak self] in
                if move {
                    self?.archiveClipboard = nil
                    if shouldAnimateArrival {
                        self?.queueArrivalAnimation(
                            archivePath: arrivalArchivePath,
                            destinationPath: destinationPath,
                            paths: addedPaths
                        )
                    }
                }
                onSuccess?()
            }
        ) { temporaryArchive, password in
            if move {
                try await self.engine.moveEntries(
                    in: temporaryArchive,
                    paths: acceptedPaths,
                    destinationPath: destinationPath,
                    destinationNames: names,
                    password: password
                )
            } else {
                try await self.engine.copyEntries(
                    in: temporaryArchive,
                    paths: acceptedPaths,
                    destinationPath: destinationPath,
                    destinationNames: names,
                    password: password
                )
            }
        }
    }

    private func topLevelPaths(_ paths: [String]) -> [String] {
        let unique = Array(Set(paths)).sorted()
        return unique.filter { candidate in
            !unique.contains { parent in
                parent != candidate && candidate.hasPrefix(parent + "/")
            }
        }
    }

    private func isValidEntryName(_ name: String) -> Bool {
        !name.isEmpty
            && name != "."
            && name != ".."
            && !name.contains("/")
            && !name.contains("\\")
            && ArchivePathValidator.isSafe(name)
    }

    private func extract(
        paths: [String],
        archive: ArchiveContents,
        destination requestedDestination: URL? = nil,
        autoExtract: Bool = false
    ) {
        let destinationParent: URL
        if let requestedDestination {
            destinationParent = requestedDestination
        } else {
            destinationParent = defaultExtractionDestination(for: archive)
        }
        let selectedEntries = archiveEntries(for: paths, in: archive)
        let unsafeLinkPaths = selectedEntries
            .filter { $0.isSymbolicLink && !isSafeLink($0) }
            .flatMap { link in
                archive.entries
                    .filter {
                        $0.path == link.path || $0.path.hasPrefix(link.path + "/")
                    }
                    .map(\.path)
            }
        let extractionSize = estimatedExtractionBytes(for: selectedEntries, in: archive)
        let capacity = engine.availableCapacity(at: destinationParent)
        if !isIndexing, let capacity, capacity < extractionSize + 100 * 1024 * 1024 {
            alert = AppAlert(
                title: "磁盘空间不足",
                message: "解压至少需要 \(ByteCountFormatter.string(fromByteCount: extractionSize, countStyle: .file))，请释放磁盘空间后重试。",
                details: "目标位置剩余空间：\(ByteCountFormatter.string(fromByteCount: capacity, countStyle: .file))"
            )
            return
        }
        guard confirmExtractionIfNeeded(
            archive: archive,
            entries: selectedEntries,
            destination: destinationParent,
            capacity: capacity
        ) else {
            return
        }
        let outcomeBox = ExtractionOutcomeBox((destinationParent, 0))
        let isFullExtraction = paths.isEmpty
        let password = sessionPassword
        let excludedPaths = unsafeLinkPaths
        // 7z/旧编码 ZIP 等非原生路线里，同名（含大小写/字形折叠）条目会被覆盖，
        // 解压后比对落盘数量，把这种“少文件”情况明确告诉用户，不再静默。
        let expectedFileCount = isFullExtraction
            ? selectedEntries.filter { !$0.isDirectory }.count
            : 0
        runOperation(
            title: paths.isEmpty ? "正在全部解压" : "正在解压所选项目"
        ) { progress in
            let final = try await self.extractStaged(
                archive: archive,
                selectedPaths: paths,
                excludedPaths: excludedPaths,
                password: password,
                destinationParent: destinationParent,
                progress: progress
            )
            outcomeBox.outcome = final
        } completion: { [weak self] _ in
            self?.operation = OperationState()
            if let self {
                self.rememberPassword(self.sessionPassword, for: archive.url)
            }
            let final = outcomeBox.outcome
            let resultURL = final.url
            let sanitizedCount = self?.sanitizeExtractedNames(at: resultURL) ?? 0
            OneZipNotifier.shared.operationCompleted(
                title: "解压完成",
                message: resultURL.lastPathComponent
            )
            if UserDefaults.standard.object(forKey: "revealAfterExtract") as? Bool ?? true {
                NSWorkspace.shared.activateFileViewerSelecting([resultURL])
            }
            if UserDefaults.standard.bool(forKey: "removeQuarantineAfterExtract") {
                self?.removeQuarantineRecursively(at: resultURL)
            }
            var messages: [String] = []
            if archive.isRecovered {
                messages.append("原压缩包目录信息已受损，本次为只读恢复解压，可能缺少部分文件，请核对解压结果。")
            }
            if !unsafeLinkPaths.isEmpty {
                messages.append("已跳过 \(unsafeLinkPaths.count) 个外部符号链接。")
            }
            if sanitizedCount > 0 {
                messages.append("已安全重命名 \(sanitizedCount) 个包含不可见控制字符的项目。")
            }
            if final.filtered > 0 {
                messages.append("已过滤 \(final.filtered) 个系统辅助或无关项目。")
            }
            if isFullExtraction, expectedFileCount > 0 {
                let written = Self.countRegularFiles(at: resultURL)
                let accounted = written + final.filtered + unsafeLinkPaths.count + sanitizedCount
                if accounted < expectedFileCount {
                    messages.append(
                        "有 \(expectedFileCount - accounted) 个项目未单独落盘：它们与包内其他条目同名（大小写或字形不同），只能保留其中一个。"
                    )
                }
            }
            if !messages.isEmpty {
                self?.alert = AppAlert(
                    title: "解压完成",
                    message: messages.joined(separator: "\n")
                )
            }
            if isFullExtraction {
                self?.handlePostExtractionArchive(archive.url, succeeded: true)
                if ExtractionPreferences.autoClose {
                    self?.closeArchive(showWindow: !autoExtract)
                }
            }
        }
    }

    nonisolated private func extractStaged(
        archive: ArchiveContents,
        selectedPaths: [String],
        excludedPaths: [String],
        password: String?,
        destinationParent: URL,
        progress: @escaping ArchiveEngine.ProgressHandler
    ) async throws -> (url: URL, filtered: Int) {
        let fm = FileManager.default
        let cache = fm.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("OneZip", isDirectory: true)
            .appendingPathComponent("Extract-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: cache, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: cache) }
        try await runEngineExtraction(
            archive: archive,
            selectedPaths: selectedPaths,
            excludedPaths: excludedPaths,
            password: password,
            staging: cache,
            progress: progress
        )
        var filtered = 0
        if ExtractionPreferences.filterJunk {
            filtered = removeJunkFiles(at: cache, preservedTopLevel: Set(selectedPaths.map {
                $0.split(separator: "/").first.map(String.init) ?? $0
            }))
        }
        let finalURL = try ExtractionOrganizer.apply(
            staging: cache,
            archiveBaseName: archive.url.deletingPathExtension().lastPathComponent,
            destinationParent: destinationParent,
            excludeNames: [".DS_Store"]
        )
        return (finalURL, filtered)
    }

    nonisolated private func runEngineExtraction(
        archive: ArchiveContents,
        selectedPaths: [String],
        excludedPaths: [String],
        password: String?,
        staging: URL,
        progress: @escaping ArchiveEngine.ProgressHandler
    ) async throws {
        let engine = ArchiveEngine.shared
        let normalizedSelection = normalizeSelection(selectedPaths)
        let isZIP = archive.url.pathExtension.lowercased() == "zip"
        let usesNativeParallel = ExtractionPreferences.parallelZIP
            && isZIP
            && (password == nil || archive.encryptedCount == 0)
        let concurrency = usesNativeParallel
            ? ParallelExtractionPlanner.cpuLimit(configured: ExtractionPreferences.cpuLimit)
            : 0
        try await engine.extract(
            ExtractionRequest(
                archiveURL: archive.url,
                destinationURL: staging,
                selectedPaths: normalizedSelection,
                excludedPaths: excludedPaths,
                legacyEncoding: archive.legacyEncoding,
                password: password,
                concurrency: concurrency,
                parallelZIP: ExtractionPreferences.parallelZIP
            ),
            progress: progress
        )
    }

    nonisolated private func normalizeSelection(_ paths: [String]) -> [String] {
        let unique = Array(Set(paths)).sorted()
        return unique.filter { path in
            !unique.contains { other in
                other != path && path.hasPrefix(other + "/")
            }
        }
    }

    nonisolated private func removeJunkFiles(at root: URL, preservedTopLevel: Set<String>) -> Int {
        let fm = FileManager.default
        var removed = 0
        let junkNames: Set<String> = [
            ".DS_Store", "Thumbs.db", "desktop.ini", "Icon\r",
            ".VolumeIcon.icns"
        ]
        guard let enumerator = fm.enumerator(
            at: root,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: []
        ) else { return 0 }
        var toRemove: [URL] = []
        for case let url as URL in enumerator {
            let rel = url.path.hasPrefix(root.path + "/")
                ? String(url.path.dropFirst(root.path.count + 1))
                : url.lastPathComponent
            let top = rel.split(separator: "/").first.map(String.init) ?? rel
            if preservedTopLevel.contains(top) { continue }
            let name = url.lastPathComponent
            let values = try? url.resourceValues(forKeys: [.isDirectoryKey])
            let isDir = values?.isDirectory ?? false
            if isDir && name.lowercased().hasSuffix(".app") {
                enumerator.skipDescendants()
                continue
            }
            if name == "__MACOSX" || name == ".Trashes" || name == ".fseventsd"
                || name == ".Spotlight-V100" || name.hasPrefix("._") || junkNames.contains(name)
                || (rel.split(separator: "/").contains("__MACOSX")) {
                toRemove.append(url)
                if isDir { enumerator.skipDescendants() }
            }
        }
        for url in toRemove {
            if (try? fm.removeItem(at: url)) != nil { removed += 1 }
        }
        return removed
    }

    private func handleInstalledArchive(_ sourceArchive: URL) {
        let action = UserDefaults.standard.string(forKey: "installArchiveAction") ?? "keep"
        switch action {
        case "trash":
            trashArchiveAfterExtraction(sourceArchive)
        case "ask":
            let alert = NSAlert()
            alert.alertStyle = .informational
            alert.messageText = "安装完成"
            alert.informativeText = LF("“%@”已安装成功。要把原安装包移入废纸篓吗？", sourceArchive.lastPathComponent)
            alert.addButton(withTitle: "保留")
            alert.addButton(withTitle: "移入废纸篓")
            if alert.runModal() == .alertSecondButtonReturn {
                trashArchiveAfterExtraction(sourceArchive)
            }
        default:
            break
        }
        let autoClose = UserDefaults.standard.bool(forKey: "installAutoClose")
        if autoClose,
           archive?.url.standardizedFileURL == sourceArchive.standardizedFileURL {
            closeArchive()
        }
    }

    private func handlePostExtractionArchive(_ archiveURL: URL, succeeded: Bool) {
        guard succeeded else { return }
        // 恢复视图的解压可能不完整，不引导把原压缩包移入废纸篓。
        if archive?.isRecovered == true { return }
        let action = ExtractionPreferences.postExtractAction
        switch action {
        case .keep:
            return
        case .ask:
            let alert = NSAlert()
            alert.alertStyle = .informational
            alert.messageText = "解压完成"
            if !self.externalEditSessions.isEmpty || !self.pendingCreatePaths.isEmpty {
                self.alert = AppAlert(
                    title: "有未保存的压缩包修改",
                    message: "当前还有外部编辑未写回或待创建项目，已阻止把原压缩包移入废纸篓。请先保存并关闭相关编辑后再操作。"
                )
                return
            }
            alert.informativeText = "“\(archiveURL.lastPathComponent)”已全部解压成功。要把原压缩包移入废纸篓吗？"
            alert.addButton(withTitle: "保留")
            alert.addButton(withTitle: "移入废纸篓")
            guard alert.runModal() == .alertSecondButtonReturn else { return }
            trashArchiveAfterExtraction(archiveURL)
        case .trash:
            trashArchiveAfterExtraction(archiveURL)
        }
    }

    private func trashArchiveAfterExtraction(_ url: URL) {
        let path = url.standardizedFileURL.path
        let models = ([AppModel.shared] + WindowRegistry.shared.allModels() + MiniWindowController.shared.allModels)
        let isRecovered = (archive?.url.standardizedFileURL.path == path && archive?.isRecovered == true)
            || models.contains {
                $0.archive?.url.standardizedFileURL.path == path && $0.archive?.isRecovered == true
            }
        if isRecovered {
            alert = AppAlert(
                title: "已保留原压缩包",
                message: LF("“%@”是从受损目录恢复出的压缩包，已保留原文件，不会自动移入废纸篓。", url.lastPathComponent)
            )
            return
        }
        for model in models where model.archive?.url.standardizedFileURL.path == path && model.isBusy {
            alert = AppAlert(
                title: "无法移入废纸篓",
                message: "“\(url.lastPathComponent)”仍有活动任务或未保存修改，已保留原压缩包。"
            )
            return
        }
        if ProgressCenter.shared.activeCount > 0 {
            alert = AppAlert(
                title: "无法移入废纸篓",
                message: "当前仍有活动任务，已保留原压缩包。"
            )
            return
        }
        do {
            try fileManager.trashItem(at: url, resultingItemURL: nil)
        } catch {
            alert = AppAlert(
                title: "无法移入废纸篓",
                message: "“\(url.lastPathComponent)”移入废纸篓失败。",
                details: error.localizedDescription
            )
        }
    }

    private func defaultExtractionDestination(for archive: ArchiveContents) -> URL {
        let raw = UserDefaults.standard.string(
            forKey: "defaultExtractionLocation"
        )
        let legacyDownloads = UserDefaults.standard.bool(
            forKey: "extractToDownloads"
        )
        let mode = ExtractionLocation(rawValue: raw ?? "")
            ?? (legacyDownloads ? .downloads : .archiveFolder)
        switch mode {
        case .archiveFolder:
            return archive.url.deletingLastPathComponent()
        case .downloads:
            return fileManager.urls(
                for: .downloadsDirectory,
                in: .userDomainMask
            )[0]
        case .custom:
            let path = UserDefaults.standard.string(
                forKey: "customExtractionDirectory"
            ) ?? ""
            if !path.isEmpty, fileManager.fileExists(atPath: path) {
                return URL(fileURLWithPath: path, isDirectory: true)
            }
            return archive.url.deletingLastPathComponent()
        }
    }

    private func archiveEntries(
        for paths: [String],
        in archive: ArchiveContents
    ) -> [ArchiveEntry] {
        guard !paths.isEmpty else { return archive.entries }
        return archive.entries.filter { entry in
            paths.contains { path in
                entry.path == path || entry.path.hasPrefix(path + "/")
            }
        }
    }

    /// F15：TAR 稀疏文件按实际占用块估算（Apparent Size 可能远大于磁盘实际占用）。
    private func estimatedExtractionBytes(
        for entries: [ArchiveEntry],
        in archive: ArchiveContents
    ) -> Int64 {
        let isTar = archive.formatName.uppercased().contains("TAR")
            || ["tar", "tar.gz", "tgz", "tar.bz2", "tbz2", "tar.xz", "txz", "tar.zst"].contains(
                archive.url.pathExtension.lowercased()
            )
            || archive.url.lastPathComponent.lowercased().hasSuffix(".tar")
        let block: Int64 = 4096
        return entries.filter { !$0.isDirectory }.reduce(Int64(0)) { total, entry in
            if isTar, let packed = entry.packedSize, packed >= 0, packed < entry.size {
                let allocated = max(
                    block,
                    packed > Int64.max - block ? Int64.max : ((packed + block - 1) / block) * block
                )
                return total.saturatedAdding(allocated)
            }
            return total.saturatedAdding(entry.size)
        }
    }

    /// F15：保存归档时优先原子替换；exFAT / SMB / iCloud 等不支持时改为“备份旧文件→移入新文件→删备份”，
    /// 失败则恢复旧文件，避免旧逻辑先删原文件导致数据丢失。
    private func replaceFileSafely(at originalURL: URL, with temporaryURL: URL) throws {
        do {
            _ = try fileManager.replaceItemAt(
                originalURL,
                withItemAt: temporaryURL,
                backupItemName: nil,
                options: []
            )
            return
        } catch {
            // 回退路径
        }
        let parent = originalURL.deletingLastPathComponent()
        let backupURL = parent.appendingPathComponent(
            ".onezip-backup-\(UUID().uuidString).\(originalURL.pathExtension)"
        )
        var movedOriginal = false
        if fileManager.fileExists(atPath: originalURL.path) {
            do {
                try fileManager.moveItem(at: originalURL, to: backupURL)
                movedOriginal = true
            } catch {
                // 某些云盘/SMB 不允许重命名旧文件：尝试复制备份后删除
                try fileManager.copyItem(at: originalURL, to: backupURL)
                movedOriginal = true
                try? fileManager.removeItem(at: originalURL)
            }
        }
        do {
            do {
                try fileManager.moveItem(at: temporaryURL, to: originalURL)
            } catch {
                try fileManager.copyItem(at: temporaryURL, to: originalURL)
                try? fileManager.removeItem(at: temporaryURL)
            }
            if movedOriginal {
                try? fileManager.removeItem(at: backupURL)
            }
        } catch {
            // 只要发布没有明确成功，就清理目标路径上可能残留的半成品，再恢复旧文件。
            if fileManager.fileExists(atPath: originalURL.path) {
                try? fileManager.removeItem(at: originalURL)
            }
            if movedOriginal {
                do {
                    try fileManager.moveItem(at: backupURL, to: originalURL)
                } catch {
                    try? fileManager.copyItem(at: backupURL, to: originalURL)
                }
            }
            throw error
        }
    }

    private func confirmExtractionIfNeeded(
        archive: ArchiveContents,
        entries: [ArchiveEntry],
        destination: URL,
        capacity: Int64?
    ) -> Bool {
        let totalSize = estimatedExtractionBytes(for: entries, in: archive)
        let unsafeLinks = entries.filter {
            $0.isSymbolicLink && !isSafeLink($0)
        }
        let unsafeNames = entries.filter {
            $0.path.split(separator: "/").contains { component in
                ArchiveNameSanitizer.filesystemName(String(component)) != component
            }
        }
        let requiresPassword = archive.isEncrypted && sessionPassword == nil
        let isLarge = totalSize >= 1024 * 1024 * 1024
        let hasManyFiles = entries.count >= 1000
        // 压缩炸弹：展开量很大且压缩比异常（>100 倍）时也先让人确认，避免一键把盘写满。
        let packedTotal = entries.reduce(Int64(0)) { partial, entry in
            partial.saturatedAdding(entry.packedSize ?? 0)
        }
        let compressionRatio: Double = packedTotal > 0
            ? Double(totalSize) / Double(packedTotal)
            : 1
        let isSuspiciousRatio = compressionRatio >= 100
            && totalSize >= 256 * 1024 * 1024
        guard isLarge || hasManyFiles || requiresPassword || isSuspiciousRatio
            || !unsafeLinks.isEmpty || !unsafeNames.isEmpty else {
            return true
        }

        let alert = NSAlert()
        alert.alertStyle = unsafeLinks.isEmpty && unsafeNames.isEmpty && !isSuspiciousRatio
            ? .informational
            : .warning
        alert.messageText = "确认解压"
        let capacityText = capacity.map {
            ByteCountFormatter.string(fromByteCount: $0, countStyle: .file)
        } ?? L("未知")
        let pathText = entries.allSatisfy { ArchivePathValidator.isSafe($0.path) }
            ? L("未发现") : L("已发现")
        let linkText = unsafeLinks.isEmpty
            ? L("未发现") : LF("%lld 个，将跳过", unsafeLinks.count)
        let nameText = unsafeNames.isEmpty
            ? L("未发现") : LF("%lld 个，将安全改名", unsafeNames.count)
        alert.informativeText = LF(
            "格式：%@\n文件数量：%lld\n预计大小：%@\n密码：%@\n目标剩余空间：%@\n危险路径：%@\n外部符号链接：%@\n异常显示名称：%@\n\n目标位置：%@",
            archive.formatName,
            entries.count,
            ByteCountFormatter.string(fromByteCount: totalSize, countStyle: .file),
            requiresPassword ? L("需要密码") : L("无需输入密码"),
            capacityText,
            pathText,
            linkText,
            nameText,
            destination.path
        )
        if isSuspiciousRatio {
            alert.informativeText += "\n\n" + LF(
                "压缩比异常：展开后约是压缩包的 %.0f 倍，可能是压缩炸弹，请确认目标磁盘容量充足。",
                compressionRatio
            )
        }
        alert.addButton(withTitle: "继续解压")
        alert.addButton(withTitle: "取消")
        return alert.runModal() == .alertFirstButtonReturn
    }

    @discardableResult
    private func sanitizeExtractedNames(at root: URL) -> Int {
        guard let enumerator = fileManager.enumerator(
            at: root,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: []
        ) else {
            return 0
        }
        var urls: [URL] = []
        while let url = enumerator.nextObject() as? URL {
            urls.append(url)
        }
        var renamed = 0
        for url in urls.sorted(by: { $0.pathComponents.count > $1.pathComponents.count }) {
            let original = url.lastPathComponent
            let sanitized = ArchiveNameSanitizer.filesystemName(original)
            guard sanitized != original else { continue }
            let parent = url.deletingLastPathComponent()
            var target = parent.appendingPathComponent(sanitized)
            var index = 2
            while fileManager.fileExists(atPath: target.path) {
                let stem = (sanitized as NSString).deletingPathExtension
                let fileExtension = (sanitized as NSString).pathExtension
                let candidate = fileExtension.isEmpty
                    ? "\(stem) \(index)"
                    : "\(stem) \(index).\(fileExtension)"
                target = parent.appendingPathComponent(candidate)
                index += 1
            }
            do {
                try fileManager.moveItem(at: url, to: target)
                renamed += 1
            } catch {
                OneZipDiagnostics.log(
                    "extract",
                    "sanitizeFailed name=\(ArchiveNameSanitizer.display(original))"
                )
            }
        }
        return renamed
    }

    private func isSafeLink(_ entry: ArchiveEntry) -> Bool {
        guard let target = entry.linkTarget, !target.isEmpty else {
            return true
        }
        guard !target.hasPrefix("/"), !target.hasPrefix("\\"),
              !target.hasPrefix("~") else {
            return false
        }
        var components = entry.parentPath
            .split(separator: "/")
            .map(String.init)
        for component in target.replacingOccurrences(of: "\\", with: "/")
            .split(separator: "/") {
            if component == "." {
                continue
            }
            if component == ".." {
                guard !components.isEmpty else { return false }
                components.removeLast()
            } else {
                components.append(String(component))
            }
        }
        return true
    }

    private func runOperation(
        title: String,
        completionDestination: URL? = nil,
        work: @escaping @Sendable (@escaping ArchiveEngine.ProgressHandler) async throws -> Void,
        completion: @escaping (URL) -> Void
    ) {
        let outputURL = completionDestination ?? packagingDestinationHint
        operation = OperationState(title: title, isRunning: true)
        let taskID = ProgressCenter.shared.enqueue(
            title: title,
            work: { [weak self] report in
                guard let self else { return }
                self.operation = OperationState(title: title, isRunning: true)
                report(0, "准备")
                var attempts = 0
                while attempts < 3 {
                    do {
                        report(nil, "启动引擎")
                        try await work { [weak self] progress, detail in
                            report(progress, detail)
                            Task { @MainActor in
                                self?.operation.progress = progress
                                self?.operation.detail = detail
                            }
                        }
                        report(1, "清理")
                        return
                    } catch is CancellationError {
                        if let outputURL {
                            self.removeOperationOutput(at: outputURL)
                        }
                        throw CancellationError()
                    } catch let error as ArchiveError {
                        if (error == .passwordRequired || error == .wrongPassword) {
                            report(nil, "等待密码")
                        }
                        if (error == .passwordRequired || error == .wrongPassword),
                           attempts < 2,
                           let password = PasswordPrompt.request(
                               title: error == .wrongPassword ? "密码错误" : "需要密码",
                               message: error == .wrongPassword
                                   ? "密码不正确，请重新输入。"
                                   : "此压缩包受密码保护，请输入密码。"
                           ) {
                            if let outputURL {
                                self.removeOperationOutput(at: outputURL)
                            }
                            self.sessionPassword = password
                            self.sessionPasswordArchivePath =
                                self.archive?.url.standardizedFileURL.path
                            attempts += 1
                            continue
                        }
                        if let outputURL {
                            self.removeOperationOutput(at: outputURL)
                        }
                        throw error
                    } catch {
                        if let outputURL {
                            self.removeOperationOutput(at: outputURL)
                        }
                        throw error
                    }
                }
            },
            completion: { [weak self] id, result in
                guard let self else { return }
                self.operation = OperationState()
                self.progressTaskIDs.removeAll { $0 == id }
                self.packagingDestinationHint = nil
                switch result {
                case .success:
                    if let completionDestination {
                        completion(completionDestination)
                    } else if let outputURL {
                        completion(outputURL)
                    }
                case .failure(let error):
                    if !(error is CancellationError) {
                        self.present(error: error)
                    }
                }
            }
        )
        progressTaskIDs.append(taskID)
    }

    func editEntryWithExternalApp(_ entry: ArchiveEntry) {
        guard canEditCurrentArchive, !entry.isDirectory, !isBusy, let archive else { return }
        Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                guard let previewURL = try await self.preparePreviewFile(
                    entry: entry,
                    archive: archive,
                    allowPasswordPrompt: true
                ) else {
                    self.alert = AppAlert(title: "无法外部编辑", message: "无法从压缩包提取该文件。")
                    return
                }
                let directory = self.fileManager.temporaryDirectory
                    .appendingPathComponent("OneZipExternalEdit-\(UUID().uuidString)", isDirectory: true)
                try self.fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
                let fileURL = directory.appendingPathComponent(entry.name)
                try self.fileManager.copyItem(at: previewURL, to: fileURL)
                let archiveStamp = try? archive.url.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])
                let session = ExternalEditSession(
                    entryPath: entry.path,
                    entryName: entry.name,
                    fileURL: fileURL,
                    archiveURL: archive.url,
                    originalModDate: archiveStamp?.contentModificationDate,
                    originalSize: Int64(archiveStamp?.fileSize ?? 0),
                    lastHash: Self.hashFile(fileURL)
                )
                self.externalEditSessions[entry.path] = session
                NSWorkspace.shared.open(fileURL)
                session.monitorTask = Task { @MainActor [weak self, weak session] in
                    while !Task.isCancelled {
                        try? await Task.sleep(nanoseconds: 1_200_000_000)
                        guard let self, let session, !session.isApplying else { break }
                        let hash = Self.hashFile(session.fileURL)
                        if hash != session.lastHash, hash != nil {
                            session.lastHash = hash
                            self.autoWriteBackExternalEdit(session)
                        }
                    }
                }
            } catch {
                self.alert = AppAlert(title: "无法外部编辑", message: error.localizedDescription)
            }
        }
    }

    /// 统计目录下的普通文件数量（不含目录本身），用于解压后核对是否少了同名条目。
    nonisolated private static func copyFileInBackground(
        from source: URL,
        to destination: URL
    ) async throws {
        try await Task.detached(priority: .userInitiated) {
            try FileManager.default.copyItem(at: source, to: destination)
        }.value
    }

    nonisolated static func countRegularFiles(at root: URL) -> Int {
        let fm = FileManager.default
        guard let enumerator = fm.enumerator(
            at: root,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else { return 0 }
        var count = 0
        while let item = enumerator.nextObject() as? URL {
            let isDirectory = (try? item.resourceValues(forKeys: [.isDirectoryKey]))
                .flatMap(\.isDirectory) ?? false
            if !isDirectory { count += 1 }
        }
        return count
    }

    static func hashFile(_ url: URL) -> String? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private func autoWriteBackExternalEdit(_ session: ExternalEditSession) {
        guard !isBusy, let currentArchive = archive,
              currentArchive.url.standardizedFileURL == session.archiveURL.standardizedFileURL else { return }
        session.isApplying = true
        Task { @MainActor [weak self] in
            guard let self else { return }
            defer { session.isApplying = false }
            var destinationName = session.entryName
            let stamp = try? session.archiveURL.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])
            let changed = stamp?.contentModificationDate != session.originalModDate
                || Int64(stamp?.fileSize ?? 0) != session.originalSize
            var targetArchive = currentArchive
            if changed {
                let alert = NSAlert()
                alert.alertStyle = .warning
                alert.messageText = "压缩包在外部编辑期间被修改"
                alert.informativeText = "“\(session.archiveURL.lastPathComponent)”已被其他程序改动。请选择如何处理外部编辑的“\(session.entryName)”。"
                alert.addButton(withTitle: "同时保留副本")
                alert.addButton(withTitle: "应用到新版本")
                alert.addButton(withTitle: "重新打开包内版本")
                alert.addButton(withTitle: "取消")
                switch alert.runModal() {
                case .alertFirstButtonReturn:
                    let ext = (session.entryName as NSString).pathExtension
                    let stem = (session.entryName as NSString).deletingPathExtension
                    destinationName = ext.isEmpty ? "\(stem)（外部编辑副本）" : "\(stem)（外部编辑副本）.\(ext)"
                case .alertSecondButtonReturn:
                    if let fresh = try? await self.engine.list(archiveURL: session.archiveURL, password: self.sessionPassword) {
                        targetArchive = fresh.withComment(ArchiveCommentReader.read(from: session.archiveURL))
                        self.archive = targetArchive
                    }
                case .alertThirdButtonReturn:
                    // 以前整段用 try? 吞错误：解压或拷贝失败时界面无任何提示，还照样更新 lastHash。
                    do {
                        let fresh = try await self.engine.list(
                            archiveURL: session.archiveURL,
                            password: self.sessionPassword
                        )
                        self.archive = fresh.withComment(ArchiveCommentReader.read(from: session.archiveURL))
                        try? self.fileManager.removeItem(at: session.fileURL)
                        try self.fileManager.createDirectory(
                            at: session.fileURL.deletingLastPathComponent(),
                            withIntermediateDirectories: true
                        )
                        let ext = session.fileURL.pathExtension
                        let temp = session.fileURL.deletingLastPathComponent()
                            .appendingPathComponent("reopen-\(UUID().uuidString).\(ext)")
                        let req = ExtractionRequest(
                            archiveURL: session.archiveURL,
                            destinationURL: temp.deletingLastPathComponent()
                                .appendingPathComponent("out", isDirectory: true),
                            selectedPaths: [session.entryPath],
                            legacyEncoding: self.archive?.legacyEncoding,
                            password: self.sessionPassword
                        )
                        try await self.engine.extract(req)
                        var restored = false
                        if let enumerator = self.fileManager.enumerator(
                            at: req.destinationURL,
                            includingPropertiesForKeys: nil
                        ) {
                            while let item = enumerator.nextObject() as? URL {
                                if item.lastPathComponent == session.entryName || item.pathExtension == ext {
                                    try self.fileManager.copyItem(at: item, to: session.fileURL)
                                    restored = true
                                    break
                                }
                            }
                        }
                        guard restored else {
                            throw ArchiveError.failed(
                                "压缩包中没有找到“\(session.entryName)”，无法重新打开包内版本。"
                            )
                        }
                        session.lastHash = Self.hashFile(session.fileURL)
                        NSWorkspace.shared.open(session.fileURL)
                    } catch {
                        self.alert = AppAlert(
                            title: "无法重新打开包内版本",
                            message: error.localizedDescription
                        )
                    }
                    return
                default:
                    return
                }
            }
            let parentPath = (session.entryPath as NSString).deletingLastPathComponent
            // 在这里固化成常量，避免 @Sendable 闭包捕获可变变量。
            let targetName = destinationName
            self.beginArchiveEdit(
                archive: targetArchive,
                title: "正在自动回写外部编辑",
                selectionAfterEdit: [parentPath.isEmpty ? targetName : parentPath + "/" + targetName],
                onSuccess: { [weak self] in
                    self?.externalEditBadgePaths.insert(session.entryPath)
                    if let stamp = try? session.archiveURL.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey]) {
                        session.originalModDate = stamp.contentModificationDate
                        session.originalSize = Int64(stamp.fileSize ?? 0)
                    }
                    session.lastHash = Self.hashFile(session.fileURL)
                    OneZipNotifier.shared.operationCompleted(title: "外部编辑已自动回写", message: session.entryName)
                }
            ) { temporaryArchive, password in
                try await self.engine.addFiles(
                    to: temporaryArchive,
                    files: [session.fileURL],
                    destinationPath: parentPath,
                    destinationNames: [targetName],
                    password: password
                )
            }
            // 保存失败时保留临时文件并给出重试入口（beginArchiveEdit 会通过 alert 呈现错误）
        }
    }

    func undoArchiveEdit() {
        if isDraftArchive {
            performDraftHistorySwap(isUndo: true)
            return
        }
        performHistorySwap(isUndo: true, actionName: "撤销")
    }

    func redoArchiveEdit() {
        if isDraftArchive {
            performDraftHistorySwap(isUndo: false)
            return
        }
        performHistorySwap(isUndo: false, actionName: "重做")
    }

    private func performDraftHistorySwap(isUndo: Bool) {
        guard isDraftArchive, !isBusy, let archive else { return }
        let snapshot: DraftEditSnapshot?
        if isUndo {
            snapshot = draftUndoStack.popLast()
        } else {
            snapshot = draftRedoStack.popLast()
        }
        guard let snapshot else { return }
        let current = DraftEditSnapshot(
            entries: archive.entries,
            sources: draftEntrySources,
            selection: selection,
            currentPath: currentPath
        )
        if isUndo {
            draftRedoStack.append(current)
        } else {
            draftUndoStack.append(current)
        }
        draftEntrySources = snapshot.sources
        pendingCreatePaths = Set(snapshot.entries.map(\.id))
        self.archive = ArchiveContents(
            url: draftPlaceholderURL(),
            entries: snapshot.entries,
            formatName: "ZIP（待创建）"
        )
        selection = snapshot.selection.filter { id in
            snapshot.entries.contains { $0.id == id }
        }
        currentPath = snapshot.currentPath
        hoverPreviewCache = [:]
        previewFileCache = [:]
    }

    private func performHistorySwap(isUndo: Bool, actionName: String) {
        guard let archive, !isBusy else { return }
        let snapshot: URL?
        if isUndo { snapshot = editUndoStack.popLast() } else { snapshot = editRedoStack.popLast() }
        guard let snapshot else { return }
        guard fileManager.fileExists(atPath: snapshot.path) else {
            alert = AppAlert(title: "无法\(actionName)", message: "历史快照已不存在。")
            return
        }
        let originalURL = archive.url
        let working = originalURL.deletingLastPathComponent()
            .appendingPathComponent(".onezip-edit-\(UUID().uuidString).\(originalURL.pathExtension)")
        let currentSnapshot = makeEditSnapshotURL(fileExtension: originalURL.pathExtension)
        let password = sessionPasswordArchivePath == originalURL.standardizedFileURL.path ? sessionPassword : nil
        operation = OperationState(title: "正在\(actionName)", isRunning: true)
        ProgressCenter.shared.enqueue(title: "正在\(actionName)") { [weak self] report in
            guard let self else { return }
            report(0, "准备")
            do {
                try await Self.copyFileInBackground(from: originalURL, to: currentSnapshot)
                try await Self.copyFileInBackground(from: snapshot, to: working)
                let stagedContents = try await self.engine.list(archiveURL: working, password: password)
                let stagedComment = ArchiveCommentReader.read(from: working)
                try self.replaceFileSafely(at: originalURL, with: working)
                let updated = ArchiveContents(
                    url: originalURL,
                    entries: stagedContents.entries,
                    formatName: stagedContents.formatName,
                    legacyEncoding: stagedContents.legacyEncoding,
                    comment: stagedComment,
                    isRecovered: stagedContents.isRecovered
                )
                self.archive = updated
                self.hoverPreviewCache = [:]
                self.previewFileCache = [:]
                self.editHighlightPaths = []
                try? self.fileManager.removeItem(at: snapshot)
                if isUndo {
                    self.editRedoStack.append(currentSnapshot)
                } else {
                    self.editUndoStack.append(currentSnapshot)
                }
                report(1, "完成")
            } catch {
                try? self.fileManager.removeItem(at: working)
                try? self.fileManager.removeItem(at: currentSnapshot)
                if isUndo { self.editUndoStack.append(snapshot) } else { self.editRedoStack.append(snapshot) }
                throw error
            }
        } completion: { [weak self] id, result in
            guard let self else { return }
            self.operation = OperationState()
            self.progressTaskIDs.removeAll { $0 == id }
            if case .failure(let error) = result {
                self.alert = AppAlert(title: "\(actionName)失败", message: error.localizedDescription)
            }
        }
    }

    private func beginArchiveEdit(
        archive original: ArchiveContents,
        title: String,
        selectionAfterEdit: [String] = [],
        onSuccess: (() -> Void)? = nil,
        edit: @escaping @Sendable (URL, String?) async throws -> Void
    ) {
        if ["jar", "war", "apk"].contains(original.url.pathExtension.lowercased()) {
            let ext = original.url.pathExtension.lowercased()
            let warning = NSAlert()
            warning.alertStyle = .warning
            warning.messageText = "修改 \(ext.uppercased()) 可能破坏数字签名"
            warning.informativeText = "保存后原签名可能失效，\(ext == "jar" || ext == "war" ? "部署包也可能无法继续运行或加载" : "文件也可能无法继续运行")。是否继续？"
            warning.addButton(withTitle: "继续修改")
            warning.addButton(withTitle: "取消")
            guard warning.runModal() == .alertFirstButtonReturn else { return }
        }
        operation = OperationState(title: title, isRunning: true)
        OneZipDiagnostics.log("edit", "start")

        let originalURL = original.url
        let originalModDate = (try? originalURL.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
        let originalSize = (try? originalURL.resourceValues(forKeys: [.fileSizeKey]))?.fileSize
        let snapshotURL = makeEditSnapshotURL(fileExtension: originalURL.pathExtension)
        let temporaryURL = originalURL.deletingLastPathComponent()
            .appendingPathComponent(
                ".onezip-edit-\(UUID().uuidString).\(originalURL.pathExtension)"
            )

        let taskID = ProgressCenter.shared.enqueue(
            title: title,
            work: { [weak self] report in
                guard let self else { return }
                report(0, "准备云端文件")
                try await self.ensureCloudFileAvailable(originalURL)
                report(0, "准备")
                try await Self.copyFileInBackground(from: originalURL, to: temporaryURL)
                do {
                    try await Self.copyFileInBackground(from: originalURL, to: snapshotURL)
                } catch {
                    try? self.fileManager.removeItem(at: temporaryURL)
                    throw ArchiveError.failed(
                        LF("无法创建撤销快照，已取消编辑，原压缩包未改动：%@", error.localizedDescription)
                    )
                }

                var password = original.isEncrypted
                    && self.sessionPasswordArchivePath == originalURL.standardizedFileURL.path
                    ? self.sessionPassword
                    : nil
                var triedSavedPassword = false
                var lastError: Error = ArchiveError.cancelled
                for attempt in 0..<3 {
                    var editApplied = false
                    do {
                        report(nil, "启动引擎")
                        // 保存前校验：源压缩包在编辑期间被其他程序修改时先询问
                        let currentModDate = (try? originalURL.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
                        let currentSize = (try? originalURL.resourceValues(forKeys: [.fileSizeKey]))?.fileSize
                        if currentModDate != originalModDate || currentSize != originalSize {
                            let conflict = NSAlert()
                            conflict.alertStyle = .warning
                            conflict.messageText = "源压缩包在编辑期间被外部修改"
                            conflict.informativeText = "“\(originalURL.lastPathComponent)”已被其他程序改动。继续保存会覆盖外部修改。"
                            conflict.addButton(withTitle: "覆盖外部修改")
                            conflict.addButton(withTitle: "取消保存")
                            guard conflict.runModal() == .alertFirstButtonReturn else {
                                throw ArchiveError.cancelled
                            }
                        }
                        try await edit(temporaryURL, password)
                        editApplied = true
                        report(nil, "核对新压缩包")
                        // 先验证临时产物，再覆盖原压缩包；验证失败时原包不会被改动。
                        let stagedContents = try await self.engine.list(
                            archiveURL: temporaryURL,
                            password: password
                        )
                        let stagedComment = ArchiveCommentReader.read(from: temporaryURL)
                        report(nil, "发布")
                        try self.replaceFileSafely(at: originalURL, with: temporaryURL)
                        report(nil, "清理")
                        let updated = ArchiveContents(
                            url: originalURL,
                            entries: stagedContents.entries,
                            formatName: stagedContents.formatName,
                            legacyEncoding: stagedContents.legacyEncoding,
                            comment: stagedComment,
                            isRecovered: stagedContents.isRecovered
                        )
                        self.archive = updated
                        self.hoverPreviewCache = [:]
                        self.previewFileCache = [:]
                        self.editHighlightPaths = Set(selectionAfterEdit)
                        self.editUndoStack.append(snapshotURL)
                        if self.editUndoStack.count > 20 {
                            let removed = self.editUndoStack.removeFirst()
                            try? self.fileManager.removeItem(at: removed)
                        }
                        for redo in self.editRedoStack {
                            try? self.fileManager.removeItem(at: redo)
                        }
                        self.editRedoStack.removeAll()
                        self.sessionPassword = password
                        self.sessionPasswordArchivePath =
                            originalURL.standardizedFileURL.path
                        self.rememberPassword(password, for: originalURL)
                        if !updated.entries.contains(where: { $0.path == self.currentPath }) {
                            self.currentPath = ""
                        }
                        self.selection = Set(
                            updated.entries
                                .filter { selectionAfterEdit.contains($0.path) }
                                .map(\.id)
                        )
                        return
                    } catch let error as ArchiveError {
                        lastError = error
                        if (error == .passwordRequired || error == .wrongPassword),
                           attempt < 2,
                           !editApplied {
                            if !triedSavedPassword {
                                triedSavedPassword = true
                                password = await self.savedPassword(for: originalURL)
                                if password != nil {
                                    continue
                                }
                            }
                            guard
                           let entered = PasswordPrompt.request(
                               title: error == .wrongPassword ? "密码错误" : "需要密码",
                               message: "请输入“\(originalURL.lastPathComponent)”的密码。"
                           ) else {
                                try? self.fileManager.removeItem(at: temporaryURL)
                                try? self.fileManager.removeItem(at: snapshotURL)
                                throw error
                            }
                            password = entered
                            continue
                        }
                        try? self.fileManager.removeItem(at: temporaryURL)
                        try? self.fileManager.removeItem(at: snapshotURL)
                        throw error
                    } catch {
                        let preserved = originalURL.deletingLastPathComponent()
                            .appendingPathComponent(".onezip-unsaved-\(UUID().uuidString).\(originalURL.pathExtension)")
                        if (try? self.fileManager.copyItem(at: temporaryURL, to: preserved)) != nil {
                            self.alert = AppAlert(
                                title: "保存失败，已保留未保存内容",
                                message: "写入压缩包失败：\(error.localizedDescription)\n未保存内容已保留在：\(preserved.path)\n可稍后重试或手动恢复。"
                            )
                        }
                        try? self.fileManager.removeItem(at: temporaryURL)
                        try? self.fileManager.removeItem(at: snapshotURL)
                        throw error
                    }
                }
                try? self.fileManager.removeItem(at: temporaryURL)
                try? self.fileManager.removeItem(at: snapshotURL)
                throw lastError
            },
            completion: { [weak self] id, result in
                guard let self else { return }
                self.operation = OperationState()
                self.progressTaskIDs.removeAll { $0 == id }
                switch result {
                case .success:
                    onSuccess?()
                    OneZipDiagnostics.log(
                        "edit",
                        "finish format=\(originalURL.pathExtension.lowercased()) entries=\(self.archive?.entries.count ?? 0)"
                    )
                    OneZipNotifier.shared.operationCompleted(
                        title: "压缩包已更新",
                        message: originalURL.lastPathComponent
                    )
                case .failure(let error):
                    if !(error is CancellationError) {
                        OneZipDiagnostics.log(
                            "edit",
                            "failed error=\(error.localizedDescription)"
                        )
                        self.present(error: error)
                    }
                }
            }
        )
        progressTaskIDs.append(taskID)
    }

    private var packagingDestinationHint: URL?
    private var lastPerItemJob: PerItemPackagingJob?
    private var lastPerItemFailedSources: [URL] = []
    private var perItemReservedDestinations: Set<String> = []
    private var lastPerItemOutcome: PerItemPackagingOutcome?

    private func extractToCache(
        entry: ArchiveEntry,
        archive: ArchiveContents,
        purpose: String
    ) async throws -> URL {
        let directory = cacheRoot
            .appendingPathComponent(purpose, isDirectory: true)
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        try? fileManager.setAttributes(
            [.posixPermissions: 0o700],
            ofItemAtPath: directory.path
        )
        await previewExtractionLimiter.acquire()
        do {
            guard !Task.isCancelled else {
                await previewExtractionLimiter.release()
                throw ArchiveError.cancelled
            }
            try await engine.extract(
                ExtractionRequest(
                    archiveURL: archive.url,
                    destinationURL: directory,
                    selectedPaths: [entry.path],
                    legacyEncoding: archive.legacyEncoding,
                    password: sessionPassword
                )
            )
            rememberPassword(sessionPassword, for: archive.url)
            await previewExtractionLimiter.release()
            return directory
        } catch {
            await previewExtractionLimiter.release()
            try? fileManager.removeItem(at: directory)
            throw error
        }
    }

    private func extractToCachePromptingIfNeeded(
        entry: ArchiveEntry,
        archive: ArchiveContents,
        purpose: String
    ) async throws -> URL {
        guard !(isIndexing && !isArchiveFullyIndexed) else {
            throw ArchiveError.failed("正在建立文件索引，暂时不能预览、拖出或打开。")
        }
        var enteredPassword: String?
        for attempt in 0..<3 {
            do {
                let directory = try await extractToCache(
                    entry: entry,
                    archive: archive,
                    purpose: purpose
                )
                if let enteredPassword {
                    rememberPassword(enteredPassword, for: archive.url)
                }
                return directory
            } catch let error as ArchiveError {
                guard error == .passwordRequired || error == .wrongPassword,
                      attempt < 2 else {
                    throw error
                }
                guard let password = PasswordPrompt.request(
                    title: error == .wrongPassword ? "密码错误" : "需要密码",
                    message: "请输入“\(archive.url.lastPathComponent)”的密码。"
                ) else {
                    throw ArchiveError.cancelled
                }
                enteredPassword = password
                sessionPassword = password
                sessionPasswordArchivePath = archive.url.standardizedFileURL.path
            }
        }
        throw ArchiveError.cancelled
    }

    private func findExtractedItem(
        for entry: ArchiveEntry,
        in directory: URL
    ) -> URL? {
        let exact = entry.path.split(separator: "/").reduce(directory) {
            $0.appendingPathComponent(String($1))
        }
        if fileManager.fileExists(atPath: exact.path) {
            touchCacheFile(exact)
            return exact
        }
        guard let enumerator = fileManager.enumerator(
            at: directory,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else {
            return nil
        }
        var suffixMatches: [URL] = []
        var nameMatches: [URL] = []
        for case let url as URL in enumerator {
            let relative = url.path.replacingOccurrences(
                of: directory.path + "/",
                with: ""
            )
            if relative == entry.path {
                return url
            }
            if relative.hasSuffix("/" + entry.path)
                || entry.path.hasSuffix("/" + relative) {
                suffixMatches.append(url)
            }
            if url.lastPathComponent == entry.name {
                nameMatches.append(url)
            }
        }
        return suffixMatches.first
            ?? (nameMatches.count == 1 ? nameMatches[0] : nil)
    }

    static func renderPDFFirstPage(_ url: URL, maxSize: NSSize = NSSize(width: 720, height: 520)) -> NSImage? {
        guard let document = PDFDocument(url: url), let page = document.page(at: 0) else { return nil }
        let bounds = page.bounds(for: .mediaBox)
        guard bounds.width > 0, bounds.height > 0 else { return nil }
        let scale = min(maxSize.width / bounds.width, maxSize.height / bounds.height, 2.0)
        let size = NSSize(width: max(1, bounds.width * scale), height: max(1, bounds.height * scale))
        let image = NSImage(size: size)
        image.lockFocus()
        NSColor.white.setFill()
        NSRect(origin: .zero, size: size).fill()
        if let context = NSGraphicsContext.current?.cgContext {
            context.saveGState()
            context.scaleBy(x: scale, y: scale)
            page.draw(with: .mediaBox, to: context)
            context.restoreGState()
        }
        image.unlockFocus()
        return image
    }

    private func generateThumbnail(for url: URL) async throws -> NSImage? {
        let request = QLThumbnailGenerator.Request(
            fileAt: url,
            size: NSSize(width: 480, height: 320),
            scale: NSScreen.main?.backingScaleFactor ?? 2,
            representationTypes: [.thumbnail, .lowQualityThumbnail]
        )
        return try await withCheckedThrowingContinuation { continuation in
            QLThumbnailGenerator.shared.generateBestRepresentation(for: request) { representation, error in
                if let error {
                    continuation.resume(throwing: error)
                } else {
                    continuation.resume(returning: representation?.nsImage)
                }
            }
        }
    }

    func quickExtractToChosenDirectory(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        let panel = NSOpenPanel()
        panel.title = "选择快速解压位置"
        panel.prompt = "解压到此处"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let dir = panel.url else { return }
        quickExtractArchives(urls, destinationParent: dir)
    }

    /// 压缩包检验（可多选），结果显示在独立结果窗口。
    func verifyArchives(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        let archives = urls.filter { ArchiveFormat.archiveExtensions.contains($0.pathExtension.lowercased()) || SplitVolumeResolver.isSplitVolume($0) }
        guard !archives.isEmpty else { return }
        operation = OperationState(title: "正在检验压缩包", isRunning: true)
        let box = VerificationBox(count: archives.count)
        for url in archives {
            let taskID = ProgressCenter.shared.enqueue(
                title: "检验 \(url.lastPathComponent)",
                work: { [weak self] report in
                    guard let self else { return }
                    report(0.05, "准备")
                    let missing = SplitVolumeResolver.missingVolumes(for: url)
                    if !missing.isEmpty {
                        box.record(url: url, outcome: .failed, detail: "缺少分卷：\(missing.map(\.lastPathComponent).joined(separator: "、"))")
                        return
                    }
                    var password: String?
                    var triedSaved = false
                    for attempt in 0..<3 {
                        do {
                            try await self.engine.testArchive(url, password: password)
                            box.record(url: url, outcome: .passed, detail: "格式、密码和 CRC 数据检查通过。")
                            return
                        } catch let error as ArchiveError {
                            if (error == .passwordRequired || error == .wrongPassword), attempt < 2 {
                                if !triedSaved {
                                    triedSaved = true
                                    password = await self.savedPassword(for: url)
                                    if password != nil { continue }
                                }
                                guard let entered = PasswordPrompt.request(
                                    title: error == .wrongPassword ? "密码错误" : "需要密码",
                                    message: "请输入“\(url.lastPathComponent)”的密码。",
                                    allowSkip: true
                                ) else {
                                    box.record(url: url, outcome: .incomplete, detail: "需要密码，已跳过。")
                                    return
                                }
                                password = entered
                                continue
                            }
                            box.record(url: url, outcome: .failed, detail: error.localizedDescription)
                            return
                        } catch {
                            box.record(url: url, outcome: .failed, detail: error.localizedDescription)
                            return
                        }
                    }
                    box.record(url: url, outcome: .incomplete, detail: "未能在重试次数内完成检验。")
                },
                completion: { [weak self] id, result in
                    guard let self else { return }
                    if case .failure(let error) = result {
                        if !(error is CancellationError) {
                            box.record(url: url, outcome: .incomplete, detail: error.localizedDescription)
                        }
                    }
                    if box.finishOne() {
                        self.operation = OperationState()
                        let sorted = archives.compactMap { box.item(for: $0) }
                        P3Panels.showVerification(VerificationResult(items: sorted))
                    }
                }
            )
            progressTaskIDs.append(taskID)
        }
    }

    // MARK: - P3 磁盘映像 / 快速安装

    func openDiskImage(_ url: URL) {
        guard let volume = DiskImageManager.shared.mount(url) else {
            let apply = {
                guard let volume = DiskImageManager.shared.mount(url, acceptLicense: true) else {
                    self.alert = AppAlert(
                        title: "无法挂载磁盘映像",
                        message: "“\(url.lastPathComponent)”挂载失败，可能已损坏或格式不受支持。"
                    )
                    return
                }
                self.diskImageBrowser = DiskImageBrowserModel(volume: volume, items: [])
            }
            let alert = NSAlert()
            alert.messageText = "磁盘映像许可协议"
            alert.informativeText = "挂载“\(url.lastPathComponent)”前需要同意磁盘映像中的许可协议。是否同意并继续挂载？"
            alert.addButton(withTitle: "同意并挂载")
            alert.addButton(withTitle: "拒绝")
            if alert.runModal() == .alertFirstButtonReturn {
                apply()
            }
            return
        }
        diskImageBrowser = DiskImageBrowserModel(volume: volume, items: [])
        showMainWindow()
    }

    func installFromDiskImage(_ url: URL) async {
        let ext = url.pathExtension.lowercased()
        if ext == "app" {
            await installApplication(from: url)
        } else if ext == "pkg" {
            await installPackage(at: url)
        }
    }

    func installArchiveApplication(entry: ArchiveEntry) {
        guard let archive else { return }
        let staging = fileManager.temporaryDirectory
            .appendingPathComponent("OneZipInstall-\(UUID().uuidString)", isDirectory: true)
        operation = OperationState(title: "正在准备安装", isRunning: true)
        let taskID = ProgressCenter.shared.enqueue(
            title: "正在准备安装 \(entry.name)",
            work: { [weak self] report in
                guard let self else { return }
                try self.fileManager.createDirectory(at: staging, withIntermediateDirectories: true)
                report(0.1, "正在解压应用")
                try await self.engine.extract(
                    ExtractionRequest(
                        archiveURL: archive.url,
                        destinationURL: staging,
                        selectedPaths: [entry.path],
                        legacyEncoding: archive.legacyEncoding,
                        password: self.sessionPassword
                    )
                )
                report(0.9, "解压完成")
            },
            completion: { [weak self] id, result in
                guard let self else { return }
                self.operation = OperationState()
                self.progressTaskIDs.removeAll { $0 == id }
                switch result {
                case .success:
                    if let app = self.findApplication(in: staging) {
                        Task { await self.installApplication(from: app, cleanup: staging, sourceArchive: archive.url) }
                    } else if let pkg = self.findPackage(in: staging) {
                        Task {
                            await self.installPackage(at: pkg, cleanup: staging, sourceArchive: archive.url)
                        }
                    } else {
                        self.alert = AppAlert(title: "无法安装", message: "没有在所选项目中找到 .app 应用或 .pkg 安装包。")
                    }
                case .failure(let error):
                    if !(error is CancellationError) { self.present(error: error) }
                }
            }
        )
        progressTaskIDs.append(taskID)
    }

    private func findPackage(in directory: URL) -> URL? {
        let fm = fileManager
        if let items = try? fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) {
            if let pkg = items.first(where: { $0.pathExtension.lowercased() == "pkg" }) { return pkg }
        }
        if let enumerator = fm.enumerator(at: directory, includingPropertiesForKeys: nil) {
            for case let url as URL in enumerator where url.pathExtension.lowercased() == "pkg" {
                return url
            }
        }
        return nil
    }

    func revealSourceArchive() {
        guard let archive else { return }
        NSWorkspace.shared.activateFileViewerSelecting([archive.url])
    }

    func shareSourceArchive() {
        guard let archive else { return }
        shareFiles([archive.url], anchorView: WindowActions.targetWindow?.contentView)
    }

    func shareSelectedEntries() {
        guard let archive, !selectedEntries.isEmpty else { return }
        if !(isIndexing && !isArchiveFullyIndexed), isArchiveFullyLocked {
            presentEncryptedUnlockPrompt { [weak self] in
                self?.shareSelectedEntries()
            }
            return
        }
        guard confirmRecoveryPreviewIfNeeded(for: archive) else { return }
        let entries = selectedEntries
        Task {
            do {
                var urls: [URL] = []
                for entry in entries {
                    let directory = try await extractToCachePromptingIfNeeded(
                        entry: entry,
                        archive: archive,
                        purpose: "Share"
                    )
                    if let url = findExtractedItem(for: entry, in: directory) {
                        urls.append(url)
                    }
                }
                guard !urls.isEmpty else { return }
                shareFiles(urls, anchorView: WindowActions.targetWindow?.contentView)
            } catch {
                present(error: error)
            }
        }
    }

    private func shareFiles(_ urls: [URL], anchorView: NSView?) {
        guard !urls.isEmpty else { return }
        let picker = NSSharingServicePicker(items: urls)
        sharingPicker = picker
        if let view = anchorView {
            picker.show(
                relativeTo: NSRect(x: view.bounds.midX, y: view.bounds.midY, width: 1, height: 1),
                of: view,
                preferredEdge: .minY
            )
        } else {
            picker.show(relativeTo: .zero, of: NSApp.mainWindow?.contentView ?? NSView(), preferredEdge: .minY)
        }
    }

    func removeRecentArchive(_ url: URL) {
        recentArchives.removeAll { $0.standardizedFileURL == url.standardizedFileURL }
        UserDefaults.standard.set(recentArchives.map(\.path), forKey: "recentArchivePaths")
    }

    private func findApplication(in directory: URL) -> URL? {
        let fm = fileManager
        if let items = try? fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) {
            if let app = items.first(where: { $0.pathExtension.lowercased() == "app" }) { return app }
        }
        if let enumerator = fm.enumerator(at: directory, includingPropertiesForKeys: nil) {
            for case let url as URL in enumerator where url.pathExtension.lowercased() == "app" {
                return url
            }
        }
        return nil
    }

    func installApplication(from appURL: URL, cleanup: URL? = nil, sourceArchive: URL? = nil) async {
        let appName = appURL.lastPathComponent
        let dest = URL(fileURLWithPath: "/Applications").appendingPathComponent(appName)
        let fm = fileManager
        let exists = fm.fileExists(atPath: dest.path)
        if exists {
            let alert = NSAlert()
            alert.messageText = "替换“\(appName)”？"
            alert.informativeText = "“应用程序”中已有同名应用。替换会移除旧版本。"
            alert.addButton(withTitle: "替换")
            alert.addButton(withTitle: "取消")
            guard alert.runModal() == .alertFirstButtonReturn else { return }
        }
        let signed = (try? runProcess("/usr/bin/codesign", ["-dv", "--deep", appURL.path]))?.contains("Signature") ?? false
        if !signed {
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = "应用未签名或未通过公证"
            alert.informativeText = "“\(appName)”没有可验证的签名。请只安装来自可信来源的应用。仍要继续吗？"
            alert.addButton(withTitle: "仍然安装")
            alert.addButton(withTitle: "取消")
            guard alert.runModal() == .alertFirstButtonReturn else { return }
        }
        operation = OperationState(title: "正在安装 \(appName)", isRunning: true)
        let taskID = ProgressCenter.shared.enqueue(
            title: "安装 \(appName)",
            work: { [weak self] report in
                guard let self else { return }
                report(0.1, "准备安装")
                if fm.fileExists(atPath: dest.path) { try fm.trashItem(at: dest, resultingItemURL: nil) }
                report(0.4, "复制到应用程序")
                try fm.copyItem(at: appURL, to: dest)
                if UserDefaults.standard.bool(forKey: "removeQuarantineAfterExtract") {
                    _ = try? self.runProcess("/usr/bin/xattr", ["-dr", "com.apple.quarantine", dest.path])
                }
                report(1, "完成")
            },
            completion: { [weak self] id, result in
                guard let self else { return }
                self.operation = OperationState()
                self.progressTaskIDs.removeAll { $0 == id }
                if let cleanup { try? self.fileManager.removeItem(at: cleanup) }
                switch result {
                case .success:
                    OneZipNotifier.shared.operationCompleted(title: "安装完成", message: appName)
                    self.alert = AppAlert(title: "安装完成", message: "“\(appName)”已安装到“应用程序”。")
                    if let sourceArchive, sourceArchive != appURL, sourceArchive.isFileURL {
                        self.handleInstalledArchive(sourceArchive)
                    }
                case .failure(let error):
                    ErrorDetailsDialog.show(
                        title: "安装失败",
                        message: "无法安装“\(appName)”。",
                        code: "INSTALL-APP",
                        request: "复制应用到 /Applications",
                        affected: [appURL.path],
                        detail: error.localizedDescription
                    )
                }
            }
        )
        progressTaskIDs.append(taskID)
    }

    func installPackage(at pkgURL: URL, cleanup: URL? = nil, sourceArchive: URL? = nil) async {
        let alert = NSAlert()
        alert.messageText = "安装软件包“\(pkgURL.lastPathComponent)”？"
        alert.informativeText = "PKG 安装包会调用 macOS 系统安装器，可能需要管理员密码。"
        alert.addButton(withTitle: "继续安装")
        alert.addButton(withTitle: "取消")
        guard alert.runModal() == .alertFirstButtonReturn else {
            if let cleanup { try? fileManager.removeItem(at: cleanup) }
            return
        }
        operation = OperationState(title: "正在安装软件包", isRunning: true)
        let taskID = ProgressCenter.shared.enqueue(
            title: "安装 \(pkgURL.lastPathComponent)",
            work: { [weak self] report in
                guard let self else { return }
                report(0.2, "启动系统安装器")
                let result = try self.runProcess("/usr/sbin/installer", ["-pkg", pkgURL.path, "-target", "/"])
                if !result.isEmpty { report(0.9, result) }
            },
            completion: { [weak self] id, result in
                guard let self else { return }
                self.operation = OperationState()
                self.progressTaskIDs.removeAll { $0 == id }
                if let cleanup { try? self.fileManager.removeItem(at: cleanup) }
                switch result {
                case .success:
                    self.alert = AppAlert(title: "安装完成", message: "软件包“\(pkgURL.lastPathComponent)”已安装。")
                    if let sourceArchive, sourceArchive != pkgURL, sourceArchive.isFileURL {
                        self.handleInstalledArchive(sourceArchive)
                    }
                case .failure(let error):
                    ErrorDetailsDialog.show(
                        title: "安装失败",
                        message: "系统安装器未能完成安装。",
                        code: "INSTALL-PKG",
                        request: "installer -pkg",
                        affected: [pkgURL.path],
                        detail: error.localizedDescription
                    )
                }
            }
        )
        progressTaskIDs.append(taskID)
    }

    private nonisolated func runProcess(_ path: String, _ args: [String]) throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = args
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        try process.run()
        process.waitUntilExit()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        let output = String(data: data, encoding: .utf8) ?? ""
        if process.terminationStatus != 0 {
            throw ArchiveError.failed(output.isEmpty ? "命令执行失败：\(path)" : output)
        }
        return output
    }

    private func present(error: Error) {
        if case ArchiveError.cancelled = error {
            return
        }
        if let archiveError = error as? ArchiveError {
            switch archiveError {
            case .archiveCorrupted:
                alert = AppAlert(
                    title: "压缩包已损坏",
                    message: "数据校验失败、文件被截断或分卷不完整。"
                )
            case .wrongPassword:
                alert = AppAlert(title: "密码错误", message: "请重新输入压缩包密码。")
            case .passwordRequired:
                alert = AppAlert(title: "需要密码", message: "此压缩包受密码保护。")
            case .fileNotFound:
                alert = AppAlert(title: "文件不存在", message: "文件或压缩包已被移动或删除。")
            case .permissionDenied:
                alert = AppAlert(title: "没有权限", message: "OneZip 无法读取该项目。")
            case .destinationNotWritable:
                alert = AppAlert(title: "目标文件夹不可写", message: "请选择其他位置。")
            case .unsafeSymbolicLink:
                alert = AppAlert(
                    title: "压缩包包含不安全的符号链接",
                    message: "OneZip 没有继续解压，以免链接指向压缩包外部。"
                )
            case .diskFull:
                alert = AppAlert(title: "磁盘空间不足", message: "请释放空间后重试。")
            case .unsupportedMethod:
                alert = AppAlert(title: "不支持的压缩方法", message: "当前引擎无法处理此压缩包。")
            case .dragRejected:
                alert = AppAlert(title: "拖拽未完成", message: "目标位置不接受这些文件。")
            case .failed(let detail):
                let lines = detail.split(separator: "\n").map(String.init)
                alert = AppAlert(
                    title: "操作失败",
                    message: lines.first ?? detail,
                    details: lines.dropFirst().joined(separator: "\n")
                )
            default:
                alert = AppAlert(
                    title: "操作失败",
                    message: archiveError.localizedDescription
                )
            }
            let code = String(describing: archiveError)
            let affected = [self.archive?.url.path].compactMap { $0 }
            alert?.secondaryTitle = "查看详情…"
            alert?.secondaryAction = { [weak self] in
                ErrorDetailsDialog.show(
                    title: "错误详情",
                    message: archiveError.localizedDescription,
                    code: "ARCHIVE-\(code)",
                    request: "读取/处理压缩包",
                    affected: affected,
                    detail: String(describing: archiveError),
                    retry: nil
                )
                _ = self
            }
            return
        }
        let nsError = error as NSError
        if nsError.domain == NSCocoaErrorDomain {
            switch nsError.code {
            case NSFileNoSuchFileError:
                alert = AppAlert(title: "文件不存在", message: "文件已被移动或删除。")
                return
            case NSFileWriteNoPermissionError, NSFileReadNoPermissionError:
                alert = AppAlert(title: "没有权限", message: "无法读取或写入该项目。")
                return
            case NSFileWriteOutOfSpaceError:
                alert = AppAlert(title: "磁盘空间不足", message: "请释放空间后重试。")
                return
            default:
                break
            }
        }
        alert = AppAlert(
            title: "操作失败",
            message: error.localizedDescription
        )
        let affected = [self.archive?.url.path].compactMap { $0 }
        alert?.secondaryTitle = "查看详情…"
        alert?.secondaryAction = { [weak self] in
            ErrorDetailsDialog.show(
                title: "错误详情",
                message: error.localizedDescription,
                code: "ERR-\(nsError.domain):\(nsError.code)",
                request: "当前操作",
                affected: affected,
                detail: String(describing: error),
                retry: nil
            )
            _ = self
        }
    }

    private func removeOperationOutput(at url: URL) {
        try? fileManager.removeItem(at: url)
        var index = 1
        while index <= 999 {
            let volume = URL(
                fileURLWithPath: String(format: "%@.%03d", url.path, index)
            )
            guard fileManager.fileExists(atPath: volume.path) else {
                if index > 1 {
                    break
                }
                index += 1
                continue
            }
            try? fileManager.removeItem(at: volume)
            index += 1
        }
    }

    private func removeQuarantineRecursively(at root: URL) {
        removexattr(root.path, "com.apple.quarantine", 0)
        guard let enumerator = fileManager.enumerator(
            at: root,
            includingPropertiesForKeys: nil,
            options: []
        ) else {
            return
        }
        while let url = enumerator.nextObject() as? URL {
            removexattr(url.path, "com.apple.quarantine", 0)
        }
    }

    private func savedPassword(for url: URL) async -> String? {
        guard UserDefaults.standard.bool(forKey: "saveArchivePasswords") else {
            return nil
        }
        return await PasswordVault.load(
            for: url,
            requireAuthentication: UserDefaults.standard.bool(forKey: "touchIDPasswords")
        )
    }

    private func rememberPassword(_ password: String?, for url: URL) {
        guard let password, !password.isEmpty else { return }
        if UserDefaults.standard.bool(forKey: "saveArchivePasswords") {
            PasswordVault.save(password, for: url)
        }
        if UserDefaults.standard.object(forKey: "passwordBookAutoSave") as? Bool ?? true {
            PackagingPasswordBookStore.shared.add(name: url.lastPathComponent, password: password)
        }
    }

    func movePreviewTarget(step: Int) {
        guard HoverPreviewSession.shared.isActive,
              let currentPath = HoverPreviewSession.shared.currentEntryPath else { return }
        let visible = visibleEntries
        guard !visible.isEmpty else { return }
        let index = visible.firstIndex(where: { $0.path == currentPath }) ?? 0
        let nextIndex = min(max(index + step, 0), visible.count - 1)
        guard nextIndex != index else { return }
        let next = visible[nextIndex]
        selection = [next.id]
        HoverPreviewSession.shared.currentEntryPath = next.path
        HoverPreviewSession.shared.controller?.switchEntry(to: next)
    }

    private func applyDefaultView() {
        let configured = UserDefaults.standard.string(
            forKey: "defaultMainView"
        )
        viewMode = BrowserViewMode(rawValue: configured ?? "") ?? .icons
    }

    private func rememberCurrentDirectory() {
        guard let archive else { return }
        let key = archive.url.standardizedFileURL.path
        let path = currentPath
        directoryPersistenceTask?.cancel()
        directoryPersistenceTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 300_000_000)
            guard !Task.isCancelled else { return }
            var saved = UserDefaults.standard.dictionary(
                forKey: "lastArchiveDirectories"
            ) as? [String: String] ?? [:]
            saved[key] = path
            if saved.count > 80 {
                for staleKey in saved.keys.sorted().prefix(saved.count - 80) {
                    saved.removeValue(forKey: staleKey)
                }
            }
            UserDefaults.standard.set(saved, forKey: "lastArchiveDirectories")
        }
    }

    private static func savedDirectory(for archiveURL: URL) -> String? {
        let saved = UserDefaults.standard.dictionary(
            forKey: "lastArchiveDirectories"
        ) as? [String: String] ?? [:]
        return saved[archiveURL.standardizedFileURL.path]
    }

    private func rebuildArchiveIndex() {
        let entries = archive?.entries ?? []
        entriesByParent = Dictionary(grouping: entries, by: \.parentPath)
        entriesByPath = Dictionary(entries.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        visibleEntriesCache = nil
        listRowsCache = nil
    }

    /// 流式索引增量更新：只并入新条目，不重新分组已有几万条数据。
    private func appendEntriesToIndex(_ newEntries: [ArchiveEntry]) {
        for entry in newEntries {
            if entriesByPath[entry.id] == nil {
                entriesByPath[entry.id] = entry
                entriesByParent[entry.parentPath, default: []].append(entry)
            }
        }
    }

    private func rememberArchive(_ url: URL) {
        recentArchives.removeAll { $0.standardizedFileURL == url.standardizedFileURL }
        recentArchives.insert(url, at: 0)
        recentArchives = Array(recentArchives.prefix(8))
        UserDefaults.standard.set(
            recentArchives.map(\.path),
            forKey: "recentArchivePaths"
        )
    }

    private static func loadRecentArchives() -> [URL] {
        let paths = UserDefaults.standard.stringArray(forKey: "recentArchivePaths") ?? []
        return paths
            .map(URL.init(fileURLWithPath:))
            .filter { FileManager.default.fileExists(atPath: $0.path) }
    }

    func cleanupTemporaryFiles() {
        cleanupEditHistorySnapshots()
        cleanupDraftStaging()
        removeTemporaryDirectories()
        cleanupSendStagingIfNeeded()
    }

    private func loadImageThumbnail(
        entry: ArchiveEntry,
        archive: ArchiveContents,
        key: String
    ) async -> NSImage? {
        await thumbnailLimiter.acquire()
        let result: NSImage?
        do {
            guard !Task.isCancelled else {
                await thumbnailLimiter.release()
                return nil
            }
            guard let sourceURL = try await preparePreviewFile(
                entry: entry,
                archive: archive,
                allowPasswordPrompt: false
            ) else {
                result = nil
                await thumbnailLimiter.release()
                return nil
            }
            let diskURL = thumbnailDiskURL(for: key)
            let processed = await Task.detached(priority: .userInitiated) { () -> ThumbnailProcessingResult in
                guard let sourceImage = NSImage(contentsOf: sourceURL) else {
                    return ThumbnailProcessingResult(image: nil, wroteDiskCache: false)
                }
                let thumbnail = Self.resizedImage(sourceImage, maxDimension: 256)
                var wrote = false
                if let data = Self.pngData(for: thumbnail) {
                    try? FileManager.default.createDirectory(
                        at: diskURL.deletingLastPathComponent(),
                        withIntermediateDirectories: true
                    )
                    wrote = (try? data.write(to: diskURL, options: .atomic)) != nil
                }
                return ThumbnailProcessingResult(image: thumbnail, wroteDiskCache: wrote)
            }.value
            if processed.wroteDiskCache {
                cacheWriteCount += 1
                if cacheWriteCount.isMultiple(of: 25) {
                    trimCaches()
                }
            }
            if let thumbnail = processed.image {
                thumbnailMemoryCache.setObject(
                    thumbnail,
                    forKey: key as NSString,
                    cost: Int(thumbnail.size.width * thumbnail.size.height * 4)
                )
            }
            result = processed.image
        } catch {
            result = nil
        }
        await thumbnailLimiter.release()
        return result
    }

    private func thumbnailCacheKey(for entry: ArchiveEntry, archive: ArchiveContents) -> String {
        let raw = [
            archive.url.path,
            entry.path,
            String(entry.size),
            String(entry.modified?.timeIntervalSince1970 ?? 0)
        ].joined(separator: "|")
        return SHA256.hash(data: Data(raw.utf8))
            .map { String(format: "%02x", $0) }
            .joined()
    }

    private func thumbnailDiskURL(for key: String) -> URL {
        cacheRoot
            .appendingPathComponent("Thumbnails", isDirectory: true)
            .appendingPathComponent(key + ".png")
    }

    nonisolated private static func resizedImage(_ image: NSImage, maxDimension: CGFloat) -> NSImage {
        // 使用原始像素代表性尺寸，避免多表示（2x/矢量）导致比例计算偏差
        let baseSize: NSSize
        if let rep = image.representations.max(by: { $0.pixelsWide * $0.pixelsHigh < $1.pixelsWide * $1.pixelsHigh }), rep.pixelsWide > 0, rep.pixelsHigh > 0 {
            baseSize = NSSize(width: rep.pixelsWide, height: rep.pixelsHigh)
        } else {
            baseSize = image.size
        }
        guard baseSize.width > 0, baseSize.height > 0 else { return image }
        let scale = min(maxDimension / max(baseSize.width, baseSize.height), 1)
        let targetSize = NSSize(
            width: max(1, floor(baseSize.width * scale)),
            height: max(1, floor(baseSize.height * scale))
        )
        let cornerRadius = min(8, min(targetSize.width, targetSize.height) * 0.12)
        let width = max(1, Int(targetSize.width))
        let height = max(1, Int(targetSize.height))
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let bitmap = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return image }
        let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil)
            ?? image.representations.compactMap { ($0 as? NSBitmapImageRep)?.cgImage }.first
        guard let cgImage else { return image }
        bitmap.interpolationQuality = .high
        let rect = CGRect(x: 0, y: 0, width: width, height: height)
        bitmap.clear(rect)
        bitmap.addPath(CGPath(
            roundedRect: rect,
            cornerWidth: cornerRadius,
            cornerHeight: cornerRadius,
            transform: nil
        ))
        bitmap.clip()
        bitmap.draw(cgImage, in: rect)
        guard let output = bitmap.makeImage() else { return image }
        let rep = NSBitmapImageRep(cgImage: output)
        rep.size = targetSize
        let result = NSImage(size: targetSize)
        result.addRepresentation(rep)
        return result
    }

    nonisolated private static func pngData(for image: NSImage) -> Data? {
        guard let tiff = image.tiffRepresentation,
              let representation = NSBitmapImageRep(data: tiff) else {
            return nil
        }
        return representation.representation(using: .png, properties: [:])
    }

    private func removeTemporaryDirectories() {
        for name in [
            "Preview", "Drag", "DragPromise", "DragStagingTemp", "Hover", "Nested", "Reveal",
            "Application", "Font", "ThumbnailSource"
        ] {
            try? fileManager.removeItem(
                at: cacheRoot.appendingPathComponent(name, isDirectory: true)
            )
        }
        try? fileManager.createDirectory(
            at: cacheRoot.appendingPathComponent("Thumbnails", isDirectory: true),
            withIntermediateDirectories: true
        )
        try? fileManager.setAttributes(
            [.posixPermissions: 0o700],
            ofItemAtPath: cacheRoot.path
        )
    }

    private func conflictChoice(for names: [String]) -> ExternalDropConflictChoice {
        let policy = ArchiveConflictPolicy(
            rawValue: UserDefaults.standard.string(
                forKey: "defaultConflictPolicy"
            ) ?? ""
        ) ?? .ask
        switch policy {
        case .ask:
            break
        case .keepBoth:
            return .keepBoth
        case .replace:
            return .replace
        case .skip:
            return .skip
        }

        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = LF("已有 %lld 个同名项目", names.count)
        var note = LF(
            "请选择如何处理“%@”%@。",
            names.prefix(3).joined(separator: "、"),
            names.count > 3 ? L("等") : ""
        )
        if let archive {
            let conflictPaths = Set(archive.entries.filter { names.contains($0.name) }.map(\.path))
            let hasFolderConflict = archive.entries.contains { entry in
                guard entry.isDirectory else { return false }
                return conflictPaths.contains(where: { entry.path == $0 || entry.path.hasPrefix($0 + "/") })
            }
            if hasFolderConflict {
                note += "\n注意：若替换文件夹，会同时替换该文件夹及其内部全部项目，不能只替换父级而保留旧子项。"
            }
        }
        alert.informativeText = note
        alert.addButton(withTitle: "保留两者")
        alert.addButton(withTitle: "替换")
        alert.addButton(withTitle: "跳过")
        alert.addButton(withTitle: "取消")
        alert.buttons.last?.keyEquivalent = "\u{1b}"
        switch alert.runModal() {
        case .alertFirstButtonReturn:
            return .keepBoth
        case .alertSecondButtonReturn:
            return .replace
        case .alertThirdButtonReturn:
            return .skip
        default:
            return .cancel
        }
    }

    private func uniqueArchiveName(
        for name: String,
        reserved: inout Set<String>
    ) -> String {
        func normalized(_ value: String) -> String {
            value.precomposedStringWithCanonicalMapping.lowercased()
        }
        let reservedNormalized = Set(reserved.map(normalized))
        guard reserved.contains(name) || reservedNormalized.contains(normalized(name)) else {
            reserved.insert(name)
            return name
        }
        let stem = (name as NSString).deletingPathExtension
        let fileExtension = (name as NSString).pathExtension
        var index = 2
        while true {
            let candidate = fileExtension.isEmpty
                ? "\(stem) \(index)"
                : "\(stem) \(index).\(fileExtension)"
            if !reserved.contains(candidate) && !reservedNormalized.contains(normalized(candidate)) {
                reserved.insert(candidate)
                return candidate
            }
            index += 1
        }
    }

    /// 当前可清理的预览/临时缓存占用（不含缩略图和诊断日志）。
    func temporaryCacheUsage() -> Int64 {
        let thumbnailPrefix = cacheRoot.appendingPathComponent("Thumbnails").path + "/"
        return cacheFiles(in: cacheRoot)
            .filter { !$0.path.hasPrefix(thumbnailPrefix) }
            .reduce(Int64(0)) { $0 + cacheFileSize($1) }
    }

    func clearPreviewCache() {
        removeTemporaryDirectories()
        previewFileCache = [:]
        hoverPreviewCache = [:]
        thumbnailTasks.values.forEach { $0.cancel() }
        thumbnailTasks = [:]
        trimCaches()
    }

    private func isAutoPreviewCandidate(_ entry: ArchiveEntry) -> Bool {
        let type = UTType(filenameExtension: entry.fileExtension)
        return entry.isImage
            || type?.conforms(to: .text) == true
            || type?.conforms(to: .pdf) == true
    }

    private func touchCacheFile(_ url: URL) {
        let path = url.path
        Task.detached(priority: .utility) {
            try? FileManager.default.setAttributes(
                [.modificationDate: Date()],
                ofItemAtPath: path
            )
        }
    }

    private func trimCaches() {
        let thumbnailLimit = Int64(256 * 1024 * 1024)
        let totalLimit = Int64(512 * 1024 * 1024)
        let thumbnailDirectory = cacheRoot.appendingPathComponent(
            "Thumbnails",
            isDirectory: true
        )
        let thumbnails = cacheFiles(in: thumbnailDirectory)
        trimOldest(thumbnails, untilTotalAtMost: thumbnailLimit)

        let allFiles = cacheFiles(in: cacheRoot)
        let sendStagingPrefix = sendStagingRoot.path + "/"
        let nonThumbnailFiles = allFiles.filter {
            !$0.path.hasPrefix(thumbnailDirectory.path + "/")
                // 拖拽暂存有自己的 1 小时 TTL 和 2GB 容量清理，不能被通用 512MB 缓存裁剪提前删文件。
                && !$0.path.hasPrefix(sendStagingPrefix)
        }
        let thumbnailBytes = cacheFiles(in: thumbnailDirectory)
            .reduce(Int64(0)) { $0 + cacheFileSize($1) }
        trimOldest(
            nonThumbnailFiles,
            untilTotalAtMost: max(totalLimit - thumbnailBytes, 0)
        )
        OneZipDiagnostics.log("cache", "trim")
    }

    private func cacheFiles(in directory: URL) -> [URL] {
        guard let enumerator = fileManager.enumerator(
            at: directory,
            includingPropertiesForKeys: [
                .isRegularFileKey, .contentModificationDateKey, .fileSizeKey
            ],
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }
        var files: [URL] = []
        for case let url as URL in enumerator {
            let values = try? url.resourceValues(forKeys: [.isRegularFileKey])
            if values?.isRegularFile == true {
                files.append(url)
            }
        }
        return files
    }

    private func cacheFileSize(_ url: URL) -> Int64 {
        Int64(
            (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
        )
    }

    private func trimOldest(_ files: [URL], untilTotalAtMost limit: Int64) {
        var retained = files.reduce(Int64(0)) { $0 + cacheFileSize($1) }
        guard retained > limit else { return }
        let oldestFirst = files.sorted {
            let left = (try? $0.resourceValues(
                forKeys: [.contentModificationDateKey]
            ))?.contentModificationDate ?? .distantPast
            let right = (try? $1.resourceValues(
                forKeys: [.contentModificationDateKey]
            ))?.contentModificationDate ?? .distantPast
            return left < right
        }
        for file in oldestFirst where retained > limit {
            retained -= cacheFileSize(file)
            try? fileManager.removeItem(at: file)
        }
    }
}

@MainActor
private final class VerificationBox {
    private var pending: Int
    private var results: [URL: VerificationItem] = [:]
    init(count: Int) { pending = count }
    func record(url: URL, outcome: VerificationItem.Outcome, detail: String) {
        results[url.standardizedFileURL] = VerificationItem(url: url, outcome: outcome, detail: detail)
    }
    func item(for url: URL) -> VerificationItem? {
        results[url.standardizedFileURL] ?? VerificationItem(url: url, outcome: .incomplete, detail: "检验未返回结果。")
    }
    func finishOne() -> Bool {
        pending -= 1
        return pending <= 0
    }
}

@MainActor
private final class ExternalEditSession {
    let entryPath: String
    let entryName: String
    let fileURL: URL
    let archiveURL: URL
    var originalModDate: Date?
    var originalSize: Int64
    var lastHash: String?
    var isApplying = false
    var monitorTask: Task<Void, Never>?
    init(entryPath: String, entryName: String, fileURL: URL, archiveURL: URL, originalModDate: Date?, originalSize: Int64, lastHash: String?) {
        self.entryPath = entryPath
        self.entryName = entryName
        self.fileURL = fileURL
        self.archiveURL = archiveURL
        self.originalModDate = originalModDate
        self.originalSize = originalSize
        self.lastHash = lastHash
    }
}

private final class BatchExtractionState {
    private let pendingTotal: Int
    private var pending: Int
    let batchRoot: URL?
    private(set) var succeededURLs: [URL] = []
    private(set) var succeededArchives: [URL] = []
    private(set) var failureDetails: [(name: String, reason: String)] = []
    private(set) var skippedDetails: [(name: String, reason: String)] = []
    private(set) var successNotes: [String] = []
    private var passwordCache: [String] = []

    func rememberPassword(_ password: String) {
        guard !password.isEmpty, !passwordCache.contains(password) else { return }
        passwordCache.append(password)
    }

    func knownPasswords() -> [String] { passwordCache }

    func matchingPassword(forName name: String) -> String? {
        guard let first = passwordCache.first else { return nil }
        _ = name
        return first
    }

    init(count: Int, batchRoot: URL? = nil) {
        pendingTotal = count
        pending = count
        self.batchRoot = batchRoot
    }

    func recordSuccess(url: URL, destination: URL, detail: String?) {
        succeededURLs.append(destination)
        succeededArchives.append(url)
        if let detail, !detail.isEmpty {
            successNotes.append("\(url.lastPathComponent)：\(detail)")
        }
    }

    func recordFailure(url: URL, reason: String) {
        failureDetails.append((url.lastPathComponent, reason))
    }

    func recordSkipped(url: URL, reason: String) {
        skippedDetails.append((url.lastPathComponent, reason))
    }

    func finishOne() -> Bool {
        pending -= 1
        return pending <= 0
    }

    var succeeded: Int { succeededURLs.count }
    var failed: Int { failureDetails.count }
    var skipped: Int { skippedDetails.count }
}

private actor ThumbnailLimiter {
    private let limit: Int
    private var active = 0
    private var waiters: [CheckedContinuation<Void, Never>] = []

    init(limit: Int) {
        self.limit = limit
    }

    func acquire() async {
        if active < limit {
            active += 1
            return
        }
        await withCheckedContinuation { continuation in
            waiters.append(continuation)
        }
    }

    func release() {
        if waiters.isEmpty {
            active = max(0, active - 1)
        } else {
            waiters.removeFirst().resume()
        }
    }
}

@MainActor
enum PasswordPrompt {
    private static var accessory: PasswordPromptAccessory?

    static func request(
        title: String,
        message: String,
        allowSkip: Bool = false,
        preferredName: String? = nil,
        requireConfirmation: Bool = false
    ) -> String? {
        let alert = NSAlert()
        alert.alertStyle = title == "密码错误" ? .critical : .informational
        alert.messageText = title
        alert.informativeText = message
        alert.addButton(withTitle: "继续")
        alert.addButton(withTitle: allowSkip ? "跳过" : "取消")

        let view = PasswordPromptAccessory(
            preferredName: preferredName,
            requireConfirmation: requireConfirmation
        )
        accessory = view
        alert.accessoryView = view
        alert.window.initialFirstResponder = view.focusField
        alert.window.setContentSize(NSSize(width: 430, height: 0))
        NSApp.activate(ignoringOtherApps: true)
        defer { accessory = nil }
        while true {
            let response = alert.runModal()
            if view.openPasswordBookRequested {
                DispatchQueue.main.async {
                    NSApp.sendAction(Selector(("showSettingsWindow:")), to: nil, from: nil)
                }
            }
            guard response == .alertFirstButtonReturn else { return nil }
            let password = view.password
            if password.isEmpty {
                presentPasswordPromptError(
                    title: "密码不能为空",
                    message: "请输入密码后再继续，或点击“取消”。"
                )
                alert.window.initialFirstResponder = view.focusField
                continue
            }
            if requireConfirmation, password != view.confirmPassword {
                presentPasswordPromptError(
                    title: "两次输入的密码不一致",
                    message: "请重新输入两次相同的密码，或点击“取消”。"
                )
                alert.window.initialFirstResponder = view.focusField
                continue
            }
            if let preferredName, view.saveToPasswordBook {
                PackagingPasswordBookStore.shared.add(name: preferredName, password: password)
            }
            return password
        }
    }

    private static func presentPasswordPromptError(title: String, message: String) {
        let warn = NSAlert()
        warn.alertStyle = .warning
        warn.messageText = L(title)
        warn.informativeText = L(message)
        warn.addButton(withTitle: L("好"))
        NSApp.activate(ignoringOtherApps: true)
        warn.runModal()
    }
}

@MainActor
final class PasswordPromptAccessory: NSView {
    private let secureField = NSSecureTextField()
    private let plainField = NSTextField()
    private let confirmSecureField = NSSecureTextField()
    private let confirmPlainField = NSTextField()
    private let revealButton = NSButton(checkboxWithTitle: "显示密码", target: nil, action: nil)
    private let saveButton = NSButton(checkboxWithTitle: "保存到密码本", target: nil, action: nil)
    private let bookButton = NSPopUpButton()
    private let manageButton = NSButton(title: "管理密码本…", target: nil, action: nil)
    private let preferredName: String?
    private let requireConfirmation: Bool
    private var bookPasswords: [String: String] = [:]
    var openPasswordBookRequested = false

    var focusField: NSTextField { secureField }
    var password: String { secureField.isHidden ? plainField.stringValue : secureField.stringValue }
    var confirmPassword: String { confirmSecureField.isHidden ? confirmPlainField.stringValue : confirmSecureField.stringValue }
    var saveToPasswordBook: Bool { saveButton.state == .on }

    init(preferredName: String?, requireConfirmation: Bool) {
        self.preferredName = preferredName
        self.requireConfirmation = requireConfirmation
        super.init(frame: NSRect(x: 0, y: 0, width: 360, height: 140))

        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 8
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)

        secureField.placeholderString = "压缩包密码"
        plainField.placeholderString = "压缩包密码"
        plainField.isHidden = true
        for field in [secureField, plainField] {
            field.widthAnchor.constraint(equalToConstant: 320).isActive = true
            stack.addArrangedSubview(field)
        }
        if requireConfirmation {
            confirmSecureField.placeholderString = "再次输入密码"
            confirmPlainField.placeholderString = "再次输入密码"
            confirmPlainField.isHidden = true
            for field in [confirmSecureField, confirmPlainField] {
                field.widthAnchor.constraint(equalToConstant: 320).isActive = true
                stack.addArrangedSubview(field)
            }
        }

        revealButton.target = self
        revealButton.action = #selector(toggleReveal)
        stack.addArrangedSubview(revealButton)

        let bookRow = NSStackView()
        bookRow.orientation = .horizontal
        bookRow.spacing = 8
        bookButton.addItem(withTitle: "从密码本选择…")
        bookButton.target = self
        bookButton.action = #selector(selectFromBook)
        bookButton.widthAnchor.constraint(greaterThanOrEqualToConstant: 160).isActive = true
        bookRow.addArrangedSubview(bookButton)
        manageButton.bezelStyle = .rounded
        manageButton.controlSize = .small
        manageButton.target = self
        manageButton.action = #selector(openBook)
        bookRow.addArrangedSubview(manageButton)
        stack.addArrangedSubview(bookRow)

        if preferredName != nil {
            saveButton.state = (UserDefaults.standard.object(forKey: "passwordBookAutoSave") as? Bool ?? true) ? .on : .off
            stack.addArrangedSubview(saveButton)
        }

        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])

        reloadBookChoices()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func reloadBookChoices() {
        let store = PackagingPasswordBookStore.shared
        bookButton.removeAllItems()
        bookButton.addItem(withTitle: "从密码本选择…")
        bookPasswords = [:]
        let available = store.isLocked && store.hasMasterPassword ? [] : store.entries
        for entry in available {
            let title = entry.name + "（" + String(repeating: "•", count: min(8, max(4, entry.password.count))) + "）"
            bookButton.addItem(withTitle: title)
            bookPasswords[title] = entry.password
        }
        if available.isEmpty {
            bookButton.addItem(withTitle: store.isLocked ? "密码本已锁定" : "密码本为空")
        }
    }

    @objc private func toggleReveal() {
        let show = revealButton.state == .on
        if show { plainField.stringValue = secureField.stringValue }
        else { secureField.stringValue = plainField.stringValue }
        plainField.isHidden = !show
        secureField.isHidden = show
        if requireConfirmation {
            if show { confirmPlainField.stringValue = confirmSecureField.stringValue }
            else { confirmSecureField.stringValue = confirmPlainField.stringValue }
            confirmPlainField.isHidden = !show
            confirmSecureField.isHidden = show
        }
        (show ? plainField : secureField).window?.makeFirstResponder(show ? plainField : secureField)
    }

    @objc private func selectFromBook() {
        guard let title = bookButton.selectedItem?.title,
              let value = bookPasswords[title] else { return }
        secureField.stringValue = value
        plainField.stringValue = value
        if requireConfirmation {
            confirmSecureField.stringValue = value
            confirmPlainField.stringValue = value
        }
    }

    @objc private func openBook() {
        openPasswordBookRequested = true
        if let window = window, let parent = window.sheetParent {
            parent.endSheet(window, returnCode: .cancel)
        } else if let window {
            window.close()
        }
        NSApp.stopModal(withCode: .cancel)
    }
}

@MainActor
enum TextInputPrompt {
    static func request(
        title: String,
        message: String,
        initialValue: String = ""
    ) -> String? {
        let alert = NSAlert()
        alert.alertStyle = .informational
        alert.messageText = title
        alert.informativeText = message
        alert.addButton(withTitle: "确定")
        alert.addButton(withTitle: "取消")

        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 320, height: 24))
        field.stringValue = initialValue
        alert.accessoryView = field
        alert.window.initialFirstResponder = field
        NSApp.activate(ignoringOtherApps: true)
        guard alert.runModal() == .alertFirstButtonReturn else { return nil }
        return field.stringValue
    }
}


extension Notification.Name {
    static let oneZipScrollToSelection = Notification.Name("local.liu.onezip.scrollToSelection")
}
