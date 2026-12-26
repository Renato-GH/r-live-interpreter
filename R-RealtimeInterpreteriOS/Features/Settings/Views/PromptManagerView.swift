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
                Picker("提示词类型", selection: $selectedType) {
                    ForEach(PromptType.allCases) { type in
                        Label(type.localizedName, systemImage: type.icon)
                            .tag(type)
                    }
                }
                .pickerStyle(.segmented)
            } header: {
                Text("选择要管理的提示词类型")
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
                                Label("删除", systemImage: "trash")
                            }
                        }

                        if !promptManager.isInUse(prompt) {
                            Button {
                                promptManager.setActivePrompt(id: prompt.id)
                            } label: {
                                Label("使用", systemImage: "checkmark.circle")
                            }
                            .tint(.brand)
                        } else if !prompt.isDefault {
                            Button {
                                promptManager.clearActivePrompt(type: prompt.type)
                            } label: {
                                Label("停止使用", systemImage: "arrow.counterclockwise")
                            }
                            .tint(.secondary)
                        }
                    }
                }
            } header: {
                Text("\(selectedType.localizedName) 提示词")
            } footer: {
                Text("左滑可设为使用中或删除。使用中的提示词会在下次连接会话时生效。默认提示词不可删除。")
            }

            // 操作按钮
            Section {
                Button {
                    showAddSheet = true
                } label: {
                    Label("添加自定义提示词", systemImage: "plus.circle.fill")
                        .foregroundColor(.brand)
                }

                Button {
                    showResetConfirmation = true
                } label: {
                    Label("恢复默认提示词", systemImage: "arrow.counterclockwise")
                        .foregroundColor(.orange)
                }
            }
        }
        .navigationTitle("Prompt 管理器")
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
        .alert("恢复默认", isPresented: $showResetConfirmation) {
            Button("取消", role: .cancel) {}
            Button("恢复", role: .destructive) {
                promptManager.resetToDefault(type: selectedType)
            }
        } message: {
            Text("这将删除所有自定义的 \(selectedType.localizedName) 提示词，并恢复默认提示词。此操作不可撤销。")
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
                Text(prompt.name)
                    .font(.headline)

                if isDefault {
                    Text("默认")
                        .font(.callout)
                        .padding(.horizontal, AppSpacing.sm)
                        .padding(.vertical, AppSpacing.xs)
                        .background(Color.brand.opacity(0.1))
                        .foregroundColor(.brand)
                        .clipShape(Capsule())
                }

                if isInUse {
                    Label("使用中", systemImage: "checkmark.circle.fill")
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

            Text("更新于 \(prompt.updatedAt, style: .date)")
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
        _name = State(initialValue: prompt.name)
        _content = State(initialValue: prompt.content)
    }

    var body: some View {
        NavigationView {
            Form {
                Section {
                    TextField("名称", text: $name)
                        .font(.headline)
                } header: {
                    Text("提示词名称")
                }

                Section {
                    TextEditor(text: $content)
                        .font(.body)
                        .frame(minHeight: 300)
                } header: {
                    Text("提示词内容")
                } footer: {
                    Text("可用变量：{sourceLanguage}, {targetLanguage}, {scenario}, {role}, {goal}")
                        .font(.callout)
                }

                if prompt.isDefault {
                    Section {
                        Text("这是默认提示词，保存时会创建一份副本。")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .navigationTitle("编辑提示词")
#if !os(macOS)
            .navigationBarTitleDisplayMode(.inline)
#endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") {
                        onCancel()
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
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
                    TextField("名称", text: $name)
                        .font(.headline)
                } header: {
                    Text("提示词名称")
                }

                Section {
                    TextEditor(text: $content)
                        .font(.body)
                        .frame(minHeight: 300)
                } header: {
                    Text("提示词内容")
                } footer: {
                    Text("可用变量：{sourceLanguage}, {targetLanguage}, {scenario}, {role}, {goal}")
                        .font(.callout)
                }

                Section {
                    Text("类型：\(type.localizedName)")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }
            .navigationTitle("添加提示词")
#if !os(macOS)
            .navigationBarTitleDisplayMode(.inline)
#endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") {
                        onCancel()
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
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
