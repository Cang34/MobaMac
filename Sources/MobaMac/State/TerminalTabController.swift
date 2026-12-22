import AppKit
import CoreGraphics
import Foundation
import SwiftTerm
import MobaMacCore

public enum TerminalConnectionStatus: Equatable {
    case connecting
    case connected
    case disconnected(Int32?)
    case error(String)

    public var label: String {
        switch self {
        case .connecting: return "正在连接..."
        case .connected: return "已连接"
        case .disconnected(let code):
            if let code, code != 0 {
                return "已断开 (退出码 \(code))"
            }
            return "会话已结束"
        case .error(let message): return "连接失败：\(message)"
        }
    }
}

/// Manages a single terminal or VNC pane:
/// - Transports: Local PTY, OpenSSH ControlMaster, Serial (IOKit/termios), Telnet (RFC854), VNC (RFB)
/// - Phase 2: Syntax Highlighting, Remote Server Monitoring (60s history), MultiExec Broadcast, Macro Recording
/// - Phase 3: Offline Command Intelligence (Ghost Text, Dictionary/History/SFTP completions, Lint, High-Risk Guard, Error Capsules)
@MainActor
public final class TerminalTabController: NSObject, ObservableObject, Identifiable {
    public let id: UUID
    public private(set) var session: SessionConfig
    @Published public var title: String
    @Published public var status: TerminalConnectionStatus = .connecting {
        didSet {
            if status != oldValue, appState?.settings.operationLogs == true {
                let label: String
                switch status {
                case .connected: label = "已连接"
                case .connecting: label = "正在连接"
                case .disconnected: label = "已断开"
                case .error: label = "连接失败"
                }
                appState?.operationLog.record(host: session.historyHostKey, event: label)
            }
            // A confirmation belongs to one live connection only.
            if status != oldValue, status != .connected {
                invalidateInput()
            }
        }
    }
    @Published public var currentDirectory: String = ""

    // Phase 2: Remote Monitor (SSH)
    @Published public var latestMonitorSnapshot: RemoteSystemSnapshot? = nil
    @Published public var monitorHistory: [RemoteSystemSnapshot] = []

    // Phase 3: Command Intelligence State (Inline Ghost Text + Non-overlapping Alerts)
    @Published public var intelligenceEnabledForPane: Bool = true
    @Published public var lintWarning: CommandLintWarning? = nil
    @Published public private(set) var pendingHighRisk: HighRiskAssessment? = nil
    private struct TargetState: Equatable {
        let id: UUID
        let connection: UUID
        let revision: Int
        let line: String?
    }
    private enum Route { case keyboard, direct, broadcast, paste }
    private struct Submission {
        let targets: [TargetState]
        let route: Route
        let routingRevision: Int
        let payload: String
    }
    private var submission: Submission?
    private weak var inputOwner: TerminalTabController?
    private(set) var connectionID = UUID()
    private var inputRevision = 0
    private(set) var pendingTargetSummary = ""

    var acceptsInput: Bool {
        guard !hasClosed else { return false }
        switch status {
        case .connecting, .connected: return true
        case .error, .disconnected: return false
        }
    }

    private var inputLocked: Bool { pendingHighRisk != nil || inputOwner?.pendingHighRisk != nil }

    private func invalidateInput() {
        connectionID = UUID()
        if let owner = inputOwner { owner.clearSubmission() }
        clearSubmission()
    }

    private func clearSubmission() {
        for state in submission?.targets ?? [] {
            if let pane = workspaceTab?.panes[state.id], pane.inputOwner === self { pane.inputOwner = nil }
        }
        inputOwner = nil
        submission = nil
        pendingTargetSummary = ""
        if pendingHighRisk != nil { pendingHighRisk = nil }
    }

    @Published public var activeErrorCapsule: OutputErrorCapsule? = nil
    @Published public var lastExecutedCommand: String = ""

    // Kept non-@Published so keystrokes and PTY echoes NEVER trigger SwiftUI view tree re-renders!
    private var currentInputLine: String = ""
    private var ghostSuffix: String? = nil
    private var ghostSyncWorkItem: DispatchWorkItem?
    private var errorDiagnosisWorkItem: DispatchWorkItem?

    // Phase 3: VNC Live Framebuffer
    @Published public var vncImage: CGImage? = nil
    @Published public var vncDesktopSize: CGSize = .zero
    @Published public var vncDesktopName: String = ""

    public let terminalView: MobaTerminalView
    public private(set) var sftpModel: SFTPBrowserViewModel?
    public weak var workspaceTab: WorkspaceTab?

    private weak var appState: AppState?
    private var localProcess: LocalProcess?
    private var serialTransport: SerialTransport?
    private var telnetTransport: TelnetTransport?
    private var vncClient: VNCClient?
    private var askPassServer: SSHAskPassServer?
    private var sshSpec: SSHLaunchSpec?

    private var controlMonitorTask: Task<Void, Never>?
    private var remoteMonitorTask: Task<Void, Never>?
    private var remoteMonitorProbe: RemoteMonitorProbe?

    private let cwdTracker = CWDTracker()
    private let highlightEngine = SyntaxHighlightEngine()
    private let intelligenceEngine = CommandIntelligenceEngine()

    private var hasSentStartupCommand = false
    private var hasClosed = false
    private var pendingCommandOutputBuffer: String = ""

