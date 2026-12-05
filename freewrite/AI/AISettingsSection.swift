import SwiftUI

/// The AI rows of the Settings page: one key row per provider and the model picker.
struct AISettingsSection: View {
    @ObservedObject var controller: AIController
    let palette: ThemePalette
    var labelWidth: CGFloat = 78

    @State private var drafts: [AIProvider: String] = [:]
    @State private var replacing: Set<AIProvider> = []

    private var primary: Color { palette.text.color }
    private var secondary: Color { palette.text.color.opacity(0.62) }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(AIProvider.allCases) { provider in
                row(provider.label) {
                    keyControls(for: provider)
                }
                Divider()
            }

            if !controller.models.isEmpty {
                row("Model") {
                    modelPicker
                }
                Divider()
            }

            Text("Keys stay in your Mac's Keychain. Chat sends the entry to the provider you pick.")
                .font(.system(size: 11))
                .foregroundColor(secondary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.vertical, 9)
        }
        .task {
            await controller.refreshModels()
        }
    }

    private func row<Content: View>(_ label: String, @ViewBuilder content: @escaping () -> Content) -> some View {
        SettingsRow(label: label, color: secondary, labelWidth: labelWidth, content: content)
    }

    @ViewBuilder
    private func keyControls(for provider: AIProvider) -> some View {
        let source = controller.source(for: provider)
        if source == .none || replacing.contains(provider) {
            keyEntry(for: provider, canCancel: source != .none)
        } else {
            HStack(spacing: 4) {
                Image(systemName: "checkmark")
                    .font(.system(size: 10, weight: .medium))
                Text(source == .saved ? "Key saved" : "Using \(provider.environmentVariable)")
                    .font(.system(size: 12))
                    .lineLimit(1)
                Spacer(minLength: 8)
                chip(source == .saved ? "Replace" : "Add key") {
                    controller.clearError(for: provider)
                    replacing.insert(provider)
                }
                if source == .saved {
                    chip("Remove") {
                        controller.removeKey(for: provider)
                    }
                }
            }
            .foregroundColor(primary)
            .padding(.top, 4)
        }
    }

    private func keyEntry(for provider: AIProvider, canCancel: Bool) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                SecureField("\(provider.label) API key", text: draftBinding(for: provider))
                    .textFieldStyle(.plain)
                    .font(.system(size: 12))
                    .foregroundColor(primary)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 4)
                    .frame(maxWidth: 240)
                    .background(RoundedRectangle(cornerRadius: 6).strokeBorder(Color.gray.opacity(0.4), lineWidth: 0.5))
                    .onSubmit { save(provider) }
                    .disabled(controller.testing.contains(provider))

                if controller.testing.contains(provider) {
                    ProgressView()
                        .controlSize(.small)
                        .frame(width: 82)
                } else {
                    chip("Test and save", isSelected: true) {
                        save(provider)
                    }
                }
                if canCancel && !controller.testing.contains(provider) {
                    chip("Cancel") {
                        cancel(provider)
                    }
                }
            }
            if let error = controller.keyErrors[provider] {
                Text(error)
                    .font(.system(size: 11))
                    .foregroundColor(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var modelPicker: some View {
        Menu {
            ForEach(AIProvider.allCases) { provider in
                let models = controller.models(for: provider)
                if !models.isEmpty {
                    Section(provider.label) {
                        ForEach(models) { model in
                            Button {
                                controller.selectModel(model)
                            } label: {
                                if model.id == controller.selectedModelID {
                                    Label(model.name, systemImage: "checkmark")
                                } else {
                                    Text(model.name)
                                }
                            }
                        }
                    }
                }
            }
        } label: {
            Text(controller.selectedModel?.name ?? "Choose a model")
                .font(.system(size: 12))
                .foregroundColor(primary)
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .padding(.top, 2)
    }

    private func chip(_ title: String, isSelected: Bool = false, action: @escaping () -> Void) -> some View {
        SettingsChip(title: title, isSelected: isSelected, palette: palette, action: action)
    }

    private func draftBinding(for provider: AIProvider) -> Binding<String> {
        Binding(
            get: { drafts[provider] ?? "" },
            set: { drafts[provider] = $0 }
        )
    }

    private func save(_ provider: AIProvider) {
        let key = drafts[provider] ?? ""
        Task {
            if await controller.testAndSave(key: key, for: provider) {
                // The key is in the Keychain now; do not keep a copy in the view.
                drafts[provider] = nil
                replacing.remove(provider)
            }
        }
    }

    private func cancel(_ provider: AIProvider) {
        drafts[provider] = nil
        replacing.remove(provider)
        controller.clearError(for: provider)
    }
}
