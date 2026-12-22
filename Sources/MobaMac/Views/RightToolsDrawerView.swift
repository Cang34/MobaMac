import SwiftUI
import MobaMacCore

struct RightToolsDrawerView: View {
    @EnvironmentObject private var appState: AppState

    var body: some View {
        VStack(spacing: 0) {
            Picker("", selection: $appState.settings.rightDrawerTab) {
                ForEach(RightDrawerTab.allCases) { tab in
                    Text(tab.displayName).tag(tab)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .padding(.horizontal, 10)
            .padding(.vertical, 7)

            Divider()

            switch appState.settings.rightDrawerTab {
            case .snippets:
                SnippetsDrawerTabView()
            case .macros:
                MacrosDrawerTabView()
            case .tunnels:
                TunnelsDrawerTabView()
            case .ai:
                AIDrawerTabView()
            }
        }
        .background(Color(nsColor: .controlBackgroundColor).opacity(0.45))
    }
}

// MARK: - 1. Snippets Tab

private struct SnippetsDrawerTabView: View {
    @EnvironmentObject private var appState: AppState
    @State private var searchText = ""
    @State private var editingSnippet: CommandSnippet? = nil
    @State private var showCreateSheet = false
    @State private var broadcastMultiExec = false

    private var filtered: [CommandSnippet] {
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return appState.productivity.snippets }
        return appState.productivity.snippets.filter {
            $0.name.lowercased().contains(q) || $0.command.lowercased().contains(q) || $0.group.lowercased().contains(q)
        }
    }

    private var groupedKeys: [String] {
        Array(Set(filtered.map(\.group))).sorted()
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                HStack(spacing: 4) {
                    Image(systemName: "magnifyingglass").font(.caption).foregroundStyle(.secondary)
                    TextField("搜索快捷命令...", text: $searchText)
                        .textFieldStyle(.plain)
                        .font(.system(size: 12))
                }
                .padding(.horizontal, 7)
                .padding(.vertical, 5)
                .background(RoundedRectangle(cornerRadius: 6).fill(Color(nsColor: .textBackgroundColor)))

                Button {
                    showCreateSheet = true
                } label: {
                    Image(systemName: "plus")
                        .font(.system(size: 11.5, weight: .semibold))
                        .frame(width: 24, height: 24)
                }
                .buttonStyle(.plain)
                .background(RoundedRectangle(cornerRadius: 6).fill(Color.primary.opacity(0.06)))
                .help("新建快捷命令")
            }
            .padding(8)

            if appState.activeWorkspaceTab?.isMultiExecEnabled == true {
                Toggle("发送到全部 MultiExec 窗格", isOn: $broadcastMultiExec)
                    .font(.caption)
                    .padding(.horizontal, 10)
                    .padding(.bottom, 6)
            }

            Divider()

            ScrollView {
                LazyVStack(alignment: .leading, spacing: 8) {
                    ForEach(groupedKeys, id: \.self) { group in
                        let items = filtered.filter { $0.group == group }
                        VStack(alignment: .leading, spacing: 4) {
                            Text(group)
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 4)

                            ForEach(items) { snippet in
                                VStack(alignment: .leading, spacing: 3) {
                                    HStack {
                                        Text(snippet.name)
                                            .font(.system(size: 12, weight: .medium))
                                        Spacer()
                                        if !snippet.templateVariables().isEmpty {
                                            Text("含参数")
                                                .font(.system(size: 9))
                                                .padding(.horizontal, 4)
                                                .padding(.vertical, 1)
                                                .background(Color.accentColor.opacity(0.14), in: Capsule())
                                                .foregroundStyle(Color.accentColor)
                                        }
                                    }
                                    Text(snippet.command)
                                        .font(.system(size: 10.5, design: .monospaced))
                                        .foregroundStyle(.secondary)
                                        .lineLimit(2)
                                }
                                .padding(8)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(RoundedRectangle(cornerRadius: 7).fill(Color.primary.opacity(0.045)))
                                .contentShape(Rectangle())
                                .onTapGesture {
                                    appState.triggerSnippet(snippet, broadcastToMultiExec: broadcastMultiExec)
                                }
                                .contextMenu {
                                    Button("执行") { appState.triggerSnippet(snippet, broadcastToMultiExec: false) }
                                    if appState.activeWorkspaceTab?.isMultiExecEnabled == true {
                                        Button("广播到全部 MultiExec 窗格") {
                                            appState.triggerSnippet(snippet, broadcastToMultiExec: true)
                                        }
                                    }
                                    Divider()
                                    Button("编辑...") { editingSnippet = snippet }
                                    Button("删除", role: .destructive) { appState.deleteSnippet(id: snippet.id) }
                                }
                            }
                        }
                    }
                }
                .padding(8)
            }
        }
        .sheet(isPresented: $showCreateSheet) {
            SnippetEditorSheet(existing: nil) { created in
                appState.saveSnippet(created)
            }
        }
        .sheet(item: $editingSnippet) { snippet in
            SnippetEditorSheet(existing: snippet) { updated in
                appState.saveSnippet(updated)
            }
        }
    }
}

