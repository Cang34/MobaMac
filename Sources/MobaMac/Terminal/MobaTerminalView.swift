import AppKit
import CoreText
import MetalKit
import SwiftUI
import SwiftTerm
import MobaMacCore

/// Click-through inline ghost-text layer drawn pixel-aligned at the exact terminal cursor cell.
@MainActor
private final class GhostTextOverlayView: NSView {
    var ghostText: String = ""
    var terminalFont: NSFont = NSFont.monospacedSystemFont(ofSize: 13, weight: .regular)
    var foregroundColor: NSColor = .white
    var backgroundColor: NSColor = .black
    var cellWidth: CGFloat = 8
    var isTerminalFocused: Bool = true

    override var isOpaque: Bool { false }

    override func hitTest(_ point: NSPoint) -> NSView? {
        // Always click-through so mouse selection, clicks, and scrolling are completely unaffected
        nil
    }

    override func draw(_ dirtyRect: NSRect) {
        guard !ghostText.isEmpty, let ctx = NSGraphicsContext.current?.cgContext else { return }

        let ctFont = terminalFont as CTFont
        let glyphW = terminalFont.glyph(withName: "W")
        let naturalAdvance = terminalFont.advancement(forGlyph: glyphW).width
        let kern = max(0, cellWidth - naturalAdvance)
        let baselineFromBottom = ceil(CTFontGetDescent(ctFont) + CTFontGetLeading(ctFont))

        let mutedColor = foregroundColor.withAlphaComponent(0.38)
        let attr = NSMutableAttributedString(
            string: ghostText,
            attributes: [
                .font: terminalFont,
                .foregroundColor: mutedColor,
                .kern: kern
            ]
        )

        // When the terminal is focused and has a solid block cursor covering cell 0,
        // tint the first ghost character against the cursor fill so it remains legible.
        if isTerminalFocused && attr.length > 0 {
            let firstRange = (ghostText as NSString).rangeOfComposedCharacterSequence(at: 0)
            attr.addAttribute(
                .foregroundColor,
                value: backgroundColor.withAlphaComponent(0.75),
                range: firstRange
            )
        }

        ctx.saveGState()
        ctx.textMatrix = .identity
        ctx.textPosition = CGPoint(x: 0, y: baselineFromBottom)
        let line = CTLineCreateWithAttributedString(attr)
        CTLineDraw(line, ctx)
        ctx.restoreGState()
    }
}

@MainActor
public final class MobaTerminalView: TerminalView {
    public var copyOnSelectEnabled: Bool = false
    public var rightClickPasteEnabled: Bool = true
    public var onRequestReconnect: (() -> Void)?
    public var onRequestClear: (() -> Void)?
    public var onCopyToast: ((String) -> Void)?
    public var onAskAIExplainSelection: ((String) -> Void)?
    public var onMouseDownFocus: (() -> Void)?
    var onReviewPaste: ((String) -> Void)?

    public override func paste(_ sender: Any) {
        if let text = NSPasteboard.general.string(forType: .string),
           text.contains(where: \.isNewline), let onReviewPaste {
            onReviewPaste(text)
            return
        }
        super.paste(sender)
    }

    // Inline Fish-style ghost text callbacks
    public var onAcceptGhostFull: (() -> Void)?
    public var onAcceptGhostWord: (() -> Void)?
    public var onDismissGhost: (() -> Void)?

    private let ghostOverlay = GhostTextOverlayView(frame: .zero)
    private var currentGhostSuffix: String = ""
    private var cachedBackgroundColor: NSColor = .black
    private var cachedForegroundColor: NSColor = .white

    private var hasAttemptedMetalEnable = false
    private var pendingFocusWorkItem: DispatchWorkItem?
    private var pendingFocusVerifyWorkItem: DispatchWorkItem?

    public override init(frame: CGRect) {
        super.init(frame: frame)
        self.wantsLayer = true
        self.scrollerStyle = .overlay
        self.allowMouseReporting = true

        ghostOverlay.wantsLayer = true
        ghostOverlay.layer?.zPosition = 50
        ghostOverlay.isHidden = true
        addSubview(ghostOverlay)
    }

