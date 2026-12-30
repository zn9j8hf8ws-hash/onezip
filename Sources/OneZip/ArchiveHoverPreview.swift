import AppKit
import AVKit
import OneZipCore
import SwiftUI

@MainActor
final class HoverPreviewSession {
    static let shared = HoverPreviewSession()
    weak var controller: ArchiveHoverPreviewController?
    var currentEntryPath: String?
    var isActive: Bool { controller != nil && currentEntryPath != nil }
    func activate(controller: ArchiveHoverPreviewController, entry: ArchiveEntry) {
        self.controller = controller
        self.currentEntryPath = entry.path
    }
    func deactivate(controller: ArchiveHoverPreviewController) {
        guard self.controller === controller else { return }
        self.controller = nil
        self.currentEntryPath = nil
    }
}

@MainActor
final class ArchiveHoverPreviewController {
    private weak var anchorView: NSView?
    private let model: AppModel
    private var entry: ArchiveEntry
    var anchorRect: NSRect?
    private var task: Task<Void, Never>?
    private var popover: NSPopover?
    private var toastPanel: NSPanel?
    private var toastTask: Task<Void, Never>?

    init(model: AppModel, entry: ArchiveEntry, anchorView: NSView) {
        self.model = model
        self.entry = entry
        self.anchorView = anchorView
    }

    func switchEntry(to newEntry: ArchiveEntry) {
        task?.cancel()
        entry = newEntry
        task = Task { @MainActor [weak self] in
            guard let self else { return }
            if let preview = await model.hoverPreview(for: newEntry) {
                guard !Task.isCancelled else { return }
                show(preview)
                HoverPreviewSession.shared.activate(controller: self, entry: newEntry)
            }
        }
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
        toastTask?.cancel()
        toastTask = nil
        toastPanel?.orderOut(nil)
        toastPanel = nil
        HoverPreviewSession.shared.deactivate(controller: self)
    }

    private func showToast(_ message: String) {
        popover?.close()
        popover = nil
        toastPanel?.orderOut(nil)
        toastTask?.cancel()
        let size = NSSize(width: max(180, min(420, CGFloat(message.count) * 13 + 36)), height: 34)
        let panel = NSPanel(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .floating
        panel.ignoresMouseEvents = true
        panel.collectionBehavior = [.canJoinAllSpaces, .transient, .ignoresCycle]
        panel.contentViewController = NSHostingController(rootView: HoverToastCapsule(message: message))
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first(where: { NSMouseInRect(mouse, $0.frame, false) }) ?? NSScreen.main
        var origin = NSPoint(x: mouse.x + 14, y: mouse.y - size.height - 14)
        if let frame = screen?.frame {
            origin.x = min(max(origin.x, frame.minX + 8), frame.maxX - size.width - 8)
            origin.y = min(max(origin.y, frame.minY + 8), frame.maxY - size.height - 8)
        }
        panel.setFrameOrigin(origin)
        panel.orderFrontRegardless()
        toastPanel = panel
        toastTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 2_200_000_000)
            guard !Task.isCancelled, let self else { return }
            self.toastPanel?.orderOut(nil)
            self.toastPanel = nil
        }
    }

    private func show(_ preview: HoverPreviewData) {
        guard let anchorView else { return }
        if preview.image == nil, preview.mediaURL == nil, let message = preview.message, !message.isEmpty {
            showToast(message)
            return
        }
        if let popover {
            popover.contentViewController = NSHostingController(
                rootView: ArchiveHoverPreviewCard(data: preview)
            )
            return
        }
        let popover = NSPopover()
        popover.behavior = .semitransient
        popover.animates = false
        popover.contentViewController = NSHostingController(
            rootView: ArchiveHoverPreviewCard(data: preview)
        )
        popover.show(
            relativeTo: anchorRect ?? anchorView.bounds,
            of: anchorView,
            preferredEdge: .maxX
        )
        self.popover = popover
        HoverPreviewSession.shared.activate(controller: self, entry: entry)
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
                    Spacer()
                    if data.isEncryptedPreview {
                        badge("加密", color: .orange)
                    }
                    if data.isReadOnlyPreview {
                        badge("只读预览", color: .secondary)
                    }
                }

                if let url = data.mediaURL, data.mediaKind == .video {
                    HoverVideoPlayerView(url: url)
                        .frame(width: 380, height: 250)
                        .background(Color.black, in: RoundedRectangle(cornerRadius: 8))
                    Text("只读预览 · 默认静音播放")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                } else if let url = data.mediaURL, data.mediaKind == .audio {
                    HoverAudioPlayerView(url: url, artwork: data.image)
                        .frame(width: 380, height: 250)
                } else if let image = data.image {
                    Image(nsImage: image)
                        .resizable()
                        .scaledToFit()
                        .frame(width: 380, height: 250)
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
                    .frame(width: 380, height: 250)
                    .padding(8)
                    .background(
                        .quaternary,
                        in: RoundedRectangle(cornerRadius: 8)
                    )
                } else {
                    ContentUnavailableView(
                        "无法生成预览",
                        systemImage: "doc",
                        description: Text(data.message ?? "此文件类型没有可用的悬停预览。")
                    )
                    .frame(width: 380, height: 250)
                }

                if let message = data.message {
                    HStack(spacing: 6) {
                        Image(systemName: "info.circle")
                        Text(message).font(.caption)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(Color.orange.opacity(0.14), in: Capsule())
                }
                if data.isIndexing {
                    Text("目录较大，预览和索引按需生成；可继续点击浏览。")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            } else {
                ProgressView()
                    .frame(width: 380, height: 280)
            }
        }
        .padding(12)
    }

    private func badge(_ text: String, color: Color) -> some View {
        Text(text)
            .font(.caption2.weight(.medium))
            .foregroundStyle(color)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(color.opacity(0.12), in: Capsule())
    }
}

