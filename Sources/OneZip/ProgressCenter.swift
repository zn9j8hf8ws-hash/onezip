import AppKit
import Combine
import OneZipCore
import SwiftUI

/// 合并高频进度回调：工作线程只登记最新进度，主线程最多保留一个待执行的刷新任务。
private final class ProgressReportCoalescer: @unchecked Sendable {
    private let lock = NSLock()
    private var pendingProgress: Double?
    private var pendingDetail: String?
    private var scheduled = false
    private let flushHandler: @MainActor (Double?, String?) -> Void

    init(flushHandler: @escaping @MainActor (Double?, String?) -> Void) {
        self.flushHandler = flushHandler
    }

    func submit(_ progress: Double?, _ detail: String?) {
        lock.lock()
        if let progress { pendingProgress = progress }
        if let detail { pendingDetail = detail }
        let shouldSchedule = !scheduled
        if shouldSchedule { scheduled = true }
        lock.unlock()
        if shouldSchedule {
            Task { @MainActor [weak self] in
                self?.flush()
            }
        }
    }

    @MainActor
    func flushNow() {
        flush()
    }

    @MainActor
    private func flush() {
        lock.lock()
        let progress = pendingProgress
        let detail = pendingDetail
        pendingProgress = nil
        pendingDetail = nil
        scheduled = false
        lock.unlock()
        guard progress != nil || detail != nil else { return }
        flushHandler(progress, detail)
    }
}

enum ProgressSubtaskState: Equatable {
    case waiting
    case running
    case succeeded
    case failed(String)
    case cancelled
}

struct ProgressSubtask: Identifiable, Equatable {
    let id: UUID
    var title: String
    var detail: String?
    var progress: Double?
    var state: ProgressSubtaskState = .waiting
}

/// 逐项压缩等批量任务的子任务控制器：每一项可单独更新进度和取消。
@MainActor
final class ProgressSubtaskGroup {
    private weak var center: ProgressCenter?
    private var taskID: UUID?
    private(set) var ids: [UUID] = []

    fileprivate func attach(center: ProgressCenter, taskID: UUID, titles: [String]) {
        self.center = center
        self.taskID = taskID
        ids = center.installSubtasks(taskID: taskID, titles: titles)
    }

    func update(
        id: UUID,
        progress: Double? = nil,
        detail: String? = nil,
        state: ProgressSubtaskState? = nil
    ) {
        guard let center, let taskID else { return }
        center.updateSubtask(
            taskID: taskID,
            subtaskID: id,
            progress: progress,
            detail: detail,
            state: state
        )
    }

    func setCancelHandler(id: UUID, handler: @escaping @MainActor () -> Void) {
        guard let center, let taskID else { return }
        center.setSubtaskCancelHandler(taskID: taskID, subtaskID: id, handler: handler)
    }
}

/// 全局任务中心：串行执行任务队列，并把进度同步给进度窗口 / 胶囊。
@MainActor
final class ProgressCenter: ObservableObject {
    static let shared = ProgressCenter()

    enum TaskState: Equatable {
        case waiting
        case running
        case failed(String)
        case cancelled
    }

    struct ProgressTask: Identifiable {
        let id: UUID
        var title: String
        var detail: String?
        var progress: Double?
        var state: TaskState
        var subtasks: [ProgressSubtask] = []
    }

    typealias Report = @Sendable (Double?, String?) -> Void
    typealias Work = @MainActor (_ report: @escaping Report) async throws -> Void
    typealias Completion = @MainActor (_ taskID: UUID, _ result: Result<Void, Error>) -> Void

    private struct Job {
        let title: String
        let work: Work
        let completion: Completion
    }

    @Published private(set) var tasks: [ProgressTask] = []
    @Published var isQueueExpanded = false
    @Published var isCollapsed = false
    @Published var alwaysOnTop: Bool {
        didSet {
            UserDefaults.standard.set(alwaysOnTop, forKey: "progressWindowAlwaysOnTop")
        }
    }