    public override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil && !hasAttemptedMetalEnable {
            hasAttemptedMetalEnable = true
            // Enable Apple Silicon Metal GPU renderer once attached to an NSWindow
            // so CAMetalLayer binds directly without an extra tear-down/rebind cycle.
            try? self.setUseMetal(true)
            if isUsingMetalRenderer {
                self.layer?.backgroundColor = NSColor.clear.cgColor
            }
        }
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    public func applyPalette(_ palette: TerminalColorPalette) {
        let bg = palette.background.nsColor
        let fg = palette.foreground.nsColor
        self.cachedBackgroundColor = bg
        self.cachedForegroundColor = fg
        self.nativeBackgroundColor = bg
        self.nativeForegroundColor = fg
        self.caretColor = palette.cursor.nsColor
        self.selectedTextBackgroundColor = palette.selection.nsColor
        if palette.ansi.count == 16 {
            self.installColors(palette.ansi.map(\.swiftTermColor))
        }
        if !isUsingMetalRenderer {
            self.layer?.backgroundColor = bg.cgColor
        } else {
            self.layer?.backgroundColor = NSColor.clear.cgColor
        }
        ghostOverlay.foregroundColor = fg
        ghostOverlay.backgroundColor = bg
        ghostOverlay.needsDisplay = true
        self.needsDisplay = true
    }

    public func applyFont(family: String, size: CGFloat) {
        let resolved = Formatters.resolveTerminalFont(family: family, size: Double(size))
        // Reassigning the same font resets the terminal and clears the current selection.
        if self.font != resolved { self.font = resolved }
        ghostOverlay.terminalFont = resolved
        refreshInlineGhostLayout()
    }

    public func openFindBar() {
        let item = NSMenuItem()
        item.tag = Int(NSFindPanelAction.showFindPanel.rawValue)
        performFindPanelAction(item)
    }

    // MARK: - True Inline Ghost Text Rendering

    public func setInlineGhostText(_ suffix: String?) {
        let next = suffix ?? ""
        if next == currentGhostSuffix {
            if next.isEmpty && ghostOverlay.isHidden { return }
            if !next.isEmpty && !ghostOverlay.isHidden { return }
        }
        currentGhostSuffix = next
        if next.isEmpty {
            ghostOverlay.ghostText = ""
            ghostOverlay.isHidden = true
            return
        }
        refreshInlineGhostLayout()
    }

    public func refreshInlineGhostLayout() {
        guard !currentGhostSuffix.isEmpty else {
            if !ghostOverlay.isHidden {
                ghostOverlay.isHidden = true
            }
            return
        }

        guard let win = self.window,
              !getTerminal().isCurrentBufferAlternate else {
            ghostOverlay.isHidden = true
            return
        }

        // Query SwiftTerm's exact live cursor rect (works in both CoreGraphics and Metal modes via caretFrame)
        let localCaretRect = self.caretFrame
        guard localCaretRect.width > 0.5, localCaretRect.height > 0.5 else {
            ghostOverlay.isHidden = true
            return
        }

        // Ensure cursor is visible within the terminal viewport
        guard localCaretRect.minX >= 0,
              localCaretRect.minY >= -2,
              localCaretRect.maxY <= bounds.height + 2 else {
            ghostOverlay.isHidden = true
            return
        }

        let cellW = localCaretRect.width
        let availableWidth = max(0, bounds.width - localCaretRect.minX - 10)
        let maxChars = Int(floor(availableWidth / max(1, cellW)))
        guard maxChars >= 1 else {
            ghostOverlay.isHidden = true
            return
        }

        let displaySuffix: String
        if currentGhostSuffix.count > maxChars {
            displaySuffix = String(currentGhostSuffix.prefix(maxChars))
        } else {
            displaySuffix = currentGhostSuffix
        }

        // Never call removeFromSuperview/addSubview during layout() — keep ghost overlay on top via layer zPosition!
        if ghostOverlay.superview !== self {
            ghostOverlay.wantsLayer = true
            ghostOverlay.layer?.zPosition = 50
            addSubview(ghostOverlay)
        } else {
            ghostOverlay.wantsLayer = true
            ghostOverlay.layer?.zPosition = 50
        }

        ghostOverlay.terminalFont = self.font
        ghostOverlay.foregroundColor = cachedForegroundColor
        ghostOverlay.backgroundColor = cachedBackgroundColor
        ghostOverlay.cellWidth = cellW
        ghostOverlay.isTerminalFocused = (win.firstResponder === self)
        ghostOverlay.ghostText = displaySuffix
        let targetFrame = NSRect(
            x: localCaretRect.minX,
            y: localCaretRect.minY,
            width: availableWidth,
            height: localCaretRect.height
        )
        if ghostOverlay.frame != targetFrame {
            ghostOverlay.frame = targetFrame
        }
        ghostOverlay.isHidden = false
        ghostOverlay.needsDisplay = true
    }

    /// Reads the live active screen line right out of SwiftTerm's terminal buffer.
    public func liveCommandLineContext() -> (lineBeforeCursor: String, hasTextAfterCursor: Bool, isAlternateScreen: Bool, trailing: String)? {
        let term = getTerminal()
        if term.isCurrentBufferAlternate {
            return ("", false, true, "")
        }
        let cursor = term.getCursorLocation()
        guard let line = term.getLine(row: cursor.y) else { return nil }
        let before = line.translateToString(trimRight: false, startCol: 0, endCol: cursor.x)
        let after = line.translateToString(trimRight: true, startCol: cursor.x, endCol: term.cols)
        let hasAfter = !after.trimmingCharacters(in: .whitespaces).isEmpty
        return (before, hasAfter, false, after)
    }