    public init(session: SessionConfig, appState: AppState, id: UUID = UUID()) {
        self.id = id
        self.session = session
        self.title = session.name
        self.appState = appState
        self.intelligenceEnabledForPane = appState.settings.commandIntelligenceEnabled
        self.terminalView = MobaTerminalView(frame: NSRect(x: 0, y: 0, width: 900, height: 600))
        super.init()

        self.terminalView.terminalDelegate = self
        self.terminalView.onRequestReconnect = { [weak self] in
            self?.reconnect()
        }
        self.terminalView.onRequestClear = { [weak self] in
            self?.clearTerminal()
        }
        self.terminalView.onCopyToast = { [weak appState] msg in
            appState?.showToast(msg, style: .info)
        }
        self.terminalView.onAskAIExplainSelection = { [weak self] selectedText in
            self?.appState?.analyzeErrorWithAI(logExcerpt: selectedText, lastCommand: self?.lastExecutedCommand)
        }
        self.terminalView.onReviewPaste = { [weak self] text in self?.reviewPaste(text) }
        self.terminalView.onMouseDownFocus = { [weak self] in
            guard let self else { return }
            self.workspaceTab?.focusPane(self.id)
        }
        self.terminalView.onAcceptGhostFull = { [weak self] in
            self?.acceptGhostSuffix()
        }
        self.terminalView.onAcceptGhostWord = { [weak self] in
            self?.acceptGhostNextWord()
        }
        self.terminalView.onDismissGhost = { [weak self] in
            self?.dismissGhost()
        }

        applySettings(
            appState.settings,
            isSystemDark: appState.isSystemDark,
            highlightRules: appState.productivity.highlightRules
        )
    }

    public func start() {
        hasClosed = false
        hasSentStartupCommand = false
        status = .connecting
        highlightEngine.resetState()
        resetIntelligenceLine()
        activeErrorCapsule = nil

        switch session.protocolType {
        case .localShell:
            startLocalShell()
        case .ssh:
            startSSH()
        case .serial:
            startSerial()
        case .telnet:
            startTelnet()
        case .vnc:
            startVNC()
        case .rdp:
            status = .connected
        }
    }

    public func focusTerminal(forceOverTextInput: Bool = true) {
        guard session.protocolType.usesTerminalView else { return }
        terminalView.claimKeyboardFocus(forceOverTextInput: forceOverTextInput)
    }

    public func reconnect() {
        // Reload latest session config (e.g. if user updated password policy or options in SessionEditor!)
        if let latest = appState?.allSessions.first(where: { $0.id == session.id }) {
            self.session = latest
            self.title = latest.name
        }
        let closeMaster = (session.protocolType == .ssh && session.ssh.authMethod == .password && session.ssh.passwordPolicy == .alwaysPrompt)
        stopTransports(closeControlMaster: closeMaster)
        if session.protocolType.usesTerminalView {
            terminalView.feed(text: "\r\n\u{1B}[90m──────── 正在重新连接 \(session.name)... ────────\u{1B}[0m\r\n")
        }
        start()
        focusTerminal(forceOverTextInput: true)
    }

    public func close() {
        hasClosed = true
        let shouldCloseMaster: Bool
        if let spec = sshSpec, let appState {
            let otherSharingSocket = appState.allPanes.contains {
                $0.id != self.id && $0.sshSpec?.controlPath == spec.controlPath
            }
            shouldCloseMaster = !otherSharingSocket
        } else {
            shouldCloseMaster = true
        }
        stopTransports(closeControlMaster: shouldCloseMaster)
    }

    private func stopTransports(closeControlMaster: Bool) {
        invalidateInput()
        ghostSyncWorkItem?.cancel()
        ghostSyncWorkItem = nil
        errorDiagnosisWorkItem?.cancel()
        errorDiagnosisWorkItem = nil
        controlMonitorTask?.cancel()
        controlMonitorTask = nil
        remoteMonitorTask?.cancel()
        remoteMonitorTask = nil
        remoteMonitorProbe = nil

        sftpModel?.disconnect()
        sftpModel = nil

        if let proc = localProcess, proc.running {
            proc.terminate()
        }
        localProcess = nil

        serialTransport?.disconnect()
        serialTransport = nil

        telnetTransport?.disconnect()
        telnetTransport = nil

        vncClient?.disconnect()
        vncClient = nil

        askPassServer?.stop()
        askPassServer = nil

        if closeControlMaster, let spec = sshSpec {
            let builder = SSHCommandBuilder()
            DispatchQueue.global(qos: .utility).async {
                builder.closeControlMaster(controlPath: spec.controlPath, target: spec.target)
            }
        }
    }

    public func applySettings(_ settings: AppSettings, isSystemDark: Bool, highlightRules: [SyntaxHighlightRule]) {
        let theme = settings.effectiveTheme(isSystemDark: isSystemDark)
        terminalView.applyPalette(theme.palette)
        terminalView.applyFont(family: settings.fontFamily, size: CGFloat(settings.fontSize))
        let limit = settings.effectiveScrollbackLines
        if session.protocolType.usesTerminalView, terminalView.getTerminal().options.scrollback != limit {
            terminalView.changeScrollback(limit)
        }
        terminalView.copyOnSelectEnabled = settings.copyOnSelect
        terminalView.rightClickPasteEnabled = settings.rightClickPaste
        terminalView.optionAsMetaKey = settings.optionAsMeta
        terminalView.bellStyle = settings.bellAudible ? .sound : .none

        highlightEngine.setEnabled(settings.syntaxHighlightEnabled)
        highlightEngine.updateRules(highlightRules)

        sftpModel?.autoFollowEnabled = settings.sftpAutoFollow
        sftpModel?.showHiddenFiles = settings.sftpShowHiddenFiles

        if settings.remoteMonitorEnabled {
            startRemoteMonitorIfReady()
        } else {
            remoteMonitorTask?.cancel()
            remoteMonitorTask = nil
        }
    }

    public func openFindBar() {
        terminalView.openFindBar()
    }

    public func clearTerminal() {
        terminalView.feed(text: "\u{1B}[2J\u{1B}[H")
        activeErrorCapsule = nil
        focusTerminal(forceOverTextInput: true)
    }

    /// Sends text directly to the active transport (used by Snippets, AI insert, Quick Fix, Macros).
    public func sendTextDirect(_ text: String) {
        _ = submitText(text, targets: [self], broadcast: false)
    }

