import AppKit
import SwiftUI
import MobaMacCore

/// Renders a `WorkspaceTab`'s recursive `SplitNode` tree (or zoomed single pane) with draggable dividers
/// and MultiExec synchronization guardrails.
struct SplitWorkspaceView: View {
    @ObservedObject var workspaceTab: WorkspaceTab
    @State private var historyMonitor: Any?
    @EnvironmentObject private var appState: AppState

    var body: some View {
        VStack(spacing: 0) {
            // MultiExec Guardrail Banner when active
            if workspaceTab.isMultiExecEnabled {
                HStack(spacing: 10) {
                    Image(systemName: "bolt.circle.fill")
                        .foregroundStyle(.orange)
                    Text("MultiExec 同步输入已开启（参与 \(workspaceTab.broadcastTargets.count)/\(workspaceTab.panes.count) 个窗格）")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.orange)
                    Spacer()
                    Button("全选") {
                        workspaceTab.selectAllForMultiExec()
                        workspaceTab.focusedPane?.focusTerminal(forceOverTextInput: true)
                    }
                    .controlSize(.mini)
                    Button("排除生产主机") {
                        workspaceTab.excludeProductionFromMultiExec()
                        workspaceTab.focusedPane?.focusTerminal(forceOverTextInput: true)
                    }
                    .controlSize(.mini)
                    Button("退出同步") {
                        workspaceTab.isMultiExecEnabled = false
                        workspaceTab.focusedPane?.focusTerminal(forceOverTextInput: true)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.orange)
                    .controlSize(.mini)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(Color.orange.opacity(0.14))
                Divider()
            }

            if let zoomedId = workspaceTab.zoomedPaneId, let zoomedPane = workspaceTab.panes[zoomedId] {
                PaneCellView(
                    controller: zoomedPane,
                    workspaceTab: workspaceTab,
                    isFocused: true,
                    isZoomed: true
                )
            } else {
                SplitNodeRecursiveView(node: workspaceTab.layout, workspaceTab: workspaceTab)
            }
        }
        .onAppear { [workspaceTab] in
            guard historyMonitor == nil else { return }
            historyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak workspaceTab] event in
                guard event.modifierFlags.intersection([.command, .option, .shift, .control, .function]) == .control,
                      event.charactersIgnoringModifiers?.lowercased() == "r",
                      let pane = workspaceTab?.focusedPane, pane.handleHistoryShortcut(event) else { return event }
                return nil
            }
        }
        .onDisappear {
            if let historyMonitor { NSEvent.removeMonitor(historyMonitor) }
            historyMonitor = nil
        }
    }
}

private struct SplitNodeRecursiveView: View {
    let node: SplitNode
    @ObservedObject var workspaceTab: WorkspaceTab

    var body: some View {
        switch node {
        case .pane(let paneId):
            if let pane = workspaceTab.panes[paneId] {
                PaneCellView(
                    controller: pane,
                    workspaceTab: workspaceTab,
                    isFocused: workspaceTab.focusedPaneId == paneId,
                    isZoomed: false
                )
            } else {
                Color.clear
            }

        case .split(let splitId, let axis, let ratio, let first, let second):
            GeometryReader { geo in
                let totalSize = axis == .horizontal ? geo.size.width : geo.size.height
                let dividerThickness: CGFloat = 5
                let usable = max(1, totalSize - dividerThickness)
                let firstLength = max(100, min(usable - 100, usable * CGFloat(ratio)))
                let secondLength = max(100, usable - firstLength)

                if axis == .horizontal {
                    HStack(spacing: 0) {
                        SplitNodeRecursiveView(node: first, workspaceTab: workspaceTab)
                            .frame(width: firstLength)

                        SplitDividerHandle(axis: .horizontal) { delta in
                            let newRatio = Double((firstLength + delta) / usable)
                            workspaceTab.updateSplitRatio(splitId: splitId, ratio: newRatio)
                        }

                        SplitNodeRecursiveView(node: second, workspaceTab: workspaceTab)
                            .frame(width: secondLength)
                    }
                } else {
                    VStack(spacing: 0) {
                        SplitNodeRecursiveView(node: first, workspaceTab: workspaceTab)
                            .frame(height: firstLength)

                        SplitDividerHandle(axis: .vertical) { delta in
                            let newRatio = Double((firstLength + delta) / usable)
                            workspaceTab.updateSplitRatio(splitId: splitId, ratio: newRatio)
                        }

                        SplitNodeRecursiveView(node: second, workspaceTab: workspaceTab)
                            .frame(height: secondLength)
                    }
                }
            }
        }
    }
}

