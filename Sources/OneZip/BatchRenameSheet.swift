import OneZipCore
import SwiftUI

/// 访达式紧凑批量重命名面板：只保留“格式 / 替换文本 / 添加文本”三种常用模式。
struct BatchRenameSheet: View {
    @ObservedObject var model: AppModel
    @State private var mode: BatchRenameMode = .format
    @State private var nameFormat: BatchRenameNameFormat = .nameAndIndex
    @State private var namePosition: BatchRenamePosition = .after
    @State private var customFormat = ""
    @State private var startNumber = 1
    @State private var findText = ""
    @State private var replacementText = ""
    @State private var addedText = ""
    @State private var addPosition: BatchRenamePosition = .before

    private var rule: BatchRenameRule {
        BatchRenameRule(
            mode: mode,
            nameFormat: nameFormat,
            namePosition: namePosition,
            customFormat: customFormat,
            startNumber: startNumber,
            findText: findText,
            replacementText: replacementText,
            addedText: addedText,
            addPosition: addPosition
        )
    }

    private var plan: BatchRenamePlan {
        model.batchRenamePlan(rule)
    }

    private var sampleName: String? {
        guard let item = plan.items.first else { return nil }
        return (item.newPath as NSString).lastPathComponent
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .firstTextBaseline) {
                Text("给所选项目重新命名：")
                    .font(.headline)
                Spacer()
                Text("\(model.batchRenameDraft?.selectedPaths.count ?? 0) 个项目")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }

            Picker("", selection: $mode) {
                ForEach(BatchRenameMode.allCases, id: \.rawValue) { item in
                    Text(item.title).tag(item)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()

            Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 9) {
                switch mode {
                case .format:
                    GridRow {
                        Text("名称格式")
                            .foregroundStyle(.secondary)
                        Picker("", selection: $nameFormat) {
                            ForEach(BatchRenameNameFormat.allCases, id: \.rawValue) { item in
                                Text(item.title).tag(item)
                            }
                        }
                        .labelsHidden()
                        .frame(width: 170)
                    }
                    if nameFormat == .nameAndIndex {
                        GridRow {
                            Text("位置")
                                .foregroundStyle(.secondary)
                            Picker("", selection: $namePosition) {
                                ForEach(BatchRenamePosition.allCases, id: \.rawValue) { item in
                                    Text(item.title).tag(item)
                                }
                            }
                            .labelsHidden()
                            .frame(width: 170)
                        }
                        GridRow {
                            Text("自定义格式")
                                .foregroundStyle(.secondary)
                            TextField("", text: $customFormat)
                                .textFieldStyle(.roundedBorder)
                                .frame(width: 200)
                        }
                    } else if nameFormat == .name {
                        GridRow {
                            Text("自定义格式")
                                .foregroundStyle(.secondary)
                            TextField("", text: $customFormat)
                                .textFieldStyle(.roundedBorder)
                                .frame(width: 200)
                        }
                    }
                    if nameFormat != .name {
                        GridRow {
                            Text("开始数字为")
                                .foregroundStyle(.secondary)
                            TextField("", value: $startNumber, format: .number)
                                .textFieldStyle(.roundedBorder)
                                .frame(width: 70)
                        }
                    }
                case .replace:
                    GridRow {
                        Text("查找")
                            .foregroundStyle(.secondary)
                        TextField("", text: $findText)
                            .textFieldStyle(.roundedBorder)
                            .frame(width: 240)
                    }
                    GridRow {
                        Text("替换为")
                            .foregroundStyle(.secondary)
                        TextField("", text: $replacementText)
                            .textFieldStyle(.roundedBorder)
                            .frame(width: 240)
                    }
                case .add:
                    GridRow {
                        Text("添加文本")
                            .foregroundStyle(.secondary)
                        TextField("", text: $addedText)
                            .textFieldStyle(.roundedBorder)
                            .frame(width: 240)
                    }
                    GridRow {
                        Text("位置")
                            .foregroundStyle(.secondary)
                        Picker("", selection: $addPosition) {
                            ForEach(BatchRenamePosition.allCases, id: \.rawValue) { item in
                                Text(item.title).tag(item)
                            }
                        }
                        .labelsHidden()
                        .frame(width: 170)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            Divider()

            Group {
                if let error = plan.errorMessage {
                    Text(error)
                        .font(.callout)
                        .foregroundStyle(.red)
                        .lineLimit(2)
                } else if let sample = sampleName {
                    HStack(spacing: 0) {
                        Text("示例：")
                            .foregroundStyle(.secondary)
                        Text(sample)
                            .fontWeight(.medium)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    .font(.callout)
                } else {
                    Text("没有选择要重命名的项目。")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity, minHeight: 20, alignment: .leading)

            HStack(spacing: 10) {
                Spacer()
                Button("取消") {
                    model.batchRenameDraft = nil
                }
                .keyboardShortcut(.cancelAction)
                Button("重命名") {
                    model.applyBatchRename(rule)
                }
                .keyboardShortcut(.defaultAction)
                .disabled(!plan.isValid)
            }
        }
        .padding(20)
        .frame(width: 420)
    }
}
