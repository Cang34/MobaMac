import Foundation
import MobaMacCore

/// A single tab in the top tab bar that can host a recursive tree of split terminal/VNC panes
/// and coordinate MultiExec synchronized keyboard broadcasting across selected panes.
@MainActor
public final class WorkspaceTab: ObservableObject, Identifiable {
    public let id: UUID
    @Published public var layout: SplitNode
    @Published public var panes: [UUID: TerminalTabController]
    @Published public var focusedPaneId: UUID {
        didSet { if focusedPaneId != oldValue { appState?.stopMacroReplay() } }
    }
    @Published public var zoomedPaneId: UUID? = nil {
        didSet { if zoomedPaneId != oldValue { routingChanged() } }
    }

    // MultiExec Broadcast State
    @Published public var isMultiExecEnabled: Bool = false {
        didSet { if oldValue != isMultiExecEnabled { routingChanged() } }
    }
    @Published public var multiExecTargetIds: Set<UUID> = [] {
        didSet { if oldValue != multiExecTargetIds { routingChanged() } }
    }
    private(set) var routingRevision = 0

    private func routingChanged() {
        routingRevision &+= 1
        appState?.stopMacroReplay()
    }

    var canApplyFourPanePreset: Bool { panes.count <= 4 }

    var broadcastTargets: [TerminalTabController] {
        guard isMultiExecEnabled else { return [] }
        return orderedPanes.filter {
            multiExecTargetIds.contains($0.id) && $0.session.protocolType.usesTerminalView &&
            (zoomedPaneId == nil || zoomedPaneId == $0.id) && $0.acceptsInput
        }
    }

    func keyboardTargets(from sender: TerminalTabController) -> [TerminalTabController] {
        guard isMultiExecEnabled, multiExecTargetIds.contains(sender.id) else { return [sender] }
        let targets = broadcastTargets
        return targets.contains(where: { $0 === sender }) ? targets : []
    }

    private weak var appState: AppState?

    public init(rootPane: TerminalTabController, appState: AppState) {
        self.id = UUID()
        self.layout = .pane(rootPane.id)
        self.panes = [rootPane.id: rootPane]
        self.focusedPaneId = rootPane.id
        self.multiExecTargetIds = rootPane.session.environmentTag.isHighRisk ? [] : [rootPane.id]
        self.appState = appState
        rootPane.workspaceTab = self
    }

    public var focusedPane: TerminalTabController? {
        panes[focusedPaneId] ?? orderedPanes.first
    }

    public var orderedPanes: [TerminalTabController] {
        layout.allPaneIDs.compactMap { panes[$0] }
    }

    public var title: String {
        if panes.count > 1 {
            let primary = focusedPane?.title ?? orderedPanes.first?.title ?? "工作区"
            return "\(primary) (\(panes.count))"
        }
        return focusedPane?.title ?? orderedPanes.first?.title ?? "终端"
    }

    public var primaryEnvironmentTag: EnvironmentTag {
        if orderedPanes.contains(where: { $0.session.environmentTag == .production }) {
            return .production
        }
        return focusedPane?.session.environmentTag ?? .none
    }

    public var primaryStatus: TerminalConnectionStatus {
        focusedPane?.status ?? .connected
    }

    public func focusPane(_ paneId: UUID) {
        guard let pane = panes[paneId] else { return }
        let changed = (focusedPaneId != paneId) || (zoomedPaneId != nil && zoomedPaneId != paneId)
        focusedPaneId = paneId
        if let zoomed = zoomedPaneId, zoomed != paneId {
            zoomedPaneId = paneId
        }
        pane.focusTerminal(forceOverTextInput: true)
        if changed {
            appState?.objectWillChange.send()
        }
    }

    public func toggleZoomFocused() {
        if zoomedPaneId != nil {
            zoomedPaneId = nil
        } else if panes.count > 1 {
            zoomedPaneId = focusedPaneId
        }
        focusedPane?.focusTerminal(forceOverTextInput: true)
    }

    public func splitFocused(axis: SplitAxis, session customSession: SessionConfig? = nil) {
        guard let appState else { return }
        let targetSession: SessionConfig
        if let customSession {
            targetSession = customSession
        } else if let current = focusedPane?.session, current.protocolType.usesTerminalView {
            targetSession = current
        } else {
            targetSession = SessionConfig.makeLocalShell(name: "本地终端")
        }

        let newPane = TerminalTabController(session: targetSession, appState: appState)
        newPane.workspaceTab = self
        panes[newPane.id] = newPane
        layout = layout.splitting(paneId: focusedPaneId, axis: axis, newPaneId: newPane.id)
        if !targetSession.environmentTag.isHighRisk {
            multiExecTargetIds.insert(newPane.id)
        }
        zoomedPaneId = nil
        focusedPaneId = newPane.id
        newPane.start()
        appState.objectWillChange.send()
        appState.focusActiveTerminal(forceOverTextInput: true)
    }

