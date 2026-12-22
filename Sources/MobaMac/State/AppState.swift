import AppKit
import Foundation
import SwiftUI
import MobaMacCore

public enum ToastStyle {
    case info
    case success
    case warning
    case error

    var iconName: String {
        switch self {
        case .info: return "info.circle.fill"
        case .success: return "checkmark.circle.fill"
        case .warning: return "exclamationmark.triangle.fill"
        case .error: return "xmark.octagon.fill"
        }
    }

    var color: Color {
        switch self {
        case .info: return .blue
        case .success: return .green
        case .warning: return .orange
        case .error: return .red
        }
    }
}

public struct ToastMessage: Identifiable, Equatable {
    public let id = UUID()
    public let text: String
    public let style: ToastStyle
}

public struct ActiveAuthPrompt: Identifiable {
    public let id: UUID
    public let request: SSHPromptRequest
    private let continuation: CheckedContinuation<String?, Never>

    public init(request: SSHPromptRequest, continuation: CheckedContinuation<String?, Never>) {
        self.id = request.id
        self.request = request
        self.continuation = continuation
    }

    public func resolve(with response: String?) {
        continuation.resume(returning: response)
    }
}

public struct BuiltInEditorDocument: Identifiable {
    public let id = UUID()
    public let tabId: UUID
    public let sessionName: String
    public let remotePath: String
    public let fileName: String
    public let content: String
    public let encodingLabel: String
    public let onSave: @Sendable (String) async throws -> Void
}

public enum SessionEditorContext: Identifiable {
    case create(folderId: UUID?, protocolType: SessionProtocolType)
    case edit(SessionConfig)

    public var id: String {
        switch self {
        case .create(let folderId, let proto):
            return "create-\(folderId?.uuidString ?? "root")-\(proto.rawValue)"
        case .edit(let session):
            return "edit-\(session.id.uuidString)"
        }
    }
}

public enum FolderEditorContext: Identifiable {
    case create(parentId: UUID?)
    case rename(SessionFolder)

    public var id: String {
        switch self {
        case .create(let pid): return "create-folder-\(pid?.uuidString ?? "root")"
        case .rename(let folder): return "rename-folder-\(folder.id.uuidString)"
        }
    }
}

public struct SnippetFillContext: Identifiable {
    public let id = UUID()
    public let snippet: CommandSnippet
    public let variables: [String]
    public let broadcastToMultiExec: Bool
}

public struct AIDiagnosisSheetContext: Identifiable {
    public let id = UUID()
    public let sourceLog: String
    public var isLoading: Bool = true
    public var result: AIDiagnosisResult? = nil
    public var errorMessage: String? = nil
}

@MainActor
public final class AppState: ObservableObject {
    public let persistence: SessionPersistence
    public let productivityPersistence: ProductivityPersistence
    public let credentialStore: CredentialStore
    public let localAuthVault = LocalAuthVault()
    public let commandHistoryStore: CommandHistoryStore
    public let operationLog: OperationLog
    @Published var pasteReview: PasteReview?
    @Published var historyPane: TerminalTabController?
    private var didRestore = false
    let updater = UpdateController()
    @Published var showUpdater = false

    func checkUpdates(automatic: Bool = false) {
        if !automatic { showUpdater = true }
        updater.check(automatic: automatic) { [weak self] in self?.showUpdater = true }
    }

    func startup() {
        guard !didRestore else { return }
        didRestore = true
        restoreLastWorkspace()
        if settings.checkForUpdates { checkUpdates(automatic: true) }
    }
    public let tunnelManager = SSHTunnelManager()
    public let aiService = AIAssistantService()
    public let rdpLauncher = RDPLauncher()

    @Published public var isCredentialVaultUnlocked: Bool = false

    @Published public var library: SessionLibrary
    @Published public var productivity: ProductivityLibrary
    @Published public var sshConfigSessions: [SessionConfig] = []
    @Published public var settings: AppSettings {
        didSet {
            saveSettings()
            if !settings.restoreWorkspace && oldValue.restoreWorkspace { saveWorkspace() }
            applyAppearanceAndTerminalSettings()
            if oldValue.passwordUnlockDuration != settings.passwordUnlockDuration && settings.passwordUnlockDuration == .onceOnly {
                Task { [weak self] in
                    guard let self else { return }
                    await self.localAuthVault.lockNow()
                    self.isCredentialVaultUnlocked = false
                }
            }
        }
    }