private struct HoverVideoPlayerView: NSViewRepresentable {
    let url: URL

    func makeNSView(context: Context) -> AVPlayerView {
        let view = AVPlayerView()
        view.controlsStyle = .inline
        view.showsFullScreenToggleButton = false
        let item = AVPlayerItem(url: url)
        let player = AVPlayer(playerItem: item)
        player.isMuted = true
        player.actionAtItemEnd = .pause
        view.player = player
        if UserDefaults.standard.object(forKey: PreviewSettings.audioAutoplayKey) as? Bool ?? true {
            player.play()
        }
        return view
    }

    func updateNSView(_ nsView: AVPlayerView, context: Context) {
        if let current = nsView.player?.currentItem?.asset as? AVURLAsset,
           current.url == url {
            return
        }
        let item = AVPlayerItem(url: url)
        let player = AVPlayer(playerItem: item)
        player.isMuted = true
        nsView.player = player
        if UserDefaults.standard.object(forKey: PreviewSettings.audioAutoplayKey) as? Bool ?? true {
            player.play()
        }
    }

    static func dismantleNSView(_ nsView: AVPlayerView, coordinator: ()) {
        nsView.player?.pause()
        nsView.player = nil
    }
}

@MainActor
private final class HoverAudioPlayerModel: ObservableObject {
    let player: AVPlayer
    @Published var isPlaying = false
    @Published var currentTime: Double = 0
    @Published var duration: Double = 1
    private var timeObserver: Any?
    private var endObserver: NSObjectProtocol?

    init(url: URL) {
        player = AVPlayer(url: url)
        player.actionAtItemEnd = .pause
        timeObserver = player.addPeriodicTimeObserver(
            forInterval: CMTime(seconds: 0.25, preferredTimescale: 600),
            queue: .main
        ) { [weak self] time in
            Task { @MainActor in
                guard let self else { return }
                self.currentTime = max(0, time.seconds.isFinite ? time.seconds : 0)
                if let itemDuration = self.player.currentItem?.duration.seconds,
                   itemDuration.isFinite, itemDuration > 0 {
                    self.duration = itemDuration
                }
            }
        }
        endObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime,
            object: player.currentItem,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.isPlaying = false
                self?.currentTime = 0
                self?.player.seek(to: .zero)
            }
        }
        if UserDefaults.standard.object(forKey: PreviewSettings.audioAutoplayKey) as? Bool ?? true {
            player.play()
            isPlaying = true
        }
    }

    deinit {
        if let timeObserver { player.removeTimeObserver(timeObserver) }
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        player.pause()
    }

    func toggle() {
        if isPlaying {
            player.pause()
        } else {
            if duration > 0, currentTime >= duration - 0.2 {
                player.seek(to: .zero)
            }
            player.play()
        }
        isPlaying.toggle()
    }

    func seek(_ seconds: Double) {
        player.seek(to: CMTime(seconds: seconds, preferredTimescale: 600))
        currentTime = seconds
    }
}

private struct HoverAudioPlayerView: View {
    let url: URL
    let artwork: NSImage?
    @StateObject private var model: HoverAudioPlayerModel

    init(url: URL, artwork: NSImage?) {
        self.url = url
        self.artwork = artwork
        _model = StateObject(wrappedValue: HoverAudioPlayerModel(url: url))
    }

    var body: some View {
        VStack(spacing: 12) {
            if let artwork {
                Image(nsImage: artwork)
                    .resizable()
                    .scaledToFit()
                    .frame(maxWidth: 150, maxHeight: 120)
                    .clipShape(RoundedRectangle(cornerRadius: 10))
            } else {
                Image(systemName: "music.note")
                    .font(.system(size: 54))
                    .foregroundStyle(.secondary)
                    .frame(height: 110)
            }
            Text(url.lastPathComponent)
                .font(.caption.weight(.medium))
                .lineLimit(1)
            HStack(spacing: 10) {
                Button {
                    model.toggle()
                } label: {
                    Image(systemName: model.isPlaying ? "pause.circle.fill" : "play.circle.fill")
                        .font(.system(size: 28))
                }
                .buttonStyle(.plain)
                Slider(
                    value: Binding(
                        get: { model.currentTime },
                        set: { model.seek($0) }
                    ),
                    in: 0...max(model.duration, 0.1)
                )
                Text(timeString(model.currentTime))
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .frame(width: 38)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.quaternary, in: RoundedRectangle(cornerRadius: 8))
    }

    private func timeString(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds >= 0 else { return "0:00" }
        let total = Int(seconds)
        return String(format: "%d:%02d", total / 60, total % 60)
    }
}


struct HoverToastCapsule: View {
    let message: String

    var body: some View {
        Text(message)
            .font(.system(size: 12, weight: .medium))
            .lineLimit(2)
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background(.regularMaterial, in: Capsule())
            .overlay(Capsule().strokeBorder(Color.orange.opacity(0.55), lineWidth: 1))
            .shadow(color: .black.opacity(0.18), radius: 6, y: 2)
            .fixedSize(horizontal: false, vertical: true)
    }
}