private struct SnippetEditorSheet: View {
    @Environment(\.dismiss) private var dismiss
    let existing: CommandSnippet?
    let onSave: (CommandSnippet) -> Void

    @State private var name = ""
    @State private var group = "常用排查"
    @State private var command = ""
    @State private var description = ""
    @State private var autoExecute = true

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(existing == nil ? "新建快捷命令" : "编辑快捷命令")
                .font(.headline)

            Form {
                TextField("名称", text: $name, prompt: Text("例如：抓包 443 端口"))
                TextField("分组", text: $group, prompt: Text("例如：常用排查 / 网络排障"))
                TextField("命令内容（支持 {{变量名}}）", text: $command, axis: .vertical)
                    .font(.system(size: 12, design: .monospaced))
                    .lineLimit(2...5)
                TextField("说明（可选）", text: $description)
                Toggle("发送后自动回车执行", isOn: $autoExecute)
            }
            .formStyle(.grouped)

            HStack {
                Spacer()
                Button("取消") { dismiss() }
                Button("保存") {
                    let s = CommandSnippet(
                        id: existing?.id ?? UUID(),
                        name: name.trimmingCharacters(in: .whitespaces),
                        group: group.trimmingCharacters(in: .whitespaces).isEmpty ? "默认" : group,
                        command: command,
                        description: description,
                        autoExecute: autoExecute
                    )
                    onSave(s)
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
                .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty || command.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(16)
        .frame(width: 440, height: 340)
        .onAppear {
            if let existing {
                name = existing.name
                group = existing.group
                command = existing.command
                description = existing.description
                autoExecute = existing.autoExecute
            }
        }
    }
}

// MARK: - 2. Macros Tab

private struct MacrosDrawerTabView: View {
    @EnvironmentObject private var appState: AppState
    @State private var showSaveMacroAlert = false
    @State private var newMacroName = ""
    @State private var fastReplay = false