    public override func layout() {
        super.layout()
        if !currentGhostSuffix.isEmpty {
            refreshInlineGhostLayout()
        }
    }

    public override func hitTest(_ point: NSPoint) -> NSView? {
        let hit = super.hitTest(point)
        // SwiftTerm mounts a plain MTKView (acceptsFirstResponder == false) on top of the canvas.
        // Returning `self` ensures AppKit immediately grants firstResponder to MobaTerminalView on click
        // while leaving NSScroller and the Find bar subviews completely interactive.
        if hit is MTKView {
            return self
        }
        return hit
    }

    public override func mouseDown(with event: NSEvent) {
        if let win = self.window, win.firstResponder !== self {
            win.makeFirstResponder(self)
        }
        onMouseDownFocus?()
        super.mouseDown(with: event)
    }

    public override func mouseUp(with event: NSEvent) {
        super.mouseUp(with: event)
        if copyOnSelectEnabled, let selected = getSelection(), !selected.isEmpty {
            let pb = NSPasteboard.general
            pb.clearContents()
            pb.setString(selected, forType: .string)
            onCopyToast?("已自动复制选中内容")
        }
    }

    public override func rightMouseDown(with event: NSEvent) {
        if let win = self.window, win.firstResponder !== self {
            win.makeFirstResponder(self)
        }
        onMouseDownFocus?()
        let optionHeld = event.modifierFlags.contains(.option)
        if rightClickPasteEnabled && !optionHeld {
            if let str = NSPasteboard.general.string(forType: .string), !str.isEmpty {
                paste(self)
                return
            }
        }
        let menu = buildContextMenu()
        NSMenu.popUpContextMenu(menu, with: event, for: self)
    }

