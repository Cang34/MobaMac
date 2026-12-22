import AppKit
import SwiftUI
import MobaMacCore

struct SettingsView: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.dismiss) private var dismiss
    var isPresentedAsSheet: Bool = false

    @State private var aiApiKeyInput: String = ""
    @State private var hasStoredAIKey: Bool = false
    @State private var newRuleName: String = ""
    @State private var newRulePattern: String = ""
    @State private var newRuleColorHex: String = "#FF6B6B"
    @State private var newRuleBold: Bool = true
    @State private var proposedScrollback: Int?

    var body: some View {
        VStack(spacing: 0) {
            TabView {
                terminalAndAppearanceTab
                    .tabItem { Label("终端与外观", systemImage: "terminal") }

                sftpAndEditorTab
                    .tabItem { Label("SFTP 与监控", systemImage: "folder.badge.gearshape") }

                syntaxHighlightTab
                    .tabItem { Label("语法高亮", systemImage: "paintbrush") }

                intelligenceAndAITab
                    .tabItem { Label("智能与 AI", systemImage: "sparkles") }

                workspaceTab
                    .tabItem { Label("工作区", systemImage: "rectangle.split.3x1") }
            }
            .padding(14)

            if isPresentedAsSheet {
                Divider()
                HStack {
                    Spacer()
                    Button("完成") { dismiss() }
                        .buttonStyle(.borderedProminent)
                        .keyboardShortcut(.defaultAction)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
            }
        }
        .onAppear {
            hasStoredAIKey = appState.hasStoredAIApiKey()
        }
    }

    private var workspaceTab: some View {
        Form {
            Section("启动与更新") {
                Toggle("恢复上次退出时的标签和分屏，手动重连", isOn: $appState.settings.restoreWorkspace)
                Toggle("启动时自动检查 GitHub 更新（每天最多一次）", isOn: $appState.settings.checkForUpdates)
                Text("更新需手动确认。随时可通过 MobaMac 菜单检查更新。")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("终端操作") {
                Toggle("使用 Ctrl+R 搜索本机命令历史", isOn: $appState.settings.historyShortcut)
                Toggle("按主机和日期保存本地操作日志", isOn: $appState.settings.operationLogs)
                Text("只记录连接事件和提交的命令。会过滤常见凭据，仍可能包含业务信息。")
                    .font(.caption).foregroundStyle(.secondary)
                Button("打开日志目录") {
                    let folder = appState.operationLog.directory
                    try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                                            attributes: [.posixPermissions: 0o700])
                    NSWorkspace.shared.open(folder)
                }
            }
            Section("SFTP 传输") {
                Picker("每项新任务限速", selection: $appState.settings.transferLimitKiB) {
                    Text("不限速").tag(0)
                    Text("512 KiB/s").tag(512)
                    ForEach([1, 2, 5, 10, 20, 50], id: \.self) { mb in Text("\(mb) MiB/s").tag(mb * 1024) }
                }
            }
        }.formStyle(.grouped)
    }

    private var scrollbackPicker: some View {
        let current = appState.settings.effectiveScrollbackLines
        let choices = Set([1_000, 5_000, AppSettings.defaultScrollbackLines, 20_000, 50_000,
                           AppSettings.maximumScrollbackLines, current]).sorted()
        return Picker("每个窗格的回滚行数", selection: Binding(
            get: { current },
            set: { limit in
                let wouldTrim = limit < current && appState.allPanes.contains { pane in
                    let term = pane.terminalView.getTerminal()
                    return term.isCurrentBufferAlternate || term.bufferLine(atRow: term.rows + limit) != nil
                }
                if wouldTrim { proposedScrollback = limit }
                else { appState.settings.scrollbackLines = limit }
            }
        )) {
            ForEach(choices, id: \.self) { lines in
                Text("\(lines.formatted()) 行").tag(lines)
            }
        }
        .alert("缩短回滚记录？", isPresented: Binding(
            get: { proposedScrollback != nil },
            set: { if !$0 { proposedScrollback = nil } }
        ), presenting: proposedScrollback) { limit in
            Button("取消", role: .cancel) {}
            Button("缩短", role: .destructive) { appState.settings.scrollbackLines = limit }
        } message: { limit in
            Text("每个窗格将只保留最近 \(limit.formatted()) 行回滚记录。更早的输出会被丢弃，无法恢复。")
        }
    }

    private var terminalAndAppearanceTab: some View {
        Form {
            Section("应用外观") {
                Picker("界面主题", selection: $appState.settings.appearanceMode) {
                    ForEach(AppearanceMode.allCases) { mode in
                        Text(mode.displayName).tag(mode)
                    }
                }
                .pickerStyle(.segmented)

                Toggle("浅色模式下自动切换为浅色终端配色", isOn: $appState.settings.autoMatchTerminalTheme)
            }

            Section("终端历史输出") {
                scrollbackPicker
                Text("向上滚动或按 ⌘F 查找当前会话的输出。行数越多，占用的内存越大。关闭窗格后不会保留输出。")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section("终端配色与字体") {
                Picker("主终端主题", selection: $appState.settings.terminalTheme) {
                    ForEach(TerminalThemeID.allCases) { theme in
                        Text(theme.displayName).tag(theme)
                    }
                }

                if appState.settings.autoMatchTerminalTheme {
                    Picker("浅色模式主题", selection: $appState.settings.lightTerminalTheme) {
                        ForEach(TerminalThemeID.allCases) { theme in
                            Text(theme.displayName).tag(theme)
                        }
                    }
                }

                ThemePreviewSwatch(theme: appState.settings.effectiveTheme(isSystemDark: appState.isSystemDark))

                Picker("终端字体", selection: $appState.settings.fontFamily) {
                    ForEach(Formatters.recommendedMonospaceFonts, id: \.self) { fontName in
                        Text(fontName).tag(fontName)
                    }
                }

                HStack {
                    Text("字号：\(Int(appState.settings.fontSize)) pt")
                    Slider(value: $appState.settings.fontSize, in: 10...24, step: 1)
                }
            }

            Section("交互行为") {
                Toggle("选中文本时自动复制（Copy on Select）", isOn: $appState.settings.copyOnSelect)
                Toggle("鼠标右键直接粘贴（按住 Option 键呼出右键菜单）", isOn: $appState.settings.rightClickPaste)
                Toggle("将 Option 键映射为 Meta 键", isOn: $appState.settings.optionAsMeta)
                Toggle("启用终端提示音 (Bell)", isOn: $appState.settings.bellAudible)
            }
        }
        .formStyle(.grouped)
    }

    private var sftpAndEditorTab: some View {
        Form {
            Section("密码与本机安全校验") {
                Picker("本机密码 / 触控 ID 授权方式", selection: $appState.settings.passwordUnlockDuration) {
                    ForEach(PasswordUnlockDuration.allCases) { dur in
                        Text(dur.displayName).tag(dur)
                    }
                }

                HStack {
                    if appState.settings.passwordUnlockDuration == .onceOnly {
                        Label("当前模式：允许一次（每次连接免密主机前均需校验本机密码）", systemImage: "person.badge.key.fill")
                            .font(.caption)
                            .foregroundStyle(.orange)
                    } else {
                        Label(
                            appState.isCredentialVaultUnlocked ? "当前状态：已解锁（免密有效期内）" : "当前状态：待验证（首次免密连接时校验 1 次本机密码）",
                            systemImage: appState.isCredentialVaultUnlocked ? "lock.open.fill" : "lock.fill"
                        )
                        .font(.caption)
                        .foregroundStyle(appState.isCredentialVaultUnlocked ? .green : .secondary)
                    }
                    Spacer()
                    if appState.isCredentialVaultUnlocked {
                        Button("立即锁定") {
                            appState.lockCredentialVaultNow()
                        }
                        .controlSize(.small)
                    }
                }

                Text("默认「始终允许（本次启动期间免输）」：验证 1 次触控 ID 或本机密码即可免密连接所有已保存主机；也可单独切换为「允许一次」或指定限时，或在单个主机中设为每次手动输入服务器密码。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("SFTP 浏览与跟随") {
                Toggle("默认开启目录自动跟随（Follow Terminal Folder）", isOn: $appState.settings.sftpAutoFollow)
                Toggle("默认显示隐藏文件（以 . 开头）", isOn: $appState.settings.sftpShowHiddenFiles)

                Picker("侧边栏默认布局", selection: $appState.settings.sidebarMode) {
                    ForEach(SidebarViewMode.allCases) { mode in
                        Text(mode.displayName).tag(mode)
                    }
                }
            }

            Section("远程服务器状态监控") {
                Toggle("开启 SSH 底部实时资源监控条（CPU / 内存 / 负载 / 磁盘 / 网卡）", isOn: $appState.settings.remoteMonitorEnabled)
                Text("复用当前 SSH ControlMaster 通道定时采集 /proc 指标，无需在远端安装 Agent，后台标签自动降频。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("双击远程文件编辑") {
                Picker("默认编辑器", selection: $appState.settings.externalEditor) {
                    ForEach(ExternalEditorPreset.allCases) { preset in
                        Text(preset.displayName).tag(preset)
                    }
                }

                if appState.settings.externalEditor == .custom {
                    HStack {
                        TextField("编辑器应用路径 (.app)", text: $appState.settings.customEditorPath, prompt: Text("/Applications/Cursor.app"))
                        Button("选择应用...") { pickCustomEditorApp() }.controlSize(.small)
                    }
                }

                Text("使用外部编辑器打开远程文件后，在编辑器中按下 ⌘S 保存，MobaMac 自动检测变化并回传服务器。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }

    private var syntaxHighlightTab: some View {
        Form {
            Section("终端输出语法高亮（自动避让 vim / top / less 等全屏程序）") {
                Toggle("启用非全屏终端输出正则高亮", isOn: $appState.settings.syntaxHighlightEnabled)
                HStack {
                    Spacer()
                    Button("恢复内置默认规则") {
                        appState.resetHighlightRulesToDefault()
                    }
                    .controlSize(.small)
                }
            }

            Section("已启用规则列表") {
                ForEach(appState.productivity.highlightRules) { rule in
                    HStack(spacing: 8) {
                        Toggle("", isOn: Binding(
                            get: { rule.isEnabled },
                            set: { enabled in
                                var copy = appState.productivity.highlightRules
                                if let idx = copy.firstIndex(where: { $0.id == rule.id }) {
                                    copy[idx].isEnabled = enabled
                                    appState.updateHighlightRules(copy)
                                }
                            }
                        ))
                        .labelsHidden()

                        Circle()
                            .fill(Color(hexString: rule.colorHex))
                            .frame(width: 10, height: 10)

                        VStack(alignment: .leading, spacing: 1) {
                            Text(rule.name).font(.callout)
                            Text(rule.pattern)
                                .font(.caption2.monospaced())
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                        Spacer()
                        if rule.category == .custom {
                            Button(role: .destructive) {
                                var copy = appState.productivity.highlightRules
                                copy.removeAll { $0.id == rule.id }
                                appState.updateHighlightRules(copy)
                            } label: {
                                Image(systemName: "trash").font(.caption)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }

            Section("新增自定义正则规则") {
                TextField("规则名称", text: $newRuleName, prompt: Text("例如：订单号 / 自定义报错"))
                TextField("正则表达式", text: $newRulePattern, prompt: Text("例如：ORD-[0-9]{6,}"))
                    .font(.system(size: 12, design: .monospaced))
                HStack {
                    TextField("十六进制颜色", text: $newRuleColorHex).frame(width: 100)
                    Circle().fill(Color(hexString: newRuleColorHex)).frame(width: 14, height: 14)
                    Toggle("粗体", isOn: $newRuleBold)
                    Spacer()
                    Button("添加规则") {
                        let r = SyntaxHighlightRule(
                            name: newRuleName.trimmingCharacters(in: .whitespaces),
                            pattern: newRulePattern.trimmingCharacters(in: .whitespaces),
                            colorHex: newRuleColorHex,
                            isBold: newRuleBold,
                            category: .custom
                        )
                        var copy = appState.productivity.highlightRules
                        copy.append(r)
                        appState.updateHighlightRules(copy)
                        newRuleName = ""
                        newRulePattern = ""
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .disabled(newRuleName.trimmingCharacters(in: .whitespaces).isEmpty || newRulePattern.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
        }
        .formStyle(.grouped)
    }

    private var intelligenceAndAITab: some View {
        Form {
            Section("本地离线智能命令引擎（零延迟、零网络依赖）") {
                Toggle("开启命令预测、运维词典/远端路径补全、拼写检查与报错建议胶囊", isOn: $appState.settings.commandIntelligenceEnabled)
                Toggle("仅对标记为「生产环境」的会话拦截高危命令（关闭则对所有会话生效）", isOn: $appState.settings.highRiskGuardForProductionOnly)
            }

            Section("可选 AI 增强（默认关闭，凭据 AES-256 加密存储，发送前自动脱敏）") {
                Toggle("启用 AI 助手（⌘I 自然语言转命令 + 报错深度排障）", isOn: $appState.settings.aiEnabled)

                if appState.settings.aiEnabled {
                    HStack(spacing: 8) {
                        Text("快捷预设：").font(.caption).foregroundStyle(.secondary)
                        Button("本地 Ollama") {
                            appState.settings.aiBaseURL = "http://127.0.0.1:11434/v1"
                            appState.settings.aiModel = "qwen2.5-coder:7b"
                        }
                        .controlSize(.mini)
                        Button("OpenAI") {
                            appState.settings.aiBaseURL = "https://api.openai.com/v1"
                            appState.settings.aiModel = "gpt-4o-mini"
                        }
                        .controlSize(.mini)
                        Button("DeepSeek") {
                            appState.settings.aiBaseURL = "https://api.deepseek.com/v1"
                            appState.settings.aiModel = "deepseek-chat"
                        }
                        .controlSize(.mini)
                    }

                    TextField("API Base URL", text: $appState.settings.aiBaseURL, prompt: Text("http://127.0.0.1:11434/v1"))
                    TextField("模型名称 (Model)", text: $appState.settings.aiModel, prompt: Text("qwen2.5-coder:7b / gpt-4o-mini"))

                    HStack {
                        SecureField(
                            hasStoredAIKey ? "API Key 已加密保存（留空保持不变）" : "API Key（本地 Ollama 可留空）",
                            text: $aiApiKeyInput
                        )
                        Button("保存 Key") {
                            appState.saveAIApiKey(aiApiKeyInput)
                            hasStoredAIKey = !aiApiKeyInput.trimmingCharacters(in: .whitespaces).isEmpty
                            aiApiKeyInput = ""
                            appState.showToast("AI API Key 已加密保存", style: .success)
                        }
                        .controlSize(.small)
                    }
                }
            }
        }
        .formStyle(.grouped)
    }

    private func pickCustomEditorApp() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowedContentTypes = [.applicationBundle]
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        if panel.runModal() == .OK, let url = panel.url {
            appState.settings.customEditorPath = url.path
        }
    }
}

private struct ThemePreviewSwatch: View {
    let theme: TerminalThemeID

    var body: some View {
        let p = theme.palette
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 4) {
                Text("root@prod-web").foregroundStyle(p.ansi[2].swiftUIColor)
                Text(":").foregroundStyle(p.foreground.swiftUIColor)
                Text("/var/log/nginx").foregroundStyle(p.ansi[4].swiftUIColor)
                Text("# tail -f error.log").foregroundStyle(p.foreground.swiftUIColor)
            }
            HStack(spacing: 6) {
                Text("[OK]").foregroundStyle(p.ansi[2].swiftUIColor)
                Text("[WARN]").foregroundStyle(p.ansi[3].swiftUIColor)
                Text("[ERROR]").foregroundStyle(p.ansi[1].swiftUIColor)
                Text("10.0.12.8:443").foregroundStyle(p.ansi[6].swiftUIColor)
            }
        }
        .font(.system(size: 11.5, design: .monospaced))
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(p.background.swiftUIColor, in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.primary.opacity(0.14), lineWidth: 0.7))
    }
}