    // Tabs (each tab holds a recursive SplitNode of panes!)
    @Published public var tabs: [WorkspaceTab] = []
    @Published public var selectedTabID: UUID? = nil {
        didSet { if oldValue != selectedTabID { stopMacroReplay() } }
    }

    // Layout & Modal State
    @Published public var isSidebarVisible: Bool = true
    @Published public var isRightDrawerVisible: Bool = false
    @Published public var isQuickConnectPresented: Bool = false
    @Published public var isAICommandPalettePresented: Bool = false
    @Published public var sessionEditorContext: SessionEditorContext? = nil
    @Published public var folderEditorContext: FolderEditorContext? = nil
    @Published public var activeAuthPrompt: ActiveAuthPrompt? = nil
    @Published public var builtInEditor: BuiltInEditorDocument? = nil
    @Published public var snippetFillContext: SnippetFillContext? = nil
    @Published public var aiDiagnosisContext: AIDiagnosisSheetContext? = nil

    // Transfers & Toasts
    @Published public var transfers: [SFTPTransferItem] = []
    @Published public var toasts: [ToastMessage] = []
    @Published public var isSystemDark: Bool = false

    // Phase 2: Macro Recorder
    @Published public var isRecordingMacro: Bool = false
    @Published public var recordedMacroEventsCount: Int = 0
    @Published public private(set) var isRecordingPaused = false
    @Published public private(set) var isReplayingMacro = false
    private var replayTask: Task<Void, Never>?
    private var recordingEvents: [MacroKeystrokeEvent] = []
    private var lastMacroEventTime: Date? = nil

    // Phase 2: SSH Tunnel Runtime Status & Logs
    @Published public var tunnelStatuses: [UUID: SSHTunnelRuntimeStatus] = [:]
    @Published public var tunnelLogs: [UUID: [String]] = [:]

    private var transferControls: [UUID: TransferControl] = [:]
    private var transferTasks: [UUID: Task<Void, Never>] = [:]
    private var sshConfigWatcher: SSHConfigWatcher?
    private let sshConfigParser = SSHConfigParser()
    private var authPromptQueue: [(SSHPromptRequest, CheckedContinuation<String?, Never>)] = []

    public init(
        persistence: SessionPersistence = SessionPersistence(),
        credentialStore: CredentialStore = EncryptedVaultCredentialStore.shared
    ) {
        self.persistence = persistence
        self.operationLog = OperationLog(base: persistence.paths.baseDirectory)
        self.productivityPersistence = ProductivityPersistence(paths: persistence.paths)
        self.credentialStore = credentialStore
        self.commandHistoryStore = CommandHistoryStore(
            databaseURL: persistence.paths.baseDirectory.appendingPathComponent("history.sqlite")
        )
        self.library = persistence.loadLibrary()
        self.productivity = self.productivityPersistence.load()
        self.settings = persistence.loadSettings()
        self.isSystemDark = Self.detectSystemDarkAppearance()

        reloadSSHConfig()
        self.sshConfigWatcher = SSHConfigWatcher { [weak self] in
            Task { @MainActor [weak self] in
                self?.reloadSSHConfig()
            }
        }
        applyAppearanceAndTerminalSettings()
    }

    // MARK: - Computed Helpers

    public var activeWorkspaceTab: WorkspaceTab? {
        guard let selectedTabID else { return nil }
        return tabs.first(where: { $0.id == selectedTabID })
    }

    public var activeTab: TerminalTabController? {
        activeWorkspaceTab?.focusedPane
    }

    public var allPanes: [TerminalTabController] {
        tabs.flatMap { $0.orderedPanes }
    }

    public var activeSFTPModel: SFTPBrowserViewModel? {
        activeTab?.sftpModel
    }

    public var allSessions: [SessionConfig] {
        library.sessions + sshConfigSessions
    }