    private var jobs: [UUID: Job] = [:]
    private var subtaskCancelHandlers: [UUID: [UUID: @MainActor () -> Void]] = [:]
    private var activeTaskID: UUID?
    private var activeHandle: Task<Void, Never>?
    private var removalTasks: [UUID: Task<Void, Never>] = [:]
    private var hideTask: Task<Void, Never>?
    var quitWhenFinished = false
    @Published var isWindowHidden = false

    /// 允许在任务运行中关闭进度窗口；任务继续执行，新任务入队时自动重新显示。
    func hideWindow() {
        isWindowHidden = true
        ProgressWindowController.shared.sync()
    }

    var runningTask: ProgressTask? {
        tasks.first { $0.state == .running }
    }

    var waitingTasks: [ProgressTask] {
        tasks.filter { $0.state == .waiting }
    }

    var failedCount: Int {
        tasks.filter {
            if case .failed = $0.state { return true }
            return false
        }.count
    }

    var activeCount: Int {
        tasks.filter { $0.state == .running || $0.state == .waiting }.count
    }

    var overallProgress: Double? {
        guard let running = runningTask else { return nil }
        return running.progress
    }

    private init() {
        if UserDefaults.standard.object(forKey: "progressWindowAlwaysOnTop") == nil {
            alwaysOnTop = true
        } else {
            alwaysOnTop = UserDefaults.standard.bool(forKey: "progressWindowAlwaysOnTop")
        }
    }

    @discardableResult
    func enqueue(
        title: String,
        work: @escaping Work,
        completion: @escaping Completion = { _, _ in }
    ) -> UUID {
        hideTask?.cancel()
        hideTask = nil
        isWindowHidden = false
        let task = ProgressTask(
            id: UUID(),
            title: title,
            detail: nil,
            progress: nil,
            state: .waiting
        )
        tasks.append(task)
        jobs[task.id] = Job(title: title, work: work, completion: completion)
        startNextIfNeeded()
        return task.id
    }

    /// 用于逐项压缩：同一个主进度任务下显示每一项的子任务进度，并可单独取消。
    @discardableResult
    func enqueueWithSubtasks(
        title: String,
        subtaskTitles: [String],
        work: @escaping @MainActor (_ report: @escaping Report, _ subtasks: ProgressSubtaskGroup) async throws -> Void,
        completion: @escaping Completion = { _, _ in }
    ) -> UUID {
        let group = ProgressSubtaskGroup()
        let taskID = enqueue(
            title: title,
            work: { report in
                try await work(report, group)
            },
            completion: completion
        )
        group.attach(center: self, taskID: taskID, titles: subtaskTitles)
        return taskID
    }

    fileprivate func installSubtasks(taskID: UUID, titles: [String]) -> [UUID] {
        let subtasks = titles.map { ProgressSubtask(id: UUID(), title: $0) }
        update(taskID) { $0.subtasks = subtasks }
        return subtasks.map(\.id)
    }

    fileprivate func setSubtaskCancelHandler(
        taskID: UUID,
        subtaskID: UUID,
        handler: @escaping @MainActor () -> Void
    ) {
        subtaskCancelHandlers[taskID, default: [:]][subtaskID] = handler
    }

    fileprivate func updateSubtask(
        taskID: UUID,
        subtaskID: UUID,
        progress: Double? = nil,
        detail: String? = nil,
        state: ProgressSubtaskState? = nil
    ) {
        guard let taskIndex = tasks.firstIndex(where: { $0.id == taskID }),
              let subIndex = tasks[taskIndex].subtasks.firstIndex(where: { $0.id == subtaskID }) else {
            return
        }
        let currentState = tasks[taskIndex].subtasks[subIndex].state
        switch currentState {
        case .succeeded, .failed, .cancelled:
            return
        case .waiting, .running:
            break
        }
        if let progress { tasks[taskIndex].subtasks[subIndex].progress = max(0, min(1, progress)) }
        if let detail { tasks[taskIndex].subtasks[subIndex].detail = detail }
        if let state { tasks[taskIndex].subtasks[subIndex].state = state }
        ProgressWindowController.shared.sync()
    }

