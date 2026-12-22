import AppKit
import Testing
import MobaMacCore
@testable import MobaMac

@MainActor
@Suite("High-risk terminal confirmation")
final class HighRiskConfirmationTests {
    // Exercise the real terminal and controller without opening a shell or a visible window.
    private final class TestWindow: NSWindow {
        override var isKeyWindow: Bool { true }
    }

    private let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private let app: AppState
    private let pane: TerminalTabController
    private let window: NSWindow
    private let command = "echo 'DROP TABLE example'"

    init() {
        _ = NSApplication.shared
        app = AppState(persistence: SessionPersistence(paths: AppPaths(baseDirectory: directory)),
                       credentialStore: InMemoryCredentialStore())
        pane = TerminalTabController(session: .makeLocalShell(), appState: app)
        pane.status = .connected
        let tab = WorkspaceTab(rootPane: pane, appState: app)
        app.tabs = [tab]
        app.selectedTabID = tab.id
        window = TestWindow(contentRect: pane.terminalView.frame, styleMask: .borderless,
                            backing: .buffered, defer: false)
        window.contentView = pane.terminalView
        window.makeFirstResponder(pane.terminalView)
        pane.terminalView.feed(text: "$ " + command)
        app.isRecordingMacro = true
        pane.terminalView.send(txt: "\r")
    }

    deinit {
        try? FileManager.default.removeItem(at: directory)
    }

    private func press(_ key: String, _ flags: NSEvent.ModifierFlags = [], repeatKey: Bool = false) throws -> Bool {
        let event = try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0,
            windowNumber: window.windowNumber, context: nil, characters: key,
            charactersIgnoringModifiers: key, isARepeat: repeatKey, keyCode: 0
        ))
        return pane.handleHighRiskKeyDown(event)
    }

    @Test("Only an explicit Y confirms, once", arguments: ["y", "Y"])
    func confirm(key: String) throws {
        #expect(pane.pendingHighRisk?.command == command)
        #expect(app.recordedMacroEventsCount == 0)
        #expect(try press(key, key == "Y" ? .shift : []))
        #expect(pane.pendingHighRisk == nil)
        #expect(pane.lastExecutedCommand == command)
        #expect(try !press(key))
        app.stopMacroRecording(saveAs: "confirm")
        #expect(app.productivity.macros.first?.events.map(\.bytes) == [Data([0x0D])])
    }

    @Test("N, Escape and Ctrl+C discard the line without executing it", arguments: ["n", "N", "\u{1B}", "c"])
    func cancel(key: String) throws {
        #expect(try press(key, key == "c" ? .control : []))
        #expect(pane.pendingHighRisk == nil)
        #expect(pane.lastExecutedCommand.isEmpty)
        app.stopMacroRecording(saveAs: "cancel")
        #expect(app.productivity.macros.first?.events.map(\.bytes) == [Data([0x03])])
    }

    @Test("Pastes, repeated keys, inactive panes and direct input cannot approve a command")
    func ignoreOtherInput() throws {
        for text in ["y", "Y", "yes\r", "\r", "\n"] { pane.terminalView.send(txt: text) }
        pane.sendTextDirect("echo test\r")
        #expect(try press("\r"))
        #expect(try press("y", repeatKey: true))
        #expect(try press("y", .option))
        #expect(try press("y", .control))
        #expect(try !press("y", .command))
        window.makeFirstResponder(nil)
        #expect(try !press("y"))
        window.makeFirstResponder(pane.terminalView)
        app.selectedTabID = nil
        #expect(try !press("y"))
        #expect(pane.pendingHighRisk?.command == command)
        #expect(pane.lastExecutedCommand.isEmpty)
        #expect(app.recordedMacroEventsCount == 0)
        pane.status = .disconnected(0)
        #expect(pane.pendingHighRisk == nil)
    }

    @Test("A cancelled prompt releases ordinary terminal input and ignores a stale click")
    func resumeTyping() throws {
        pane.resolvePendingHighRisk(execute: false)
        pane.resolvePendingHighRisk(execute: true)
        #expect(try !press("y"))
        pane.terminalView.send(txt: "y")
        #expect(pane.lastExecutedCommand.isEmpty)
        app.stopMacroRecording(saveAs: "typing")
        #expect(app.productivity.macros.first?.events.map(\.bytes) == [Data([0x03]), Data("y".utf8)])
    }
}

