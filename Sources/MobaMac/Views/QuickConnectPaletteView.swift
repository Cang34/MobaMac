import SwiftUI
import MobaMacCore

struct QuickConnectPaletteView: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.dismiss) private var dismiss

    @State private var query: String = ""
    @State private var selectedIndex: Int = 0
    @FocusState private var isInputFocused: Bool

    private var trimmed: String {
        query.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var matchingSessions: [SessionConfig] {
        if trimmed.isEmpty {
            let recent = appState.recentSessions
            let rest = appState.allSessions.filter { s in !recent.contains(where: { $0.id == s.id }) }
            return Array((recent + rest).prefix(12))
        }
        let q = trimmed.lowercased()
        return appState.allSessions.filter { s in
            fuzzyMatch(s.name.lowercased(), query: q)
                || s.ssh.host.lowercased().contains(q)
                || s.ssh.username.lowercased().contains(q)
                || s.environmentTag.displayName.lowercased().contains(q)
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            // Search input header
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 16))
                    .foregroundStyle(Color.accentColor)

                TextField("搜索会话，或直接输入 user@host:port 快速连接...", text: $query)
                    .textFieldStyle(.plain)
                    .font(.system(size: 15))
                    .focused($isInputFocused)
                    .onSubmit {
                        confirmSelection()
                    }

                if !query.isEmpty {
                    Button {
                        query = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                }

                Text("ESC")
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 2)
                    .background(Color.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: 4))
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 13)

            Divider()

            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    if !trimmed.isEmpty {
                        // Direct SSH quick connect option
                        HStack(spacing: 10) {
                            Image(systemName: "bolt.fill")
                                .foregroundStyle(.orange)
                                .frame(width: 22)
                            VStack(alignment: .leading, spacing: 1) {
                                Text("快速 SSH 连接：\(trimmed)")
                                    .font(.system(size: 13, weight: .medium))
                                Text("临时建立 SSH + SFTP 会话（不保存到会话列表）")
                                    .font(.system(size: 11))
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Text("↵")
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundStyle(.secondary)
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .background(
                            RoundedRectangle(cornerRadius: 7)
                                .fill(matchingSessions.isEmpty ? Color.accentColor.opacity(0.18) : Color.clear)
                        )
                        .contentShape(Rectangle())
                        .onTapGesture {
                            appState.quickConnect(trimmed)
                            dismiss()
                        }

                        if !matchingSessions.isEmpty {
                            Divider()
                                .padding(.vertical, 4)
                        }
                    }

                    ForEach(Array(matchingSessions.enumerated()), id: \.element.id) { index, session in
                        HStack(spacing: 10) {
                            if session.environmentTag != .none {
                                Circle()
                                    .fill(session.environmentTag.badgeColor)
                                    .frame(width: 8, height: 8)
                                    .frame(width: 22)
                            } else {
                                Image(systemName: session.isReadOnlySSHConfig ? "link" : session.protocolType.systemImage)
                                    .font(.system(size: 13))
                                    .foregroundStyle(session.isReadOnlySSHConfig ? .teal : .secondary)
                                    .frame(width: 22)
                            }

                            VStack(alignment: .leading, spacing: 2) {
                                HStack(spacing: 6) {
                                    Text(session.name)
                                        .font(.system(size: 13, weight: .medium))
                                    if session.isReadOnlySSHConfig {
                                        Text("ssh config")
                                            .font(.system(size: 9))
                                            .padding(.horizontal, 5)
                                            .padding(.vertical, 1)
                                            .background(Color.teal.opacity(0.16), in: Capsule())
                                            .foregroundStyle(.teal)
                                    }
                                    if session.environmentTag != .none {
                                        Text(session.environmentTag.displayName)
                                            .font(.system(size: 9))
                                            .padding(.horizontal, 5)
                                            .padding(.vertical, 1)
                                            .background(session.environmentTag.badgeColor.opacity(0.16), in: Capsule())
                                            .foregroundStyle(session.environmentTag.badgeColor)
                                    }
                                }
                                Text(session.subtitle)
                                    .font(.system(size: 11, design: .monospaced))
                                    .foregroundStyle(.secondary)
                            }

                            Spacer()

                            if index == selectedIndex {
                                Text("↵ 连接")
                                    .font(.system(size: 10, weight: .medium))
                                    .foregroundStyle(Color.accentColor)
                            }
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 7)
                        .background(
                            RoundedRectangle(cornerRadius: 7)
                                .fill(index == selectedIndex ? Color.accentColor.opacity(0.16) : Color.clear)
                        )
                        .contentShape(Rectangle())
                        .onTapGesture {
                            appState.openSession(session)
                            dismiss()
                        }
                    }

                    if matchingSessions.isEmpty && trimmed.isEmpty {
                        HStack(spacing: 10) {
                            Image(systemName: "apple.terminal")
                                .foregroundStyle(.blue)
                                .frame(width: 22)
                            Text("打开本地终端")
                                .font(.system(size: 13, weight: .medium))
                            Spacer()
                            Text("⌘T")
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundStyle(.secondary)
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .contentShape(Rectangle())
                        .onTapGesture {
                            appState.openNewLocalShell()
                            dismiss()
                        }
                    }
                }
                .padding(8)
            }
            .frame(maxHeight: 340)

            Divider()

            HStack(spacing: 14) {
                Label("↑↓ 选择", systemImage: "arrow.up.arrow.down")
                Label("↵ 连接", systemImage: "return")
                Spacer()
                Button("打开本地终端") {
                    appState.openNewLocalShell()
                    dismiss()
                }
                .buttonStyle(.link)
                .font(.system(size: 11))
            }
            .font(.system(size: 11))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
        }
        .frame(width: 540)
        .onAppear {
            selectedIndex = 0
            isInputFocused = true
        }
        .onChange(of: query) { _, _ in
            selectedIndex = 0
        }
        .onKeyPress(.upArrow) {
            if !matchingSessions.isEmpty {
                selectedIndex = max(0, selectedIndex - 1)
            }
            return .handled
        }
        .onKeyPress(.downArrow) {
            if !matchingSessions.isEmpty {
                selectedIndex = min(matchingSessions.count - 1, selectedIndex + 1)
            }
            return .handled
        }
        .onKeyPress(.escape) {
            dismiss()
            return .handled
        }
    }

    private func confirmSelection() {
        if !matchingSessions.isEmpty, matchingSessions.indices.contains(selectedIndex) {
            appState.openSession(matchingSessions[selectedIndex])
            dismiss()
        } else if !trimmed.isEmpty {
            appState.quickConnect(trimmed)
            dismiss()
        }
    }

    private func fuzzyMatch(_ text: String, query: String) -> Bool {
        if text.contains(query) { return true }
        var qIdx = query.startIndex
        for ch in text {
            if ch == query[qIdx] {
                qIdx = query.index(after: qIdx)
                if qIdx == query.endIndex {
                    return true
                }
            }
        }
        return false
    }
}