    public var favoriteSessions: [SessionConfig] {
        library.sessions
            .filter(\.isFavorite)
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    public var recentSessions: [SessionConfig] {
        let lookup = Dictionary(uniqueKeysWithValues: allSessions.map { ($0.id, $0) })
        return library.recentSessionIds.compactMap { lookup[$0] }
    }

    public var activeTransfersCount: Int {
        transfers.filter(\.isActive).count
    }

    // MARK: - SSH Config Reload

    public func reloadSSHConfig() {
        sshConfigSessions = sshConfigParser.parseDefaultUserConfig()
    }

    // MARK: - Session & Folder CRUD

    public func saveSession(
        _ session: SessionConfig,
        password: String?,
        keyPassphrase: String?,
        clearPassword: Bool = false,
        clearPassphrase: Bool = false
    ) {
        var updated = session
        updated.updatedAt = Date()
        updated.isReadOnlySSHConfig = false

        if let idx = library.sessions.firstIndex(where: { $0.id == updated.id }) {
            library.sessions[idx] = updated
        } else {
            updated.sortOrder = library.sessions.count
            library.sessions.append(updated)
        }

        if clearPassword || (updated.protocolType == .ssh && updated.ssh.authMethod == .password && updated.ssh.passwordPolicy == .alwaysPrompt) {
            credentialStore.deleteSecret(for: updated.id, kind: .sshPassword)
        } else if let password, !password.isEmpty {
            try? credentialStore.saveSecret(password, for: updated.id, kind: .sshPassword)
        }

        if clearPassphrase {
            credentialStore.deleteSecret(for: updated.id, kind: .sshKeyPassphrase)
        } else if let keyPassphrase, !keyPassphrase.isEmpty {
            try? credentialStore.saveSecret(keyPassphrase, for: updated.id, kind: .sshKeyPassphrase)
        }

        persistLibrary()
    }

    public func deleteSession(_ session: SessionConfig) {
        library.sessions.removeAll { $0.id == session.id }
        library.recentSessionIds.removeAll { $0 == session.id }
        credentialStore.deleteSecret(for: session.id, kind: .sshPassword)
        credentialStore.deleteSecret(for: session.id, kind: .sshKeyPassphrase)
        persistLibrary()
        showToast("已删除会话 \(session.name)", style: .info)
    }

    public func duplicateSession(_ session: SessionConfig) {
        var copy = session
        copy.id = UUID()
        copy.name = "\(session.name) 副本"
        copy.isReadOnlySSHConfig = false
        copy.sshConfigSourceFile = nil
        copy.createdAt = Date()
        copy.updatedAt = Date()
        copy.lastConnectedAt = nil
        library.sessions.append(copy)
        persistLibrary()
        showToast("已复制会话 \(copy.name)", style: .success)
    }

    public func cloneSSHConfigSession(_ session: SessionConfig) {
        var managed = session
        managed.id = UUID()
        managed.isReadOnlySSHConfig = false
        managed.sshConfigSourceFile = nil
        managed.notes = "克隆自 ~/.ssh/config (\(session.name))"
        managed.createdAt = Date()
        managed.updatedAt = Date()
        library.sessions.append(managed)
        persistLibrary()
        showToast("已将 \(session.name) 克隆为托管会话", style: .success)
        sessionEditorContext = .edit(managed)
    }

    public func toggleFavorite(_ session: SessionConfig) {
        guard let idx = library.sessions.firstIndex(where: { $0.id == session.id }) else { return }
        library.sessions[idx].isFavorite.toggle()
        persistLibrary()
    }

    public func updateSessionPasswordPolicy(_ session: SessionConfig, policy: PasswordAuthPolicy) {
        guard let idx = library.sessions.firstIndex(where: { $0.id == session.id }) else { return }
        library.sessions[idx].ssh.passwordPolicy = policy
        library.sessions[idx].updatedAt = Date()
        if policy == .alwaysPrompt {
            credentialStore.deleteSecret(for: session.id, kind: .sshPassword)
        }
        persistLibrary()
        showToast("已将「\(session.name)」密码策略切换为：\(policy.shortTag)", style: .info)
    }

    public func authorizeLocalVault(for sessionName: String) async -> Bool {
        let duration = settings.passwordUnlockDuration
        let reason: String
        switch duration {
        case .untilAppQuit:
            reason = "验证本机密码或触控 ID，本次启动期间始终免输「\(sessionName)」等已保存的主机密码"
        case .onceOnly:
            reason = "验证本机密码或触控 ID，以允许本次连接自动填充「\(sessionName)」的登录密码"
        default:
            reason = "验证本机密码或触控 ID，以自动填充「\(sessionName)」的登录密码（\(duration.displayName)）"
        }
        let ok = await localAuthVault.ensureUnlocked(duration: duration, reason: reason)
        isCredentialVaultUnlocked = await localAuthVault.isCurrentlyUnlocked()
        focusActiveTerminal(forceOverTextInput: true, delayMs: 120)
        return ok
    }

    public func lockCredentialVaultNow() {
        Task { [weak self] in
            guard let self else { return }
            await self.localAuthVault.lockNow()
            self.isCredentialVaultUnlocked = false
            self.showToast("已锁定本机免密凭据，下次连接将重新校验本机密码", style: .info)
        }
    }

    public func moveSession(id sessionId: UUID, toFolder folderId: UUID?) {
        guard let idx = library.sessions.firstIndex(where: { $0.id == sessionId }) else { return }
        library.sessions[idx].folderId = folderId
        library.sessions[idx].updatedAt = Date()
        persistLibrary()
    }

    public func createFolder(name: String, parentId: UUID?) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let folder = SessionFolder(name: trimmed, parentId: parentId, sortOrder: library.folders.count)
        library.folders.append(folder)
        persistLibrary()
    }

