import SwiftUI

struct BrowserChromeFooter: View {
    @ObservedObject var model: AppModel
    @EnvironmentObject private var themeAccent: ThemeAccentStore
    @AppStorage("windowAlwaysOnTop") private var windowAlwaysOnTop = false

    var body: some View {
        HStack(spacing: 14) {
            if model.operation.isRunning {
                runningOperation
            } else {
                actionButtons
                    .fixedSize(horizontal: true, vertical: false)
                    .layoutPriority(2)
            }

            Spacer(minLength: 12)

            if let notice = model.archiveSpecialFormatNotice {
                Text(notice)
                    .font(.system(size: 12))
                    .foregroundStyle(Color(hex: 0xB26B00))
                    .lineLimit(1)
                    .layoutPriority(1)
                    .help(notice)
            }

            Text(footerStatusText)
                .font(.system(size: 14))
                .foregroundStyle(OneZipTheme.textMuted)
                .lineLimit(1)
                .truncationMode(.tail)
                .layoutPriority(0)
                .help(footerStatusText)
        }
        .padding(.horizontal, 20)
        .frame(height: 58)
        .background(OneZipTheme.windowBackground)
    }

    private var selectedCount: Int {
        model.selection.count
    }

    private var isDraft: Bool {
        model.isDraftArchive
    }

    private var footerStatusText: String {
        if model.isIndexing {
            return model.statusText
        }
        if selectedCount == 0 {
            let base = model.statusText
            return base.hasPrefix("当前文件夹") ? base : "当前文件夹 · \(base)"
        }
        var text = "已选 \(selectedCount) 项 · 当前文件夹共 \(model.visibleEntries.count) 项"
        if model.hiddenAuxiliaryCount > 0 {
            text += " · 已隐藏 \(model.hiddenAuxiliaryCount) 个辅助项目"
        }
        return text
    }

    private var runningOperation: some View {
        HStack(spacing: 10) {
            ProgressView()
                .controlSize(.small)
            VStack(alignment: .leading, spacing: 2) {
                Text(model.operation.detail ?? model.operation.title)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(OneZipTheme.textPrimary)
                    .lineLimit(1)
                if let progress = model.operation.progress {
                    ProgressView(value: progress)
                        .frame(width: 150)
                }
            }
            Button("取消") {
                model.cancelOperation()
            }
            .buttonStyle(.plain)
            .font(.system(size: 13, weight: .medium))
            .foregroundStyle(OneZipTheme.accent)
        }
        .padding(.horizontal, 18)
        .frame(height: 35)
        .background(
            OneZipTheme.windowBackground,
            in: Capsule()
        )
        .overlay {
            Capsule().stroke(OneZipTheme.controlBorder, lineWidth: 1)
        }
    }

    private var actionButtons: some View {
        HStack(spacing: 14) {
            extractButton
            previewButton
            pinButton
        }
        .fixedSize(horizontal: true, vertical: false)
    }

