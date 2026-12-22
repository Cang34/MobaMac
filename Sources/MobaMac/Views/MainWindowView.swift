import AppKit
import SwiftUI
import MobaMacCore

struct MainWindowView: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.openSettings) private var openSettings
    @Environment(\.colorScheme) private var colorScheme

    private var hasActiveModalSheet: Bool {
        appState.isQuickConnectPresented
            || appState.isAICommandPalettePresented
            || appState.sessionEditorContext != nil
            || appState.folderEditorContext != nil
            || appState.aiDiagnosisContext != nil
            || appState.snippetFillContext != nil
            || appState.activeAuthPrompt != nil
            || appState.builtInEditor != nil
            || appState.historyPane != nil
            || appState.showUpdater
            || appState.pasteReview != nil
    }

    var body: some View {
        VStack(spacing: 0) {
            // Unified Top Tab Bar (Home + Tabs + Split + MultiExec + Search + Right Drawer + Settings)
            TopTabBarView(onOpenSettings: {
                openSettings()
            })

            Divider()

            // Main Split Workspace: Left Sidebar + Center Canvas + Right Collapsible Tools Drawer
            HSplitView {
                if appState.isSidebarVisible {
                    SidebarContainerView()
                        .frame(minWidth: 230, idealWidth: 275, maxWidth: 440)
                }

                // Center Workspace Canvas
                Group {
                    if let activeWorkspace = appState.activeWorkspaceTab {
                        SplitWorkspaceView(workspaceTab: activeWorkspace)
                            .id(activeWorkspace.id)
                    } else {
                        HomeDashboardView()
                    }
                }
                .frame(minWidth: 420, maxWidth: .infinity, maxHeight: .infinity)

                // Right Collapsible Drawer (Snippets / Macros / Tunnels / AI)
                if appState.isRightDrawerVisible {
                    RightToolsDrawerView()
                        .frame(minWidth: 250, idealWidth: 285, maxWidth: 420)
                }
            }
        }
        .overlay(alignment: .bottomTrailing) {
            ToastStackView(toasts: appState.toasts)
                .padding(16)
        }
        .sheet(item: $appState.sessionEditorContext) { ctx in
            SessionEditorSheet(context: ctx)
                .environmentObject(appState)
        }
        .sheet(item: $appState.folderEditorContext) { ctx in
            FolderEditorSheet(context: ctx)
                .environmentObject(appState)
        }
        .sheet(isPresented: $appState.isQuickConnectPresented) {
            QuickConnectPaletteView()
                .environmentObject(appState)
        }
        .sheet(isPresented: $appState.isAICommandPalettePresented) {
            AICommandPaletteSheet()
                .environmentObject(appState)
        }
        .sheet(item: $appState.aiDiagnosisContext) { ctx in
            AIDiagnosisResultSheet(context: ctx)
                .environmentObject(appState)
        }
        .sheet(item: $appState.snippetFillContext) { ctx in
            SnippetVariableFillSheet(context: ctx)
                .environmentObject(appState)
        }
        .sheet(item: $appState.activeAuthPrompt) { prompt in
            SSHAuthPromptSheet(prompt: prompt)
                .environmentObject(appState)
                .interactiveDismissDisabled(true)
        }
        .sheet(isPresented: $appState.showUpdater) { UpdateView(updater: appState.updater) }
        .sheet(item: $appState.pasteReview) { PasteReviewView(review: $0) }
        .sheet(item: $appState.historyPane) { HistorySearchView(pane: $0).environmentObject(appState) }
        .sheet(item: $appState.builtInEditor) { doc in
            BuiltInEditorSheet(document: doc)
                .environmentObject(appState)
        }
        .onChange(of: colorScheme) { _, _ in
            appState.refreshSystemAppearance()
        }
        .onChange(of: appState.selectedTabID) { _, newTabID in
            if newTabID != nil {
                appState.focusActiveTerminal(forceOverTextInput: true, delayMs: 50)
            }
        }
        .onChange(of: appState.settings.sidebarMode) { _, _ in
            appState.focusActiveTerminal(forceOverTextInput: true, delayMs: 50)
        }
        .onChange(of: appState.settings.rightDrawerTab) { _, _ in
            appState.focusActiveTerminal(forceOverTextInput: true, delayMs: 50)
        }
        .onChange(of: appState.isSidebarVisible) { _, _ in
            appState.focusActiveTerminal(forceOverTextInput: true, delayMs: 60)
        }
        .onChange(of: appState.isRightDrawerVisible) { _, _ in
            appState.focusActiveTerminal(forceOverTextInput: true, delayMs: 60)
        }
        .onChange(of: hasActiveModalSheet) { wasOpen, isOpen in
            if wasOpen && !isOpen {
                appState.focusActiveTerminal(forceOverTextInput: true, delayMs: 120)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didEndSheetNotification)) { note in
            guard let win = note.object as? NSWindow,
                  let activeTab = appState.activeTab else { return }
            if let termWin = activeTab.terminalView.window, termWin !== win {
                return
            }
            appState.focusActiveTerminal(forceOverTextInput: true, delayMs: 50)
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { note in
            guard let win = note.object as? NSWindow,
                  let termWin = appState.activeTab?.terminalView.window,
                  termWin === win else { return }
            appState.focusActiveTerminal(forceOverTextInput: false, delayMs: 40)
        }
    }
}

