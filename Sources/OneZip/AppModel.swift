import AppKit
import CoreText
import CryptoKit
import Darwin
import Foundation
import OneZipCore
import QuickLookThumbnailing
import UniformTypeIdentifiers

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
}

struct PackagingDraft: Identifiable {
    let id = UUID()
    let sources: [URL]
}

struct BatchRenameDraft: Identifiable {
    let id = UUID()
    let selectedPaths: Set<String>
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

enum FlowActionKind {
    case openDirectory
    case preview
    case enterArchive
    case installFont
    case openApplication
    case extractSelection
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
}

@MainActor
final class AppModel: ObservableObject {
    static let shared = AppModel()

    @Published var archive: ArchiveContents? {
        didSet {
            rebuildArchiveIndex()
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
    @Published var pathBackStack: [String] = []
    @Published var pathForwardStack: [String] = []
    @Published var selection: Set<String> = [] {
        didSet {
            schedulePreviewPreparation()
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
    private var hoverPreviewCache: [String: HoverPreviewData] = [:]
    private var previewFileCache: [String: URL] = [:]
    private let thumbnailMemoryCache = NSCache<NSString, NSImage>()
    private var thumbnailTasks: [String: Task<ThumbnailResult, Never>] = [:]
    private let thumbnailLimiter = ThumbnailLimiter(limit: 3)
    private let previewExtractionLimiter = ThumbnailLimiter(limit: 3)
    private let dragLimiter = ThumbnailLimiter(limit: 1)
    private var entriesByParent: [String: [ArchiveEntry]] = [:]
    private var visibleEntriesCache: (key: VisibleEntriesCacheKey, entries: [ArchiveEntry])?
    private var archiveClipboard: ArchiveClipboardState?
    private(set) var activeInternalDrag: ArchiveDragPayload?
    private var suppressDirectoryPersistence = false
    private var directoryPersistenceTask: Task<Void, Never>?

    let engine = ArchiveEngine.shared
    private var operationTask: Task<Void, Never>?
    private var previewTask: Task<Void, Never>?
    private var previewPreparationTask: Task<Void, Never>?
    private var sessionPassword: String?
    private var sessionPasswordArchivePath: String?
    private let fileManager = FileManager.default
    private var cacheWriteCount = 0

    private var cacheRoot: URL {
        fileManager.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("OneZip", isDirectory: true)
    }

    private init() {
        viewMode = .icons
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
        guard let archive else { return [] }
        return archive.entries.filter { selection.contains($0.id) }
    }

    var canEditCurrentArchive: Bool {
        guard let archive, archiveHistory.isEmpty else { return false }
        return [
            "zip", "zipx", "7z", "tar", "jar", "apk"
        ].contains(archive.url.pathExtension.lowercased())
    }

    var canRenameSelectedEntry: Bool {
        canEditCurrentArchive && selectedEntries.count == 1
    }

    var canRenameArchiveEntries: Bool {
        canEditCurrentArchive
    }

    var archiveEditStatusText: String {
        canEditCurrentArchive ? "可编辑" : "只读"
    }

    var archiveReadOnlyReason: String? {
        guard let archive, !canEditCurrentArchive else { return nil }
        if !archiveHistory.isEmpty {
            return "嵌套压缩包为临时副本，不能直接修改。"
        }
        return "\(archive.formatName) 格式不支持直接编辑。"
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
                    title: "打开应用",
                    systemImage: "play.circle",
                    kind: .openApplication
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
            title: "预览",
            systemImage: "eye",
            kind: .preview
        )
    }

    var visibleEntries: [ArchiveEntry] {
        guard let archive else { return [] }
        let key = VisibleEntriesCacheKey(
            archivePath: archive.url.path,
            currentPath: currentPath,
            searchText: searchText,
            sortField: sortField,
            sortAscending: sortAscending,
            entryCount: archive.entries.count
        )
        if let visibleEntriesCache, visibleEntriesCache.key == key {
            return visibleEntriesCache.entries
        }

        let source: [ArchiveEntry]
        if searchActive {
            let query = searchText.folding(
                options: [.caseInsensitive, .diacriticInsensitive],
                locale: .current
            )
            source = archive.entries.filter {
                $0.path.folding(
                    options: [.caseInsensitive, .diacriticInsensitive],
                    locale: .current
                ).contains(query)
            }
        } else {
            source = entriesByParent[currentPath] ?? []
        }
        let sorted = source.sorted { left, right in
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
        visibleEntriesCache = (key, sorted)
        return sorted
    }

    var currentDisplayName: String {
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
        if !selection.isEmpty {
            return "已选 \(selection.count) 项 · 当前 \(visibleEntries.count) 个项目"
        }
        if searchActive {
            return "\(visibleEntries.count) 个搜索结果"
        }
        let count = visibleEntries.count
        if visibleEntries.contains(where: { !$0.isDirectory && !$0.hasKnownSize }) {
            return "\(count) 个项目 · 大小未知"
        }
        let size = visibleEntries.reduce(Int64(0)) {
            $0 + ($1.isDirectory ? 0 : $1.size)
        }
        return "\(count) 个项目 · \(ByteCountFormatter.string(fromByteCount: size, countStyle: .file))"
    }

    func handleOpenURLs(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        let archives = urls.filter { ArchiveFormat.archiveExtensions.contains($0.pathExtension.lowercased()) }
        if let first = archives.first {
            let directExtract = UserDefaults.standard.bool(forKey: "directExtractOnOpen")
                && !NSEvent.modifierFlags.contains(.shift)
            Task { await openArchive(first, autoExtract: directExtract) }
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

    func quickExtractArchives(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        operationTask?.cancel()
        operation = OperationState(title: "正在批量解压", isRunning: true)
        operationTask = Task {
            var succeeded = 0
            var failed = 0
            var skipped = 0
            var lastDestination: URL?

            for (index, url) in urls.enumerated() {
                if Task.isCancelled { break }
                operation.detail = "\(index + 1)/\(urls.count) · \(url.lastPathComponent)"
                do {
                    var password: String?
                    var triedSavedPassword = false
                    var contents: ArchiveContents?
                    for attempt in 0..<3 {
                        do {
                            contents = try await engine.list(
                                archiveURL: url,
                                password: password
                            )
                            break
                        } catch let error as ArchiveError {
                            guard (error == .passwordRequired || error == .wrongPassword),
                                  attempt < 2 else {
                                throw error
                            }
                            if !triedSavedPassword,
                               let saved = await savedPassword(for: url) {
                                triedSavedPassword = true
                                password = saved
                                continue
                            }
                            guard
                                  let entered = PasswordPrompt.request(
                                      title: error == .wrongPassword ? "密码错误" : "需要密码",
                                      message: "请输入“\(url.lastPathComponent)”的密码。"
                                  ) else {
                                throw error
                            }
                            password = entered
                        }
                    }
                    guard let contents else {
                        throw ArchiveError.failed("无法读取压缩包。")
                    }
                    let destination = OutputPathResolver.uniqueExtractionDirectory(for: url)
                    try await engine.extract(
                        ExtractionRequest(
                            archiveURL: url,
                            destinationURL: destination,
                            legacyEncoding: contents.legacyEncoding,
                            password: password
                        )
                    )
                    rememberPassword(password, for: url)
                    lastDestination = destination
                    rememberArchive(url)
                    succeeded += 1
                } catch is CancellationError {
                    skipped += urls.count - index
                    break
                } catch {
                    failed += 1
                }
            }

            operation = OperationState()
            if succeeded > 0 {
                OneZipNotifier.shared.operationCompleted(
                    title: "批量解压完成",
                    message: "成功 \(succeeded) 个，失败 \(failed) 个"
                )
            }
            if let lastDestination {
                NSWorkspace.shared.activateFileViewerSelecting([lastDestination])
            }
            if failed > 0 || skipped > 0 {
                alert = AppAlert(
                    title: "批量解压结果",
                    message: "成功 \(succeeded) 个，失败 \(failed) 个，跳过 \(skipped) 个。"
                )
            }
        }
    }

    func openArchive(
        _ url: URL,
        autoExtract: Bool = false
    ) async {
        isLoading = true
        selection = []
        searchText = ""
        suppressDirectoryPersistence = true
        currentPath = ""
        suppressDirectoryPersistence = false
        pathBackStack = []
        pathForwardStack = []
        operation = OperationState()

        var password: String?
        var triedSavedPassword = false
        var lastError: Error?
        for attempt in 0..<3 {
            do {
                let contents = try await engine.list(archiveURL: url, password: password)
                if password == nil,
                   contents.isEncrypted,
                   let saved = await savedPassword(for: url) {
                    password = saved
                }
                archive = contents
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
                    showMainWindow()
                    extractAll()
                } else {
                    showMainWindow()
                }
                return
            } catch let error as ArchiveError {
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
                    if password != nil {
                        continue
                    }
                }
                guard
                      let entered = PasswordPrompt.request(
                        title: error == .wrongPassword ? "密码错误" : "需要密码",
                        message: "请输入“\(url.lastPathComponent)”的密码。"
                      ) else {
                    break
                }
                password = entered
            } catch {
                lastError = error
                break
            }
        }

        isLoading = false
        present(error: lastError ?? ArchiveError.unsupportedFormat)
    }

    func closeArchive() {
        archive = nil
        archiveHistory = []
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
        showMainWindow()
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
        guard let entry = selectedEntries.first,
              let action = primaryFlowAction else { return }
        switch action.kind {
        case .openDirectory, .preview:
            enter(entry)
        case .enterArchive:
            openNestedArchive(entry)
        case .installFont:
            installFont(entry)
        case .openApplication:
            openArchivedApplication(entry)
        case .extractSelection:
            extractSelection()
        }
    }

    func reveal(_ entry: ArchiveEntry) {
        currentPath = entry.isDirectory ? entry.path : entry.parentPath
        selection = [entry.id]
        searchText = ""
    }

    func navigate(to path: String) {
        guard path != currentPath else {
            selection = []
            searchText = ""
            return
        }
        pathBackStack.append(currentPath)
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
        pathForwardStack.append(currentPath)
        currentPath = previous
        selection = []
        searchText = ""
    }

    func goForwardPath() {
        guard let next = pathForwardStack.popLast() else { return }
        pathBackStack.append(currentPath)
        currentPath = next
        selection = []
        searchText = ""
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
        recentArchives = []
        UserDefaults.standard.removeObject(forKey: "recentArchivePaths")
    }

    func extractAll() {
        guard let archive else { return }
        guard !archive.entries.isEmpty else {
            alert = AppAlert(
                title: "压缩包为空",
                message: "这个压缩包中没有可解压的文件。"
            )
            return
        }
        extract(paths: [], archive: archive)
    }

    func extractSelection() {
        guard let archive else { return }
        let paths = selectedEntries.map(\.path)
        guard !paths.isEmpty else { return }
        extract(paths: paths, archive: archive)
    }

    func extractToChosenDirectory(selectionOnly: Bool) {
        guard let archive else { return }
        let paths = selectionOnly ? selectedEntries.map(\.path) : []
        if selectionOnly && paths.isEmpty { return }
        let panel = NSOpenPanel()
        panel.title = "选择解压位置"
        panel.prompt = "解压到此处"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let selectedDirectory = panel.url else { return }
        let destination = OutputPathResolver.uniqueDirectory(
            named: archive.url.deletingPathExtension().lastPathComponent,
            in: selectedDirectory
        )
        extract(paths: paths, archive: archive, destination: destination)
    }

    func cancelOperation() {
        operationTask?.cancel()
    }

    func preview(_ entry: ArchiveEntry) {
        guard !entry.isDirectory, let archive else { return }
        if let cached = cachedPreviewURL(for: entry, archive: archive) {
            QuickLookCoordinator.shared.preview(url: cached)
            return
        }

        previewTask?.cancel()
        previewTask = Task {
            isPreparingPreview = true
            defer { isPreparingPreview = false }
            do {
                if let url = try await preparePreviewFile(
                    entry: entry,
                    archive: archive,
                    allowPasswordPrompt: false
                ) {
                    QuickLookCoordinator.shared.preview(url: url)
                    return
                }
                guard let url = try await preparePreviewFile(
                    entry: entry,
                    archive: archive,
                    allowPasswordPrompt: true
                ) else {
                    throw ArchiveError.failed("无法准备预览文件。")
                }
                QuickLookCoordinator.shared.preview(url: url)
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
                let configuration = NSWorkspace.OpenConfiguration()
                configuration.activates = true
                try await NSWorkspace.shared.openApplication(
                    at: appURL,
                    configuration: configuration
                )
            } catch {
                present(error: error)
            }
        }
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
                ? "请先按空格预览并输入密码，然后再拖动文件。"
                : "请稍等片刻后重新拖动。"
        )
        return NSItemProvider()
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
            throw error
        }
    }

    func cancelPendingDragPreparations() {
        for name in ["Drag", "DragPromise"] {
            try? fileManager.removeItem(
                at: cacheRoot.appendingPathComponent(name, isDirectory: true)
            )
        }
        activeDragPreparations = 0
        OneZipDiagnostics.log("drag", "cancelled")
    }

    func beginInternalDrag(
        archive: ArchiveContents,
        paths: [String]
    ) {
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
        guard !entry.isDirectory,
              entry.size >= 20 * 1024 * 1024,
              entry.size <= 100 * 1024 * 1024,
              let archive,
              !archive.isEncrypted || sessionPassword != nil else {
            return nil
        }
        if let cached = hoverPreviewCache[entry.path] {
            return cached
        }
        do {
            guard let fileURL = try await preparePreviewFile(
                entry: entry,
                archive: archive,
                allowPasswordPrompt: false
            ) else { return nil }

            let contentType = UTType(filenameExtension: entry.fileExtension)
            var image: NSImage?
            var text: String?

            if contentType?.conforms(to: .image) == true {
                image = NSImage(contentsOf: fileURL)
            } else if contentType?.conforms(to: .text) == true
                        || ["md", "markdown", "json", "xml", "swift", "js", "css", "html"]
                            .contains(entry.fileExtension) {
                if let handle = try? FileHandle(forReadingFrom: fileURL) {
                    let data = (try? handle.read(upToCount: 8192)) ?? Data()
                    try? handle.close()
                    text = String(decoding: data, as: UTF8.self)
                }
            } else {
                image = try await generateThumbnail(for: fileURL)
            }

            let data = HoverPreviewData(
                title: entry.displayName,
                path: entry.displayPath,
                image: image,
                text: text
            )
            if hoverPreviewCache.count >= 40 {
                hoverPreviewCache.removeAll(keepingCapacity: true)
            }
            hoverPreviewCache[entry.path] = data
            return data
        } catch ArchiveError.cancelled {
            return nil
        } catch {
            return nil
        }
    }

    func imageThumbnail(for entry: ArchiveEntry) async -> NSImage? {
        guard entry.isImage, !entry.isDirectory, entry.size <= 20 * 1024 * 1024,
              let archive else {
            return nil
        }
        let key = thumbnailCacheKey(for: entry, archive: archive)
        if let cached = thumbnailMemoryCache.object(forKey: key as NSString) {
            return cached
        }
        let diskURL = thumbnailDiskURL(for: key)
        if let image = NSImage(contentsOf: diskURL) {
            touchCacheFile(diskURL)
            thumbnailMemoryCache.setObject(
                image,
                forKey: key as NSString,
                cost: Int(image.size.width * image.size.height * 4)
            )
            return image
        }
        if let task = thumbnailTasks[key] {
            return await task.value.image
        }

        let task = Task<ThumbnailResult, Never> { @MainActor [weak self] in
            guard let self else { return ThumbnailResult(image: nil) }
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

    func beginPackaging(with sources: [URL]? = nil) {
        if let sources, !sources.isEmpty {
            packagingDraft = PackagingDraft(sources: sources)
            showMainWindow()
            return
        }
        let panel = NSOpenPanel()
        panel.title = "选择要压缩的文件"
        panel.prompt = "添加"
        panel.allowsMultipleSelection = true
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        guard panel.runModal() == .OK else { return }
        packagingDraft = PackagingDraft(sources: panel.urls)
        showMainWindow()
    }

    func addFilesToCurrentArchive() {
        guard archive != nil, canEditCurrentArchive else { return }
        let panel = NSOpenPanel()
        panel.title = "添加文件到压缩包"
        panel.prompt = "添加"
        panel.allowsMultipleSelection = true
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        guard panel.runModal() == .OK else { return }
        handleExternalDrop(panel.urls)
    }

    func createFolder() {
        guard let archive, canEditCurrentArchive, !isBusy else { return }
        guard let input = TextInputPrompt.request(
            title: "新建文件夹",
            message: "文件夹将创建在当前目录中。",
            initialValue: "新建文件夹"
        ) else {
            return
        }
        let name = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard isValidEntryName(name) else {
            alert = AppAlert(
                title: "名称无效",
                message: "名称不能为空，也不能包含路径分隔符或控制字符。"
            )
            return
        }
        let path = currentPath.isEmpty ? name : currentPath + "/" + name
        if archive.entries.contains(where: { $0.path == path }) {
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
            let confirmation = NSAlert()
            confirmation.alertStyle = .warning
            confirmation.messageText = "删除压缩包中的 \(paths.count) 个项目？"
            confirmation.informativeText = paths.count == 1
                ? "“\((paths[0] as NSString).lastPathComponent)”将从压缩包中删除。"
                : "所选项目将从压缩包中删除。"
            confirmation.addButton(withTitle: "删除")
            confirmation.addButton(withTitle: "取消")
            guard confirmation.runModal() == .alertFirstButtonReturn else { return }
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

    func renameSelectedEntry() {
        guard canRenameSelectedEntry,
              let archive,
              let entry = selectedEntries.first else {
            return
        }
        guard let newName = TextInputPrompt.request(
            title: "重命名压缩包项目",
            message: "请输入新的名称。",
            initialValue: entry.name
        ) else {
            return
        }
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

    func pasteIntoArchive() {
        guard let archive, canEditCurrentArchive, !isBusy else { return }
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
                to: currentPath,
                copy: state.mode == .copy,
                archive: archive
            )
            return
        }
        let urls = externalPasteboardFileURLs()
        guard !urls.isEmpty else { return }
        handleExternalDrop(urls)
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
        operationTask?.cancel()
        operation = OperationState(title: "正在检查压缩包", isRunning: true)
        operationTask = Task {
            var password = archive.isEncrypted
                && sessionPasswordArchivePath == archive.url.standardizedFileURL.path
                ? sessionPassword
                : nil
            var triedSavedPassword = false
            for attempt in 0..<3 {
                do {
                    try await engine.testArchive(archive.url, password: password)
                    operation = OperationState()
                    alert = AppAlert(
                        title: "压缩包完整",
                        message: "已通过格式、密码和 CRC 数据检查。"
                    )
                    return
                } catch let error as ArchiveError {
                    if (error == .passwordRequired || error == .wrongPassword),
                       attempt < 2 {
                        if !triedSavedPassword {
                            triedSavedPassword = true
                            password = await savedPassword(for: archive.url)
                            if password != nil {
                                continue
                            }
                        }
                        guard
                       let entered = PasswordPrompt.request(
                           title: error == .wrongPassword ? "密码错误" : "需要密码",
                           message: "请输入“\(archive.url.lastPathComponent)”的密码。"
                       ) else {
                            operation = OperationState()
                            present(error: error)
                            return
                        }
                        password = entered
                        continue
                    }
                    operation = OperationState()
                    present(error: error)
                    return
                } catch {
                    operation = OperationState()
                    present(error: error)
                    return
                }
            }
        }
    }

    func showInfo(for entry: ArchiveEntry) {
        let directory = entry.isDirectory ? "是" : "否"
        let size = entry.hasKnownSize
            ? ByteCountFormatter.string(fromByteCount: entry.size, countStyle: .file)
            : "未知"
        let modified = entry.modified?.formatted(
            date: .abbreviated,
            time: .shortened
        ) ?? "未知"
        let link = entry.isSymbolicLink
            ? "\n符号链接：\(entry.linkTarget ?? "未知")"
            : ""
        alert = AppAlert(
            title: entry.displayName,
            message: """
            路径：\(entry.displayPath)
            文件夹：\(directory)
            大小：\(size)
            修改时间：\(modified)
            加密：\(entry.isEncrypted ? "是" : "否")\(link)
            """
        )
    }

    func createArchive(
        sources: [URL],
        destination: URL,
        format: ArchiveFormat,
        password: String?,
        compressionLevel: CompressionLevel,
        splitVolumeSize: Int64?,
        filterAuxiliaryFiles: Bool,
        windowsFriendlyNames: Bool
    ) {
        packagingDraft = nil
        let resolvedDestination = OutputPathResolver.uniqueArchiveURL(preferredURL: destination)
        packagingDestinationHint = resolvedDestination
        runOperation(title: "正在创建压缩包") { [engine] progress in
            try await engine.create(
                PackagingRequest(
                    sources: sources,
                    destinationURL: resolvedDestination,
                    format: format,
                    password: password?.isEmpty == true ? nil : password,
                    compressionLevel: compressionLevel,
                    splitVolumeSize: splitVolumeSize,
                    filterAuxiliaryFiles: filterAuxiliaryFiles,
                    windowsFriendlyNames: windowsFriendlyNames
                ),
                progress: progress
            )
        } completion: { [weak self] destination in
            self?.operation = OperationState()
            let visibleDestination = FileManager.default.fileExists(atPath: destination.path)
                ? destination
                : URL(fileURLWithPath: destination.path + ".001")
            OneZipNotifier.shared.operationCompleted(
                title: "创建完成",
                message: visibleDestination.lastPathComponent
            )
            NSWorkspace.shared.activateFileViewerSelecting([visibleDestination])
            self?.alert = AppAlert(
                title: "压缩包已创建",
                message: visibleDestination.lastPathComponent,
                details: visibleDestination.deletingLastPathComponent().path
            )
        }
    }

    func openNestedArchive(_ entry: ArchiveEntry) {
        guard let archive else { return }
        operationTask?.cancel()
        operationTask = Task {
            operation = OperationState(title: "正在打开嵌套压缩包", isRunning: true)
            do {
                let directory = try await extractToCachePromptingIfNeeded(
                    entry: entry,
                    archive: archive,
                    purpose: "Nested"
                )
                guard let nestedURL = findExtractedItem(for: entry, in: directory) else {
                    throw ArchiveError.failed("无法准备嵌套压缩包。")
                }
                let contents = try await engine.list(
                    archiveURL: nestedURL,
                    password: sessionPassword
                )
                archiveHistory.append(archive)
                self.archive = contents
                sessionPasswordArchivePath = nestedURL.standardizedFileURL.path
                hoverPreviewCache = [:]
                previewFileCache = [:]
                currentPath = ""
                pathBackStack = []
                pathForwardStack = []
                selection = []
                searchText = ""
                operation = OperationState()
            } catch {
                operation = OperationState()
                present(error: error)
            }
        }
    }

    func showMainWindow() {
        NSApp.activate(ignoringOtherApps: true)
        let window = NSApp.windows.first {
            $0.identifier?.rawValue == "OneZip.MainWindow"
        } ?? NSApp.windows.first {
            $0.title == "OneZip" && $0.canBecomeKey
        }
        window?.makeKeyAndOrderFront(nil)
    }

    func handleExternalDrop(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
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

        let destinationPath = currentPath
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
                alert = AppAlert(
                    title: "无需移动",
                    message: "所选项目已经在当前文件夹中。"
                )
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
        searchText = ""
        let selectionAfterTransfer: [String]
        if move, destinationPath != currentPath {
            selectionAfterTransfer = destinationPath.isEmpty
                ? []
                : [destinationPath]
        } else {
            selectionAfterTransfer = addedPaths
        }
        beginArchiveEdit(
            archive: archive,
            title: move ? "正在移动项目" : "正在粘贴项目",
            selectionAfterEdit: selectionAfterTransfer,
            onSuccess: { [weak self] in
                if move {
                    self?.archiveClipboard = nil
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
        destination requestedDestination: URL? = nil
    ) {
        let destination: URL
        if let requestedDestination {
            destination = requestedDestination
        } else {
            destination = defaultExtractionDestination(for: archive)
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
        let extractionSize = selectedEntries
            .filter { !$0.isDirectory }
            .reduce(Int64(0)) { $0 + $1.size }
        let capacity = engine.availableCapacity(at: destination)
        if let capacity, capacity < extractionSize + 100 * 1024 * 1024 {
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
            destination: destination,
            capacity: capacity
        ) else {
            return
        }
        runOperation(
            title: paths.isEmpty ? "正在全部解压" : "正在解压所选项目",
            completionDestination: destination
        ) { [engine] progress in
            try await engine.extract(
                ExtractionRequest(
                    archiveURL: archive.url,
                    destinationURL: destination,
                    selectedPaths: paths,
                    excludedPaths: unsafeLinkPaths,
                    legacyEncoding: archive.legacyEncoding,
                    password: self.sessionPassword
                ),
                progress: progress
            )
        } completion: { [weak self] destination in
            self?.operation = OperationState()
            if let self {
                self.rememberPassword(self.sessionPassword, for: archive.url)
            }
            let sanitizedCount = self?.sanitizeExtractedNames(at: destination) ?? 0
            OneZipNotifier.shared.operationCompleted(
                title: "解压完成",
                message: destination.lastPathComponent
            )
            if UserDefaults.standard.object(forKey: "revealAfterExtract") as? Bool ?? true {
                NSWorkspace.shared.activateFileViewerSelecting([destination])
            }
            if UserDefaults.standard.bool(forKey: "removeQuarantineAfterExtract") {
                self?.removeQuarantineRecursively(at: destination)
            }
            if !unsafeLinkPaths.isEmpty || sanitizedCount > 0 {
                var messages: [String] = []
                if !unsafeLinkPaths.isEmpty {
                    messages.append("已跳过 \(unsafeLinkPaths.count) 个外部符号链接。")
                }
                if sanitizedCount > 0 {
                    messages.append("已安全重命名 \(sanitizedCount) 个包含不可见控制字符的项目。")
                }
                self?.alert = AppAlert(
                    title: "解压完成",
                    message: messages.joined(separator: "\n")
                )
            }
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
        let parent: URL
        switch mode {
        case .archiveFolder:
            return OutputPathResolver.uniqueExtractionDirectory(for: archive.url)
        case .downloads:
            parent = fileManager.urls(
                for: .downloadsDirectory,
                in: .userDomainMask
            )[0]
        case .custom:
            let path = UserDefaults.standard.string(
                forKey: "customExtractionDirectory"
            ) ?? ""
            guard !path.isEmpty,
                  fileManager.fileExists(atPath: path) else {
                return OutputPathResolver.uniqueExtractionDirectory(for: archive.url)
            }
            parent = URL(fileURLWithPath: path, isDirectory: true)
        }
        return OutputPathResolver.uniqueDirectory(
            named: archive.url.deletingPathExtension().lastPathComponent,
            in: parent
        )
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

    private func confirmExtractionIfNeeded(
        archive: ArchiveContents,
        entries: [ArchiveEntry],
        destination: URL,
        capacity: Int64?
    ) -> Bool {
        let totalSize = entries
            .filter { !$0.isDirectory }
            .reduce(Int64(0)) { $0 + $1.size }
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
        guard isLarge || hasManyFiles || requiresPassword
            || !unsafeLinks.isEmpty || !unsafeNames.isEmpty else {
            return true
        }

        let alert = NSAlert()
        alert.alertStyle = unsafeLinks.isEmpty && unsafeNames.isEmpty
            ? .informational
            : .warning
        alert.messageText = "确认解压"
        let capacityText = capacity.map {
            ByteCountFormatter.string(fromByteCount: $0, countStyle: .file)
        } ?? "未知"
        alert.informativeText = """
        格式：\(archive.formatName)
        文件数量：\(entries.count)
        预计大小：\(ByteCountFormatter.string(fromByteCount: totalSize, countStyle: .file))
        密码：\(requiresPassword ? "需要密码" : "无需输入密码")
        目标剩余空间：\(capacityText)
        危险路径：\(entries.allSatisfy { ArchivePathValidator.isSafe($0.path) } ? "未发现" : "已发现")
        外部符号链接：\(unsafeLinks.isEmpty ? "未发现" : "\(unsafeLinks.count) 个，将跳过")
        异常显示名称：\(unsafeNames.isEmpty ? "未发现" : "\(unsafeNames.count) 个，将安全改名")

        目标位置：\(destination.path)
        """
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
        operationTask?.cancel()
        operation = OperationState(title: title, isRunning: true)
        let outputURL = completionDestination ?? packagingDestinationHint

        operationTask = Task {
            var attempts = 0
            while attempts < 3 {
                do {
                    try await work { [weak self] progress, detail in
                        Task { @MainActor in
                            self?.operation.progress = progress
                            self?.operation.detail = detail
                        }
                    }
                    if let completionDestination {
                        completion(completionDestination)
                    } else if case let .some(url) = packagingDestinationHint {
                        completion(url)
                    }
                    packagingDestinationHint = nil
                    return
                } catch is CancellationError {
                    if let outputURL {
                        self.removeOperationOutput(at: outputURL)
                    }
                    operation = OperationState()
                    return
                } catch let error as ArchiveError {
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
                        sessionPassword = password
                        sessionPasswordArchivePath =
                            archive?.url.standardizedFileURL.path
                        attempts += 1
                        continue
                    }
                    if let outputURL {
                        self.removeOperationOutput(at: outputURL)
                    }
                    operation = OperationState()
                    present(error: error)
                    return
                } catch {
                    if let outputURL {
                        self.removeOperationOutput(at: outputURL)
                    }
                    operation = OperationState()
                    present(error: error)
                    return
                }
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
        if ["jar", "apk"].contains(original.url.pathExtension.lowercased()) {
            let warning = NSAlert()
            warning.alertStyle = .warning
            warning.messageText = "修改 JAR 或 APK 可能破坏数字签名"
            warning.informativeText = "保存后原签名可能失效，文件也可能无法继续运行。是否继续？"
            warning.addButton(withTitle: "继续修改")
            warning.addButton(withTitle: "取消")
            guard warning.runModal() == .alertFirstButtonReturn else { return }
        }
        operationTask?.cancel()
        operation = OperationState(title: title, isRunning: true)
        OneZipDiagnostics.log("edit", "start")

        let originalURL = original.url
        let temporaryURL = originalURL.deletingLastPathComponent()
            .appendingPathComponent(
                ".onezip-edit-\(UUID().uuidString).\(originalURL.pathExtension)"
            )

        operationTask = Task {
            do {
                try fileManager.copyItem(at: originalURL, to: temporaryURL)
            } catch {
                operation = OperationState()
                present(error: error)
                return
            }

            var password = original.isEncrypted
                && sessionPasswordArchivePath == originalURL.standardizedFileURL.path
                ? sessionPassword
                : nil
            var triedSavedPassword = false
            for attempt in 0..<3 {
                do {
                    try await edit(temporaryURL, password)
                    _ = try fileManager.replaceItemAt(
                        originalURL,
                        withItemAt: temporaryURL,
                        backupItemName: nil,
                        options: []
                    )
                    let updated = try await engine.list(
                        archiveURL: originalURL,
                        password: password
                    )
                    archive = updated
                    hoverPreviewCache = [:]
                    previewFileCache = [:]
                    sessionPassword = password
                    sessionPasswordArchivePath = originalURL.standardizedFileURL.path
                    rememberPassword(password, for: originalURL)
                    if !updated.entries.contains(where: { $0.path == currentPath }) {
                        currentPath = ""
                    }
                    selection = Set(
                        updated.entries
                            .filter { selectionAfterEdit.contains($0.path) }
                            .map(\.id)
                    )
                    operation = OperationState()
                    onSuccess?()
                    OneZipDiagnostics.log(
                        "edit",
                        "finish format=\(originalURL.pathExtension.lowercased()) entries=\(updated.entries.count)"
                    )
                    OneZipNotifier.shared.operationCompleted(
                        title: "压缩包已更新",
                        message: originalURL.lastPathComponent
                    )
                    return
                } catch let error as ArchiveError {
                    if (error == .passwordRequired || error == .wrongPassword),
                       attempt < 2 {
                        if !triedSavedPassword {
                            triedSavedPassword = true
                            password = await savedPassword(for: originalURL)
                            if password != nil {
                                continue
                            }
                        }
                        guard
                       let entered = PasswordPrompt.request(
                           title: error == .wrongPassword ? "密码错误" : "需要密码",
                           message: "请输入“\(originalURL.lastPathComponent)”的密码。"
                       ) else {
                            try? fileManager.removeItem(at: temporaryURL)
                            operation = OperationState()
                            present(error: error)
                            return
                        }
                        password = entered
                        continue
                    }
                    try? fileManager.removeItem(at: temporaryURL)
                    operation = OperationState()
                    OneZipDiagnostics.log("edit", "failed error=\(error.localizedDescription)")
                    present(error: error)
                    return
                } catch {
                    try? fileManager.removeItem(at: temporaryURL)
                    operation = OperationState()
                    OneZipDiagnostics.log("edit", "failed error=\(error.localizedDescription)")
                    present(error: error)
                    return
                }
            }
        }
    }

    private var packagingDestinationHint: URL?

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
        for attempt in 0..<3 {
            do {
                return try await extractToCache(
                    entry: entry,
                    archive: archive,
                    purpose: purpose
                )
            } catch let error as ArchiveError {
                guard (error == .passwordRequired || error == .wrongPassword),
                      attempt < 2,
                      let password = PasswordPrompt.request(
                          title: error == .wrongPassword ? "密码错误" : "需要密码",
                          message: "请输入“\(archive.url.lastPathComponent)”的密码。"
                      ) else {
                    throw error
                }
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
        guard UserDefaults.standard.bool(forKey: "saveArchivePasswords"),
              let password, !password.isEmpty else {
            return
        }
        PasswordVault.save(password, for: url)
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
        entriesByParent = Dictionary(
            grouping: archive?.entries ?? [],
            by: \.parentPath
        )
        visibleEntriesCache = nil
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
        removeTemporaryDirectories()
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
            ), let sourceImage = NSImage(contentsOf: sourceURL) else {
                result = nil
                await thumbnailLimiter.release()
                return nil
            }
            let thumbnail = resizedImage(sourceImage, maxDimension: 256)
            if let data = pngData(for: thumbnail) {
                try? fileManager.createDirectory(
                    at: thumbnailDiskURL(for: key).deletingLastPathComponent(),
                    withIntermediateDirectories: true
                )
                try? data.write(to: thumbnailDiskURL(for: key), options: .atomic)
                cacheWriteCount += 1
                if cacheWriteCount.isMultiple(of: 25) {
                    trimCaches()
                }
            }
            thumbnailMemoryCache.setObject(
                thumbnail,
                forKey: key as NSString,
                cost: Int(thumbnail.size.width * thumbnail.size.height * 4)
            )
            result = thumbnail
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

    private func resizedImage(_ image: NSImage, maxDimension: CGFloat) -> NSImage {
        let size = image.size
        guard size.width > 0, size.height > 0 else { return image }
        let scale = min(maxDimension / max(size.width, size.height), 1)
        let targetSize = NSSize(
            width: max(1, size.width * scale),
            height: max(1, size.height * scale)
        )
        let result = NSImage(size: targetSize)
        result.lockFocus()
        NSGraphicsContext.current?.imageInterpolation = .high
        image.draw(
            in: NSRect(origin: .zero, size: targetSize),
            from: NSRect(origin: .zero, size: size),
            operation: .copy,
            fraction: 1
        )
        result.unlockFocus()
        return result
    }

    private func pngData(for image: NSImage) -> Data? {
        guard let tiff = image.tiffRepresentation,
              let representation = NSBitmapImageRep(data: tiff) else {
            return nil
        }
        return representation.representation(using: .png, properties: [:])
    }

    private func removeTemporaryDirectories() {
        for name in [
            "Preview", "Drag", "DragPromise", "Hover", "Nested", "Reveal",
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
        alert.messageText = "已有 \(names.count) 个同名项目"
        alert.informativeText = "请选择如何处理“\(names.prefix(3).joined(separator: "、"))”\(names.count > 3 ? "等" : "")。"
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
        guard reserved.contains(name) else {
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
            if !reserved.contains(candidate) {
                reserved.insert(candidate)
                return candidate
            }
            index += 1
        }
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
        try? fileManager.setAttributes(
            [.modificationDate: Date()],
            ofItemAtPath: url.path
        )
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
        let nonThumbnailFiles = allFiles.filter {
            !$0.path.hasPrefix(thumbnailDirectory.path + "/")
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
    static func request(title: String, message: String) -> String? {
        let alert = NSAlert()
        alert.alertStyle = title == "密码错误" ? .critical : .informational
        alert.messageText = title
        alert.informativeText = message
        alert.addButton(withTitle: "继续")
        alert.addButton(withTitle: "取消")

        let field = NSSecureTextField(frame: NSRect(x: 0, y: 0, width: 320, height: 24))
        field.placeholderString = "压缩包密码"
        alert.accessoryView = field
        alert.window.initialFirstResponder = field
        NSApp.activate(ignoringOtherApps: true)
        guard alert.runModal() == .alertFirstButtonReturn, !field.stringValue.isEmpty else {
            return nil
        }
        return field.stringValue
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
