import Foundation
import MobaMacCore

private struct WorkspaceArchive: Codable {
    struct Pane: Codable {
        let id: UUID
        let sessionID: UUID
        let fallback: SessionConfig?
    }
    struct Tab: Codable {
        let id: UUID
        let layout: SplitNode
        let focus: UUID
        let zoom: UUID?
        let panes: [Pane]
    }
    let selected: UUID?
    let tabs: [Tab]
}

extension AppState {
    private var archivePath: URL { persistence.paths.baseDirectory.appendingPathComponent("workspace.json") }

    func saveWorkspace() {
        guard settings.restoreWorkspace else {
            try? FileManager.default.removeItem(at: archivePath)
            return
        }
        let known = Set(allSessions.map(\.id))
        let saved = tabs.map { tab in
            WorkspaceArchive.Tab(id: tab.id, layout: tab.layout, focus: tab.focusedPaneId,
                                 zoom: tab.zoomedPaneId, panes: tab.orderedPanes.map { pane in
                var config = pane.session
                // Named sessions are resolved against the current library. Ad hoc tabs have no credentials.
                config.ssh.startupCommand = ""
                config.localShell.startupCommand = ""
                config.notes = ""
                return WorkspaceArchive.Pane(id: pane.id, sessionID: config.id,
                                             fallback: known.contains(config.id) ? nil : config)
            })
        }
        do {
            try FileManager.default.createDirectory(at: persistence.paths.baseDirectory, withIntermediateDirectories: true)
            let archive = WorkspaceArchive(selected: selectedTabID, tabs: saved)
            try JSONEncoder().encode(archive).write(to: archivePath, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: archivePath.path)
        } catch {
            showToast("工作区保存失败，\(error.localizedDescription)", style: .error)
        }
    }

    func restoreLastWorkspace() {
        guard settings.restoreWorkspace, tabs.isEmpty,
              let data = try? Data(contentsOf: archivePath),
              let archive = try? JSONDecoder().decode(WorkspaceArchive.self, from: data) else { return }
        let sessions = allSessions
        for item in archive.tabs {
            var layout: SplitNode? = item.layout
            var panes: [UUID: TerminalTabController] = [:]
            for entry in item.panes where item.layout.contains(paneId: entry.id) {
                guard let session = sessions.first(where: { $0.id == entry.sessionID }) ?? entry.fallback,
                      session.protocolType != .rdp else {
                    layout = layout?.removing(paneId: entry.id)
                    continue
                }
                let pane = TerminalTabController(session: session, appState: self, id: entry.id)
                pane.status = .disconnected(nil)
                panes[pane.id] = pane
            }
            guard let layout, let first = layout.allPaneIDs.first, let root = panes[first],
                  layout.paneCount == panes.count, Set(layout.allPaneIDs) == Set(panes.keys) else { continue }
            let tab = WorkspaceTab(rootPane: root, appState: self)
            tab.layout = layout
            tab.panes = panes
            for pane in panes.values { pane.workspaceTab = tab }
            tab.focusedPaneId = panes[item.focus] != nil ? item.focus : first
            if item.zoom == tab.focusedPaneId { tab.zoomedPaneId = item.zoom }
            tab.multiExecTargetIds = []
            tabs.append(tab)
            if item.id == archive.selected { selectedTabID = tab.id }
        }
        if !tabs.isEmpty { showToast("已恢复 \(tabs.count) 个标签页，选择窗格后按 R 连接", style: .info) }
    }
}
