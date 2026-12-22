import AppKit
import SwiftUI
import MobaMacCore

@MainActor
final class MobaMacAppDelegate: NSObject, NSApplicationDelegate {
    weak var appState: AppState?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }

    func applicationWillTerminate(_ notification: Notification) {
        appState?.saveWorkspace()
        appState?.shutdownAllSessions()
        appState?.operationLog.flush()
    }
}

struct MobaMacApp: App {
    @NSApplicationDelegateAdaptor(MobaMacAppDelegate.self) private var appDelegate
    @StateObject private var appState = AppState()

    var body: some Scene {
        WindowGroup("MobaMac") {
            MainWindowView()
                .environmentObject(appState)
                .frame(minWidth: 960, minHeight: 620)
                .onAppear {
                    appDelegate.appState = appState
                    appState.startup()
                }
        }
        .windowStyle(.titleBar)
        .defaultSize(width: 1320, height: 820)
        .commands {
            CommandGroup(after: .appInfo) {
                Button("检查更新…") { appState.checkUpdates() }
            }

            CommandGroup(replacing: .newItem) {
                Button("新建本地终端标签") {
                    appState.openNewLocalShell()
                }
                .keyboardShortcut("t", modifiers: .command)

                Button("新建会话...") {
                    appState.sessionEditorContext = .create(folderId: nil, protocolType: .ssh)
                }
                .keyboardShortcut("n", modifiers: .command)

                Divider()

                Button("快速连接 / 搜索会话...") {
                    appState.isQuickConnectPresented.toggle()
                }
                .keyboardShortcut("k", modifiers: .command)

                Button("AI 自然语言转命令...") {
                    appState.isAICommandPalettePresented = true
                }
                .keyboardShortcut("i", modifiers: .command)

                Divider()

                Button("关闭当前窗格/标签") {
                    appState.closeActiveTab()
                }
                .keyboardShortcut("w", modifiers: .command)
                .disabled(appState.selectedTabID == nil)
            }

            CommandMenu("终端与分屏") {
                Button("左右分屏") {
                    appState.activeWorkspaceTab?.splitFocused(axis: .horizontal)
                }
                .keyboardShortcut("d", modifiers: .command)
                .disabled(appState.activeWorkspaceTab == nil)

                Button("上下分屏") {
                    appState.activeWorkspaceTab?.splitFocused(axis: .vertical)
                }
                .keyboardShortcut("d", modifiers: [.command, .shift])
                .disabled(appState.activeWorkspaceTab == nil)

                Button("四分屏网格模板") {
                    appState.activeWorkspaceTab?.applyFourPanePreset()
                }
                .disabled(appState.activeWorkspaceTab?.canApplyFourPanePreset != true)

                Button("临时最大化/恢复当前窗格") {
                    appState.activeWorkspaceTab?.toggleZoomFocused()
                }
                .keyboardShortcut(.return, modifiers: [.command, .shift])
                .disabled(appState.activeWorkspaceTab == nil)

                Divider()

                Button("开启/关闭 MultiExec 同步广播") {
                    appState.activeWorkspaceTab?.toggleMultiExec()
                }
                .keyboardShortcut("m", modifiers: [.command, .shift])
                .disabled(appState.activeWorkspaceTab == nil)

                Divider()

                Button("搜索命令历史…") { appState.historyPane = appState.activeTab }
                    .disabled(appState.activeTab?.status != .connected)

                Button("在终端中查找...") {
                    appState.activeTab?.openFindBar()
                }
                .keyboardShortcut("f", modifiers: .command)
                .disabled(appState.activeTab == nil)

                Button("清屏") {
                    appState.activeTab?.clearTerminal()
                }
                .keyboardShortcut("l", modifiers: [.command, .shift])
                .disabled(appState.activeTab == nil)

                Button("重新连接当前会话") {
                    appState.activeTab?.reconnect()
                }
                .keyboardShortcut("r", modifiers: [.command, .shift])
                .disabled(appState.activeTab == nil)

                Divider()

                Button("显示/隐藏左侧边栏") {
                    withAnimation(.easeInOut(duration: 0.16)) {
                        appState.isSidebarVisible.toggle()
                    }
                }
                .keyboardShortcut("\\", modifiers: .command)

                Button("显示/隐藏右侧工具抽屉") {
                    withAnimation(.easeInOut(duration: 0.16)) {
                        appState.isRightDrawerVisible.toggle()
                    }
                }
                .keyboardShortcut("t", modifiers: [.command, .shift])
            }
        }

        Settings {
            SettingsView(isPresentedAsSheet: false)
                .environmentObject(appState)
                .frame(width: 650, height: 520)
        }
    }
}
