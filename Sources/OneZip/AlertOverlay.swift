import SwiftUI

struct OneZipAlertOverlay: View {
    let alert: AppAlert
    let dismiss: () -> Void

    var body: some View {
        ZStack {
            Color.black.opacity(0.18)
                .ignoresSafeArea()
                .onTapGesture {}

            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 10) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                    Text(alert.title)
                        .font(.headline)
                }

                if alertContent.count > 280 {
                    ScrollView {
                        alertBody
                    }
                    .frame(maxHeight: 220)
                } else {
                    alertBody
                }

                HStack {
                    Button(alert.confirmTitle) {
                        dismiss()
                        alert.confirmAction?()
                    }
                        .buttonStyle(.borderedProminent)
                        .keyboardShortcut(.defaultAction)
                    if let secondaryTitle = alert.secondaryTitle,
                       let secondaryAction = alert.secondaryAction {
                        Button(secondaryTitle) {
                            dismiss()
                            secondaryAction()
                        }
                    }
                    Spacer(minLength: 0)
                }
            }
            .padding(20)
            .frame(minWidth: 320, idealWidth: 420, maxWidth: 480)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
            .overlay {
                RoundedRectangle(cornerRadius: 14)
                    .stroke(.white.opacity(0.28), lineWidth: 1)
            }
            .shadow(color: .black.opacity(0.2), radius: 24, y: 10)
            .onExitCommand(perform: dismiss)
        }
    }

    private var alertContent: String {
        [alert.message, alert.details]
            .compactMap { $0 }
            .joined(separator: "\n")
    }

    private var alertBody: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(alert.message)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)

            if let details = alert.details?
                .trimmingCharacters(in: .whitespacesAndNewlines),
               !details.isEmpty {
                Divider()
                Text(details)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }
}