private struct SplitDividerHandle: View {
    let axis: SplitAxis
    let onDragDelta: (CGFloat) -> Void
    @State private var isHovering = false

    var body: some View {
        Rectangle()
            .fill(isHovering ? Color.accentColor.opacity(0.65) : Color.primary.opacity(0.12))
            .frame(
                width: axis == .horizontal ? 5 : nil,
                height: axis == .vertical ? 5 : nil
            )
            .contentShape(Rectangle())
            .onHover { hovering in
                isHovering = hovering
                if hovering {
                    if axis == .horizontal {
                        NSCursor.resizeLeftRight.push()
                    } else {
                        NSCursor.resizeUpDown.push()
                    }
                } else {
                    NSCursor.pop()
                }
            }
            .gesture(
                DragGesture(minimumDistance: 1)
                    .onChanged { value in
                        let delta = axis == .horizontal ? value.translation.width : value.translation.height
                        onDragDelta(delta)
                    }
            )
    }
}

// MARK: - Single Pane Cell (Terminal or VNC + Phase 2 Monitor + Phase 3 Command Intelligence)

private struct PaneCellView: View {
    @ObservedObject var controller: TerminalTabController
    @ObservedObject var workspaceTab: WorkspaceTab
    @EnvironmentObject private var appState: AppState
    let isFocused: Bool
    let isZoomed: Bool

    private var participatesInMultiExec: Bool {
        workspaceTab.isMultiExecEnabled && workspaceTab.multiExecTargetIds.contains(controller.id)
    }

    var body: some View {
        Group {
            if controller.session.protocolType == .vnc {
                VNCWorkspacePaneView(controller: controller)
            } else {
                terminalPaneBody
            }
        }
        .overlay(
            RoundedRectangle(cornerRadius: 2)
                .strokeBorder(paneBorderColor, lineWidth: participatesInMultiExec ? 2.2 : (workspaceTab.panes.count > 1 && isFocused ? 1.4 : 0))
        )
    }

    private var paneBorderColor: Color {
        if participatesInMultiExec {
            return .orange
        }
        if workspaceTab.panes.count > 1 && isFocused {
            return .accentColor.opacity(0.7)
        }
        return .clear
    }

    private var terminalPaneBody: some View {
        VStack(spacing: 0) {
            // Pane Header Bar
            HStack(spacing: 7) {
                if workspaceTab.isMultiExecEnabled {
                    Toggle("", isOn: Binding(
                        get: { workspaceTab.multiExecTargetIds.contains(controller.id) },
                        set: { _ in workspaceTab.toggleMultiExecParticipation(paneId: controller.id) }
                    ))
                    .toggleStyle(.checkbox)
                    .labelsHidden()
                    .help("勾选以参与 MultiExec 同步广播输入")
                }

                Circle()
                    .fill(statusColor)
                    .frame(width: 7.5, height: 7.5)
                    .help(controller.status.label)

                Text(controller.session.name)
                    .font(.system(size: 11.5, weight: .semibold))
                    .lineLimit(1)

                if controller.session.environmentTag != .none {
                    Text(controller.session.environmentTag.displayName)
                        .font(.system(size: 9.5, weight: .medium))
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1.5)
                        .background(controller.session.environmentTag.badgeColor.opacity(0.16), in: Capsule())
                        .foregroundStyle(controller.session.environmentTag.badgeColor)
                }

                Text(controller.session.subtitle)
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)

                if !controller.currentDirectory.isEmpty {
                    Text("•").foregroundStyle(.quaternary)
                    Label(controller.currentDirectory, systemImage: "folder")
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.head)
                }

                Spacer(minLength: 4)

