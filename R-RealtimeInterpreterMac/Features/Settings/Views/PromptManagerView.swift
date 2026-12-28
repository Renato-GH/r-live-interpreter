import SwiftUI
import AppCore

// MARK: - Prompt Manager View
/// Prompt 管理器主界面
struct PromptManagerView: View {
    @StateObject private var promptManager = PromptManager.shared
    @State private var selectedType: PromptType = .interpreter
    @State private var showResetConfirmation = false

    var body: some View {
        List {
            // 类型选择器
            Section {
                Picker("Prompt Type", selection: $selectedType) {
                    ForEach(PromptType.allCases) { type in
                        Label(type.localizedName, systemImage: type.icon)
                            .tag(type)
                    }
                }
                .pickerStyle(.segmented)
            } header: {
                Text("Choose which type of prompt to manage")
            }

            // 当前类型提示词列表
            Section {
                ForEach(promptsForSelectedType) { prompt in
                    NavigationLink {
                        PromptEditorView(
                            prompt: prompt,
                            onSave: { name, content in
                                promptManager.updatePrompt(id: prompt.id, name: name, content: content)
                            }
                        )
                    } label: {
                        PromptRow(
                            prompt: prompt,
                            isDefault: prompt.isDefault,
                            isInUse: promptManager.isInUse(prompt)
                        )
                    }
                    .swipeActions(edge: .trailing) {
                        promptActions(for: prompt)
                    }
                    // 鼠标无法左滑：右键菜单提供同一组操作
                    .contextMenu {
                        promptActions(for: prompt)
                    }
                }
            } header: {
                Text("\(selectedType.localizedName) Prompts")
            } footer: {
                Text("Swipe left or right-click to use or delete a prompt. The prompt in use takes effect the next time you connect. The default prompt can’t be deleted.")
            }

            // 操作按钮
            Section {
                NavigationLink {
                    PromptAddView(
                        type: selectedType,
                        onSave: { name, content in
                            promptManager.addPrompt(type: selectedType, name: name, content: content)
                        }
                    )
                } label: {
                    Label("Add Custom Prompt", systemImage: "plus.circle.fill")
                        .foregroundColor(.brand)
                }

                Button {
                    showResetConfirmation = true
                } label: {
                    Label("Restore Default Prompt", systemImage: "arrow.counterclockwise")
                        .foregroundColor(.orange)
                }
            }
        }
        .navigationTitle("Prompt Manager")
        .alert("Restore Default?", isPresented: $showResetConfirmation) {
            Button("Cancel", role: .cancel) {}
            Button("Restore", role: .destructive) {
                promptManager.resetToDefault(type: selectedType)
            }
        } message: {
            Text("This deletes all your custom \(selectedType.localizedName) prompts and restores the default prompt. You can’t undo this.")
        }
    }

    private var promptsForSelectedType: [CustomPrompt] {
        promptManager.prompts(for: selectedType)
    }

    @ViewBuilder
    private func promptActions(for prompt: CustomPrompt) -> some View {
        if !prompt.isDefault {
            Button(role: .destructive) {
                promptManager.deletePrompt(id: prompt.id)
            } label: {
                Label("Delete", systemImage: "trash")
            }
        }

        if !promptManager.isInUse(prompt) {
            Button {
                promptManager.setActivePrompt(id: prompt.id)
            } label: {
                Label("Use", systemImage: "checkmark.circle")
            }
            .tint(.brand)
        } else if !prompt.isDefault {
            Button {
                promptManager.clearActivePrompt(type: prompt.type)
            } label: {
                Label("Stop Using", systemImage: "arrow.counterclockwise")
            }
            .tint(.secondary)
        }
    }
}

// MARK: - Prompt Row
private struct PromptRow: View {
    let prompt: CustomPrompt
    let isDefault: Bool
    let isInUse: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: AppSpacing.sm) {
            HStack {
                Text(prompt.displayName)
                    .font(.headline)

                if isDefault {
                    Text("Default")
                        .font(.callout)
                        .padding(.horizontal, AppSpacing.sm)
                        .padding(.vertical, AppSpacing.xs)
                        .background(Color.brand.opacity(0.1))
                        .foregroundColor(.brand)
                        .clipShape(Capsule())
                }

                if isInUse {
                    Label("In Use", systemImage: "checkmark.circle.fill")
                        .font(.callout)
                        .padding(.horizontal, AppSpacing.sm)
                        .padding(.vertical, AppSpacing.xs)
                        .background(Color.success.opacity(0.1))
                        .foregroundColor(.success)
                        .clipShape(Capsule())
                }

                Spacer()
            }

            Text(promptPreview)
                .font(.callout)
                .foregroundStyle(.secondary)
                .lineLimit(2)

            Text("Updated \(prompt.updatedAt, style: .date)")
                .font(.callout)
                .foregroundStyle(.tertiary)
        }
        .padding(.vertical, AppSpacing.xs)
    }

    private var promptPreview: String {
        let preview = prompt.content
            .replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespaces)
        return String(preview.prefix(100)) + (preview.count > 100 ? "..." : "")
    }
}