    var body: some View {
        VStack(spacing: 0) {
            VStack(spacing: 8) {
                if appState.isReplayingMacro {
                    Button("停止回放") { appState.stopMacroReplay() }
                        .buttonStyle(.borderedProminent).tint(.red)
                } else if appState.isRecordingMacro {
                    HStack(spacing: 8) {
                        Circle().fill(.red).frame(width: 8, height: 8)
                        Text(appState.isRecordingPaused ? "已暂停录制" : "正在录制 (\(appState.recordedMacroEventsCount) 次按键)")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.red)
                        Spacer()
                    }
                    HStack(spacing: 6) {
                        Button(appState.isRecordingPaused ? "继续" : "暂停") {
                            if appState.isRecordingPaused { appState.resumeMacroRecording() }
                            else { appState.pauseMacroRecording() }
                        }
                        Button("停止并保存") {
                            newMacroName = "宏 \(appState.productivity.macros.count + 1)"
                            showSaveMacroAlert = true
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(.red)
                        .controlSize(.small)
                        Button("丢弃") {
                            appState.stopMacroRecording(saveAs: nil)
                        }
                        .controlSize(.small)
                    }
                } else {
                    Button {
                        appState.startMacroRecording()
                    } label: {
                        Label("开始录制终端操作宏", systemImage: "record.circle")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                }

                Toggle("快速回放（忽略录制间隔）", isOn: $fastReplay)
                    .font(.caption)
            }
            .padding(10)

            Divider()

            if appState.productivity.macros.isEmpty {
                VStack(spacing: 6) {
                    Image(systemName: "record.circle")
                        .font(.title2)
                        .foregroundStyle(.tertiary)
                    Text("暂无已保存的宏")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text("点击上方「开始录制」捕获终端键盘输入序列，保存后可在任意标签页一键回放。")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 14)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 6) {
                        ForEach(appState.productivity.macros) { macro in
                            VStack(alignment: .leading, spacing: 4) {
                                HStack {
                                    Text(macro.name)
                                        .font(.system(size: 12, weight: .semibold))
                                    Spacer()
                                    Text("\(macro.events.count) 步")
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                                Text(macro.previewText.isEmpty ? "(控制序列)" : macro.previewText)
                                    .font(.system(size: 10.5, design: .monospaced))
                                    .foregroundStyle(.secondary)
                                    .lineLimit(2)

                                HStack(spacing: 6) {
                                    Button {
                                        appState.replayMacro(macro, fastMode: fastReplay, broadcastToMultiExec: false)
                                    } label: {
                                        Label("回放", systemImage: "play.fill")
                                            .font(.caption)
                                    }
                                    .buttonStyle(.bordered)
                                    .controlSize(.mini)

                                    if appState.activeWorkspaceTab?.isMultiExecEnabled == true {
                                        Button("广播回放") {
                                            appState.replayMacro(macro, fastMode: fastReplay, broadcastToMultiExec: true)
                                        }
                                        .buttonStyle(.bordered)
                                        .controlSize(.mini)
                                    }

                                    Spacer()

                                    Button(role: .destructive) {
                                        appState.deleteMacro(id: macro.id)
                                    } label: {
                                        Image(systemName: "trash")
                                            .font(.caption)
                                    }
                                    .buttonStyle(.plain)
                                    .foregroundStyle(.secondary)
                                }
                            }
                            .padding(8)
                            .background(RoundedRectangle(cornerRadius: 7).fill(Color.primary.opacity(0.045)))
                        }
                    }
                    .padding(8)
                }
            }
        }
        .alert("保存录制的宏", isPresented: $showSaveMacroAlert) {
            TextField("宏名称", text: $newMacroName)
            Button("取消", role: .cancel) {
                appState.stopMacroRecording(saveAs: nil)
            }
            Button("保存") {
                appState.stopMacroRecording(saveAs: newMacroName)
            }
        } message: {
            Text("请确认录制内容不含敏感数据\n\(appState.recordingPreview)")
        }
    }
}

// MARK: - 3. SSH Tunnels Tab

private struct TunnelsDrawerTabView: View {
    @EnvironmentObject private var appState: AppState
    @State private var showTunnelEditor = false
    @State private var editingTunnel: SSHTunnelRule? = nil
    @State private var expandedLogTunnelId: UUID? = nil

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("SSH 端口转发 / 隧道")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                Button {
                    showTunnelEditor = true
                } label: {
                    Label("新建", systemImage: "plus")
                        .font(.caption)
                }
                .buttonStyle(.bordered)
                .controlSize(.mini)
            }
            .padding(9)

            Divider()