// MARK: - Top Tab Bar

private struct TopTabBarView: View {
    @EnvironmentObject private var appState: AppState
    let onOpenSettings: () -> Void

    var body: some View {
        HStack(spacing: 6) {
            // Left Sidebar toggle
            Button {
                withAnimation(.easeInOut(duration: 0.16)) {
                    appState.isSidebarVisible.toggle()
                }
            } label: {
                Image(systemName: "sidebar.left")
                    .font(.system(size: 13))
                    .foregroundStyle(appState.isSidebarVisible ? Color.accentColor : .secondary)
                    .frame(width: 28, height: 26)
            }
            .buttonStyle(.borderless)
            .help("切换左侧边栏 (⌘\\)")

            Divider().frame(height: 16)

            // Home Tab Pill
            Button {
                appState.selectedTabID = nil
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "house.fill")
                        .font(.system(size: 11))
                    Text("首页")
                        .font(.system(size: 12, weight: appState.selectedTabID == nil ? .semibold : .regular))
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(
                    RoundedRectangle(cornerRadius: 7)
                        .fill(appState.selectedTabID == nil ? Color.accentColor.opacity(0.16) : Color.clear)
                )
                .foregroundStyle(appState.selectedTabID == nil ? Color.accentColor : .primary)
            }
            .buttonStyle(.plain)

            // Open Workspace Tabs
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 4) {
                    ForEach(appState.tabs) { tab in
                        WorkspaceTabPillView(
                            tab: tab,
                            isSelected: appState.selectedTabID == tab.id,
                            onSelect: {
                                appState.selectedTabID = tab.id
                                appState.focusActiveTerminal(forceOverTextInput: true, delayMs: 40)
                            },
                            onClose: { appState.closeTab(tab.id) }
                        )
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            // New Tab / Protocol Menu
            Menu {
                Button {
                    appState.openNewLocalShell()
                } label: {
                    Label("本地终端 (⌘T)", systemImage: "apple.terminal")
                }
                Button {
                    appState.sessionEditorContext = .create(folderId: nil, protocolType: .ssh)
                } label: {
                    Label("新建 SSH 会话 (⌘N)", systemImage: "terminal.fill")
                }
                Divider()
                Button {
                    appState.sessionEditorContext = .create(folderId: nil, protocolType: .serial)
                } label: {
                    Label("新建串口连接...", systemImage: "cable.connector")
                }
                Button {
                    appState.sessionEditorContext = .create(folderId: nil, protocolType: .telnet)
                } label: {
                    Label("新建 Telnet 连接...", systemImage: "network")
                }
                Button {
                    appState.sessionEditorContext = .create(folderId: nil, protocolType: .vnc)
                } label: {
                    Label("新建 VNC 远程桌面...", systemImage: "display")
                }
                Button {
                    appState.sessionEditorContext = .create(folderId: nil, protocolType: .rdp)
                } label: {
                    Label("新建 RDP (Windows App)...", systemImage: "rectangle.on.rectangle")
                }
            } label: {
                Image(systemName: "plus")
                    .font(.system(size: 12, weight: .medium))
                    .frame(width: 26, height: 26)
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("新建标签页或会话")

            Divider().frame(height: 16)

            // Phase 2: Split Presets Menu
            Menu {
                Button {
                    appState.activeWorkspaceTab?.splitFocused(axis: .horizontal)
                } label: {
                    Label("左右分屏 (⌘D)", systemImage: "rectangle.split.2x1")
                }
                Button {
                    appState.activeWorkspaceTab?.splitFocused(axis: .vertical)
                } label: {
                    Label("上下分屏 (⌘⇧D)", systemImage: "rectangle.split.1x2")
                }
                Button {
                    appState.activeWorkspaceTab?.applyFourPanePreset()
                } label: {
                    Label("四分屏网格模板", systemImage: "rectangle.split.2x2")
                }
                .disabled(appState.activeWorkspaceTab?.canApplyFourPanePreset != true)
                Divider()
                Button {
                    appState.activeWorkspaceTab?.toggleZoomFocused()
                } label: {
                    Label("临时最大化/恢复当前窗格 (⌘⇧↩)", systemImage: "arrow.up.left.and.arrow.down.right")
                }
            } label: {
                HStack(spacing: 3) {
                    Image(systemName: "rectangle.split.2x1")
                        .font(.system(size: 11.5))
                    Text("分屏")
                        .font(.system(size: 11))
                }
                .foregroundStyle(.secondary)
                .padding(.horizontal, 7)
                .padding(.vertical, 4)
                .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 6))
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .disabled(appState.activeWorkspaceTab == nil)
            .help("分屏布局")

            // Phase 2: MultiExec Toggle Pill
            if let workspace = appState.activeWorkspaceTab {
                MultiExecTopBarButton(workspace: workspace)
            }

            // Phase 3: Cmd+I AI Button (shown when AI is enabled)
            if appState.settings.aiEnabled {
                Button {
                    appState.isAICommandPalettePresented = true
                } label: {
                    HStack(spacing: 3) {
                        Image(systemName: "sparkles")
                            .font(.system(size: 11))
                        Text("⌘I")
                            .font(.system(size: 10, design: .monospaced))
                    }
                    .foregroundStyle(.purple)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 4)
                    .background(Color.purple.opacity(0.12), in: RoundedRectangle(cornerRadius: 6))
                }
                .buttonStyle(.plain)
                .help("AI 自然语言转命令 (⌘I)")
            }

            // Quick Connect Cmd+K Button
            Button {
                appState.isQuickConnectPresented = true
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 11))
                    Text("⌘K")
                        .font(.system(size: 10, design: .monospaced))
                }
                .foregroundStyle(.secondary)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 6))
            }
            .buttonStyle(.plain)
            .help("全局搜索与快速连接 (⌘K)")

            // Right Tools Drawer Toggle
            Button {
                withAnimation(.easeInOut(duration: 0.16)) {
                    appState.isRightDrawerVisible.toggle()
                }
            } label: {
                HStack(spacing: 3) {
                    Image(systemName: "sidebar.right")
                        .font(.system(size: 13))
                    if appState.isRecordingMacro {
                        Circle().fill(.red).frame(width: 6, height: 6)
                    }
                }
                .foregroundStyle(appState.isRightDrawerVisible ? Color.accentColor : .secondary)
                .frame(width: 28, height: 26)
            }
            .buttonStyle(.borderless)
            .help("快捷命令 / 宏 / SSH 隧道 / AI 抽屉 (⌘⇧T)")

            // Settings button
            Button(action: onOpenSettings) {
                Image(systemName: "gearshape")
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                    .frame(width: 26, height: 26)
            }
            .buttonStyle(.borderless)
            .help("偏好设置 (⌘,)")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(.bar)
    }
}