    private var extractButton: some View {
        let title: String
        let symbol: String
        let disabled: Bool
        let action: () -> Void
        if isDraft {
            title = "保存待创建压缩包…"
            symbol = "square.and.arrow.down"
            disabled = model.draftSources.isEmpty || model.isBusy
            action = { model.saveDraftArchive() }
        } else if selectedCount > 0 {
            title = "解压所选 (\(selectedCount))"
            symbol = "arrow.down.to.line"
            disabled = model.archive == nil || model.isBusy
            action = { model.extractSelection() }
        } else {
            title = "全部解压"
            symbol = "arrow.down.to.line"
            disabled = model.archive == nil
                || model.archive?.entries.isEmpty == true
                || model.isBusy
            action = { model.extractAll() }
        }
        return Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: symbol)
                    .font(.system(size: 16, weight: .medium))
                Text(title)
                    .font(.system(size: 15, weight: .semibold))
                    .lineLimit(1)
            }
            .foregroundStyle(Color.white)
            .padding(.horizontal, 24)
            .frame(minWidth: 160, minHeight: 35)
            .background(OneZipTheme.accent, in: Capsule())
            .opacity(disabled ? 0.45 : 1)
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .help(title)
    }

    @ViewBuilder
    private var previewButton: some View {
        let enabled = model.selectedEntries.count == 1
            && model.selectedEntries.first?.isDirectory == false
            && !model.isBusy
        Button {
            if let entry = model.selectedEntries.first {
                model.preview(entry)
            }
        } label: {
            HStack(spacing: 7) {
                Image(systemName: "eye")
                    .font(.system(size: 16, weight: .regular))
                Text("预览")
                    .font(.system(size: 15, weight: .medium))
                    .lineLimit(1)
                Text("空格")
                    .font(.system(size: 12))
                    .lineLimit(1)
                    .opacity(0.85)
            }
            .fixedSize(horizontal: true, vertical: false)
            .foregroundStyle(
                enabled ? OneZipTheme.previewSelectedText : OneZipTheme.disabledText
            )
            .padding(.horizontal, 20)
            .frame(height: 35)
            .background(
                enabled
                    ? OneZipTheme.previewSelectedBackground
                    : OneZipTheme.disabledBackground,
                in: Capsule()
            )
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .help("预览所选项目（空格）")
    }

    private var pinButton: some View {
        Button {
            let pinned = !windowAlwaysOnTop
            windowAlwaysOnTop = pinned
            WindowActions.setPinned(pinned)
        } label: {
            HStack(spacing: 7) {
                Image(systemName: windowAlwaysOnTop ? "pin.fill" : "pin")
                    .font(.system(size: 16, weight: .regular))
                Text(windowAlwaysOnTop ? "取消钉住" : "钉住")
                    .font(.system(size: 15, weight: .medium))
                    .lineLimit(1)
            }
            .foregroundStyle(windowAlwaysOnTop ? OneZipTheme.accent : OneZipTheme.textPrimary)
            .padding(.horizontal, 20)
            .frame(height: 35)
            .background(OneZipTheme.windowBackground, in: Capsule())
            .overlay {
                Capsule().stroke(
                    windowAlwaysOnTop ? OneZipTheme.accent : OneZipTheme.controlBorder,
                    lineWidth: 1
                )
            }
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .help(windowAlwaysOnTop ? "取消窗口置顶" : "让 OneZip 保持在普通窗口上方")
        .accessibilityLabel(windowAlwaysOnTop ? "取消钉住窗口" : "钉住窗口")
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
    @EnvironmentObject private var themeAccent: ThemeAccentStore
    var isDropTargeted: Bool = false
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Spacer()
                Button {
                    openSettings()
                } label: {
                    Image(systemName: "gearshape")
                        .font(.system(size: 18, weight: .regular))
                        .foregroundStyle(OneZipTheme.textMuted)
                        .frame(width: 36, height: 36)
                        .background(OneZipTheme.windowBackground, in: Circle())
                        .overlay {
                            Circle().stroke(OneZipTheme.controlBorder, lineWidth: 1)
                        }
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .focusEffectDisabled()
                .help("设置")
                .accessibilityLabel("设置")
            }
            .frame(height: 58)
            .padding(.leading, 20)
            .padding(.trailing, 12)

            ZStack {
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .fill(isDropTargeted ? OneZipTheme.welcomeDropBackground : Color.clear)
                if isDropTargeted {
                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .stroke(
                            OneZipTheme.welcomeGradientStart,
                            style: StrokeStyle(lineWidth: 2, dash: [8, 6])
                        )
                }

                VStack(spacing: 0) {
                    Spacer(minLength: 0)
                    appIcon
                    Text("OneZip")
                        .font(.system(size: 38, weight: .bold))
                        .tracking(-0.5)
                        .foregroundStyle(OneZipTheme.textPrimary)
                        .padding(.top, 28)
                    Text(
                        isDropTargeted
                            ? "松开鼠标，用这些文件创建压缩包"
                            : "打开压缩包，或把文件拖到这里创建压缩包"
                    )
                    .font(.system(size: 15))
                    .foregroundStyle(OneZipTheme.welcomeSubtitle)
                    .padding(.top, 10)
                    .multilineTextAlignment(.center)

                    HStack(spacing: 14) {
                        Button {
                            model.chooseArchive()
                        } label: {
                            HStack(spacing: 10) {
                                Image(systemName: "folder")
                                    .font(.system(size: 18, weight: .regular))
                                Text("打开压缩包…")
                                    .font(.system(size: 15, weight: .semibold))
                            }
                            .foregroundStyle(Color.white)
                            .padding(.horizontal, 24)
                            .frame(height: 46)
                            .background(OneZipTheme.accent, in: Capsule())
                            .shadow(
                                color: OneZipTheme.accent.opacity(0.30),
                                radius: 10,
                                y: 8
                            )
                            .contentShape(Capsule())
                        }
                        .buttonStyle(.plain)

                        welcomeSecondaryButton(
                            title: "创建压缩包…",
                            systemImage: "plus"
                        ) {
                            model.beginPackaging()
                        }

                        welcomeSecondaryButton(
                            title: "新建待创建压缩包…",
                            systemImage: "doc.badge.plus"
                        ) {
                            model.beginNewDraftArchive()
                        }
                    }
                    .padding(.top, 34)

                    Text("ZIP · 7Z · RAR · TAR · GZ · BZ2 · XZ")
                        .font(.system(size: 12))
                        .tracking(0.5)
                        .foregroundStyle(OneZipTheme.welcomeFormats)
                        .padding(.top, 30)
                    Text(welcomeVersionText)
                        .font(.system(size: 11))
                        .foregroundStyle(OneZipTheme.welcomeFormats.opacity(0.75))
                        .padding(.top, 8)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 24)
                .padding(.bottom, 40)
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 16)
        }
        .background(OneZipTheme.windowBackground)
    }

    private var welcomeVersionText: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
    }

    private var appIcon: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 30, style: .continuous)
                .fill(
                    LinearGradient(
                        colors: [OneZipTheme.welcomeGradientStart, OneZipTheme.welcomeGradientEnd],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )
            VStack(spacing: 2) {
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(Color.white)
                    .frame(width: 66, height: 15)
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(Color.white.opacity(0.94))
                    .frame(width: 58, height: 37)
                    .overlay {
                        RoundedRectangle(cornerRadius: 3.5, style: .continuous)
                            .fill(OneZipTheme.accent)
                            .frame(width: 24, height: 7)
                            .offset(y: -8)
                    }
            }
        }
        .frame(width: 128, height: 128)
        .overlay {
            RoundedRectangle(cornerRadius: 30, style: .continuous)
                .stroke(
                    LinearGradient(
                        colors: [Color.white.opacity(0.35), Color.white.opacity(0.02)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    lineWidth: 1
                )
        }
        .shadow(color: OneZipTheme.accent.opacity(0.32), radius: 20, y: 18)
    }

    private func welcomeSecondaryButton(
        title: String,
        systemImage: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: systemImage)
                    .font(.system(size: 18, weight: .regular))
                Text(title)
                    .font(.system(size: 15, weight: .medium))
            }
            .foregroundStyle(OneZipTheme.textPrimary)
            .padding(.horizontal, 24)
            .frame(height: 46)
            .background(OneZipTheme.secondaryButtonBackground, in: Capsule())
            .overlay {
                Capsule().stroke(OneZipTheme.controlBorder, lineWidth: 1)
            }
            .shadow(color: Color.black.opacity(0.06), radius: 3, y: 1)
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }
}
