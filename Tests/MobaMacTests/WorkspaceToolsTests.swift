import AppKit
import Testing
@testable import MobaMacCore
@testable import MobaMac

@MainActor
@Suite("Workspace and terminal tools")
final class WorkspaceToolsTests {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let app: AppState
    let pane: TerminalTabController
    let tab: WorkspaceTab

    init() {
        _ = NSApplication.shared
        app = AppState(persistence: .init(paths: .init(baseDirectory: folder)), credentialStore: InMemoryCredentialStore())
        var session = SessionConfig.makeLocalShell(name: "test")
        session.localShell.startupCommand = "echo not-persisted"
        pane = TerminalTabController(session: session, appState: app)
        tab = WorkspaceTab(rootPane: pane, appState: app)
        app.tabs = [tab]
        app.selectedTabID = tab.id
        pane.status = .connected
        pane.terminalView.feed(text: "$ ")
    }

    deinit { try? FileManager.default.removeItem(at: folder) }

    @Test("Terminal output older than 500 rows remains scrollable and searchable")
    func scrollback() {
        let view = pane.terminalView
        let terminal = view.getTerminal()
        #expect(terminal.options.scrollback == 10_000)
        view.feed(text: "first-output-marker\r\n" + String(repeating: "log entry\r\n", count: 2_500))
        view.scroll(toPosition: 0)
        #expect(terminal.getLine(row: 0)?.translateToString(trimRight: true).contains("first-output-marker") == true)
        #expect(view.findNext("first-output-marker", scrollToResult: false))

        app.settings.scrollbackLines = 50_000
        #expect(terminal.options.scrollback == 50_000)
        #expect(terminal.bufferLine(atRow: 0)?.translateToString(trimRight: true).contains("first-output-marker") == true)
        #expect(app.persistence.loadSettings().scrollbackLines == 50_000)
        view.scroll(toPosition: 1)
        view.feed(text: "live-prompt")
        app.settings.scrollbackLines = 1_000
        #expect(terminal.getTopVisibleRow() == 1_000)
        #expect(!view.findNext("first-output-marker", scrollToResult: false))
        #expect(view.findNext("live-prompt", scrollToResult: false))
    }

    @Test("Scrollback settings apply to background tabs, new splits and the normal screen only")
    func scrollbackAcrossPanes() {
        let other = TerminalTabController(session: .makeLocalShell(), appState: app)
        app.tabs.append(WorkspaceTab(rootPane: other, appState: app))
        pane.terminalView.feed(text: "\u{1B}[?1049h")
        app.settings.scrollbackLines = 20_000
        #expect(other.terminalView.getTerminal().options.scrollback == 20_000)
        #expect(pane.terminalView.getTerminal().isCurrentBufferAlternate)
        pane.terminalView.feed(text: String(repeating: "fullscreen\r\n", count: 100))
        #expect(!pane.terminalView.canScroll)
        pane.terminalView.feed(text: "\u{1B}[?1049l")
        #expect(pane.terminalView.getTerminal().options.scrollback == 20_000)
        let split = TerminalTabController(session: .makeLocalShell(), appState: app)
        #expect(split.terminalView.getTerminal().options.scrollback == 20_000)
    }

    @Test("Restore preserves split position, selected tab and focus without reconnect or broadcast")
    func restore() throws {
        let other = TerminalTabController(session: .makeLocalShell(), appState: app)
        tab.panes[other.id] = other
        tab.layout = tab.layout.splitting(paneId: pane.id, axis: .horizontal, newPaneId: other.id, ratio: 0.63)
        tab.focusedPaneId = other.id
        tab.zoomedPaneId = other.id
        tab.isMultiExecEnabled = true
        app.saveWorkspace()
        let archive = folder.appendingPathComponent("workspace.json")
        #expect(try !String(contentsOf: archive, encoding: .utf8).contains("not-persisted"))
        let restored = AppState(persistence: app.persistence, credentialStore: InMemoryCredentialStore())
        restored.restoreLastWorkspace()
        let active = try #require(restored.activeWorkspaceTab)
        #expect(active.layout == tab.layout && active.focusedPaneId == other.id)
        #expect(active.zoomedPaneId == other.id && active.panes.count == 2)
        #expect(!active.isMultiExecEnabled && active.multiExecTargetIds.isEmpty)
        #expect(active.orderedPanes.allSatisfy { $0.status == .disconnected(nil) })
        app.settings.restoreWorkspace = false
        #expect(!FileManager.default.fileExists(atPath: archive.path))
    }