    func cancelSubtask(taskID: UUID, subtaskID: UUID) {
        guard let task = tasks.first(where: { $0.id == taskID }),
              let subtask = task.subtasks.first(where: { $0.id == subtaskID }) else {
            return
        }
        switch subtask.state {
        case .succeeded, .failed, .cancelled:
            return
        case .waiting, .running:
            break
        }
        updateSubtask(taskID: taskID, subtaskID: subtaskID, state: .cancelled)
        subtaskCancelHandlers[taskID]?[subtaskID]?()
    }

    private func startNextIfNeeded() {
        guard activeTaskID == nil else {
            ProgressWindowController.shared.sync()
            return
        }
        guard let next = tasks.first(where: { $0.state == .waiting }),
              let job = jobs[next.id] else {
            ProgressWindowController.shared.sync()
            return
        }
        activeTaskID = next.id
        update(next.id) {
            $0.state = .running
            $0.progress = nil
            $0.detail = nil
        }
        ProgressWindowController.shared.sync()
        activeHandle = Task { @MainActor [weak self] in
            let reporter = ProgressReportCoalescer { [weak self] progress, detail in
                self?.report(id: next.id, progress: progress, detail: detail)
            }
            do {
                try await job.work { progress, detail in
                    reporter.submit(progress, detail)
                }
                reporter.flushNow()
                self?.finish(id: next.id, result: .success(()))
            } catch is CancellationError {
                self?.finish(id: next.id, result: .failure(CancellationError()))
            } catch {
                self?.finish(id: next.id, result: .failure(error))
            }
        }
    }

    private func report(id: UUID, progress: Double?, detail: String?) {
        update(id) {
            if let progress { $0.progress = progress }
            if let detail { $0.detail = detail }
        }
    }

    private func update(_ id: UUID, _ change: (inout ProgressTask) -> Void) {
        guard let index = tasks.firstIndex(where: { $0.id == id }) else { return }
        change(&tasks[index])
        ProgressWindowController.shared.sync()
    }

    private func finish(id: UUID, result: Result<Void, Error>) {
        let job = jobs.removeValue(forKey: id)
        subtaskCancelHandlers.removeValue(forKey: id)
        activeTaskID = nil
        activeHandle = nil
        switch result {
        case .success:
            tasks.removeAll { $0.id == id }
        case .failure(let error):
            let cancelled = error is CancellationError
                || (error as? ArchiveError) == .cancelled
            if cancelled {
                update(id) { $0.state = .cancelled }
                scheduleRemoval(of: id)
            } else {
                update(id) { $0.state = .failed(error.localizedDescription) }
                isCollapsed = false
                isQueueExpanded = true
            }
        }
        job?.completion(id, result)
        startNextIfNeeded()
        ProgressWindowController.shared.sync()
        checkQuitWait()
    }

    func checkQuitWait() {
        guard quitWhenFinished, activeCount == 0 else { return }
        quitWhenFinished = false
        NSApp.reply(toApplicationShouldTerminate: true)
    }

