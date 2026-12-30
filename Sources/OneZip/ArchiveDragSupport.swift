import AppKit
import OneZipCore
import UniformTypeIdentifiers

struct ArchiveDragPayload: Codable, Sendable {
    let archivePath: String
    let entryPaths: [String]
}

enum ArchiveDragPasteboard {
    static let type = NSPasteboard.PasteboardType(
        "local.liu.onezip.internal-drag"
    )
    private static let legacyFilenamesType = NSPasteboard.PasteboardType(
        "NSFilenamesPboardType"
    )

    static func mark(
        _ pasteboard: NSPasteboard,
        payload: ArchiveDragPayload? = nil
    ) {
        if pasteboard.types?.contains(type) != true {
            pasteboard.addTypes([type], owner: nil)
        }
        if let payload,
           let data = try? JSONEncoder().encode(payload),
           let json = String(data: data, encoding: .utf8) {
            pasteboard.setString(json, forType: type)
        } else {
            pasteboard.setString("1", forType: type)
        }
    }

    static func payload(from pasteboard: NSPasteboard) -> ArchiveDragPayload? {
        guard let string = pasteboard.string(forType: type),
              string != "1",
              let data = string.data(using: .utf8) else {
            return nil
        }
        return try? JSONDecoder().decode(ArchiveDragPayload.self, from: data)
    }

    static func fileURLs(from pasteboard: NSPasteboard) -> [URL] {
        if let urls = pasteboard.readObjects(
            forClasses: [NSURL.self],
            options: [.urlReadingFileURLsOnly: true]
        ) as? [URL], !urls.isEmpty {
            return urls
        }
        if let paths = pasteboard.propertyList(forType: legacyFilenamesType) as? [String] {
            return paths.map(URL.init(fileURLWithPath:))
        }
        return []
    }
}

@MainActor
func archiveDragWriter(
    for entry: ArchiveEntry,
    archive: ArchiveContents,
    model: AppModel,
    promiseStore: ArchivePromiseStore
) -> NSPasteboardWriting? {
    let stagedURL = model.stagedDragURL(for: entry, archive: archive)
    return promiseStore.provider(
        for: entry,
        archive: archive,
        model: model,
        stagedURL: stagedURL
    )
}

private final class DragSyncExtractionBox: @unchecked Sendable {
    private let lock = NSLock()
    private var error: Error?

    func set(_ error: Error?) {
        lock.lock()
        self.error = error
        lock.unlock()
    }

    func get() -> Error? {
        lock.lock()
        defer { lock.unlock() }
        return error
    }
}

enum ArchiveDragStagingExtractor {
    static func extract(_ request: ExtractionRequest) -> Error? {
        let semaphore = DispatchSemaphore(value: 0)
        let box = DragSyncExtractionBox()
        Task.detached(priority: .userInitiated) {
            do {
                try await ArchiveEngine.shared.extract(request)
                box.set(nil)
            } catch {
                box.set(error)
            }
            semaphore.signal()
        }
        semaphore.wait()
        return box.get()
    }
}

/// 同时提供 NSFilePromiseProvider 和真实 public.file-url，
/// 让只认文件地址的外部应用（微信、QQ、豆包、网页上传区）也能拿到文件。
final class ArchiveFileURLPromiseProvider: NSFilePromiseProvider {
    override func writableTypes(
        for pasteboard: NSPasteboard
    ) -> [NSPasteboard.PasteboardType] {
        var types = super.writableTypes(for: pasteboard)
        if !types.contains(.fileURL) {
            types.append(.fileURL)
        }
        return types
    }

    override func pasteboardPropertyList(
        forType type: NSPasteboard.PasteboardType
    ) -> Any? {
        if type == .fileURL, let url = userInfo as? URL {
            return (url as NSURL).pasteboardPropertyList(forType: .fileURL)
        }
        return super.pasteboardPropertyList(forType: type)
    }

    override func writingOptions(
        forType type: NSPasteboard.PasteboardType,
        pasteboard: NSPasteboard
    ) -> NSPasteboard.WritingOptions {
        if type == .fileURL { return [] }
        return super.writingOptions(forType: type, pasteboard: pasteboard)
    }
}

@MainActor
final class ArchivePromiseDelegate: NSObject, NSFilePromiseProviderDelegate,
    @unchecked Sendable {
    let id = UUID()
    let entry: ArchiveEntry
    let archive: ArchiveContents
    let model: AppModel
    var onFinish: (() -> Void)?

    init(entry: ArchiveEntry, archive: ArchiveContents, model: AppModel) {
        self.entry = entry
        self.archive = archive
        self.model = model
    }

    func filePromiseProvider(
        _ filePromiseProvider: NSFilePromiseProvider,
        fileNameForType fileType: String
    ) -> String {
        entry.name
    }

    func filePromiseProvider(
        _ filePromiseProvider: NSFilePromiseProvider,
        writePromiseTo url: URL,
        completionHandler: @escaping (Error?) -> Void
    ) {
        Task { @MainActor [weak self] in
            guard let self else {
                completionHandler(ArchiveError.dragRejected)
                return
            }
            do {
                try await model.writeDraggedEntry(entry, from: archive, to: url)
                completionHandler(nil)
                onFinish?()
            } catch {
                completionHandler(error)
                onFinish?()
            }
        }
    }

    func operationQueue(
        for filePromiseProvider: NSFilePromiseProvider
    ) -> OperationQueue {
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
        queue.qualityOfService = .userInitiated
        return queue
    }
}

@MainActor
final class ArchivePromiseStore {
    private var delegates: [UUID: ArchivePromiseDelegate] = [:]

    func provider(
        for entry: ArchiveEntry,
        archive: ArchiveContents,
        model: AppModel,
        stagedURL: URL? = nil
    ) -> NSFilePromiseProvider {
        let type = entry.isDirectory
            ? UTType.folder.identifier
            : (UTType(filenameExtension: entry.fileExtension)?.identifier
                ?? UTType.data.identifier)
        let delegate = ArchivePromiseDelegate(
            entry: entry,
            archive: archive,
            model: model
        )
        let id = delegate.id
        delegates[id] = delegate
        delegate.onFinish = { [weak self] in
            self?.delegates[id] = nil
        }
        if let stagedURL {
            let provider = ArchiveFileURLPromiseProvider(
                fileType: type,
                delegate: delegate
            )
            provider.userInfo = stagedURL
            return provider
        }
        return NSFilePromiseProvider(fileType: type, delegate: delegate)
    }

    func removeAll() {
        delegates.removeAll()
    }
}