            if appState.productivity.tunnels.isEmpty {
                VStack(spacing: 6) {
                    Image(systemName: "arrow.left.arrow.right.circle")
                        .font(.title2)
                        .foregroundStyle(.tertiary)
                    Text("尚未配置 SSH 隧道")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text("支持 Local (-L)、Remote (-R) 与 Dynamic SOCKS5 (-D) 端口转发，断线自动重连。")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 14)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 8) {
                        ForEach(appState.productivity.tunnels) { rule in
                            let status = appState.tunnelStatuses[rule.id] ?? .stopped
                            let sessionName = appState.allSessions.first(where: { $0.id == rule.sessionId })?.name ?? "已删除主机"

                            VStack(alignment: .leading, spacing: 5) {
                                HStack(spacing: 6) {
                                    Circle()
                                        .fill(tunnelStatusColor(status))
                                        .frame(width: 8, height: 8)
                                    Text(rule.name)
                                        .font(.system(size: 12, weight: .semibold))
                                        .lineLimit(1)
                                    Text(rule.kind.shortTag)
                                        .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                                        .padding(.horizontal, 4)
                                        .padding(.vertical, 1)
                                        .background(Color.accentColor.opacity(0.15), in: Capsule())
                                        .foregroundStyle(Color.accentColor)
                                    Spacer()
                                    Toggle("", isOn: Binding(
                                        get: { status.isRunning },
                                        set: { _ in appState.toggleTunnel(rule) }
                                    ))
                                    .toggleStyle(.switch)
                                    .controlSize(.mini)
                                    .labelsHidden()
                                }

                                // Visual topology diagram line
                                Text(rule.topologySummary(jumpName: sessionName))
                                    .font(.system(size: 10.5, design: .monospaced))
                                    .foregroundStyle(.secondary)

                                HStack {
                                    Text(status.label)
                                        .font(.caption2)
                                        .foregroundStyle(tunnelStatusColor(status))
                                        .lineLimit(1)
                                    Spacer()
                                    Button("日志") {
                                        expandedLogTunnelId = (expandedLogTunnelId == rule.id) ? nil : rule.id
                                    }
                                    .font(.caption2)
                                    .buttonStyle(.plain)
                                    .foregroundStyle(.secondary)

                                    Button("编辑") {
                                        editingTunnel = rule
                                    }
                                    .font(.caption2)
                                    .buttonStyle(.plain)
                                    .foregroundStyle(.secondary)

                                    Button {
                                        appState.deleteTunnel(id: rule.id)
                                    } label: {
                                        Image(systemName: "trash").font(.caption2)
                                    }
                                    .buttonStyle(.plain)
                                    .foregroundStyle(.secondary)
                                }

                                if expandedLogTunnelId == rule.id {
                                    let logs = appState.tunnelLogs[rule.id] ?? ["暂无日志"]
                                    Text(logs.suffix(8).joined(separator: "\n"))
                                        .font(.system(size: 9.5, design: .monospaced))
                                        .foregroundStyle(.secondary)
                                        .padding(6)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                        .background(RoundedRectangle(cornerRadius: 5).fill(Color(nsColor: .textBackgroundColor)))
                                }
                            }
                            .padding(8)
                            .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.045)))
                        }
                    }
                    .padding(8)
                }
            }
        }
        .sheet(isPresented: $showTunnelEditor) {
            TunnelEditorSheet(existing: nil)
                .environmentObject(appState)
        }
        .sheet(item: $editingTunnel) { rule in
            TunnelEditorSheet(existing: rule)
                .environmentObject(appState)
        }
    }

    private func tunnelStatusColor(_ status: SSHTunnelRuntimeStatus) -> Color {
        switch status {
        case .active: return .green
        case .starting, .reconnecting: return .orange
        case .error: return .red
        case .stopped: return .secondary
        }
    }
}