    /// 从任务行“报告问题”：展示诊断摘要并支持复制。
    func reportProblem(for task: ProgressTask) {
        ProgressWindowController.shared.sync()
        var errorText = ""
        if case .failed(let message) = task.state {
            errorText = message
        }
        var logTail = ""
        let logURL = OneZipDiagnostics.logFileURL
        if let data = try? Data(contentsOf: logURL), let text = String(data: data, encoding: .utf8) {
            let lines = text.split(separator: "\n").suffix(30)
            logTail = lines.joined(separator: "\n")
        }
        let version = Bundle.main.object(
            forInfoDictionaryKey: "CFBundleShortVersionString"
        ) as? String ?? "?"
        let build = Bundle.main.object(
            forInfoDictionaryKey: "CFBundleVersion"
        ) as? String ?? "?"
        let report = LF(
            "OneZip %@ (Build %@) · macOS %@\n时间：%@\n任务：%@\n错误：%@\n\n最近日志：\n%@",
            version,
            build,
            ProcessInfo.processInfo.operatingSystemVersionString,
            Date().formatted(date: .abbreviated, time: .standard),
            task.title,
            errorText,
            logTail
        )
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = LF("任务失败：%@", task.title)
        alert.informativeText = errorText.isEmpty ? L("未知错误") : errorText
        alert.accessoryView = {
            let textView = NSTextView(frame: NSRect(x: 0, y: 0, width: 420, height: 130))
            textView.isEditable = false
            textView.font = .monospacedSystemFont(ofSize: 10, weight: .regular)
            textView.string = report
            let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 420, height: 130))
            scroll.hasVerticalScroller = true
            scroll.documentView = textView
            return scroll
        }()
        alert.addButton(withTitle: L("复制诊断信息"))
        alert.addButton(withTitle: L("关闭"))
        if alert.runModal() == .alertFirstButtonReturn {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(report, forType: .string)
        }
    }

    private func scheduleRemoval(of id: UUID) {
        removalTasks[id]?.cancel()
        removalTasks[id] = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 1_200_000_000)
            guard !Task.isCancelled else { return }
            self?.tasks.removeAll { $0.id == id }
            self?.removalTasks[id] = nil
            ProgressWindowController.shared.sync()
        }
    }

    func currentTaskID() -> UUID? {
        activeTaskID
    }

    func cancel(id: UUID) {
        guard let task = tasks.first(where: { $0.id == id }) else { return }
        if task.state == .waiting {
            let job = jobs.removeValue(forKey: id)
            subtaskCancelHandlers.removeValue(forKey: id)
            tasks.removeAll { $0.id == id }
            job?.completion(id, .failure(CancellationError()))
            ProgressWindowController.shared.sync()
            checkQuitWait()
            return
        }
        if task.state == .running, activeTaskID == id {
            activeHandle?.cancel()
        }
        if case .failed = task.state {
            dismiss(id: id)
        }
    }

    func cancelCurrent() {
        if activeTaskID != nil {
            activeHandle?.cancel()
        }
    }

    func cancelAll() {
        let waitingIDs = tasks.filter { $0.state == .waiting }.map(\.id)
        for id in waitingIDs {
            cancel(id: id)
        }
        activeHandle?.cancel()
        ProgressWindowController.shared.sync()
    }

    func dismiss(id: UUID) {
        removalTasks[id]?.cancel()
        removalTasks[id] = nil
        tasks.removeAll { $0.id == id }
        ProgressWindowController.shared.sync()
    }

    func clearFinished() {
        let finished = tasks.filter {
            switch $0.state {
            case .failed, .cancelled: return true
            default: return false
            }
        }.map(\.id)
        for id in finished {
            removalTasks[id]?.cancel()
            removalTasks[id] = nil
        }
        tasks.removeAll { finished.contains($0.id) }
        ProgressWindowController.shared.sync()
    }

    func moveWaitingTask(_ id: UUID, before targetID: UUID) {
        guard id != targetID,
              let from = tasks.firstIndex(where: { $0.id == id }),
              tasks[from].state == .waiting,
              let target = tasks.firstIndex(where: { $0.id == targetID }),
              tasks[target].state == .waiting else {
            return
        }
        let task = tasks.remove(at: from)
        let insertion = from < target ? target - 1 : target
        tasks.insert(task, at: min(max(insertion, 0), tasks.count))
        objectWillChange.send()
    }
}

@MainActor
final class ProgressWindowController: NSObject {
    static let shared = ProgressWindowController()