    @Test("Paste review binds the target, normalizes line endings and still requests risk approval")
    func paste() throws {
        pane.reviewPaste("echo first\r\necho second\r")
        let old = try #require(app.pasteReview)
        #expect(old.text == "echo first\necho second\n")
        #expect(old.destinations.count == 1)
        tab.toggleMultiExec()
        old.send()
        #expect(pane.lastExecutedCommand.isEmpty)
        pane.reviewPaste("echo ok\necho 'DROP TABLE example'\n")
        let risky = try #require(app.pasteReview)
        risky.send()
        #expect(pane.pendingHighRisk != nil && pane.lastExecutedCommand.isEmpty)
        pane.resolvePendingHighRisk(execute: false)
        #expect(pane.pendingHighRisk == nil && pane.lastExecutedCommand.isEmpty)
        app.pasteReview = nil
        pane.reviewPaste("echo hello\n\u{1B}[2J")
        #expect(app.pasteReview == nil)
    }

    @Test("Ctrl+R searches hosts, with literal wildcard characters and no auto-execute")
    func history() {
        let store = app.commandHistoryStore
        store.record(command: "echo 70%", hostKey: "local")
        store.record(command: "echo 50%", hostKey: "host-b")
        #expect(store.search("ECHO", hostKey: nil).count == 2)
        #expect(store.search("%", hostKey: "local").map(\.command) == ["echo 70%"])
        let window = WorkspaceTestWindow(contentRect: pane.terminalView.frame, styleMask: .borderless,
                                         backing: .buffered, defer: false)
        window.contentView = pane.terminalView
        window.makeFirstResponder(pane.terminalView)
        let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .control, timestamp: 1,
                                     windowNumber: window.windowNumber, context: nil, characters: "\u{12}",
                                     charactersIgnoringModifiers: "r", isARepeat: false, keyCode: 15)!
        #expect(pane.handleHistoryShortcut(event))
        #expect(app.historyPane === pane)
        #expect(pane.lastExecutedCommand.isEmpty)
        app.historyPane = nil
        window.makeFirstResponder(nil)
        #expect(!pane.handleHistoryShortcut(event))
        window.makeFirstResponder(pane.terminalView)
        app.settings.historyShortcut = false
        #expect(!pane.handleHistoryShortcut(event))
        #expect(app.historyPane == nil)
    }

    private final class WorkspaceTestWindow: NSWindow {
        override var isKeyWindow: Bool { true }
    }

    @Test("Daily logs are opt-in and omit sensitive command contents")
    func log() throws {
        let store = app.operationLog
        pane.sendTextDirect("echo not-logged\r")
        store.flush()
        #expect(!FileManager.default.fileExists(atPath: store.directory.path))
        app.settings.operationLogs = true
        pane.sendTextDirect("echo logged\r")
        pane.sendTextDirect("echo token=synthetic-only\r")
        store.flush()
        let host = store.directory.appendingPathComponent("local")
        let log = try #require(try FileManager.default.contentsOfDirectory(at: host, includingPropertiesForKeys: nil).first)
        let content = try String(contentsOf: log, encoding: .utf8)
        #expect(content.contains("echo logged") && !content.contains("not-logged") && !content.contains("synthetic-only"))
        #expect(try FileManager.default.attributesOfItem(atPath: log.path)[.posixPermissions] as? Int == 0o600)
    }
}

@Suite("Release validation")
struct ReleaseCheckTests {
    @Test("Only an expected stable DMG with a matching SHA-256 can be installed")
    func verifyRelease() throws {
        let sample = """
        {"tag_name":"v1.1.0","draft":false,"prerelease":false,"assets":[{"name":"MobaMac-1.1.0.dmg","size":3,
         "digest":"sha256:ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad",
         "browser_download_url":"https://github.com/Cang34/MobaMac/releases/download/v1.1.0/MobaMac-1.1.0.dmg"}]}
        """
        let release = try AppRelease.parse(Data(sample.utf8))
        #expect(AppRelease.newer(release.version, than: "1.0.99"))
        #expect(!AppRelease.newer("1.1.0", than: "1.1.0"))
        #expect(!AppRelease.newer("1.1.1-beta", than: "1.1.0"))
        #expect(throws: AppRelease.Failure.self) {
            try AppRelease.parse(Data(sample.replacingOccurrences(of: "github.com", with: "example.org").utf8))
        }
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        try Data("abc".utf8).write(to: file)
        try release.verify(file)
        try Data("abc!".utf8).write(to: file)
        #expect(throws: AppRelease.Failure.self) { try release.verify(file) }
        try Data("abd".utf8).write(to: file)
        #expect(throws: AppRelease.Failure.self) { try release.verify(file) }
    }
}