// MARK: - Prompt Editor View
struct PromptEditorView: View {
    let prompt: CustomPrompt
    let onSave: (String, String) -> Void

    @State private var name: String
    @State private var content: String
    @Environment(\.dismiss) private var dismiss

    // @State 在 init 一次性取值，不依赖 onAppear 拷贝
    init(prompt: CustomPrompt, onSave: @escaping (String, String) -> Void) {
        self.prompt = prompt
        self.onSave = onSave
        _name = State(initialValue: prompt.displayName)
        _content = State(initialValue: prompt.content)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                // 名称输入
                VStack(alignment: .leading, spacing: 8) {
                    Text("Prompt Name")
                        .font(.headline)

                    TextField("Enter a name", text: $name)
                        .textFieldStyle(.roundedBorder)
                }

                Divider()

                // 内容输入
                VStack(alignment: .leading, spacing: 8) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Prompt Text")
                            .font(.headline)

                        Text("Available variables: {sourceLanguage}, {targetLanguage}, {scenario}")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    TextEditor(text: $content)
                        .font(.body)
                        .frame(minHeight: 300)
                        .padding(8)
                        .background(Color(NSColor.textBackgroundColor))
                        .cornerRadius(8)
                }

                // 默认提示词提示
                if prompt.isDefault {
                    HStack {
                        Image(systemName: "info.circle")
                            .foregroundStyle(.secondary)
                        Text("This is the default prompt. Saving creates a copy.")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                        Spacer()
                    }
                    .padding()
                    .background(Color.micIdle.opacity(0.1))
                    .cornerRadius(8)
                }

                // 操作按钮
                HStack {
                    Button("Cancel") {
                        dismiss()
                    }
                    .buttonStyle(.bordered)

                    Spacer()

                    Button("Save") {
                        onSave(name, content)
                        dismiss()
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(name.isEmpty || content.isEmpty)
                }
                .padding(.top)

                Spacer(minLength: 40)
            }
            .padding(24)
        }
        .navigationTitle("Edit Prompt")
        .frame(maxWidth: .infinity, minHeight: 500)
    }
}

// MARK: - Prompt Add View
struct PromptAddView: View {
    let type: PromptType
    let onSave: (String, String) -> Void

    @State private var name: String = ""
    @State private var content: String = ""
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                // 类型显示
                HStack {
                    Text("Type")
                        .font(.headline)
                    Spacer()
                    Text(type.localizedName)
                        .foregroundStyle(.secondary)
                }

                Divider()

                // 名称输入
                VStack(alignment: .leading, spacing: 8) {
                    Text("Prompt Name")
                        .font(.headline)

                    TextField("Enter a name", text: $name)
                        .textFieldStyle(.roundedBorder)
                }

                Divider()

                // 内容输入
                VStack(alignment: .leading, spacing: 8) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Prompt Text")
                            .font(.headline)

                        Text("Available variables: {sourceLanguage}, {targetLanguage}, {scenario}")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    TextEditor(text: $content)
                        .font(.body)
                        .frame(minHeight: 300)
                        .padding(8)
                        .background(Color(NSColor.textBackgroundColor))
                        .cornerRadius(8)
                }

                // 操作按钮
                HStack {
                    Button("Cancel") {
                        dismiss()
                    }
                    .buttonStyle(.bordered)

                    Spacer()

                    Button("Save") {
                        onSave(name, content)
                        dismiss()
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(name.isEmpty || content.isEmpty)
                }
                .padding(.top)

                Spacer(minLength: 40)
            }
            .padding(24)
        }
        .navigationTitle("Add Prompt")
        .frame(maxWidth: .infinity, minHeight: 500)
    }
}

// MARK: - Preview
#Preview {
    NavigationStack {
        PromptManagerView()
    }
}