    private var panel: ProgressPanel?
    private var hosting: NSHostingView<ProgressWindowView>?
    private var cancellables = Set<AnyCancellable>()
    private var moveObserver: NSObjectProtocol?

    private override init() {
        super.init()
        ProgressCenter.shared.objectWillChange
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                self?.sync()
            }
            .store(in: &cancellables)
    }

    private func observeMove(_ panel: NSWindow) {
        guard moveObserver == nil else { return }
        moveObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didMoveNotification,
            object: panel,
            queue: .main
        ) { [weak panel] _ in
            Task { @MainActor in
                guard let frame = panel?.frame else { return }
                UserDefaults.standard.set(Double(frame.maxX), forKey: "progressWindowAnchorX")
                UserDefaults.standard.set(Double(frame.maxY), forKey: "progressWindowAnchorY")
            }
        }
    }

    private func clampedFrame(_ frame: NSRect, anchor: NSPoint) -> NSRect {
        let screen = NSScreen.screens.first {
            $0.visibleFrame.contains(anchor)
                || $0.frame.contains(anchor)
        } ?? NSScreen.main
        guard let visible = screen?.visibleFrame else { return frame }
        var result = frame
        if result.maxX > visible.maxX { result.origin.x = visible.maxX - result.width }
        if result.minX < visible.minX { result.origin.x = visible.minX }
        if result.maxY > visible.maxY { result.origin.y = visible.maxY - result.height }
        if result.minY < visible.minY { result.origin.y = visible.minY }
        return result
    }

    func sync() {
        let center = ProgressCenter.shared
        let shouldShow = !center.isWindowHidden
            && !center.tasks.isEmpty
            && (center.activeCount > 0 || center.failedCount > 0)
        guard shouldShow else {
            panel?.orderOut(nil)
            if center.isCollapsed {
                DispatchQueue.main.async {
                    center.isCollapsed = false
                }
            }
            return
        }
        let panel = ensurePanel()
        panel.level = center.alwaysOnTop ? .floating : .normal
        guard let hosting else { return }
        hosting.layoutSubtreeIfNeeded()
        var size = hosting.fittingSize
        if size.width < 10 || size.height < 10 {
            size = center.isCollapsed
                ? NSSize(width: 72, height: 72)
                : NSSize(width: 376, height: 160)
        }
        let anchor: NSPoint
        if panel.isVisible {
            anchor = NSPoint(x: panel.frame.maxX, y: panel.frame.maxY)
        } else {
            anchor = defaultAnchor()
        }
        let frame = clampedFrame(
            NSRect(
                x: anchor.x - size.width,
                y: anchor.y - size.height,
                width: size.width,
                height: size.height
            ),
            anchor: anchor
        )
        if panel.isVisible, abs(panel.frame.minX - frame.minX) < 1,
           abs(panel.frame.minY - frame.minY) < 1,
           abs(panel.frame.width - frame.width) < 1,
           abs(panel.frame.height - frame.height) < 1 {
            return
        }
        panel.setFrame(frame, display: true)
        if !panel.isVisible {
            panel.orderFrontRegardless()
        }
    }

    private func defaultAnchor() -> NSPoint {
        if let sx = UserDefaults.standard.object(forKey: "progressWindowAnchorX") as? Double,
           let sy = UserDefaults.standard.object(forKey: "progressWindowAnchorY") as? Double {
            let saved = NSPoint(x: sx, y: sy)
            if NSScreen.screens.contains(where: { $0.frame.contains(saved) }) {
                return saved
            }
        }
        let point = NSEvent.mouseLocation
        let screen = NSScreen.screens.first {
            NSMouseInRect(point, $0.frame, false)
        } ?? NSScreen.main
        let visible = screen?.visibleFrame
            ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        return NSPoint(x: visible.maxX - 16, y: visible.maxY - 16)
    }

    private func ensurePanel() -> ProgressPanel {
        if let panel { return panel }
        let panel = ProgressPanel(
            contentRect: NSRect(x: 0, y: 0, width: 376, height: 160),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.isMovableByWindowBackground = true
        panel.isFloatingPanel = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        let hosting = NSHostingView(rootView: ProgressWindowView(center: ProgressCenter.shared))
        hosting.sizingOptions = [.intrinsicContentSize]
        panel.contentView = hosting
        self.hosting = hosting
        self.panel = panel
        observeMove(panel)
        return panel
    }
}

