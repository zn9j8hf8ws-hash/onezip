import AppKit
import OneZipCore
import UniformTypeIdentifiers

struct ArchiveDragPayload: Sendable {
    let archivePath: String
    let entryPaths: [String]
}

enum ArchiveDragPasteboard {
    static let type = NSPasteboard.PasteboardType(
        "local.liu.onezip.internal-drag"
    )

    static func mark(_ pasteboard: NSPasteboard) {
        if pasteboard.types?.contains(type) != true {
            pasteboard.addTypes([type], owner: nil)
        }
        pasteboard.setString("1", forType: type)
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
        model: AppModel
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
        return NSFilePromiseProvider(fileType: type, delegate: delegate)
    }

    func removeAll() {
        delegates.removeAll()
    }
}
