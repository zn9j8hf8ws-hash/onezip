import OneZipCore
import SwiftUI

struct BatchRenameSheet: View {
    @ObservedObject var model: AppModel
    @State private var findText = ""
    @State private var replacementText = ""
    @State private var prefix = ""
    @State private var suffix = ""
    @State private var numberingEnabled = false
    @State private var startNumber = 1
    @State private var numberDigits = 2
    @State private var preserveExtension = true
    @State private var caseStyle = BatchRenameCaseStyle.unchanged
    @State private var caseSensitive = true

    private var rule: BatchRenameRule {
        BatchRenameRule(
            findText: findText,
            replacementText: replacementText,
            prefix: prefix,
            suffix: suffix,
            numberingEnabled: numberingEnabled,
            startNumber: startNumber,
            numberDigits: numberDigits,
            preserveExtension: preserveExtension,
            caseStyle: caseStyle,
            caseSensitive: caseSensitive
        )
    }

    private var plan: BatchRenamePlan {
        model.batchRenamePlan(rule)
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("批量重命名")
                    .font(.title2.weight(.semibold))
                Spacer()
                Text("\(model.batchRenameDraft?.selectedPaths.count ?? 0) 个项目")
                    .foregroundStyle(.secondary)
            }
            .padding()

            Divider()

            Form {
                Section("名称规则") {
                    TextField("查找", text: $findText)
                    TextField("替换为", text: $replacementText)
                    HStack {
                        TextField("前缀", text: $prefix)
                        TextField("后缀", text: $suffix)
                    }
                    Toggle("区分大小写", isOn: $caseSensitive)
                    Picker("字母格式", selection: $caseStyle) {
                        ForEach(BatchRenameCaseStyle.allCases, id: \.rawValue) { style in
                            Text(style.title).tag(style)
                        }
                    }
                    Toggle("保留扩展名", isOn: $preserveExtension)
                }

                Section("连续编号") {
                    Toggle("添加连续编号", isOn: $numberingEnabled)
                    HStack {
                        Stepper("起始编号：\(startNumber)", value: $startNumber, in: 0...99999)
                        Stepper("位数：\(numberDigits)", value: $numberDigits, in: 1...8)
                    }
                    .disabled(!numberingEnabled)
                }
            }
            .formStyle(.grouped)
            .frame(height: 260)

            Divider()

            VStack(alignment: .leading, spacing: 6) {
                Text("重命名预览")
                    .font(.headline)
                if let error = plan.errorMessage {
                    Text(error)
                        .foregroundStyle(.red)
                }
                Table(plan.items) {
                    TableColumn("原名称") { item in
                        Text(item.oldPath)
                            .lineLimit(1)
                    }
                    TableColumn("新名称") { item in
                        Text(item.newPath)
                            .lineLimit(1)
                    }
                }
            }
            .padding()

            Divider()

            HStack {
                Spacer()
                Button("取消") {
                    model.batchRenameDraft = nil
                }
                .keyboardShortcut(.cancelAction)
                Button("应用") {
                    model.applyBatchRename(rule)
                }
                .keyboardShortcut(.defaultAction)
                .disabled(!plan.isValid)
            }
            .padding()
        }
        .frame(width: 700, height: 620)
    }
}
