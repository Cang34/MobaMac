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