private final class ProgressPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

struct ProgressWindowView: View {
    @ObservedObject var center: ProgressCenter
    @ObservedObject private var themeAccent = ThemeAccentStore.shared
    @State private var draggedID: UUID?

    var body: some View {
        Group {
            if center.isCollapsed && center.activeCount > 0 {
                capsule
            } else {
                card
            }
        }
    }

    private var capsule: some View {
        ZStack {
            Circle()
                .fill(.regularMaterial)
            Circle()
                .stroke(Color.white.opacity(0.35), lineWidth: 1)
            Circle()
                .trim(from: 0, to: max(0.03, min(center.overallProgress ?? 0, 1)))
                .stroke(
                    OneZipTheme.accent,
                    style: StrokeStyle(lineWidth: 4, lineCap: .round)
                )
                .rotationEffect(.degrees(-90))
                .padding(5)
            VStack(spacing: 1) {
                Text(percentText(center.overallProgress))
                    .font(.system(size: 12, weight: .semibold))
                    .monospacedDigit()
                Text("\(center.activeCount) 项")
                    .font(.system(size: 9))
                    .foregroundStyle(.secondary)
            }
        }
        .frame(width: 64, height: 64)
        .contentShape(Circle())
        .onTapGesture {
            center.isCollapsed = false
        }
        .help("点按恢复进度窗口")
        .padding(3)
    }