private struct TunnelEditorSheet: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.dismiss) private var dismiss
    let existing: SSHTunnelRule?

    @State private var name = ""
    @State private var selectedSessionId: UUID? = nil
    @State private var kind: SSHTunnelKind = .local
    @State private var bindHost = "127.0.0.1"
    @State private var bindPort = "18080"
    @State private var targetHost = "127.0.0.1"
    @State private var targetPort = "80"
    @State private var autoReconnect = true

    private var sshSessions: [SessionConfig] {
        appState.allSessions.filter { $0.protocolType == .ssh }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(existing == nil ? "新建 SSH 隧道" : "编辑 SSH 隧道")
                .font(.headline)

            Form {
                TextField("隧道名称", text: $name, prompt: Text("例如：内网 MySQL 转发"))

                Picker("关联 SSH 主机 / 跳板机", selection: $selectedSessionId) {
                    Text("请选择 SSH 会话...").tag(UUID?.none)
                    ForEach(sshSessions) { s in
                        Text("\(s.name) (\(s.subtitle))").tag(UUID?.some(s.id))
                    }
                }

                Picker("转发模式", selection: $kind) {
                    ForEach(SSHTunnelKind.allCases) { k in
                        Text(k.displayName).tag(k)
                    }
                }

                HStack {
                    TextField("监听地址", text: $bindHost)
                    TextField("监听端口", text: $bindPort).frame(width: 85)
                }

                if kind != .dynamicSOCKS5 {
                    HStack {
                        TextField("目标主机", text: $targetHost)
                        TextField("目标端口", text: $targetPort).frame(width: 85)
                    }
                }

                Toggle("断线自动重连", isOn: $autoReconnect)
            }
            .formStyle(.grouped)

            HStack {
                Spacer()
                Button("取消") { dismiss() }
                Button("保存") {
                    guard let sid = selectedSessionId else { return }
                    let rule = SSHTunnelRule(
                        id: existing?.id ?? UUID(),
                        name: name.trimmingCharacters(in: .whitespaces),
                        sessionId: sid,
                        kind: kind,
                        bindHost: bindHost,
                        bindPort: Int(bindPort) ?? 18080,
                        targetHost: targetHost,
                        targetPort: Int(targetPort) ?? 80,
                        autoReconnect: autoReconnect
                    )
                    appState.saveTunnel(rule)
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
                .disabled(selectedSessionId == nil || name.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(16)
        .frame(width: 460, height: 390)
        .onAppear {
            if let existing {
                name = existing.name
                selectedSessionId = existing.sessionId
                kind = existing.kind
                bindHost = existing.bindHost
                bindPort = String(existing.bindPort)
                targetHost = existing.targetHost
                targetPort = String(existing.targetPort)
                autoReconnect = existing.autoReconnect
            } else {
                selectedSessionId = sshSessions.first?.id
            }
        }
    }
}

// MARK: - 4. AI Assistant Tab

private struct AIDrawerTabView: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.openSettings) private var openSettings
    @State private var promptInput = ""
    @State private var isLoading = false
    @State private var proposal: AICommandProposal? = nil
    @State private var errorMsg: String? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if !appState.settings.aiEnabled {
                VStack(spacing: 10) {
                    Image(systemName: "sparkles")
                        .font(.title)
                        .foregroundStyle(.purple)
                    Text("AI 增强助手（可选）")
                        .font(.subheadline.weight(.semibold))
                    Text("默认关闭，支持配置 OpenAI 兼容接口或本地 Ollama。开启后支持 ⌘I 自然语言生成命令及脱敏报错诊断。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                    Button("前往设置启用 AI") {
                        openSettings()
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                }
                .padding(18)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                Text("自然语言转运维命令 (⌘I)")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)

                TextEditor(text: $promptInput)
                    .font(.system(size: 12))
                    .frame(height: 82)
                    .padding(4)
                    .background(RoundedRectangle(cornerRadius: 7).fill(Color(nsColor: .textBackgroundColor)))
                    .overlay(RoundedRectangle(cornerRadius: 7).stroke(Color.primary.opacity(0.12), lineWidth: 0.7))

                HStack {
                    Text("模型：\(appState.settings.aiModel)")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Spacer()
                    Button {
                        generate()
                    } label: {
                        if isLoading {
                            ProgressView().controlSize(.mini)
                        } else {
                            Label("生成命令", systemImage: "sparkles")
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .disabled(isLoading || promptInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }

                if let errorMsg {
                    Text(errorMsg)
                        .font(.caption)
                        .foregroundStyle(.red)
                }

                if let proposal {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(proposal.command)
                            .font(.system(size: 11.5, design: .monospaced))
                            .textSelection(.enabled)
                            .padding(8)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(RoundedRectangle(cornerRadius: 6).fill(Color(nsColor: .textBackgroundColor)))

                        Text(proposal.explanation)
                            .font(.caption)
                            .foregroundStyle(.secondary)

                        if let warn = proposal.warning {
                            Label(warn, systemImage: "exclamationmark.triangle.fill")
                                .font(.caption2)
                                .foregroundStyle(.orange)
                        }

                        Button {
                            appState.activeTab?.sendTextDirect(proposal.command)
                            appState.showToast("已填入终端（未自动回车，请确认后执行）", style: .info)
                            appState.focusActiveTerminal(forceOverTextInput: true)
                        } label: {
                            Label("填入终端输入框（不自动执行）", systemImage: "arrow.down.to.line")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                        .disabled(appState.activeTab == nil)
                    }
                    .padding(8)
                    .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.045)))
                }

                Spacer()
            }
        }
        .padding(10)
    }

    private func generate() {
        let req = promptInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !req.isEmpty else { return }
        isLoading = true
        errorMsg = nil
        proposal = nil

        let settings = appState.settings
        let apiKey = appState.loadAIApiKey()
        let cwd = appState.activeTab?.currentDirectory ?? ""
        let osHint = appState.activeTab?.latestMonitorSnapshot?.osPrettyName ?? "Linux/macOS"

        Task {
            do {
                let res = try await appState.aiService.generateCommand(
                    request: req,
                    osHint: osHint,
                    cwdHint: cwd,
                    settings: settings,
                    apiKey: apiKey
                )
                await MainActor.run {
                    self.proposal = res
                    self.isLoading = false
                }
            } catch {
                await MainActor.run {
                    self.errorMsg = error.localizedDescription
                    self.isLoading = false
                }
            }
        }
    }
}