private struct MultiExecTopBarButton: View {
    @ObservedObject var workspace: WorkspaceTab

    var body: some View {
        Button {
            workspace.toggleMultiExec()
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "bolt.fill")
                    .font(.system(size: 10.5))
                Text("MultiExec")
                    .font(.system(size: 11, weight: workspace.isMultiExecEnabled ? .semibold : .regular))
            }
            .foregroundStyle(workspace.isMultiExecEnabled ? .white : .secondary)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(
                RoundedRectangle(cornerRadius: 6)
                    .fill(workspace.isMultiExecEnabled ? Color.orange : Color.primary.opacity(0.06))
            )
        }
        .buttonStyle(.plain)
        .help("多窗格同步广播输入 (⌘⇧M)")
    }
}

private struct WorkspaceTabPillView: View {
    @ObservedObject var tab: WorkspaceTab
    let isSelected: Bool
    let onSelect: () -> Void
    let onClose: () -> Void
    @State private var isHovering = false

    var body: some View {
        HStack(spacing: 6) {
            if tab.isMultiExecEnabled {
                Image(systemName: "bolt.fill")
                    .font(.system(size: 9))
                    .foregroundStyle(.orange)
            } else if tab.primaryEnvironmentTag != .none {
                Circle()
                    .fill(tab.primaryEnvironmentTag.badgeColor)
                    .frame(width: 7, height: 7)
            } else {
                Circle()
                    .fill(statusDotColor)
                    .frame(width: 6, height: 6)
            }

            Text(tab.title)
                .font(.system(size: 12, weight: isSelected ? .semibold : .regular))
                .lineLimit(1)
                .frame(maxWidth: 160)

            Button(action: onClose) {
                Image(systemName: "xmark")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(isHovering || isSelected ? Color.secondary : Color.clear)
                    .frame(width: 14, height: 14)
            }
            .buttonStyle(.plain)
        }
        .padding(.leading, 9)
        .padding(.trailing, 6)
        .padding(.vertical, 5)
        .background(
            RoundedRectangle(cornerRadius: 7)
                .fill(isSelected ? Color.primary.opacity(0.11) : (isHovering ? Color.primary.opacity(0.05) : Color.clear))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 7)
                .strokeBorder(
                    tab.isMultiExecEnabled
                        ? Color.orange.opacity(0.6)
                        : (isSelected ? Color.primary.opacity(0.12) : Color.clear),
                    lineWidth: 0.8
                )
        )
        .contentShape(Rectangle())
        .onHover { isHovering = $0 }
        .onTapGesture(perform: onSelect)
    }

    private var statusDotColor: Color {
        switch tab.primaryStatus {
        case .connected: return .green
        case .connecting: return .orange
        case .disconnected: return .gray
        case .error: return .red
        }
    }
}