    private var card: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let running = center.runningTask {
                runningHeader(running)
                runningProgress(running)
            } else {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                    Text("\(center.failedCount) 项任务失败")
                        .font(.system(size: 13, weight: .semibold))
                    Spacer()
                }
            }
            queueArea
            footer
        }
        .padding(14)
        .frame(width: 360, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(.regularMaterial)
                .overlay {
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .stroke(Color.white.opacity(0.35), lineWidth: 1)
                }
        )
        .padding(4)
    }

    private func runningHeader(_ task: ProgressCenter.ProgressTask) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "archivebox.fill")
                .font(.system(size: 16))
                .foregroundStyle(OneZipTheme.accent)
                .frame(width: 30, height: 30)
                .background(OneZipTheme.accent.opacity(0.14), in: Circle())
            VStack(alignment: .leading, spacing: 2) {
                Text(task.title)
                    .font(.system(size: 13, weight: .semibold))
                    .lineLimit(1)
                if let detail = task.detail, !detail.isEmpty {
                    Text(detail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
            Spacer(minLength: 4)
            Button {
                center.alwaysOnTop.toggle()
            } label: {
                Image(systemName: center.alwaysOnTop ? "pin.fill" : "pin")
                    .font(.system(size: 12))
                    .foregroundStyle(center.alwaysOnTop ? OneZipTheme.accent : .secondary)
                    .frame(width: 22, height: 22)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(center.alwaysOnTop ? "取消置顶" : "保持置顶")
            Button {
                center.isCollapsed = true
            } label: {
                Image(systemName: "rectangle.compress.vertical")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .frame(width: 22, height: 22)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("收起为胶囊")
            Button {
                center.hideWindow()
            } label: {
                Image(systemName: "xmark.circle")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .frame(width: 22, height: 22)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("关闭进度窗口（任务继续）")
        }
    }

    private func runningProgress(_ task: ProgressCenter.ProgressTask) -> some View {
        VStack(spacing: 5) {
            HStack {
                Text(percentText(task.progress))
                    .font(.system(size: 12, weight: .semibold))
                    .monospacedDigit()
                Spacer()
                if center.waitingTasks.isEmpty {
                    Text("正在处理")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    Text("还有 \(center.waitingTasks.count) 项等待")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            ProgressView(value: max(0, min(task.progress ?? 0, 1)))
                .progressViewStyle(.linear)
                .tint(OneZipTheme.accent)
            if !task.subtasks.isEmpty {
                if task.subtasks.count > 5 {
                    ScrollView(.vertical, showsIndicators: true) {
                        subtaskRows(task)
                    }
                    .frame(maxHeight: 118)
                } else {
                    subtaskRows(task)
                }
            }
        }
    }

    private func subtaskRows(_ task: ProgressCenter.ProgressTask) -> some View {
        VStack(spacing: 2) {
            ForEach(task.subtasks) { subtask in
                HStack(spacing: 5) {
                    subtaskIcon(subtask.state)
                    Text(subtask.title)
                        .font(.system(size: 10))
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer(minLength: 4)
                    if subtask.state == .running {
                        Text(percentText(subtask.progress))
                            .font(.system(size: 9))
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                    if subtask.state == .waiting || subtask.state == .running {
                        Button {
                            center.cancelSubtask(taskID: task.id, subtaskID: subtask.id)
                        } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 8, weight: .semibold))
                                .foregroundStyle(.secondary)
                                .frame(width: 16, height: 16)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .help("取消")
                    }
                }
                .padding(.horizontal, 4)
                .padding(.vertical, 2)
                .background(
                    Color.primary.opacity(0.04),
                    in: RoundedRectangle(cornerRadius: 5)
                )
            }
        }
    }

    @ViewBuilder
    private func subtaskIcon(_ state: ProgressSubtaskState) -> some View {
        switch state {
        case .waiting:
            Image(systemName: "circle")
                .font(.system(size: 9))
                .foregroundStyle(.secondary)
        case .running:
            Image(systemName: "arrow.down.circle.fill")
                .font(.system(size: 9))
                .foregroundStyle(OneZipTheme.accent)
        case .succeeded:
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 9))
                .foregroundStyle(.green)
        case .failed:
            Image(systemName: "exclamationmark.circle.fill")
                .font(.system(size: 9))
                .foregroundStyle(.orange)
        case .cancelled:
            Image(systemName: "minus.circle")
                .font(.system(size: 9))
                .foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private var queueArea: some View {
        let waiting = center.waitingTasks
        let failed = center.tasks.filter {
            if case .failed = $0.state { return true }
            return false
        }
        let others = center.tasks.filter {
            if case .failed = $0.state { return false }
            return $0.state != .running && $0.state != .waiting
        }
        let queuedTasks = failed + waiting + others
        if !waiting.isEmpty || !failed.isEmpty || !others.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                Button {
                    withAnimation(.easeInOut(duration: 0.16)) {
                        center.isQueueExpanded.toggle()
                    }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: center.isQueueExpanded
                            ? "chevron.down" : "chevron.right")
                            .font(.system(size: 9, weight: .semibold))
                        if waiting.isEmpty {
                            Text("\(failed.count + others.count) 项已结束")
                        } else {
                            Text("还有 \(waiting.count) 项等待处理")
                        }
                        Spacer()
                        if !failed.isEmpty, !waiting.isEmpty {
                            Text("失败 \(failed.count) 项")
                                .foregroundStyle(.orange)
                        }
                    }
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                if center.isQueueExpanded {
                    VStack(spacing: 4) {
                        ForEach(queuedTasks) { task in
                            queueRow(task)
                        }
                    }
                }
            }
            .padding(8)
            .background(
                Color.primary.opacity(0.05),
                in: RoundedRectangle(cornerRadius: 10, style: .continuous)
            )
        }
    }

    @ViewBuilder
    private func queueRow(_ task: ProgressCenter.ProgressTask) -> some View {
        HStack(spacing: 6) {
            stateIcon(task.state)
            VStack(alignment: .leading, spacing: 1) {
                Text(task.title)
                    .font(.system(size: 12))
                    .lineLimit(1)
                if case .failed(let message) = task.state, !message.isEmpty {
                    Text(message)
                        .font(.system(size: 10))
                        .foregroundStyle(.orange)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 4)
            Text(stateText(task.state))
                .font(.system(size: 10))
                .foregroundStyle(.secondary)
            if case .failed = task.state {
                Button {
                    center.reportProblem(for: task)
                } label: {
                    Image(systemName: "exclamationmark.bubble")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.orange)
                        .frame(width: 18, height: 18)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("报告问题")
            }
            Button {
                center.cancel(id: task.id)
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 18, height: 18)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(task.state == .waiting ? "取消这项任务" : "移除")
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 4)
        .background(
            task.id == draggedID
                ? OneZipTheme.accent.opacity(0.10)
                : Color.clear,
            in: RoundedRectangle(cornerRadius: 6)
        )
        .onDrag {
            draggedID = task.id
            return NSItemProvider(object: task.id.uuidString as NSString)
        }
        .onDrop(
            of: [.plainText],
            delegate: ProgressTaskDropDelegate(
                taskID: task.id,
                draggedID: $draggedID,
                center: center
            )
        )
    }

    private var footer: some View {
        HStack(spacing: 8) {
            if center.activeCount > 0 {
                Menu {
                    Button("取消当前任务") {
                        center.cancelCurrent()
                    }
                    Button("全部取消") {
                        center.cancelAll()
                    }
                } label: {
                    Label("取消", systemImage: "xmark.circle")
                        .font(.caption.weight(.medium))
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
            } else {
                Button("清除") {
                    center.clearFinished()
                }
                .buttonStyle(.plain)
                .font(.caption.weight(.medium))
                .foregroundStyle(OneZipTheme.accent)
            }
            Spacer()
            Text(summaryText)
                .font(.system(size: 10))
                .foregroundStyle(.secondary)
        }
    }

    private var summaryText: String {
        if center.runningTask != nil {
            let total = center.activeCount
            return total > 1 ? "进行中 1 · 等待 \(total - 1)" : "进行中"
        }
        return "已完成"
    }

    private func stateIcon(_ state: ProgressCenter.TaskState) -> some View {
        Group {
            switch state {
            case .waiting:
                Image(systemName: "clock")
                    .foregroundStyle(.secondary)
            case .running:
                ProgressView()
                    .controlSize(.mini)
            case .failed:
                Image(systemName: "exclamationmark.circle.fill")
                    .foregroundStyle(.orange)
            case .cancelled:
                Image(systemName: "minus.circle")
                    .foregroundStyle(.secondary)
            }
        }
        .font(.system(size: 11))
        .frame(width: 14)
    }

    private func stateText(_ state: ProgressCenter.TaskState) -> String {
        switch state {
        case .waiting: return "等待"
        case .running: return "进行中"
        case .failed: return "失败"
        case .cancelled: return "已取消"
        }
    }

    private func percentText(_ progress: Double?) -> String {
        "\(Int((max(0, min(progress ?? 0, 1)) * 100).rounded()))%"
    }
}

private struct ProgressTaskDropDelegate: DropDelegate {
    let taskID: UUID
    @Binding var draggedID: UUID?
    let center: ProgressCenter

    func dropUpdated(info: DropInfo) -> DropProposal? {
        DropProposal(operation: .move)
    }

    func performDrop(info: DropInfo) -> Bool {
        draggedID = nil
        return true
    }

    func dropEntered(info: DropInfo) {
        guard let draggedID, draggedID != taskID else { return }
        Task { @MainActor in
            center.moveWaitingTask(draggedID, before: taskID)
        }
    }
}