    public func renameFolder(_ folder: SessionFolder, to newName: String) {
        let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let idx = library.folders.firstIndex(where: { $0.id == folder.id }) else { return }
        library.folders[idx].name = trimmed
        persistLibrary()
    }

    public func toggleFolderExpanded(_ folderId: UUID) {
        guard let idx = library.folders.firstIndex(where: { $0.id == folderId }) else { return }
        library.folders[idx].isExpanded.toggle()
        persistLibrary()
    }

    public func deleteFolder(_ folder: SessionFolder) {
        for i in library.folders.indices where library.folders[i].parentId == folder.id {
            library.folders[i].parentId = folder.parentId
        }
        for i in library.sessions.indices where library.sessions[i].folderId == folder.id {
            library.sessions[i].folderId = folder.parentId
        }
        library.folders.removeAll { $0.id == folder.id }
        persistLibrary()
    }

    // MARK: - Tabs, Splits & Connections

    public func focusActiveTerminal(forceOverTextInput: Bool = true, delayMs: Int = 0) {
        let action: @MainActor () -> Void = { [weak self] in
            self?.activeTab?.focusTerminal(forceOverTextInput: forceOverTextInput)
        }
        if delayMs > 0 {
            DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(delayMs), execute: action)
        } else {
            DispatchQueue.main.async(execute: action)
        }
    }

    public func openSession(_ session: SessionConfig, splitAxis: SplitAxis? = nil) {
        recordRecentConnection(session)

        // RDP launches macOS Windows App directly via generated .rdp file
        if session.protocolType == .rdp {
            do {
                _ = try rdpLauncher.launch(session: session)
                showToast("已生成 RDP 配置并唤起 Windows App：\(session.name)", style: .success)
            } catch {
                showToast(error.localizedDescription, style: .warning)
            }
            return
        }

        if let axis = splitAxis, let currentWorkspace = activeWorkspaceTab {
            currentWorkspace.splitFocused(axis: axis, session: session)
            return
        }

        let pane = TerminalTabController(session: session, appState: self)
        let workspaceTab = WorkspaceTab(rootPane: pane, appState: self)
        tabs.append(workspaceTab)
        selectedTabID = workspaceTab.id
        pane.start()
        focusActiveTerminal(forceOverTextInput: true, delayMs: 60)
    }

    public func openNewLocalShell() {
        let count = allPanes.filter { $0.session.protocolType == .localShell }.count + 1
        let session = SessionConfig.makeLocalShell(name: count == 1 ? "本地终端" : "本地终端 \(count)")
        let pane = TerminalTabController(session: session, appState: self)
        let workspaceTab = WorkspaceTab(rootPane: pane, appState: self)
        tabs.append(workspaceTab)
        selectedTabID = workspaceTab.id
        pane.start()
        focusActiveTerminal(forceOverTextInput: true, delayMs: 60)
    }

    public func quickConnect(_ input: String) {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        if let exact = allSessions.first(where: { $0.name.caseInsensitiveCompare(trimmed) == .orderedSame }) {
            openSession(exact)
            return
        }

        if let adHoc = SessionConfig.fromQuickConnect(trimmed) {
            openSession(adHoc)
        } else {
            showToast("无法解析目标地址：\(trimmed)", style: .warning)
        }
    }

    public func closeTab(_ tabId: UUID) {
        guard let idx = tabs.firstIndex(where: { $0.id == tabId }) else { return }
        let tab = tabs.remove(at: idx)
        tab.closeAllPanes()

        if selectedTabID == tabId {
            if tabs.isEmpty {
                selectedTabID = nil
            } else {
                let nextIdx = min(idx, tabs.count - 1)
                selectedTabID = tabs[nextIdx].id
                focusActiveTerminal(forceOverTextInput: true, delayMs: 50)
            }
        }
    }

    public func closePane(_ paneId: UUID, in workspaceTab: WorkspaceTab) {
        let tabIsEmpty = workspaceTab.closePane(paneId)
        if tabIsEmpty {
            closeTab(workspaceTab.id)
        }
    }

    public func closeActiveTab() {
        guard let activeWorkspaceTab else { return }
        if activeWorkspaceTab.panes.count > 1, let focused = activeWorkspaceTab.focusedPane {
            closePane(focused.id, in: activeWorkspaceTab)
        } else {
            closeTab(activeWorkspaceTab.id)
        }
    }

    public func shutdownAllSessions() {
        stopMacroReplay()
        for task in transferTasks.values {
            task.cancel()
        }
        transferTasks.removeAll()
        for tab in tabs {
            tab.closeAllPanes()
        }
        tabs.removeAll()
        Task { [tunnelManager] in
            await tunnelManager.stopAll()
        }
    }

    public func notifySFTPHomesResolved(tabId: UUID, homePath: String, currentPath: String) {
        allPanes.first(where: { $0.id == tabId })?.notifySFTPHomesResolved(homePath: homePath, currentPath: currentPath)
    }

    private func recordRecentConnection(_ session: SessionConfig) {
        if let idx = library.sessions.firstIndex(where: { $0.id == session.id }) {
            library.sessions[idx].lastConnectedAt = Date()
        }
        library.recentSessionIds.removeAll { $0 == session.id }
        library.recentSessionIds.insert(session.id, at: 0)
        if library.recentSessionIds.count > 12 {
            library.recentSessionIds = Array(library.recentSessionIds.prefix(12))
        }
        persistLibrary()
    }

    // MARK: - Phase 2: Snippets, Macros, Tunnels, Highlight Rules

    public func saveSnippet(_ snippet: CommandSnippet) {
        if let idx = productivity.snippets.firstIndex(where: { $0.id == snippet.id }) {
            productivity.snippets[idx] = snippet
        } else {
            productivity.snippets.append(snippet)
        }
        persistProductivity()
    }

    public func deleteSnippet(id: UUID) {
        productivity.snippets.removeAll { $0.id == id }
        persistProductivity()
    }

    public func triggerSnippet(_ snippet: CommandSnippet, broadcastToMultiExec: Bool = false) {
        guard let workspace = activeWorkspaceTab else {
            showToast("请先打开一个终端标签页", style: .warning)
            return
        }
        let vars = snippet.templateVariables()
        if !vars.isEmpty {
            snippetFillContext = SnippetFillContext(
                snippet: snippet,
                variables: vars,
                broadcastToMultiExec: broadcastToMultiExec
            )
        } else {
            workspace.sendCommand(snippet.command, execute: snippet.autoExecute, broadcastToMultiExec: broadcastToMultiExec)
            focusActiveTerminal(forceOverTextInput: true)
        }
    }

    public func executeRenderedSnippet(_ snippet: CommandSnippet, values: [String: String], broadcastToMultiExec: Bool) {
        let rendered = snippet.render(values: values)
        activeWorkspaceTab?.sendCommand(rendered, execute: snippet.autoExecute, broadcastToMultiExec: broadcastToMultiExec)
        focusActiveTerminal(forceOverTextInput: true, delayMs: 120)
    }

    // Macros
    public func startMacroRecording() {
        recordingEvents = []
        lastMacroEventTime = Date()
        recordedMacroEventsCount = 0
        stopMacroReplay()
        isRecordingPaused = false
        isRecordingMacro = true
        showToast("已开始录制宏，在终端输入的操作将被捕获", style: .info)
        focusActiveTerminal(forceOverTextInput: true)
    }

    public func pauseMacroRecording() {
        guard isRecordingMacro, !isRecordingPaused else { return }
        isRecordingPaused = true
        lastMacroEventTime = nil
        showToast("宏录制已暂停，请在完成敏感输入后手动继续", style: .warning)
    }

    public func resumeMacroRecording() {
        guard isRecordingMacro, activeTab?.isSensitivePrompt == false else { return }
        isRecordingPaused = false
        focusActiveTerminal()
    }

    var recordingPreview: String {
        RecordedMacro(name: "", events: recordingEvents).previewText
    }

    public func recordMacroBytesIfNeeded(_ bytes: Data) {
        guard isRecordingMacro, !isRecordingPaused, !bytes.isEmpty else { return }
        let now = Date()
        let deltaMs: Int
        if let last = lastMacroEventTime {
            deltaMs = Int(now.timeIntervalSince(last) * 1000.0)
        } else {
            deltaMs = 0
        }
        lastMacroEventTime = now
        recordingEvents.append(MacroKeystrokeEvent(bytes: bytes, delayMilliseconds: deltaMs))
        recordedMacroEventsCount = recordingEvents.count
    }

    public func stopMacroRecording(saveAs name: String?) {
        isRecordingMacro = false
        isRecordingPaused = false
        let captured = recordingEvents
        recordingEvents = []
        recordedMacroEventsCount = 0
        lastMacroEventTime = nil

        guard let name, !name.trimmingCharacters(in: .whitespaces).isEmpty, !captured.isEmpty else {
            showToast("已取消宏录制", style: .info)
            focusActiveTerminal(forceOverTextInput: true, delayMs: 80)
            return
        }
        let macro = RecordedMacro(name: name.trimmingCharacters(in: .whitespaces), events: captured)
        productivity.macros.insert(macro, at: 0)
        persistProductivity()
        showToast("已保存宏「\(macro.name)」(\(captured.count) 步)", style: .success)
        focusActiveTerminal(forceOverTextInput: true, delayMs: 80)
    }

    public func deleteMacro(id: UUID) {
        productivity.macros.removeAll { $0.id == id }
        persistProductivity()
    }

    public func stopMacroReplay() {
        guard isReplayingMacro else { return }
        replayTask?.cancel()
        replayTask = nil
        isReplayingMacro = false
    }

    public func replayMacro(_ macro: RecordedMacro, fastMode: Bool = false, broadcastToMultiExec: Bool = false) {
        guard let workspace = activeWorkspaceTab, let source = workspace.focusedPane, !isRecordingMacro else { return }
        let broadcast = broadcastToMultiExec && workspace.isMultiExecEnabled
        let targets = broadcast ? workspace.broadcastTargets : [source]
        guard !targets.isEmpty else { return }
        let connections = targets.map(\.connectionID)
        stopMacroReplay()
        isReplayingMacro = true
        focusActiveTerminal(forceOverTextInput: true)
        replayTask = Task { @MainActor [weak self] in
            defer { if !Task.isCancelled { self?.stopMacroReplay() } }
            var pendingLine = ""
            for event in macro.events {
                let delay = fastMode ? 15 : min(event.delayMilliseconds, 1500)
                if delay > 0 { try? await Task.sleep(for: .milliseconds(delay)) }
                guard !Task.isCancelled, let self else { return }
                let current = broadcast ? workspace.broadcastTargets : [source]
                guard self.activeTab === source, current.map(\.connectionID) == connections,
                      current.allSatisfy({ $0.acceptsInput && !$0.isSensitivePrompt }),
                      let str = String(data: event.bytes, encoding: .utf8),
                      workspace.sendCommand(str, execute: false, broadcastToMultiExec: broadcast, pendingLine: pendingLine)
                else {
                    self.showToast("宏回放已停止，请核对终端和提示", style: .warning)
                    return
                }
                pendingLine = (pendingLine + str).components(separatedBy: .newlines).last ?? ""
                await Task.yield()
            }
        }
    }

    // SSH Tunnels
    public func saveTunnel(_ rule: SSHTunnelRule) {
        if let idx = productivity.tunnels.firstIndex(where: { $0.id == rule.id }) {
            productivity.tunnels[idx] = rule
        } else {
            productivity.tunnels.append(rule)
        }
        persistProductivity()
    }

    public func deleteTunnel(id: UUID) {
        stopTunnel(id: id)
        productivity.tunnels.removeAll { $0.id == id }
        tunnelStatuses.removeValue(forKey: id)
        tunnelLogs.removeValue(forKey: id)
        persistProductivity()
    }

    public func toggleTunnel(_ rule: SSHTunnelRule) {
        let current = tunnelStatuses[rule.id] ?? .stopped
        if current.isRunning {
            stopTunnel(id: rule.id)
        } else {
            startTunnel(rule)
        }
    }

    public func startTunnel(_ rule: SSHTunnelRule) {
        guard let session = allSessions.first(where: { $0.id == rule.sessionId && $0.protocolType == .ssh }) else {
            showToast("找不到关联的 SSH 跳板机/主机", style: .error)
            return
        }
        let all = allSessions
        let creds = credentialStore
        Task { [weak self] in
            guard let self else { return }
            await self.tunnelManager.startTunnel(
                rule: rule,
                session: session,
                allSessions: all,
                credentialStore: creds,
                localAuthAuthorizer: { [weak self] in
                    guard let self else { return false }
                    return await self.authorizeLocalVault(for: session.name)
                },
                interactivePromptHandler: { [weak self] req in
                    guard let self else { return nil }
                    return await self.requestInteractiveSSHPrompt(req)
                },
                onUpdate: { [weak self] id, status, logLine in
                    Task { @MainActor [weak self] in
                        guard let self else { return }
                        self.tunnelStatuses[id] = status
                        if let logLine, !logLine.isEmpty {
                            let ts = Formatters.timeOnly.string(from: Date())
                            var logs = self.tunnelLogs[id] ?? []
                            logs.append("[\(ts)] \(logLine)")
                            if logs.count > 40 { logs.removeFirst() }
                            self.tunnelLogs[id] = logs
                        }
                    }
                }
            )
        }
    }

    public func stopTunnel(id: UUID) {
        Task { [tunnelManager] in
            await tunnelManager.stopTunnel(id: id)
            await MainActor.run {
                self.tunnelStatuses[id] = .stopped
            }
        }
    }

    // Syntax Highlight Rules
    public func updateHighlightRules(_ rules: [SyntaxHighlightRule]) {
        productivity.highlightRules = rules
        persistProductivity()
        applyAppearanceAndTerminalSettings()
    }

    public func resetHighlightRulesToDefault() {
        updateHighlightRules(SyntaxHighlightRule.builtInPresets)
        showToast("已恢复内置语法高亮规则", style: .info)
    }

    // MARK: - Phase 3: AI Assistant Helpers

    public func saveAIApiKey(_ key: String) {
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            credentialStore.deleteSecret(for: AppSettings.aiKeychainIdentifier, kind: .aiApiKey)
        } else {
            try? credentialStore.saveSecret(trimmed, for: AppSettings.aiKeychainIdentifier, kind: .aiApiKey)
        }
    }

    public func loadAIApiKey() -> String? {
        credentialStore.loadSecret(for: AppSettings.aiKeychainIdentifier, kind: .aiApiKey)
    }

    public func hasStoredAIApiKey() -> Bool {
        credentialStore.hasSecret(for: AppSettings.aiKeychainIdentifier, kind: .aiApiKey)
    }

    public func analyzeErrorWithAI(logExcerpt: String, lastCommand: String?) {
        guard settings.aiEnabled else {
            showToast("请先在「偏好设置 → 智能与 AI」中开启 AI 增强功能", style: .warning)
            return
        }
        let ctx = AIDiagnosisSheetContext(sourceLog: logExcerpt, isLoading: true)
        aiDiagnosisContext = ctx
        let currentSettings = settings
        let apiKey = loadAIApiKey()

        Task { [weak self] in
            guard let self else { return }
            do {
                let result = try await self.aiService.diagnoseError(
                    logExcerpt: logExcerpt,
                    lastCommand: lastCommand,
                    settings: currentSettings,
                    apiKey: apiKey
                )
                self.aiDiagnosisContext?.isLoading = false
                self.aiDiagnosisContext?.result = result
            } catch {
                self.aiDiagnosisContext?.isLoading = false
                self.aiDiagnosisContext?.errorMessage = error.localizedDescription
            }
        }
    }

    // MARK: - Interactive SSH / VNC Auth Prompts

    public func requestInteractiveSSHPrompt(_ request: SSHPromptRequest) async -> String? {
        await withCheckedContinuation { continuation in
            if activeAuthPrompt == nil {
                activeAuthPrompt = ActiveAuthPrompt(request: request, continuation: continuation)
            } else {
                authPromptQueue.append((request, continuation))
            }
        }
    }

    public func submitAuthPromptResponse(_ response: String?, saveToKeychain: Bool = false) {
        guard let current = activeAuthPrompt else { return }
        if saveToKeychain, let response, !response.isEmpty {
            switch current.request.kind {
            case .password:
                try? credentialStore.saveSecret(response, for: current.request.sessionId, kind: .sshPassword)
            case .keyPassphrase:
                try? credentialStore.saveSecret(response, for: current.request.sessionId, kind: .sshKeyPassphrase)
            default:
                break
            }
        }
        activeAuthPrompt = nil
        current.resolve(with: response)

        if !authPromptQueue.isEmpty {
            let (nextReq, nextCont) = authPromptQueue.removeFirst()
            activeAuthPrompt = ActiveAuthPrompt(request: nextReq, continuation: nextCont)
        } else {
            focusActiveTerminal(forceOverTextInput: true, delayMs: 140)
        }
    }

    // MARK: - Transfer Queue

    func pauseOrResume(_ id: UUID) {
        guard let idx = transfers.firstIndex(where: { $0.id == id }), transfers[idx].isActive,
              let control = transferControls[id] else { return }
        transfers[idx].isPaused.toggle()
        control.setPaused(transfers[idx].isPaused)
    }

    func canResume(_ id: UUID) -> Bool { (transferControls[id]?.resumeOffset ?? 0) > 0 }

    func retryTransfer(_ item: SFTPTransferItem) {
        guard let control = transferControls[item.id], transferTasks[item.id] == nil else { return }
        guard let model = allPanes.compactMap(\.sftpModel).first(where: {
            $0.session.id == item.sessionId && $0.session.historyHostKey == control.hostKey && $0.connectionState == .connected
        }) else {
            showToast("请先重新连接原来的 SFTP 会话", style: .warning)
            return
        }
        control.setPaused(false)
        model.enqueue(item, retry: control)
    }

    func registerTransfer(_ item: SFTPTransferItem, task: Task<Void, Never>, control: TransferControl) {
        transfers.removeAll { $0.id == item.id }
        transferControls[item.id] = control
        transfers.insert(item, at: 0)
        transferTasks[item.id] = task
        if transfers.count > 30 {
            let completed = transfers.filter { !$0.isActive }
            if let oldest = completed.last {
                transfers.removeAll { $0.id == oldest.id }
                transferControls[oldest.id] = nil
            }
        }
    }

    public func updateTransfer(id: UUID, bytesTransferred: Int64, totalBytes: Int64, speed: Double) {
        guard let idx = transfers.firstIndex(where: { $0.id == id }) else { return }
        guard transfers[idx].isActive, bytesTransferred >= transfers[idx].bytesTransferred else { return }
        transfers[idx].bytesTransferred = bytesTransferred
        transfers[idx].totalBytes = totalBytes
        transfers[idx].bytesPerSecond = speed
    }

    public func finishTransfer(id: UUID, status: SFTPTransferStatus) {
        transferTasks.removeValue(forKey: id)
        guard let idx = transfers.firstIndex(where: { $0.id == id }) else { return }
        transfers[idx].status = status
        transfers[idx].isPaused = false
        switch status {
        case .failed: break // keep resumable state until retry or explicit queue cleanup
        default: transferControls[id] = nil
        }
        transfers[idx].bytesPerSecond = 0
        if case .completed = status {
            transfers[idx].bytesTransferred = transfers[idx].totalBytes
        }
    }

    public func cancelTransfer(id: UUID) {
        transferTasks[id]?.cancel()
    }

    public func clearFinishedTransfers() {
        for item in transfers where !item.isActive { transferControls[item.id] = nil }
        transfers.removeAll { !$0.isActive }
    }

    // MARK: - Toasts

    public func showToast(_ text: String, style: ToastStyle = .info) {
        let toast = ToastMessage(text: text, style: style)
        withAnimation(.easeOut(duration: 0.2)) {
            toasts.append(toast)
            if toasts.count > 3 {
                toasts.removeFirst()
            }
        }
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(3.2))
            guard let self else { return }
            withAnimation(.easeIn(duration: 0.2)) {
                self.toasts.removeAll { $0.id == toast.id }
            }
        }
    }

    // MARK: - Persistence & Appearance

    private func persistLibrary() {
        try? persistence.saveLibrary(library)
    }

    private func persistProductivity() {
        try? productivityPersistence.save(productivity)
    }

    private func saveSettings() {
        try? persistence.saveSettings(settings)
    }

    public func refreshSystemAppearance() {
        isSystemDark = Self.detectSystemDarkAppearance()
        applyAppearanceAndTerminalSettings()
    }

    private func applyAppearanceAndTerminalSettings() {
        switch settings.appearanceMode {
        case .system:
            NSApp?.appearance = nil
        case .light:
            NSApp?.appearance = NSAppearance(named: .aqua)
        case .dark:
            NSApp?.appearance = NSAppearance(named: .darkAqua)
        }
        for tab in tabs {
            tab.applySettings(settings, isSystemDark: isSystemDark, highlightRules: productivity.highlightRules)
        }
    }

    private static func detectSystemDarkAppearance() -> Bool {
        let match = NSApp?.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua])
        if let match {
            return match == .darkAqua
        }
        return UserDefaults.standard.string(forKey: "AppleInterfaceStyle") == "Dark"
    }
}