    func handleHistoryShortcut(_ event: NSEvent) -> Bool {
        guard let window = terminalView.window, window === event.window, window.isKeyWindow,
              window.firstResponder === terminalView, window.attachedSheet == nil,
              !terminalView.hasMarkedText(), !inputLocked, status == .connected,
              appState?.settings.historyShortcut == true, appState?.activeTab === self,
              !terminalView.getTerminal().isCurrentBufferAlternate, !isSensitivePrompt else { return false }
        if !event.isARepeat { appState?.historyPane = self }
        return true
    }

    func reviewPaste(_ raw: String) {
        guard let appState, !inputLocked, acceptsInput, !isSensitivePrompt else { return }
        let text = PasteReview.normalized(raw)
        guard text.utf8.count <= 1024 * 1024,
              !text.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) && $0 != "\n" && $0 != "\t" }) else {
            appState.showToast("粘贴内容超过 1 MiB 或包含控制字符，请检查后重试", style: .warning)
            return
        }
        let targets = workspaceTab?.keyboardTargets(from: self) ?? [self]
        let snapshots = targets.map(\.targetState)
        let revision = workspaceTab?.routingRevision
        let names = targets.map { "\($0.session.name) · \($0.session.environmentTag.displayName) · \($0.session.subtitle)" }
        appState.pasteReview = PasteReview(text: text, destinations: names) { [weak self] in
            guard let self, let app = self.appState else { return }
            let current = self.workspaceTab?.keyboardTargets(from: self) ?? [self]
            guard app.activeTab === self, self.workspaceTab?.routingRevision == revision,
                  current.map(\.targetState) == snapshots, current.allSatisfy({ !$0.isSensitivePrompt && !$0.inputLocked }) else {
                app.showToast("粘贴目标或命令行发生变化，请重新粘贴", style: .warning)
                return
            }
            if self.intercept(text, command: text, route: .paste, targets: current) { return }
            for pane in current { pane.sendReviewedPaste(text) }
        }
    }

    private func sendReviewedPaste(_ text: String) {
        if terminalView.getTerminal().bracketedPasteMode {
            let bytes = Array(("\u{1b}[200~" + text + "\u{1b}[201~").utf8)
            writeBytesToTransport(bytes[...])
        } else {
            writeText(text.replacingOccurrences(of: "\n", with: "\r"))
        }
    }

    private var targetState: TargetState {
        let context = terminalView.liveCommandLineContext()
        return TargetState(id: id, connection: connectionID, revision: inputRevision,
                           line: context.map { $0.isAlternateScreen ? "\u{1B}" : $0.lineBeforeCursor + $0.trailing })
    }

    private var liveCommand: String? {
        guard let context = terminalView.liveCommandLineContext(), !context.isAlternateScreen else { return nil }
        return TerminalPromptLineExtractor.extractActiveCommand(
            fromLineBeforeCursor: context.lineBeforeCursor + context.trailing)
    }

    private var shouldGuard: Bool {
        intelligenceEnabledForPane && appState?.settings.commandIntelligenceEnabled == true &&
        (appState?.settings.highRiskGuardForProductionOnly == false || session.environmentTag.isHighRisk)
    }

    // Commands with an automatic return are staged before any bytes reach any target.
    @discardableResult
    func submitText(_ text: String, targets: [TerminalTabController], broadcast: Bool, pendingLine: String = "") -> Bool {
        guard !targets.isEmpty, !inputLocked, targets.allSatisfy({ $0.acceptsInput && !$0.inputLocked }) else { return false }
        if text.contains(where: \.isNewline),
           intercept(text, command: pendingLine + text, route: broadcast ? .broadcast : .direct, targets: targets) {
            return false
        }
        for target in targets { target.writeText(text) }
        return true
    }

    private func intercept(_ payload: String, command: String, route: Route,
                           targets: [TerminalTabController]) -> Bool {
        guard !targets.isEmpty, targets.allSatisfy({ !$0.inputLocked && $0.acceptsInput }) else { return true }
        let guarded = targets.filter(\.shouldGuard)
        guard !guarded.isEmpty else { return false }
        var candidates = [command]
        for target in guarded {
            let line = target.liveCommand ?? target.currentInputLine
            let candidate = route == .keyboard ? line : line + payload
            if candidate != command { candidates.append(candidate) }
        }
        for candidate in candidates {
            let lines = candidate.components(separatedBy: .newlines)
            guard let risk = lines.lazy.compactMap({ self.intelligenceEngine.assessRisk(command: $0) }).first else { continue }
            let names = targets.map { "\($0.session.name)（\($0.session.environmentTag.displayName)）" }
            pendingTargetSummary = "\(targets.count) 个目标 · " + names.joined(separator: "、")
            submission = Submission(targets: targets.map(\.targetState), route: route,
                                    routingRevision: workspaceTab?.routingRevision ?? 0, payload: payload)
            for target in targets { target.inputOwner = self }
            pendingHighRisk = HighRiskAssessment(severity: risk.severity, command: candidate.trimmingCharacters(in: .newlines),
                                                  reason: risk.reason)
            dismissGhost()
            return true
        }
        return false
    }

    private func writeText(_ text: String) {
        let bytes = Array(text.utf8)
        writeBytesToTransport(bytes[...])
        if text.hasSuffix("\r") || text.hasSuffix("\n") {
            let cleaned = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !cleaned.isEmpty { rememberExecution(cleaned) }
            resetIntelligenceLine()
            activeErrorCapsule = nil
        } else {
            currentInputLine += text
            scheduleDebouncedGhostSync()
        }
    }

    /// Receives broadcasted bytes from another pane during MultiExec mode.
    public func receiveBroadcastBytes(_ bytes: ArraySlice<UInt8>) {
        guard !inputLocked else { return }
        if bytes.count == 1, bytes.first == 13 || bytes.first == 10, let command = liveCommand {
            rememberExecution(command)
        }
        writeBytesToTransport(bytes)
    }

    public func notifySFTPHomesResolved(homePath: String, currentPath: String) {
        cwdTracker.setHomeDirectory(homePath)
        cwdTracker.setConfirmedDirectory(currentPath)
        if self.currentDirectory.isEmpty {
            self.currentDirectory = currentPath
        }
    }

    // MARK: - Command Intelligence Actions

    public func acceptGhostSuffix() {
        guard let suffix = ghostSuffix, !suffix.isEmpty else { return }
        dismissGhost()
        sendUserInput(Array(suffix.utf8)[...])
        currentInputLine += suffix
    }

    public func acceptGhostNextWord() {
        guard let suffix = ghostSuffix, !suffix.isEmpty else { return }
        let chunk = CommandIntelligenceEngine.nextWordChunk(of: suffix)
        guard !chunk.isEmpty else {
            acceptGhostSuffix()
            return
        }
        sendUserInput(Array(chunk.utf8)[...])
        currentInputLine += chunk
        let remaining = String(suffix.dropFirst(chunk.count))
        ghostSuffix = remaining.isEmpty ? nil : remaining
        terminalView.setInlineGhostText(ghostSuffix)
    }

    public func dismissGhost() {
        ghostSuffix = nil
        terminalView.setInlineGhostText(nil)
    }

    public func applyLintFix() {
        guard let replacement = lintWarning?.suggestedReplacement else { return }
        replaceCurrentInputLine(with: replacement)
        lintWarning = nil
        focusTerminal(forceOverTextInput: true)
    }

    // Only accept a key event from the terminal that owns the visible prompt.
    // SwiftTerm's byte stream also contains paste, IME and terminal responses.
    func handleHighRiskKeyDown(_ event: NSEvent) -> Bool {
        guard event.type == .keyDown, pendingHighRisk != nil, appState?.activeTab === self,
              let window = terminalView.window, event.window === window,
              window.isKeyWindow, window.attachedSheet == nil,
              window.firstResponder === terminalView, !terminalView.hasMarkedText(),
              !event.modifierFlags.contains(.command) else { return false }

        guard !event.isARepeat else { return true }
        let flags = event.modifierFlags.intersection([.control, .option, .shift, .function])
        let key = event.charactersIgnoringModifiers?.lowercased()
        switch (key, flags) {
        case ("y", []), ("y", .shift):
            resolvePendingHighRisk(execute: true)
        case ("n", []), ("n", .shift), ("\u{1B}", []), ("c", .control):
            resolvePendingHighRisk(execute: false)
        default:
            break
        }
        return true
    }

    func resolvePendingHighRisk(execute: Bool) {
        guard let assessment = pendingHighRisk, let pending = submission else { return }
        let targets: [TerminalTabController]
        switch pending.route {
        case .keyboard, .paste: targets = workspaceTab?.keyboardTargets(from: self) ?? [self]
        case .direct: targets = [self]
        case .broadcast: targets = workspaceTab?.broadcastTargets ?? []
        }
        let valid = (pending.route == .direct || pending.routingRevision == (workspaceTab?.routingRevision ?? 0))
            && targets.allSatisfy { $0.acceptsInput && $0.inputOwner === self }
            && targets.map(\.targetState) == pending.targets
        clearSubmission()
        guard valid else {
            appState?.showToast("目标、连接或命令已变化，未发送。请核对后重新提交", style: .warning)
            return
        }
        if pending.route == .keyboard && pending.payload == "\r" {
            let bytes: [UInt8] = [execute ? 0x0D : 0x03]
            recordInput(Data(bytes))
            for target in targets {
                if execute { target.rememberExecution(assessment.command) }
                target.resetIntelligenceLine()
                _ = target.cwdTracker.observeUserInput(bytes[...])
                target.writeBytesToTransport(bytes[...])
            }
        } else if execute {
            for target in targets {
                if pending.route == .paste { target.sendReviewedPaste(pending.payload) }
                else { target.writeText(pending.payload) }
            }
        }
        workspaceTab?.focusPane(id)
    }

    private func rememberExecution(_ command: String) {
        guard !command.isEmpty, !isSensitivePrompt else { return }
        if appState?.settings.operationLogs == true {
            appState?.operationLog.record(host: session.historyHostKey, command: command)
        }
        guard intelligenceEnabledForPane, appState?.settings.commandIntelligenceEnabled == true,
              OperationLog.safeCommand(command) != nil else { return }
        lastExecutedCommand = command
        appState?.commandHistoryStore.record(command: command, hostKey: session.historyHostKey)
        pendingCommandOutputBuffer = ""
        activeErrorCapsule = nil
    }

    public func runQuickFixFromErrorCapsule() {
        guard let cmd = activeErrorCapsule?.quickFixCommand else { return }
        activeErrorCapsule = nil
        sendTextDirect(cmd + "\r")
        focusTerminal(forceOverTextInput: true)
    }

    private func replaceCurrentInputLine(with replacement: String) {
        // Clear current line via Ctrl+U, then send replacement
        var bytes: [UInt8] = [0x15]
        bytes.append(contentsOf: replacement.utf8)
        writeBytesToTransport(bytes[...])
        workspaceTab?.broadcastUserInput(bytes[...], from: id)
        currentInputLine = replacement
    }

    private func resetIntelligenceLine() {
        currentInputLine = ""
        ghostSuffix = nil
        lintWarning = nil
        terminalView.setInlineGhostText(nil)
    }

    private func syncInlineGhostFromLiveScreen() {
        guard !inputLocked, intelligenceEnabledForPane,
              appState?.settings.commandIntelligenceEnabled == true,
              let appState else {
            dismissGhost()
            if lintWarning != nil { lintWarning = nil }
            return
        }

        // Authoritatively inspect live terminal screen line right at the cursor!
        guard let ctx = terminalView.liveCommandLineContext() else {
            dismissGhost()
            return
        }

        if ctx.isAlternateScreen || ctx.hasTextAfterCursor {
            currentInputLine = ""
            dismissGhost()
            if lintWarning != nil { lintWarning = nil }
            return
        }

        guard let liveCmd = TerminalPromptLineExtractor.extractActiveCommand(fromLineBeforeCursor: ctx.lineBeforeCursor) else {
            // Password prompt, non-prompt output, or mid-output stream -> never show ghost text!
            currentInputLine = ""
            dismissGhost()
            if lintWarning != nil { lintWarning = nil }
            return
        }

        currentInputLine = liveCmd

        if liveCmd.trimmingCharacters(in: .whitespaces).isEmpty {
            dismissGhost()
            if lintWarning != nil { lintWarning = nil }
            return
        }

        let remoteEntries = sftpModel?.entries ?? []
        if let prediction = intelligenceEngine.predictInlineGhost(
            input: liveCmd,
            hostKey: session.historyHostKey,
            historyStore: appState.commandHistoryStore,
            remoteEntries: remoteEntries,
            snippets: appState.productivity.snippets
        ) {
            ghostSuffix = prediction.suffix
            terminalView.setInlineGhostText(prediction.suffix)
        } else {
            dismissGhost()
        }

        let nextLint = intelligenceEngine.lint(input: liveCmd)
        if lintWarning != nextLint {
            lintWarning = nextLint
        }
    }

    private func scheduleDebouncedGhostSync() {
        ghostSyncWorkItem?.cancel()
        let item = DispatchWorkItem { [weak self] in
            self?.syncInlineGhostFromLiveScreen()
        }
        ghostSyncWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.045, execute: item)
    }

    // MARK: - VNC Actions

    public func sendVNCPointer(x: Int, y: Int, buttonMask: UInt8) {
        vncClient?.sendPointerEvent(x: x, y: y, buttonMask: buttonMask)
    }

    public func sendVNCKey(keysym: UInt32, isDown: Bool) {
        vncClient?.sendKeyEvent(keysym: keysym, isDown: isDown)
    }

    public func sendVNCCtrlAltDel() {
        vncClient?.sendKeyEvent(keysym: 0xFFE3, isDown: true)  // Control_L
        vncClient?.sendKeyEvent(keysym: 0xFFE9, isDown: true)  // Alt_L
        vncClient?.sendKeyEvent(keysym: 0xFFFF, isDown: true)  // Delete
        vncClient?.sendKeyEvent(keysym: 0xFFFF, isDown: false)
        vncClient?.sendKeyEvent(keysym: 0xFFE9, isDown: false)
        vncClient?.sendKeyEvent(keysym: 0xFFE3, isDown: false)
    }

    public func syncClipboardToVNC() {
        if let str = NSPasteboard.general.string(forType: .string) {
            vncClient?.sendClientCutText(str)
            appState?.showToast("已将本地剪贴板发送到远端 VNC", style: .info)
        }
    }

    // MARK: - Protocol Launchers

    private func startLocalShell() {
        let envShell = ProcessInfo.processInfo.environment["SHELL"] ?? "/bin/zsh"
        let shellPath = session.localShell.shellPath.isEmpty ? envShell : session.localShell.shellPath
        let shellName = URL(fileURLWithPath: shellPath).lastPathComponent
        let workingDir: String
        if session.localShell.workingDirectory.isEmpty {
            workingDir = FileManager.default.homeDirectoryForCurrentUser.path
        } else {
            workingDir = NSString(string: session.localShell.workingDirectory).expandingTildeInPath
        }

        cwdTracker.setHomeDirectory(FileManager.default.homeDirectoryForCurrentUser.path)
        cwdTracker.setConfirmedDirectory(workingDir)
        currentDirectory = workingDir

        let envDict = mergedBaseEnvironment()
        let envArray = envDict.map { "\($0.key)=\($0.value)" }

        let process = LocalProcess(delegate: self)
        self.localProcess = process
        process.startProcess(
            executable: shellPath,
            args: ["-l"],
            environment: envArray,
            execName: "-\(shellName)",
            currentDirectory: workingDir
        )
        status = .connected

        let startupCmd = session.localShell.startupCommand.trimmingCharacters(in: .whitespacesAndNewlines)
        if !startupCmd.isEmpty {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
                guard let self, !self.hasClosed else { return }
                self.sendTextDirect(startupCmd + "\r")
            }
        }
    }

    private func startSSH() {
        guard let appState else { return }
        let builder = SSHCommandBuilder()
        let allSessions = appState.allSessions
        let spec = builder.buildInteractiveCommand(for: session, allSessions: allSessions)
        self.sshSpec = spec

        var envDict = mergedBaseEnvironment()
        let effectivePolicy = session.ssh.passwordPolicy
        let currentSessionName = session.name

        do {
            let askPass = try SSHAskPassServer(
                sessionId: session.id,
                sessionName: session.name,
                credentialStore: appState.credentialStore,
                passwordPolicy: effectivePolicy,
                localAuthAuthorizer: { [weak appState] in
                    guard let appState else { return false }
                    return await appState.authorizeLocalVault(for: currentSessionName)
                },
                interactiveHandler: { [weak appState] request in
                    guard let appState else { return nil }
                    return await appState.requestInteractiveSSHPrompt(request)
                }
            )
            self.askPassServer = askPass
            for (k, v) in askPass.environmentVariables {
                envDict[k] = v
            }
        } catch {
            terminalView.feed(text: "\u{1B}[33m[MobaMac 警告]\u{1B}[0m AskPass 初始化失败（回退为终端交互认证）：\(error.localizedDescription)\r\n")
        }

        let sftpSpec = builder.buildSFTPSubsystemCommand(
            for: session,
            allSessions: allSessions,
            controlPath: spec.controlPath
        )
        let sftpVM = SFTPBrowserViewModel(
            tabId: id,
            session: session,
            sshSpec: sftpSpec,
            environment: envDict,
            appState: appState
        )
        self.sftpModel = sftpVM

        let envArray = envDict.map { "\($0.key)=\($0.value)" }
        let process = LocalProcess(delegate: self)
        self.localProcess = process
        process.startProcess(
            executable: spec.executable,
            args: spec.arguments,
            environment: envArray,
            execName: "ssh"
        )

        let controlPath = spec.controlPath
        let target = spec.target
        let startupCmd = session.ssh.startupCommand.trimmingCharacters(in: .whitespacesAndNewlines)

        controlMonitorTask?.cancel()
        controlMonitorTask = Task { [weak self] in
            for _ in 0..<200 {
                try? await Task.sleep(for: .milliseconds(300))
                guard !Task.isCancelled, let self, !self.hasClosed else { return }
                if case .disconnected = self.status { return }

                let alive = await Task.detached(priority: .utility) {
                    SSHCommandBuilder().isControlMasterAlive(controlPath: controlPath, target: target)
                }.value

                guard !Task.isCancelled, !self.hasClosed else { return }
                if alive {
                    self.status = .connected
                    self.sftpModel?.connect()
                    self.remoteMonitorProbe = RemoteMonitorProbe(controlPath: controlPath, target: target)
                    self.startRemoteMonitorIfReady()

                    if !startupCmd.isEmpty && !self.hasSentStartupCommand {
                        self.hasSentStartupCommand = true
                        try? await Task.sleep(for: .milliseconds(250))
                        if !Task.isCancelled && !self.hasClosed {
                            self.sendTextDirect(startupCmd + "\r")
                        }
                    }
                    return
                }
            }
        }
    }

    private func startSerial() {
        let transport = SerialTransport(
            options: session.serial,
            onData: { [weak self] data in
                let bytes = Array(data)
                Task { @MainActor [weak self] in
                    self?.handleIncomingStreamBytes(bytes[...])
                }
            },
            onClose: { [weak self] reason in
                Task { @MainActor [weak self] in
                    guard let self, !self.hasClosed else { return }
                    if let reason {
                        self.status = .error(reason)
                        self.terminalView.feed(text: "\r\n\u{1B}[31m[串口已断开]\u{1B}[0m \(reason)\r\n")
                    } else {
                        self.status = .disconnected(0)
                    }
                }
            }
        )
        self.serialTransport = transport
        do {
            try transport.connect()
            status = .connected
            terminalView.feed(text: "\u{1B}[32m[MobaMac 串口]\u{1B}[0m 已连接 \(session.serial.devicePath) (\(session.serial.baudRate) \(session.serial.dataBits)\(session.serial.parity.rawValue.prefix(1).uppercased())\(session.serial.stopBits))\r\n")
        } catch {
            status = .error(error.localizedDescription)
            terminalView.feed(text: "\u{1B}[31m[串口打开失败]\u{1B}[0m \(error.localizedDescription)\r\n")
        }
    }

    private func startTelnet() {
        terminalView.feed(text: "\u{1B}[90m正在通过 Telnet 连接 \(session.telnet.host):\(session.telnet.port)...\u{1B}[0m\r\n")
        let transport = TelnetTransport(
            options: session.telnet,
            onData: { [weak self] data in
                let bytes = Array(data)
                Task { @MainActor [weak self] in
                    self?.handleIncomingStreamBytes(bytes[...])
                }
            },
            onStateChange: { [weak self] isConnected, errorMsg in
                Task { @MainActor [weak self] in
                    guard let self, !self.hasClosed else { return }
                    if isConnected {
                        self.status = .connected
                        let term = self.terminalView.getTerminal()
                        self.telnetTransport?.resize(cols: term.cols, rows: term.rows)
                    } else if let errorMsg {
                        self.status = .error(errorMsg)
                        self.terminalView.feed(text: "\r\n\u{1B}[31m[Telnet 错误]\u{1B}[0m \(errorMsg)\r\n")
                    } else {
                        self.status = .disconnected(0)
                        self.terminalView.feed(text: "\r\n\u{1B}[90m[Telnet 连接已关闭]\u{1B}[0m\r\n")
                    }
                }
            }
        )
        self.telnetTransport = transport
        transport.connect()
    }

    private func startVNC() {
        guard let appState else { return }
        let sessionId = session.id
        let sessionName = session.name
        let credStore = appState.credentialStore

        let client = VNCClient(
            options: session.vnc,
            passwordProvider: { [weak appState] in
                if let saved = credStore.loadSecret(for: sessionId, kind: .sshPassword), !saved.isEmpty {
                    return saved
                }
                guard let appState else { return nil }
                let req = SSHPromptRequest(
                    sessionId: sessionId,
                    sessionName: sessionName,
                    prompt: "请输入 VNC 主机 \(sessionName) 的访问密码：",
                    kind: .password
                )
                return await appState.requestInteractiveSSHPrompt(req)
            },
            onState: { [weak self] vncState in
                Task { @MainActor [weak self] in
                    guard let self, !self.hasClosed else { return }
                    switch vncState {
                    case .idle, .connecting, .authenticating:
                        self.status = .connecting
                    case .connected(let name, let w, let h):
                        self.status = .connected
                        self.vncDesktopName = name
                        self.vncDesktopSize = CGSize(width: w, height: h)
                    case .disconnected(let reason):
                        if let reason {
                            self.status = .error(reason)
                        } else {
                            self.status = .disconnected(0)
                        }
                    }
                }
            },
            onFrame: { [weak self] cgImage in
                Task { @MainActor [weak self] in
                    self?.vncImage = cgImage
                }
            },
            onClipboard: { [weak appState] text in
                Task { @MainActor in
                    let pb = NSPasteboard.general
                    pb.clearContents()
                    pb.setString(text, forType: .string)
                    appState?.showToast("已从 VNC 远端同步剪贴板", style: .info)
                }
            }
        )
        self.vncClient = client
        client.connect()
    }

    // MARK: - Remote Monitor Polling

    private func startRemoteMonitorIfReady() {
        guard session.protocolType == .ssh,
              case .connected = status,
              appState?.settings.remoteMonitorEnabled == true,
              let probe = remoteMonitorProbe else {
            return
        }
        remoteMonitorTask?.cancel()
        remoteMonitorTask = Task { [weak self] in
            // Wait briefly so initial login banners / QR outputs finish cleanly without contending for ControlMaster
            try? await Task.sleep(for: .milliseconds(1200))
            var consecutiveFailures = 0
            while !Task.isCancelled {
                guard let self, !self.hasClosed else { return }
                // If SFTP already detected a restricted firewall/switch CLI banner, skip Linux /proc probing
                if case .error(let err) = self.sftpModel?.connectionState, err.contains("不支持标准 SFTP") {
                    return
                }
                let isVisibleTab = (self.appState?.selectedTabID == self.workspaceTab?.id)
                if isVisibleTab {
                    if let snapshot = await probe.sampleOnce(), !Task.isCancelled {
                        consecutiveFailures = 0
                        self.latestMonitorSnapshot = snapshot
                        self.monitorHistory.append(snapshot)
                        if self.monitorHistory.count > 60 {
                            self.monitorHistory.removeFirst()
                        }
                    } else {
                        consecutiveFailures += 1
                        // Automatically stop polling restricted firewalls / switches / non-Linux shells
                        // after 2 consecutive probe failures so we never spam or stall ControlMaster.
                        if consecutiveFailures >= 2 && self.latestMonitorSnapshot == nil {
                            return
                        }
                    }
                    try? await Task.sleep(for: .milliseconds(2500))
                } else {
                    try? await Task.sleep(for: .seconds(8))
                }
            }
        }
    }

    // MARK: - Stream I/O Helpers

    private func writeBytesToTransport(_ data: ArraySlice<UInt8>) {
        inputRevision &+= 1
        if let proc = localProcess {
            proc.send(data: data)
        } else if let serial = serialTransport {
            serial.send(Data(data))
        } else if let telnet = telnetTransport {
            telnet.sendUserInput(Data(data))
            if session.telnet.localEcho {
                terminalView.feed(byteArray: data)
            }
        }
    }

    private func handleIncomingStreamBytes(_ slice: ArraySlice<UInt8>) {
        let outputBytes = highlightEngine.process(slice)
        terminalView.feed(byteArray: outputBytes[...])
        if appState?.isRecordingMacro == true, isSensitivePrompt { appState?.pauseMacroRecording() }

        if let detectedPath = cwdTracker.observeTerminalOutput(slice) {
            handleDetectedCWD(detectedPath)
        }

        // Debounce inline ghost text sync so fast output bursts (QR codes, cat, logs) run ZERO screen reads mid-burst!
        scheduleDebouncedGhostSync()

        // Observe trailing output for post-execution error diagnosis capsules (debounced & bounded)
        if intelligenceEnabledForPane,
           appState?.settings.commandIntelligenceEnabled == true,
           !terminalView.getTerminal().isCurrentBufferAlternate {
            let tailSlice = slice.count > 512 ? slice.suffix(512) : slice
            if let chunk = String(bytes: tailSlice, encoding: .utf8) {
                pendingCommandOutputBuffer.append(chunk)
                if pendingCommandOutputBuffer.count > 600 {
                    pendingCommandOutputBuffer = String(pendingCommandOutputBuffer.suffix(400))
                }
                errorDiagnosisWorkItem?.cancel()
                let diagItem = DispatchWorkItem { [weak self] in
                    guard let self else { return }
                    if let capsule = self.intelligenceEngine.diagnoseOutput(
                        self.pendingCommandOutputBuffer,
                        lastCommand: self.lastExecutedCommand.isEmpty ? nil : self.lastExecutedCommand
                    ) {
                        self.activeErrorCapsule = capsule
                        self.pendingCommandOutputBuffer = ""
                    }
                }
                errorDiagnosisWorkItem = diagItem
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.15, execute: diagItem)
            }
        }
    }

    private func handleDetectedCWD(_ path: String) {
        currentDirectory = path
        if session.protocolType == .ssh {
            sftpModel?.followTerminalDirectory(path)
        }
    }

    private func mergedBaseEnvironment() -> [String: String] {
        var env = ProcessInfo.processInfo.environment
        env["TERM"] = "xterm-256color"
        env["COLORTERM"] = "truecolor"
        env["TERM_PROGRAM"] = "MobaMac"
        if env["LANG"] == nil {
            env["LANG"] = "en_US.UTF-8"
        }
        return env
    }
}