extension HighRiskConfirmationTests {
    private func addPane(_ environment: EnvironmentTag = .staging) -> TerminalTabController {
        var config = SessionConfig.makeLocalShell()
        config.environmentTag = environment
        let other = TerminalTabController(session: config, appState: app)
        other.status = .connected
        let tab = app.activeWorkspaceTab!
        tab.layout = tab.layout.splitting(paneId: tab.layout.allPaneIDs.last!, axis: .horizontal, newPaneId: other.id)
        tab.panes[other.id] = other
        other.workspaceTab = tab
        return other
    }

    @Test("A fifth pane cannot be lost by applying the grid or left in a production broadcast")
    func safeGrid() {
        let tab = app.activeWorkspaceTab!
        for _ in 0..<3 { _ = addPane() }
        tab.applyFourPanePreset()
        #expect(tab.layout.paneCount == 4)
        let fifth = addPane(.production)
        tab.focusedPaneId = fifth.id
        tab.toggleMultiExec()
        tab.selectAllForMultiExec()
        tab.applyFourPanePreset()
        #expect(tab.layout.paneCount == 5 && tab.layout.contains(paneId: tab.focusedPaneId))
        tab.layout = tab.layout.removing(paneId: fifth.id)!
        #expect(!tab.broadcastTargets.contains { $0.id == fifth.id })
        tab.excludeProductionFromMultiExec()
        #expect(!tab.multiExecTargetIds.contains(fifth.id))
    }

    @Test("Changing recipients or prompt contents invalidates an outstanding approval")
    func staleApproval() {
        let tab = app.activeWorkspaceTab!
        let other = addPane()
        tab.toggleMultiExec()
        tab.toggleMultiExecParticipation(paneId: other.id)
        pane.resolvePendingHighRisk(execute: true)
        #expect(app.recordedMacroEventsCount == 0)
        pane.terminalView.send(txt: "\r")
        #expect(pane.pendingHighRisk != nil)
        other.terminalView.feed(text: "$ echo different")
        pane.resolvePendingHighRisk(execute: true)
        #expect(app.recordedMacroEventsCount == 0)
        #expect(pane.lastExecutedCommand.isEmpty && other.lastExecutedCommand.isEmpty)
    }

    @Test("Shortcut and macro submissions evaluate production recipients before sending")
    func scheduledInput() {
        pane.resolvePendingHighRisk(execute: false)
        pane.terminalView.feed(text: "\r\n$ ")
        let tab = app.activeWorkspaceTab!
        let other = addPane(.production)
        app.settings.highRiskGuardForProductionOnly = true
        tab.toggleMultiExec()
        tab.selectAllForMultiExec()
        app.triggerSnippet(CommandSnippet(name: "test", command: command), broadcastToMultiExec: true)
        #expect(pane.pendingHighRisk != nil)
        #expect(other.lastExecutedCommand.isEmpty)
        other.status = .disconnected(0)
        #expect(pane.pendingHighRisk == nil)
        other.status = .connected
        #expect(!tab.sendCommand("\r", execute: false, broadcastToMultiExec: true, pendingLine: command))
        pane.resolvePendingHighRisk(execute: false)
        #expect(other.lastExecutedCommand.isEmpty)
    }

    @Test("Recording pauses before the first character of terminal authentication")
    func sensitiveRecording() {
        pane.resolvePendingHighRisk(execute: false)
        pane.terminalView.feed(text: "\r\nPassword: ")
        app.startMacroRecording()
        pane.terminalView.send(txt: "mock-only")
        #expect(app.isRecordingPaused && app.recordedMacroEventsCount == 0)
        app.stopMacroRecording(saveAs: "sensitive")
        #expect(app.productivity.macros.isEmpty)
    }

    @Test("Changing focused pane cancels macro playback")
    func replayFocus() async throws {
        pane.resolvePendingHighRisk(execute: false)
        app.stopMacroRecording(saveAs: nil)
        let other = addPane()
        app.replayMacro(RecordedMacro(name: "sample", events: [
            .init(bytes: Data("echo test\r".utf8), delayMilliseconds: 50)
        ]))
        await Task.yield()
        app.activeWorkspaceTab?.focusedPaneId = other.id
        try await Task.sleep(for: .milliseconds(80))
        #expect(!app.isReplayingMacro)
        #expect(other.lastExecutedCommand.isEmpty)
    }
}