    private func buildContextMenu() -> NSMenu {
        let menu = NSMenu(title: "终端")

        let copyItem = NSMenuItem(title: "复制", action: #selector(copySelectionAction), keyEquivalent: "c")
        copyItem.target = self
        copyItem.isEnabled = !(getSelection() ?? "").isEmpty
        menu.addItem(copyItem)

        let pasteItem = NSMenuItem(title: "粘贴", action: #selector(pasteAction), keyEquivalent: "v")
        pasteItem.target = self
        pasteItem.isEnabled = (NSPasteboard.general.string(forType: .string) != nil)
        menu.addItem(pasteItem)

        let selectAllItem = NSMenuItem(title: "全选", action: #selector(selectAllAction), keyEquivalent: "a")
        selectAllItem.target = self
        menu.addItem(selectAllItem)

        menu.addItem(.separator())

        let findItem = NSMenuItem(title: "查找...", action: #selector(findAction), keyEquivalent: "f")
        findItem.target = self
        menu.addItem(findItem)

        let aiExplainItem = NSMenuItem(title: "用 AI 分析选中日志...", action: #selector(aiExplainSelectionAction), keyEquivalent: "")
        aiExplainItem.target = self
        aiExplainItem.isEnabled = !(getSelection() ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        menu.addItem(aiExplainItem)

        let clearItem = NSMenuItem(title: "清屏", action: #selector(clearAction), keyEquivalent: "k")
        clearItem.target = self
        menu.addItem(clearItem)

        menu.addItem(.separator())

        let reconnectItem = NSMenuItem(title: "重新连接", action: #selector(reconnectAction), keyEquivalent: "")
        reconnectItem.target = self
        menu.addItem(reconnectItem)

        return menu
    }

    public func cancelPendingFocusClaim() {
        pendingFocusWorkItem?.cancel()
        pendingFocusWorkItem = nil
        pendingFocusVerifyWorkItem?.cancel()
        pendingFocusVerifyWorkItem = nil
    }

    /// Deterministically claims keyboard focus on this terminal view.
    /// - Parameter forceOverTextInput: When `true` (explicit user intent like opening/switching tabs,
    ///   dismissing a modal sheet, or clicking a toolbar action), takes focus even if a sidebar search
    ///   field previously held the field editor. When `false` (passive window reactivation or post-layout
    ///   verification), avoids stealing focus from an active `NSTextView` (search bar, SFTP path input,
    ///   or terminal Find bar).
    public func claimKeyboardFocus(forceOverTextInput: Bool = true, retriesRemaining: Int = 8) {
        pendingFocusWorkItem?.cancel()
        pendingFocusWorkItem = nil

        guard let win = self.window else {
            if retriesRemaining > 0 {
                let item = DispatchWorkItem { [weak self] in
                    self?.claimKeyboardFocus(forceOverTextInput: forceOverTextInput, retriesRemaining: retriesRemaining - 1)
                }
                pendingFocusWorkItem = item
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.05, execute: item)
            }
            return
        }

        // Wait briefly while a modal sheet is open/animating closed or another window (Settings / Touch ID) is key
        if win.attachedSheet != nil || !win.isKeyWindow {
            if retriesRemaining > 0 {
                let item = DispatchWorkItem { [weak self] in
                    self?.claimKeyboardFocus(forceOverTextInput: forceOverTextInput, retriesRemaining: retriesRemaining - 1)
                }
                pendingFocusWorkItem = item
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.08, execute: item)
            }
            return
        }

        // Never steal focus from this terminal's own embedded Find bar
        if let fr = win.firstResponder as? NSView, fr.isDescendant(of: self), fr !== self {
            return
        }

        if !forceOverTextInput, win.firstResponder is NSTextView {
            return
        }

        if win.firstResponder !== self {
            win.makeFirstResponder(self)
        }

        // One-shot post-layout verification: SwiftUI view swaps (e.g., removing HomeDashboardView,
        // hiding a banner button, or updating HSplitView) can reset firstResponder back to NSWindow
        // on the next CATransaction commit. Re-assert once after 100ms unless focus moved to a
        // text field, the Find bar, or another terminal pane.
        if forceOverTextInput {
            pendingFocusVerifyWorkItem?.cancel()
            let verifyItem = DispatchWorkItem { [weak self] in
                guard let self, let win = self.window, win.attachedSheet == nil, win.isKeyWindow else { return }
                if let fr = win.firstResponder as? NSView, fr.isDescendant(of: self), fr !== self {
                    return
                }
                if win.firstResponder is NSTextView || win.firstResponder is MobaTerminalView {
                    return
                }
                if win.firstResponder !== self {
                    win.makeFirstResponder(self)
                }
            }
            pendingFocusVerifyWorkItem = verifyItem
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.10, execute: verifyItem)
        }
    }

    @objc private func copySelectionAction() { copy(self) }
    @objc private func pasteAction() { paste(self) }
    @objc private func selectAllAction() { selectAll() }
    @objc private func findAction() { openFindBar() }
    @objc private func aiExplainSelectionAction() {
        if let selected = getSelection()?.trimmingCharacters(in: .whitespacesAndNewlines), !selected.isEmpty {
            onAskAIExplainSelection?(selected)
        }
    }
    @objc private func clearAction() { onRequestClear?() }
    @objc private func reconnectAction() { onRequestReconnect?() }
}

/// Container NSView that reliably focuses the hosted `MobaTerminalView` the moment it mounts into an NSWindow
/// (fixing focus drops on newly opened sessions, tab switches, and split-pane transitions).
@MainActor
private final class TerminalHostContainerView: NSView {
    weak var hostedTerminal: MobaTerminalView?
    var isActivePane: Bool = false

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard window != nil, isActivePane, let terminal = hostedTerminal else { return }
        DispatchQueue.main.async { [weak self, weak terminal] in
            guard let self, self.isActivePane, let terminal else { return }
            terminal.claimKeyboardFocus(forceOverTextInput: true)
        }
    }
}

/// Hosts a persistent `MobaTerminalView` inside SwiftUI so switching tabs never resets scrollback or PTY state.
struct TerminalHostRepresentable: NSViewRepresentable {
    let terminalView: MobaTerminalView
    let isActive: Bool

    func makeNSView(context: Context) -> NSView {
        let container = TerminalHostContainerView(frame: .zero)
        container.wantsLayer = true
        container.isActivePane = isActive
        container.hostedTerminal = terminalView
        attach(terminalView, to: container)
        return container
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        guard let container = nsView as? TerminalHostContainerView else { return }
        let becameActive = isActive && !container.isActivePane
        let needsReattach = terminalView.superview !== container
        container.isActivePane = isActive
        container.hostedTerminal = terminalView

        if needsReattach {
            attach(terminalView, to: container)
        }

        if !isActive {
            terminalView.cancelPendingFocusClaim()
        } else if becameActive || needsReattach {
            DispatchQueue.main.async { [weak terminalView] in
                terminalView?.claimKeyboardFocus(forceOverTextInput: true)
            }
        }
    }

    private func attach(_ view: MobaTerminalView, to container: NSView) {
        view.removeFromSuperview()
        view.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(view)
        NSLayoutConstraint.activate([
            view.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            view.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            view.topAnchor.constraint(equalTo: container.topAnchor),
            view.bottomAnchor.constraint(equalTo: container.bottomAnchor)
        ])
    }
}