// MARK: - Supporting Sheets (Snippet Variable Filler, Cmd+I AI Palette, AI Diagnosis)

struct SnippetVariableFillSheet: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.dismiss) private var dismiss
    let context: SnippetFillContext
    @State private var values: [String: String] = [:]

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("填写命令参数：\(context.snippet.name)")
                .font(.headline)

            Form {
                ForEach(context.variables, id: \.self) { variable in
                    TextField(variable, text: Binding(
                        get: { values[variable] ?? "" },
                        set: { values[variable] = $0 }
                    ), prompt: Text("输入 \(variable)"))
                }
            }
            .formStyle(.grouped)

            VStack(alignment: .leading, spacing: 4) {
                Text("预览命令")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Text(context.snippet.render(values: values))
                    .font(.system(size: 11.5, design: .monospaced))
                    .padding(8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: 6).fill(Color(nsColor: .textBackgroundColor)))
            }

            HStack {
                Spacer()
                Button("取消") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(context.snippet.autoExecute ? "发送并执行" : "填入终端") {
                    appState.executeRenderedSnippet(
                        context.snippet,
                        values: values,
                        broadcastToMultiExec: context.broadcastToMultiExec
                    )
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(18)
        .frame(width: 440)
    }
}

struct AICommandPaletteSheet: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.dismiss) private var dismiss
    @State private var naturalInput = ""
    @State private var isLoading = false
    @State private var proposal: AICommandProposal? = nil
    @State private var errorMsg: String? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Image(systemName: "sparkles").foregroundStyle(.purple)
                Text("AI 自然语言转命令 (⌘I)")
                    .font(.headline)
                Spacer()
                Button("关闭") { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }

            HStack(spacing: 8) {
                TextField("描述你的需求，例如：抓 eth0 网卡 443 端口的包保存到 /tmp/a.pcap", text: $naturalInput)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit(runQuery)
                Button("生成", action: runQuery)
                    .buttonStyle(.borderedProminent)
                    .disabled(isLoading || naturalInput.trimmingCharacters(in: .whitespaces).isEmpty)
            }

            if isLoading {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("正在生成命令...").font(.callout).foregroundStyle(.secondary)
                }
            }

            if let errorMsg {
                Text(errorMsg).font(.callout).foregroundStyle(.red)
            }

            if let proposal {
                VStack(alignment: .leading, spacing: 8) {
                    Text(proposal.command)
                        .font(.system(size: 13, design: .monospaced))
                        .textSelection(.enabled)
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(RoundedRectangle(cornerRadius: 8).fill(Color(nsColor: .textBackgroundColor)))

                    Text(proposal.explanation)
                        .font(.callout)
                        .foregroundStyle(.secondary)

                    if let warn = proposal.warning {
                        Label(warn, systemImage: "exclamationmark.triangle.fill")
                            .font(.callout)
                            .foregroundStyle(.orange)
                    }

                    HStack {
                        Spacer()
                        Button("填入终端（不自动回车）") {
                            appState.activeTab?.sendTextDirect(proposal.command)
                            dismiss()
                            appState.focusActiveTerminal(forceOverTextInput: true, delayMs: 120)
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(appState.activeTab == nil)
                    }
                }
                .padding(10)
                .background(RoundedRectangle(cornerRadius: 9).fill(Color.primary.opacity(0.04)))
            }
        }
        .padding(18)
        .frame(width: 560)
    }

    private func runQuery() {
        let req = naturalInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !req.isEmpty else { return }
        isLoading = true
        errorMsg = nil
        proposal = nil

        let settings = appState.settings
        let apiKey = appState.loadAIApiKey()
        let cwd = appState.activeTab?.currentDirectory ?? ""

        Task {
            do {
                let res = try await appState.aiService.generateCommand(
                    request: req,
                    cwdHint: cwd,
                    settings: settings,
                    apiKey: apiKey
                )
                await MainActor.run {
                    self.proposal = res
                    self.isLoading = false
                }
            } catch {
                await MainActor.run {
                    self.errorMsg = error.localizedDescription
                    self.isLoading = false
                }
            }
        }
    }
}