                // Per-pane quick tools
                HStack(spacing: 4) {
                    // Intelligence per-pane toggle
                    Button {
                        controller.intelligenceEnabledForPane.toggle()
                        controller.focusTerminal(forceOverTextInput: true)
                    } label: {
                        Image(systemName: "wand.and.stars")
                            .font(.system(size: 10.5))
                            .foregroundStyle(controller.intelligenceEnabledForPane ? Color.accentColor : Color.secondary.opacity(0.5))
                    }
                    .buttonStyle(.borderless)
                    .help(controller.intelligenceEnabledForPane ? "智能命令辅助已开启（点击单窗格静音）" : "智能命令辅助已静音（点击恢复）")

                    Button {
                        controller.openFindBar()
                    } label: {
                        Image(systemName: "magnifyingglass")
                            .font(.system(size: 10.5))
                    }
                    .buttonStyle(.borderless)
                    .help("查找 (⌘F)")

                    Button {
                        workspaceTab.focusPane(controller.id)
                        workspaceTab.splitFocused(axis: .horizontal)
                    } label: {
                        Image(systemName: "rectangle.split.2x1")
                            .font(.system(size: 10.5))
                    }
                    .buttonStyle(.borderless)
                    .help("左右分屏 (⌘D)")

                    Button {
                        workspaceTab.focusPane(controller.id)
                        workspaceTab.splitFocused(axis: .vertical)
                    } label: {
                        Image(systemName: "rectangle.split.1x2")
                            .font(.system(size: 10.5))
                    }
                    .buttonStyle(.borderless)
                    .help("上下分屏 (⌘⇧D)")

                    if workspaceTab.panes.count > 1 {
                        Button {
                            workspaceTab.focusPane(controller.id)
                            workspaceTab.toggleZoomFocused()
                        } label: {
                            Image(systemName: isZoomed ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right")
                                .font(.system(size: 10))
                        }
                        .buttonStyle(.borderless)
                        .help(isZoomed ? "退出窗格最大化 (⌘⇧↩)" : "临时最大化窗格 (⌘⇧↩)")

                        Button {
                            appState.closePane(controller.id, in: workspaceTab)
                        } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 9.5, weight: .bold))
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.borderless)
                        .help("关闭此窗格")
                    }

                    Button {
                        controller.reconnect()
                    } label: {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 10.5))
                    }
                    .buttonStyle(.borderless)
                    .help("重新连接")
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(isFocused ? Color.accentColor.opacity(0.06) : Color(nsColor: .windowBackgroundColor))
            .contentShape(Rectangle())
            .onTapGesture {
                workspaceTab.focusPane(controller.id)
            }

            Divider()

            // Disconnected / Timeout / Error Banner
            if !isAlive {
                HStack(spacing: 10) {
                    Image(systemName: "bolt.slash.circle.fill")
                        .foregroundStyle(.orange)
                    Text(controller.status.label)
                        .font(.system(size: 12, weight: .medium))
                    Text("· 按 R 键或回车立即重连")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("重新连接 (R)") {
                        controller.reconnect()
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(Color.orange.opacity(0.12))
                Divider()
            }

            // Pure, unobstructed native SwiftTerm Canvas (inline ghost text renders directly at the cursor inside MobaTerminalView!)
            TerminalHostRepresentable(terminalView: controller.terminalView, isActive: isFocused)
                .id(controller.id)
                .frame(maxWidth: .infinity, maxHeight: .infinity)

            // Non-overlapping Slim Bottom Alert Strip (only shown when High-Risk / Typo Lint / Error Diagnosis triggers)
            if let risk = controller.pendingHighRisk {
                Divider()
                HighRiskConfirmationBar(controller: controller, risk: risk)
                    .id(controller.id)
            } else if let lint = controller.lintWarning {
                Divider()
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(.orange)
                    Text(lint.title)
                        .font(.system(size: 11, weight: .medium))
                        .lineLimit(1)
                    Spacer(minLength: 8)
                    if lint.suggestedReplacement != nil {
                        Button("一键纠正") {
                            controller.applyLintFix()
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(.orange)
                        .controlSize(.mini)
                    }
                    Button {
                        controller.lintWarning = nil
                        controller.focusTerminal(forceOverTextInput: true)
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 9))
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
                .background(Color.orange.opacity(0.1))
            } else if let capsule = controller.activeErrorCapsule {
                Divider()
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.circle.fill")
                        .font(.caption)
                        .foregroundStyle(.orange)
                    Text(capsule.title)
                        .font(.system(size: 11, weight: .semibold))
                    Text("· \(capsule.detail)")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Spacer(minLength: 6)
                    if let label = capsule.quickFixLabel {
                        Button(label) {
                            controller.runQuickFixFromErrorCapsule()
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.mini)
                    }
                    if appState.settings.aiEnabled {
                        Button("AI 分析") {
                            appState.analyzeErrorWithAI(
                                logExcerpt: capsule.rawExcerpt,
                                lastCommand: controller.lastExecutedCommand
                            )
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.mini)
                    }
                    Button {
                        controller.activeErrorCapsule = nil
                        controller.focusTerminal(forceOverTextInput: true)
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 9))
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
                .background(Color.orange.opacity(0.08))
            }

            // Phase 2: Compact Bottom Remote Server Monitor Strip (SSH sessions)
            if controller.session.protocolType == .ssh && controller.latestMonitorSnapshot != nil {
                Divider()
                RemoteMonitorBarView(controller: controller)
            }
        }
    }

    private var isAlive: Bool {
        switch controller.status {
        case .connecting, .connected: return true
        case .disconnected, .error: return false
        }
    }

    private var statusColor: Color {
        switch controller.status {
        case .connected: return .green
        case .connecting: return .orange
        case .disconnected: return .gray
        case .error: return .red
        }
    }
}

