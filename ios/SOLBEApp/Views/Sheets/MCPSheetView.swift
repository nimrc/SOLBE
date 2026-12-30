import SwiftUI
import UIKit

struct MCPSheetView: View {
    @Bindable var controller: MCPController
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(verbatim: "MCP").fontWeight(.semibold)
                Spacer()
                Button("Done") { dismiss() }
                    .frame(minHeight: 44)
            }
            .font(.system(size: 14))
            Divider()
            VStack(alignment: .leading, spacing: 16) {
                DarkroomToggle(title: "MCP", isOn: $controller.isEnabled)
                if controller.isEnabled {
                    row("Address", controller.endpoint ?? "—")
                    row("Token", controller.token)
                    if let message = controller.errorMessage {
                        Text(verbatim: message)
                            .font(DarkroomFont.note)
                            .foregroundStyle(DarkroomTheme.danger)
                    }
                    if let command = controller.setupCommand {
                        Button("Copy") {
                            DarkroomHaptics.tick()
                            UIPasteboard.general.string = command
                        }
                        .font(DarkroomFont.action)
                        .frame(minHeight: 44)
                    }
                }
            }
            .padding(.vertical, 16)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 16)
        .tint(DarkroomTheme.accent)
        .presentationDetents([.medium])
    }

    private func row(_ title: LocalizedStringKey, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(DarkroomFont.note)
                .foregroundStyle(DarkroomTheme.textSecondary)
            Text(verbatim: value)
                .font(.system(size: 13, design: .monospaced))
                .foregroundStyle(DarkroomTheme.textPrimary)
                .textSelection(.enabled)
        }
    }
}
