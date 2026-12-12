import SwiftUI

struct BrowserChromeFooter: View {
    @ObservedObject var model: AppModel
    @AppStorage("windowAlwaysOnTop") private var windowAlwaysOnTop = false

    var body: some View {
        HStack(spacing: 12) {
            if model.operation.isRunning {
                runningOperation
            } else {
                actionButtons
            }

            pinButton

            Spacer()

            Text(model.statusText)
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 13)
                .frame(height: 32)
                .background(
                    Color(nsColor: .controlBackgroundColor).opacity(0.72),
                    in: Capsule()
                )
                .lineLimit(1)
        }
    }

    private var runningOperation: some View {
        HStack(spacing: 9) {
            ProgressView()
                .controlSize(.small)
            VStack(alignment: .leading, spacing: 1) {
                Text(model.operation.detail ?? model.operation.title)
                    .font(.caption)
                    .lineLimit(1)
                if let progress = model.operation.progress {
                    ProgressView(value: progress)
                        .frame(width: 140)
                }
            }
            Button("取消") {
                model.cancelOperation()
            }
            .controlSize(.small)
        }
        .padding(.horizontal, 14)
        .frame(height: 42)
        .background(toolbarBackground)
    }

    private var actionButtons: some View {
        HStack(spacing: 8) {
            Button {
                if model.selection.isEmpty {
                    model.extractAll()
                } else {
                    model.extractSelection()
                }
            } label: {
                Label(
                    model.selection.isEmpty ? "全部解压" : "解压所选",
                    systemImage: "arrow.down.to.line.compact"
                )
                .font(.system(size: 13, weight: .medium))
                .padding(.horizontal, 5)
                .frame(minWidth: 108, alignment: .leading)
            }
            .buttonStyle(.plain)
            .disabled(
                model.archive == nil
                    || model.archive?.entries.isEmpty == true
                    || model.isBusy
            )
        }
        .padding(.horizontal, 14)
        .frame(height: 42)
        .background(toolbarBackground)
    }

    private var pinButton: some View {
        Button {
            let pinned = !windowAlwaysOnTop
            windowAlwaysOnTop = pinned
            WindowActions.setPinned(pinned)
        } label: {
            Label(
                windowAlwaysOnTop ? "取消钉住" : "钉住",
                systemImage: windowAlwaysOnTop ? "pin.fill" : "pin"
            )
            .font(.system(size: 13, weight: .medium))
            .lineLimit(1)
            .padding(.horizontal, 12)
            .frame(width: 116, height: 32)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(windowAlwaysOnTop ? Color.white : Color.primary)
        .background(
            windowAlwaysOnTop
                ? AnyShapeStyle(OneZipTheme.accent)
                : AnyShapeStyle(Color(nsColor: .controlBackgroundColor).opacity(0.82)),
            in: Capsule()
        )
        .overlay {
            Capsule()
                .stroke(.white.opacity(0.32), lineWidth: 1)
        }
        .shadow(color: .black.opacity(0.08), radius: 10, y: 4)
        .help(windowAlwaysOnTop ? "取消窗口置顶" : "让 OneZip 保持在普通窗口上方")
        .accessibilityLabel(windowAlwaysOnTop ? "取消钉住窗口" : "钉住窗口")
    }

    private var toolbarBackground: some View {
        Capsule()
            .fill(Color(nsColor: .controlBackgroundColor).opacity(0.82))
            .overlay {
                Capsule()
                    .stroke(.white.opacity(0.32), lineWidth: 1)
            }
            .shadow(color: .black.opacity(0.08), radius: 10, y: 4)
    }
}

struct EmptyArchiveView: View {
    let searching: Bool

    var body: some View {
        VStack(spacing: 8) {
            Image(systemName: searching ? "magnifyingglass" : "folder")
                .font(.system(size: 34))
                .foregroundStyle(.tertiary)
            Text(searching ? "没有匹配的文件" : "此文件夹为空")
                .foregroundStyle(.secondary)
        }
    }
}

struct WelcomeView: View {
    @ObservedObject var model: AppModel

    var body: some View {
        VStack(spacing: 18) {
            Spacer()
            Image(systemName: "archivebox.fill")
                .font(.system(size: 66, weight: .medium))
                .foregroundStyle(OneZipTheme.accent)
            VStack(spacing: 5) {
                Text("OneZip")
                    .font(.system(size: 32, weight: .semibold))
                Text("打开压缩包，或把文件拖到这里创建压缩包")
                    .foregroundStyle(.secondary)
            }
            HStack(spacing: 12) {
                Button("打开压缩包…") {
                    model.chooseArchive()
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                Button("创建压缩包…") {
                    model.beginPackaging()
                }
                .controlSize(.large)
            }
            Text("ZIP · 7Z · RAR · TAR · GZ · BZ2 · XZ")
                .font(.caption)
                .foregroundStyle(.tertiary)
            Spacer()
        }
        .padding(40)
    }
}
