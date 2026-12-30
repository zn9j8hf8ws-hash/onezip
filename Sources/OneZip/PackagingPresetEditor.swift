import AppKit
import OneZipCore
import SwiftUI

struct PackagingPresetEditor: View {
    @Environment(\.dismiss) private var dismiss

    let isNew: Bool
    let onSave: (PackagingPreset, String) -> Void

    @State private var preset: PackagingPreset
    @State private var fixedPasswordDraft: String
    @State private var fillPurpose: PackagingPurpose = .general
    private let sampleSources = [URL(fileURLWithPath: "/tmp/示例文件.txt")]

    init(preset: PackagingPreset, isNew: Bool, onSave: @escaping (PackagingPreset, String) -> Void) {
        self.isNew = isNew
        self.onSave = onSave
        var initial = preset
        if isNew {
            initial.id = UUID()
            initial.isDefault = false
            initial.isPinned = false
        }
        _preset = State(initialValue: initial)
        _fixedPasswordDraft = State(
            initialValue: isNew ? "" : PresetSecretStore.password(for: preset.id)
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text(isNew ? "新建压缩预设" : "编辑压缩预设")
                    .font(.title3.weight(.semibold))
                Spacer()
                Button("取消") { dismiss() }
            }

            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    nameAndAppearance
                    Divider()
                    purposeFill
                    Divider()
                    PackagingSettingsEditor(
                        settings: $preset.settings,
                        sources: sampleSources,
                        purpose: .general,
                        presetName: preset.name,
                        fixedPasswordDraft: $fixedPasswordDraft
                    )
                }
                .padding(.trailing, 6)
            }

            HStack {
                if preset.isDefault {
                    Label("当前默认预设", systemImage: "checkmark.seal.fill")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("保存预设") {
                    var saved = preset
                    saved.name = saved.name.trimmingCharacters(in: .whitespacesAndNewlines)
                    saved.settings.normalize()
                    onSave(saved, fixedPasswordDraft)
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(preset.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(22)
        .frame(width: 680, height: 720)
    }

    private var nameAndAppearance: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("名称与外观")
                .font(.subheadline.weight(.semibold))
            HStack(spacing: 10) {
                Image(systemName: preset.icon)
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 32, height: 32)
                    .background(PresetAppearance.color(named: preset.color), in: RoundedRectangle(cornerRadius: 8))
                TextField("预设名称", text: $preset.name)
                    .textFieldStyle(.roundedBorder)
            }

            Text("图标")
                .font(.caption)
                .foregroundStyle(.secondary)
            LazyVGrid(columns: Array(repeating: GridItem(.fixed(34), spacing: 8), count: 8), spacing: 8) {
                ForEach(PresetAppearance.icons, id: \.id) { item in
                    Button {
                        preset.icon = item.id
                    } label: {
                        Image(systemName: item.id)
                            .font(.system(size: 14))
                            .frame(width: 30, height: 30)
                            .foregroundStyle(preset.icon == item.id ? .white : .secondary)
                            .background(
                                preset.icon == item.id
                                    ? PresetAppearance.color(named: preset.color)
                                    : Color.secondary.opacity(0.12),
                                in: RoundedRectangle(cornerRadius: 7)
                            )
                    }
                    .buttonStyle(.plain)
                    .help(item.title)
                }
            }

            Text("颜色")
                .font(.caption)
                .foregroundStyle(.secondary)
            HStack(spacing: 9) {
                ForEach(PresetAppearance.palette) { item in
                    Button {
                        preset.color = item.id
                    } label: {
                        Circle()
                            .fill(item.color)
                            .frame(width: 22, height: 22)
                            .overlay {
                                if preset.color == item.id {
                                    Circle().stroke(.primary, lineWidth: 2).padding(-3)
                                }
                            }
                    }
                    .buttonStyle(.plain)
                    .help(item.title)
                }
            }
        }
    }

    private var purposeFill: some View {
        HStack(spacing: 8) {
            Text("从用途预设填充")
                .font(.caption)
                .foregroundStyle(.secondary)
            Picker("用途", selection: $fillPurpose) {
                ForEach(PackagingPurpose.allCases) { purpose in
                    Text(purpose.title).tag(purpose)
                }
            }
            .labelsHidden()
            .frame(width: 150)
            Button("填充") {
                preset.settings = fillPurpose.settings()
            }
            .controlSize(.small)
            Text("填充后仍可修改各项参数。")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }
}
