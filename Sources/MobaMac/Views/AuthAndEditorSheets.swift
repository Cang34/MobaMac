import SwiftUI
import MobaMacCore

struct SSHAuthPromptSheet: View {
    @EnvironmentObject private var appState: AppState
    let prompt: ActiveAuthPrompt

    @State private var inputValue: String = ""
    @State private var saveToKeychain: Bool = true
    @FocusState private var isFieldFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                Image(systemName: headerIcon)
                    .font(.system(size: 22))
                    .foregroundStyle(headerColor)
                VStack(alignment: .leading, spacing: 2) {
                    Text(headerTitle)
                        .font(.system(size: 15, weight: .semibold))
                    Text("会话：\(prompt.request.sessionName)")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
            }

            ScrollView {
                Text(prompt.request.prompt)
                    .font(.system(size: 12, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(10)
            }
            .frame(maxHeight: 130)
            .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 8))

            if prompt.request.kind == .hostKeyConfirmation {
                HStack {
                    Spacer()
                    Button("拒绝连接", role: .cancel) {
                        appState.submitAuthPromptResponse("no")
                    }
                    .keyboardShortcut(.cancelAction)

                    Button("信任主机指纹并继续") {
                        appState.submitAuthPromptResponse("yes")
                    }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                }
            } else {
                if prompt.request.isSecret {
                    SecureField("请输入凭据...", text: $inputValue)
                        .textFieldStyle(.roundedBorder)
                        .focused($isFieldFocused)
                        .onSubmit {
                            submitSecret()
                        }
                } else {
                    TextField("请输入响应...", text: $inputValue)
                        .textFieldStyle(.roundedBorder)
                        .focused($isFieldFocused)
                        .onSubmit {
                            submitSecret()
                        }
                }

                if prompt.request.kind == .password || prompt.request.kind == .keyPassphrase {
                    if prompt.request.allowSaveToKeychain {
                        Toggle("保存到 macOS Keychain（本机校验一次后一段时间内免输）", isOn: $saveToKeychain)
                            .toggleStyle(.checkbox)
                            .font(.system(size: 12))
                    } else {
                        Label("该主机已设为「每次手动输入密码」，不会在本机保存", systemImage: "lock.shield")
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                    }
                }

                HStack {
                    Spacer()
                    Button("取消") {
                        appState.submitAuthPromptResponse(nil)
                    }
                    .keyboardShortcut(.cancelAction)

                    Button("确定") {
                        submitSecret()
                    }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                }
            }
        }
        .padding(20)
        .frame(width: 460)
        .onAppear {
            saveToKeychain = prompt.request.allowSaveToKeychain
            isFieldFocused = true
        }
    }

    private func submitSecret() {
        let shouldSave = prompt.request.allowSaveToKeychain && saveToKeychain
        appState.submitAuthPromptResponse(inputValue, saveToKeychain: shouldSave)
    }

    private var headerTitle: String {
        switch prompt.request.kind {
        case .hostKeyConfirmation: return "确认 SSH 主机指纹"
        case .password: return "SSH 密码认证"
        case .keyPassphrase: return "输入私钥口令"
        case .generic: return "SSH 交互认证"
        }
    }

    private var headerIcon: String {
        switch prompt.request.kind {
        case .hostKeyConfirmation: return "checkmark.shield.fill"
        case .password: return "key.fill"
        case .keyPassphrase: return "lock.shield.fill"
        case .generic: return "person.badge.key.fill"
        }
    }

    private var headerColor: Color {
        switch prompt.request.kind {
        case .hostKeyConfirmation: return .orange
        default: return .accentColor
        }
    }
}

struct BuiltInEditorSheet: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.dismiss) private var dismiss

    let document: BuiltInEditorDocument
    @State private var text: String = ""
    @State private var isDirty: Bool = false
    @State private var isSaving: Bool = false
    @State private var statusText: String = ""

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "doc.text.fill")
                    .foregroundStyle(Color.accentColor)
                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 6) {
                        Text(document.fileName)
                            .font(.system(size: 14, weight: .semibold))
                        if isDirty {
                            Circle()
                                .fill(Color.orange)
                                .frame(width: 7, height: 7)
                                .help("有未保存更改")
                        }
                    }
                    Text("\(document.sessionName) : \(document.remotePath)")
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                Spacer()

                if !statusText.isEmpty {
                    Text(statusText)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }

                Button {
                    saveFile()
                } label: {
                    if isSaving {
                        ProgressView()
                            .controlSize(.small)
                    } else {
                        Label("保存回传 (⌘S)", systemImage: "icloud.and.arrow.up")
                    }
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .keyboardShortcut("s", modifiers: .command)
                .disabled(isSaving)

                Button("关闭") {
                    dismiss()
                }
                .controlSize(.small)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .background(.bar)

            Divider()

            TextEditor(text: $text)
                .font(.system(size: 13, design: .monospaced))
                .scrollContentBackground(.hidden)
                .padding(8)
                .background(Color(nsColor: .textBackgroundColor))
                .onChange(of: text) { _, _ in
                    isDirty = (text != document.content)
                }

            Divider()

            HStack {
                Text("UTF-8 · \(text.components(separatedBy: .newlines).count) 行 · \(text.utf8.count) 字节")
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(.secondary)
                Spacer()
                Text("按 ⌘S 立即写回远程服务器")
                    .font(.system(size: 11))
                    .foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 6)
        }
        .frame(minWidth: 680, minHeight: 500)
        .onAppear {
            text = document.content
        }
    }

    private func saveFile() {
        guard !isSaving else { return }
        isSaving = true
        statusText = "正在回传..."
        let snapshot = text
        Task {
            do {
                try await document.onSave(snapshot)
                isSaving = false
                isDirty = false
                statusText = "已保存"
                appState.showToast("已保存并回传 \(document.fileName)", style: .success)
            } catch {
                isSaving = false
                statusText = "保存失败"
                appState.showToast("保存失败：\(error.localizedDescription)", style: .error)
            }
        }
    }
}