// MARK: - LocalProcessDelegate

extension TerminalTabController: @preconcurrency LocalProcessDelegate {
    public func processTerminated(_ source: LocalProcess, exitCode: Int32?) {
        guard source === localProcess else { return }
        controlMonitorTask?.cancel()
        remoteMonitorTask?.cancel()
        let rawStatus = exitCode ?? 0
        let decodedExit: Int32 = ((rawStatus & 0x7f) == 0) ? ((rawStatus >> 8) & 0xff) : rawStatus
        status = .disconnected(decodedExit)
        if !hasClosed {
            terminalView.feed(text: "\r\n\u{1B}[90m[会话已断开 (状态码 \(decodedExit)) — 按 R 键或回车立即重连，⌘W 关闭标签]\u{1B}[0m\r\n")
        }
        sftpModel?.disconnect()
    }

    public func dataReceived(slice: ArraySlice<UInt8>) {
        handleIncomingStreamBytes(slice)
    }

    public func getWindowSize() -> winsize {
        let cols = UInt16(max(20, terminalView.getTerminal().cols))
        let rows = UInt16(max(5, terminalView.getTerminal().rows))
        let frame = terminalView.frame
        let xpx = UInt16(clamping: max(0, Int(frame.width)))
        let ypx = UInt16(clamping: max(0, Int(frame.height)))
        return winsize(
            ws_row: rows,
            ws_col: cols,
            ws_xpixel: xpx,
            ws_ypixel: ypx
        )
    }
}