struct AIDiagnosisResultSheet: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.dismiss) private var dismiss
    let context: AIDiagnosisSheetContext

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Image(systemName: "stethoscope").foregroundStyle(.purple)
                Text("AI 报错排障分析（已自动脱敏凭据）")
                    .font(.headline)
                Spacer()
                Button("关闭") { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }

            if context.isLoading {
                HStack(spacing: 10) {
                    ProgressView()
                    Text("正在分析终端报错日志...").font(.callout)
                }
                .frame(maxWidth: .infinity, minHeight: 120)
            } else if let err = context.errorMessage {
                Text(err).foregroundStyle(.red)
            } else if let res = context.result {
                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("根因分析")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                        Text(res.summary)
                            .font(.callout)

                        if !res.steps.isEmpty {
                            Text("排查与修复步骤")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.secondary)
                            ForEach(Array(res.steps.enumerated()), id: \.offset) { idx, step in
                                Text("\(idx + 1). \(step)")
                                    .font(.callout)
                            }
                        }

                        if let cmd = res.suggestedCommand {
                            Text("建议修复命令")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.secondary)
                            HStack {
                                Text(cmd)
                                    .font(.system(size: 12, design: .monospaced))
                                    .textSelection(.enabled)
                                Spacer()
                                Button("填入终端") {
                                    appState.activeTab?.sendTextDirect(cmd)
                                    dismiss()
                                    appState.focusActiveTerminal(forceOverTextInput: true, delayMs: 120)
                                }
                                .buttonStyle(.borderedProminent)
                                .controlSize(.small)
                            }
                            .padding(8)
                            .background(RoundedRectangle(cornerRadius: 7).fill(Color(nsColor: .textBackgroundColor)))
                        }
                    }
                }
                .frame(maxHeight: 320)
            }
        }
        .padding(18)
        .frame(width: 540)
    }
}
