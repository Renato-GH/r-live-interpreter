import SwiftUI
import AppCore

// MARK: - Prompt Manager View
/// Prompt 管理器主界面
struct PromptManagerView: View {
    @StateObject private var promptManager = PromptManager.shared
    @State private var selectedType: PromptType = .interpreter
    @State private var showAddSheet = false
    @State private var editingPrompt: CustomPrompt?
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
                    PromptRow(
                        prompt: prompt,
                        isDefault: prompt.isDefault,
                        isInUse: promptManager.isInUse(prompt)
                    )
                    .contentShape(Rectangle())
                    .onTapGesture {
                        editingPrompt = prompt
                    }
                    .swipeActions(edge: .trailing) {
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
            } header: {
                Text("\(selectedType.localizedName) Prompts")
            } footer: {
                Text("Swipe left to use or delete a prompt. The prompt in use takes effect the next time you connect. The default prompt can’t be deleted.")
            }

            // 操作按钮
            Section {
                Button {
                    showAddSheet = true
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
        // item 驱动的 sheet——内容由 prompt 身份驱动重建，消除
        // isPresented 呈现时 editingPrompt 尚未就绪导致的「首开空白」
        .sheet(item: $editingPrompt) { prompt in
            PromptEditorSheet(
                prompt: prompt,
                onSave: { name, content in
                    promptManager.updatePrompt(id: prompt.id, name: name, content: content)
                    editingPrompt = nil
                },
                onCancel: {
                    editingPrompt = nil
                }
            )
        }
        .sheet(isPresented: $showAddSheet) {
            PromptAddSheet(
                type: selectedType,
                onSave: { name, content in
                    promptManager.addPrompt(type: selectedType, name: name, content: content)
                    showAddSheet = false
                },
                onCancel: {
                    showAddSheet = false
                }
            )
        }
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
}

// MARK: - Prompt Row
struct PromptRow: View {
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
                    HStack(spacing: AppSpacing.xs) {
                        Image(systemName: "checkmark.circle.fill")
                            .accessibilityHidden(true)
                        Text("In Use")
                    }
                    .font(.callout)
                    .padding(.horizontal, AppSpacing.sm)
                    .padding(.vertical, AppSpacing.xs)
                    .background(Color.success.opacity(0.1))
                    .foregroundColor(.success)
                    .clipShape(Capsule())
                }

                Spacer()

                Image(systemName: "chevron.right")
                    .font(.callout)
                    .foregroundStyle(.secondary)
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

// MARK: - Prompt Editor Sheet
struct PromptEditorSheet: View {
    let prompt: CustomPrompt
    let onSave: (String, String) -> Void
    let onCancel: () -> Void

    @State private var name: String
    @State private var content: String
    @Environment(\.dismiss) private var dismiss

    // @State 在 init 一次性取值，不依赖 onAppear 拷贝——
    // 旧实现 sheet 以空 @State 构建后首次呈现不刷新，出现「首开空白」
    init(prompt: CustomPrompt, onSave: @escaping (String, String) -> Void, onCancel: @escaping () -> Void) {
        self.prompt = prompt
        self.onSave = onSave
        self.onCancel = onCancel
        _name = State(initialValue: prompt.displayName)
        _content = State(initialValue: prompt.content)
    }

    var body: some View {
        NavigationView {
            Form {
                Section {
                    TextField("Name", text: $name)
                        .font(.headline)
                } header: {
                    Text("Prompt Name")
                }

                Section {
                    TextEditor(text: $content)
                        .font(.body)
                        .frame(minHeight: 300)
                } header: {
                    Text("Prompt Text")
                } footer: {
                    Text("Available variables: {sourceLanguage}, {targetLanguage}, {scenario}, {role}, {goal}")
                        .font(.callout)
                }

                if prompt.isDefault {
                    Section {
                        Text("This is the default prompt. Saving creates a copy.")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .navigationTitle("Edit Prompt")
#if !os(macOS)
            .navigationBarTitleDisplayMode(.inline)
#endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") {
                        onCancel()
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        onSave(name, content)
                    }
                    .disabled(name.isEmpty || content.isEmpty)
                }
            }
        }
    }
}

// MARK: - Prompt Add Sheet
struct PromptAddSheet: View {
    let type: PromptType
    let onSave: (String, String) -> Void
    let onCancel: () -> Void

    @State private var name: String = ""
    @State private var content: String = ""

    var body: some View {
        NavigationView {
            Form {
                Section {
                    TextField("Name", text: $name)
                        .font(.headline)
                } header: {
                    Text("Prompt Name")
                }

                Section {
                    TextEditor(text: $content)
                        .font(.body)
                        .frame(minHeight: 300)
                } header: {
                    Text("Prompt Text")
                } footer: {
                    Text("Available variables: {sourceLanguage}, {targetLanguage}, {scenario}, {role}, {goal}")
                        .font(.callout)
                }

                Section {
                    Text("Type: \(type.localizedName)")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }
            .navigationTitle("Add Prompt")
#if !os(macOS)
            .navigationBarTitleDisplayMode(.inline)
#endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") {
                        onCancel()
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        onSave(name, content)
                    }
                    .disabled(name.isEmpty || content.isEmpty)
                }
            }
        }
    }
}

// MARK: - Preview
#Preview {
    NavigationView {
        PromptManagerView()
    }
}
