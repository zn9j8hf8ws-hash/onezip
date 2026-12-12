import AppKit
import OneZipCore
import SwiftUI

@MainActor
final class ArchiveHoverPreviewController {
    private weak var anchorView: NSView?
    private let model: AppModel
    private let entry: ArchiveEntry
    private var task: Task<Void, Never>?
    private var popover: NSPopover?

    init(model: AppModel, entry: ArchiveEntry, anchorView: NSView) {
        self.model = model
        self.entry = entry
        self.anchorView = anchorView
    }

    func beginHover() {
        task?.cancel()
        guard UserDefaults.standard.bool(forKey: "hoverPreviewEnabled"),
              !entry.isDirectory else {
            return
        }
        let configured = UserDefaults.standard.object(forKey: "hoverPreviewDelay")
            as? Double ?? 1
        let delay = max(configured, 1)
        task = Task { @MainActor [weak self] in
            try? await Task.sleep(
                nanoseconds: UInt64(delay * 1_000_000_000)
            )
            guard !Task.isCancelled,
                  let self,
                  let preview = await model.hoverPreview(for: entry) else {
                return
            }
            show(preview)
        }
    }

    func endHover() {
        task?.cancel()
        task = nil
        popover?.close()
        popover = nil
    }

    private func show(_ preview: HoverPreviewData) {
        guard let anchorView else { return }
        let popover = NSPopover()
        popover.behavior = .transient
        popover.animates = false
        popover.contentViewController = NSHostingController(
            rootView: ArchiveHoverPreviewCard(data: preview)
        )
        popover.show(
            relativeTo: anchorView.bounds,
            of: anchorView,
            preferredEdge: .maxX
        )
        self.popover = popover
    }
}

struct ArchiveHoverPreviewCard: View {
    let data: HoverPreviewData?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let data {
                HStack(spacing: 8) {
                    Image(systemName: "eye")
                        .foregroundStyle(.secondary)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(data.title)
                            .font(.headline)
                            .lineLimit(1)
                        Text(data.path)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }

                if let image = data.image {
                    Image(nsImage: image)
                        .resizable()
                        .scaledToFit()
                        .frame(width: 360, height: 250)
                        .background(
                            .quaternary,
                            in: RoundedRectangle(cornerRadius: 8)
                        )
                } else if let text = data.text {
                    ScrollView {
                        Text(text.isEmpty ? "（空文件）" : text)
                            .font(.system(.caption, design: .monospaced))
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(width: 360, height: 250)
                    .padding(8)
                    .background(
                        .quaternary,
                        in: RoundedRectangle(cornerRadius: 8)
                    )
                } else {
                    ContentUnavailableView(
                        "无法生成预览",
                        systemImage: "doc",
                        description: Text("此文件类型没有可用的悬停预览。")
                    )
                    .frame(width: 360, height: 250)
                }
            } else {
                ProgressView()
                    .frame(width: 360, height: 280)
            }
        }
        .padding(12)
    }
}