// MARK: - TerminalViewDelegate

extension TerminalTabController: @preconcurrency TerminalViewDelegate {
    public func sizeChanged(source: TerminalView, newCols: Int, newRows: Int) {
        if let proc = localProcess, proc.running, proc.childfd >= 0 {
            var size = getWindowSize()
            size.ws_col = UInt16(max(1, newCols))
            size.ws_row = UInt16(max(1, newRows))
            _ = ioctl(proc.childfd, TIOCSWINSZ, &size)
        }
        telnetTransport?.resize(cols: newCols, rows: newRows)
    }

    public func setTerminalTitle(source: TerminalView, title: String) {
        if session.protocolType == .localShell {
            let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                self.title = trimmed
            }
        }
    }

    public func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {
        if let path = cwdTracker.handleOSC7(directory) {
            handleDetectedCWD(path)
        }
    }

    public func send(source: TerminalView, data: ArraySlice<UInt8>) {
        // When session is disconnected or timed out, pressing `R` / `r` or `Enter` immediately reconnects!
        switch status {
        case .disconnected, .error:
            if data.count == 1, let key = data.first {
                if key == 0x72 || key == 0x52 || key == 0x0D || key == 0x0A { // 'r', 'R', CR, LF
                    reconnect()
                }
            }
            return
        case .connecting, .connected:
            break
        }

        // Freeze the intercepted line, including repeated Enter and pasted single letters.
        guard !inputLocked else { return }

        // Only notify focus change if this pane isn't already focused (avoids SwiftUI redraw on every single keystroke!)
        if workspaceTab?.focusedPaneId != id {
            workspaceTab?.focusPane(id)
        }

        // Check command intelligence & high-risk interception (only outside alternate screen)
        if !terminalView.getTerminal().isCurrentBufferAlternate {
            if data.count > 1, data.contains(13) || data.contains(10) {
                let text = String(decoding: data, as: UTF8.self)
                let targets = workspaceTab?.keyboardTargets(from: self) ?? [self]
                if intercept(text, command: text, route: .keyboard, targets: targets) { return }
            }

            // When inline ghost text is visible:
            // - Right Arrow (`\e[C` or `\eOC`) accepts the full inline ghost suggestion!
            // - Option+Right Arrow (`\ef` or `\e[1;3C`) accepts the next word/path segment!
            // - Escape (`\e`) dismisses the inline ghost suggestion cleanly!
            if let suffix = ghostSuffix, !suffix.isEmpty {
                let rawBytes = Array(data)
                let isRightArrow = (rawBytes == [0x1B, 0x5B, 0x43]) || (rawBytes == [0x1B, 0x4F, 0x43])
                let isOptionRight = (rawBytes == [0x1B, 0x66]) || (rawBytes == [0x1B, 0x5B, 0x31, 0x3B, 0x33, 0x43])
                let isEscape = (rawBytes == [0x1B])

                if isRightArrow {
                    acceptGhostSuffix()
                    return
                } else if isOptionRight {
                    acceptGhostNextWord()
                    return
                } else if isEscape {
                    dismissGhost()
                    return
                }
            }

            // Check if this keystroke is Enter (CR / LF)
            if data.count == 1, let single = data.first, (single == 0x0D || single == 0x0A) {
                let command = (liveCommand ?? currentInputLine).trimmingCharacters(in: .whitespacesAndNewlines)
                let targets = workspaceTab?.keyboardTargets(from: self) ?? [self]
                if intercept("\r", command: command, route: .keyboard, targets: targets) { return }
                rememberExecution(command)
                resetIntelligenceLine()
            } else {
                // Clear stale ghost immediately while waiting for PTY echo so cursor never flickers with wrong text
                dismissGhost()
            }
        }

        sendUserInput(data)
    }

    private func recordInput(_ data: Data) {
        guard let appState, appState.isRecordingMacro else { return }
        if isSensitivePrompt { appState.pauseMacroRecording() }
        appState.recordMacroBytesIfNeeded(data)
    }

    var isSensitivePrompt: Bool {
        let prompt = terminalView.liveCommandLineContext()?.lineBeforeCursor ?? ""
        return prompt.range(of: #"(?i)(password|passwd|passphrase|verification code|otp|pin|one.time code|密码|口令|验证码|动态码)[^:\n：]{0,80}[:：]\s*$"#,
                            options: .regularExpression) != nil
    }

    private func sendUserInput(_ data: ArraySlice<UInt8>) {
        recordInput(Data(data))
        if let candidate = cwdTracker.observeUserInput(data) {
            handleDetectedCWD(candidate)
        }

        writeBytesToTransport(data)
        workspaceTab?.broadcastUserInput(data, from: id)
    }

    public func scrolled(source: TerminalView, position: Double) {
        terminalView.refreshInlineGhostLayout()
    }

    public func requestOpenLink(source: TerminalView, link: String, params: [String: String]) {
        if let url = URL(string: link) {
            NSWorkspace.shared.open(url)
        }
    }

    public func bell(source: TerminalView) {
        if appState?.settings.bellAudible == true {
            NSSound.beep()
        }
    }

    public func clipboardCopy(source: TerminalView, content: Data) {
        if let str = String(data: content, encoding: .utf8) {
            let pb = NSPasteboard.general
            pb.clearContents()
            pb.setString(str, forType: .string)
            appState?.showToast("已通过 OSC-52 复制到剪贴板", style: .info)
        }
    }

    public func clipboardRead(source: TerminalView) -> Data? {
        nil
    }

    public func iTermContent(source: TerminalView, content: ArraySlice<UInt8>) {}

    public func rangeChanged(source: TerminalView, startY: Int, endY: Int) {}
}