private struct HighRiskConfirmationBar: View {
    let controller: TerminalTabController
    let risk: HighRiskAssessment
    @State private var keyMonitor: Any?

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) {
                details.frame(idealWidth: 320, maxWidth: .infinity, alignment: .leading)
                actions
            }
            VStack(alignment: .leading, spacing: 8) {
                details
                actions.frame(maxWidth: .infinity, alignment: .trailing)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(Color.red.opacity(0.12))
        .overlay(alignment: .leading) { Color.red.frame(width: 4) }
        .onAppear { [controller] in
            // SwiftTerm's keyDown is non-open. Intercept only while this prompt is visible.
            guard keyMonitor == nil else { return }
            keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak controller] event in
                controller?.handleHighRiskKeyDown(event) == true ? nil : event
            }
        }
        .onDisappear {
            if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
            keyMonitor = nil
        }
    }

    private var details: some View {
        VStack(alignment: .leading, spacing: 4) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) { warning }
                VStack(alignment: .leading, spacing: 3) { warning }
            }
            .font(.system(size: 12))
            if !controller.pendingTargetSummary.isEmpty {
                Text(controller.pendingTargetSummary)
                    .font(.caption.bold())
                    .lineLimit(2)
                    .help(controller.pendingTargetSummary)
            }
            Text(verbatim: risk.command)
                .font(.system(size: 13, weight: .medium, design: .monospaced))
                .lineLimit(2)
                .truncationMode(.middle)
        }
        .help("\(risk.reason)\n\(risk.command)")
    }

    @ViewBuilder
    private var warning: some View {
        HStack(spacing: 6) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.red)
            Text("高危命令 · \(controller.session.environmentTag.displayName)")
                .fontWeight(.bold)
        }
        Text(risk.reason)
            .foregroundStyle(.secondary)
            .lineLimit(2)
    }

    private var actions: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) { buttons }
            VStack(spacing: 8) { buttons }
        }
        .controlSize(.large)
        .font(.system(size: 14, weight: .semibold))
    }

    @ViewBuilder
    private var buttons: some View {
        Button {
            controller.resolvePendingHighRisk(execute: false)
        } label: {
            Text("取消 (N)")
                .frame(minWidth: 76, minHeight: 30)
                .contentShape(Rectangle())
        }
        .buttonStyle(.bordered)
        .help("按 N、Esc 或 Ctrl+C 取消")

        Button(role: .destructive) {
            controller.resolvePendingHighRisk(execute: true)
        } label: {
            Text("立即执行 (Y)")
                .frame(minWidth: 104, minHeight: 30)
                .contentShape(Rectangle())
        }
        .buttonStyle(.borderedProminent)
        .tint(.red)
        .help("按 Y 执行当前拦截的命令")
    }
}