// MARK: - Left Sidebar Container

private struct SidebarContainerView: View {
    @EnvironmentObject private var appState: AppState

    var body: some View {
        VStack(spacing: 0) {
            Picker("", selection: $appState.settings.sidebarMode) {
                ForEach(SidebarViewMode.allCases) { mode in
                    Text(mode.displayName).tag(mode)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .padding(.horizontal, 10)
            .padding(.vertical, 7)

            Divider()

            switch appState.settings.sidebarMode {
            case .sessions:
                SessionTreeSidebarView()
            case .sftp:
                SFTPSidebarHostView()
            case .split:
                VSplitView {
                    SessionTreeSidebarView()
                        .frame(minHeight: 160, idealHeight: 280)
                    SFTPSidebarHostView()
                        .frame(minHeight: 180)
                }
            }
        }
        .background(Color(nsColor: .controlBackgroundColor).opacity(0.45))
    }
}

// MARK: - Floating Toast Overlay

private struct ToastStackView: View {
    let toasts: [ToastMessage]

    var body: some View {
        VStack(alignment: .trailing, spacing: 8) {
            ForEach(toasts) { toast in
                HStack(spacing: 8) {
                    Image(systemName: toast.style.iconName)
                        .foregroundStyle(toast.style.color)
                    Text(toast.text)
                        .font(.system(size: 12, weight: .medium))
                        .lineLimit(2)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))
                .overlay(
                    RoundedRectangle(cornerRadius: 10)
                        .strokeBorder(Color.primary.opacity(0.1), lineWidth: 0.7)
                )
                .shadow(color: .black.opacity(0.15), radius: 8, y: 2)
            }
        }
        .allowsHitTesting(false)
    }
}