    public func applyFourPanePreset() {
        guard canApplyFourPanePreset, let appState, let current = focusedPane else { return }
        let templateSession = current.session.protocolType.usesTerminalView
            ? current.session
            : SessionConfig.makeLocalShell(name: "本地终端")

        // Ensure we have 4 panes
        var ids = layout.allPaneIDs
        while ids.count < 4 {
            let p = TerminalTabController(session: templateSession, appState: appState)
            p.workspaceTab = self
            panes[p.id] = p
            if !templateSession.environmentTag.isHighRisk {
                multiExecTargetIds.insert(p.id)
            }
            p.start()
            ids.append(p.id)
        }
        layout = SplitNode.makeFourPaneGrid(
            topLeft: ids[0],
            topRight: ids[1],
            bottomLeft: ids[2],
            bottomRight: ids[3]
        )
        zoomedPaneId = nil
        appState.objectWillChange.send()
        appState.focusActiveTerminal(forceOverTextInput: true)
    }

    public func updateSplitRatio(splitId: UUID, ratio: Double) {
        layout = layout.updatingRatio(splitId: splitId, ratio: ratio)
    }

    /// Closes one pane. Returns `true` if no panes remain and the enclosing tab should be removed.
    @discardableResult
    public func closePane(_ paneId: UUID) -> Bool {
        guard let pane = panes.removeValue(forKey: paneId) else {
            return panes.isEmpty
        }
        pane.close()
        multiExecTargetIds.remove(paneId)
        if zoomedPaneId == paneId {
            zoomedPaneId = nil
        }

        guard let nextLayout = layout.removing(paneId: paneId) else {
            return true
        }
        layout = nextLayout
        if focusedPaneId == paneId {
            focusedPaneId = nextLayout.allPaneIDs.first ?? UUID()
        }
        if panes.count <= 1 {
            isMultiExecEnabled = false
            zoomedPaneId = nil
        }
        appState?.objectWillChange.send()
        appState?.focusActiveTerminal(forceOverTextInput: true)
        return false
    }

    public func closeAllPanes() {
        for pane in panes.values {
            pane.close()
        }
        panes.removeAll()
        multiExecTargetIds.removeAll()
        isMultiExecEnabled = false
        zoomedPaneId = nil
    }

    // MARK: - MultiExec Sync Broadcasting

    public func toggleMultiExec() {
        if !isMultiExecEnabled {
            // Safeguard: default to checking non-production panes when first turning on
            if multiExecTargetIds.isEmpty {
                let safe = orderedPanes.filter { !$0.session.environmentTag.isHighRisk }.map(\.id)
                multiExecTargetIds = Set(safe)
            }
            isMultiExecEnabled = true
        } else {
            isMultiExecEnabled = false
        }
        focusedPane?.focusTerminal(forceOverTextInput: true)
    }

    public func toggleMultiExecParticipation(paneId: UUID) {
        if multiExecTargetIds.contains(paneId) {
            multiExecTargetIds.remove(paneId)
        } else {
            multiExecTargetIds.insert(paneId)
        }
    }

    public func selectAllForMultiExec() {
        multiExecTargetIds = Set(orderedPanes.filter { $0.session.protocolType.usesTerminalView }.map(\.id))
    }

    public func excludeProductionFromMultiExec() {
        multiExecTargetIds = Set(orderedPanes.filter {
            !$0.session.environmentTag.isHighRisk && multiExecTargetIds.contains($0.id)
        }.map(\.id))
    }

    public func broadcastUserInput(_ data: ArraySlice<UInt8>, from sourcePaneId: UUID) {
        guard isMultiExecEnabled, multiExecTargetIds.contains(sourcePaneId) else { return }
        let targets = broadcastTargets
        guard targets.contains(where: { $0.id == sourcePaneId }) else { return }
        for pane in targets where pane.id != sourcePaneId {
            pane.receiveBroadcastBytes(data)
        }
    }

    @discardableResult
    public func sendCommand(_ command: String, execute: Bool, broadcastToMultiExec: Bool,
                            pendingLine: String = "") -> Bool {
        guard let source = focusedPane else { return false }
        guard !broadcastToMultiExec || isMultiExecEnabled else {
            appState?.showToast("广播已关闭，命令未发送", style: .warning)
            return false
        }
        let broadcast = broadcastToMultiExec
        let targets = broadcast ? broadcastTargets : [source]
        guard !targets.isEmpty else {
            appState?.showToast("没有已勾选的可用终端", style: .warning)
            return false
        }
        return source.submitText(execute ? command + "\r" : command, targets: targets,
                                 broadcast: broadcast, pendingLine: pendingLine)
    }

    public func applySettings(_ settings: AppSettings, isSystemDark: Bool, highlightRules: [SyntaxHighlightRule]) {
        for pane in panes.values {
            pane.applySettings(settings, isSystemDark: isSystemDark, highlightRules: highlightRules)
        }
    }
}
