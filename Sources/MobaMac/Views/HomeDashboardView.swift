import SwiftUI
import MobaMacCore

struct HomeDashboardView: View {
    @EnvironmentObject private var appState: AppState
    @State private var quickConnectInput: String = ""

    private let gridColumns = [
        GridItem(.adaptive(minimum: 220, maximum: 300), spacing: 12)
    ]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 26) {
                // Hero header & Quick Connect bar
                VStack(alignment: .leading, spacing: 14) {
                    HStack(spacing: 12) {
                        ZStack {
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .fill(
                                    LinearGradient(
                                        colors: [Color.accentColor, Color.indigo],
                                        startPoint: .topLeading,
                                        endPoint: .bottomTrailing
                                    )
                                )
                                .frame(width: 44, height: 44)
                            Image(systemName: "terminal.fill")
                                .font(.system(size: 20, weight: .semibold))
                                .foregroundStyle(.white)
                        }

                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 8) {
                                Text("MobaMac")
                                    .font(.system(size: 22, weight: .bold))
                                Text("v\(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0.1")")
                                    .font(.caption.monospaced().weight(.medium))
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(Color.accentColor.opacity(0.14), in: Capsule())
                                    .foregroundStyle(Color.accentColor)
                            }
                            Text("macOS 原生全能终端与运维工作台 · SSH + 原生 SFTP 自动跟随")
                                .font(.system(size: 12))
                                .foregroundStyle(.secondary)
                        }
                    }

                    // Quick Connect Bar
                    HStack(spacing: 10) {
                        Image(systemName: "bolt.horizontal.circle.fill")
                            .font(.system(size: 16))
                            .foregroundStyle(Color.accentColor)

                        TextField("快速连接：输入 user@host:port 或 ~/.ssh/config 别名后回车...", text: $quickConnectInput)
                            .textFieldStyle(.plain)
                            .font(.system(size: 13, design: .monospaced))
                            .onSubmit {
                                submitQuickConnect()
                            }

                        Button("连接") {
                            submitQuickConnect()
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                        .disabled(quickConnectInput.trimmingCharacters(in: .whitespaces).isEmpty)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
                    .background(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(Color(nsColor: .controlBackgroundColor))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .strokeBorder(Color.primary.opacity(0.1), lineWidth: 1)
                    )

                    // Quick action buttons
                    HStack(spacing: 10) {
                        quickActionButton(title: "本地终端", shortcut: "⌘T", icon: "apple.terminal", tint: .blue) {
                            appState.openNewLocalShell()
                        }
                        quickActionButton(title: "新建 SSH 会话", shortcut: "⌘N", icon: "plus.rectangle.on.folder", tint: .green) {
                            appState.sessionEditorContext = .create(folderId: nil, protocolType: .ssh)
                        }
                        quickActionButton(title: "快速搜索", shortcut: "⌘K", icon: "magnifyingglass", tint: .purple) {
                            appState.isQuickConnectPresented = true
                        }
                    }
                }

                // Favorites
                if !appState.favoriteSessions.isEmpty {
                    dashboardSection(title: "收藏会话", icon: "star.fill", iconColor: .yellow) {
                        LazyVGrid(columns: gridColumns, spacing: 10) {
                            ForEach(appState.favoriteSessions) { session in
                                SessionCardView(session: session) {
                                    appState.openSession(session)
                                }
                            }
                        }
                    }
                }

                // Recent connections
                if !appState.recentSessions.isEmpty {
                    dashboardSection(title: "最近连接", icon: "clock.fill", iconColor: .blue) {
                        LazyVGrid(columns: gridColumns, spacing: 10) {
                            ForEach(appState.recentSessions.prefix(8)) { session in
                                SessionCardView(session: session) {
                                    appState.openSession(session)
                                }
                            }
                        }
                    }
                }

                // ~/.ssh/config quick launch
                if !appState.sshConfigSessions.isEmpty {
                    dashboardSection(title: "~/.ssh/config 主机（自动同步）", icon: "link.circle.fill", iconColor: .teal) {
                        LazyVGrid(columns: gridColumns, spacing: 10) {
                            ForEach(appState.sshConfigSessions.prefix(12)) { session in
                                SessionCardView(session: session) {
                                    appState.openSession(session)
                                }
                            }
                        }
                    }
                }

                if appState.library.sessions.isEmpty && appState.sshConfigSessions.isEmpty {
                    VStack(spacing: 10) {
                        Image(systemName: "server.rack")
                            .font(.system(size: 32))
                            .foregroundStyle(.tertiary)
                        Text("还没有保存任何服务器会话")
                            .font(.system(size: 14, weight: .medium))
                        Text("点击上方「新建 SSH 会话」或直接在快速连接栏输入地址，也可随时打开本地终端。")
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 36)
                    .background(Color.primary.opacity(0.03), in: RoundedRectangle(cornerRadius: 12))
                }
            }
            .padding(28)
            .frame(maxWidth: 960, alignment: .leading)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(nsColor: .windowBackgroundColor))
    }

    private func submitQuickConnect() {
        let target = quickConnectInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !target.isEmpty else { return }
        appState.quickConnect(target)
        quickConnectInput = ""
    }

    private func quickActionButton(
        title: String,
        shortcut: String,
        icon: String,
        tint: Color,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: icon)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(tint)
                Text(title)
                    .font(.system(size: 12, weight: .medium))
                Text(shortcut)
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1)
                    .background(Color.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 4))
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
            .overlay(
                RoundedRectangle(cornerRadius: 8)
                    .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
            )
        }
        .buttonStyle(.plain)
    }

    private func dashboardSection<Content: View>(
        title: String,
        icon: String,
        iconColor: Color,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Image(systemName: icon)
                    .font(.system(size: 12))
                    .foregroundStyle(iconColor)
                Text(title)
                    .font(.system(size: 13, weight: .semibold))
            }
            content()
        }
    }
}

private struct SessionCardView: View {
    let session: SessionConfig
    let action: () -> Void
    @State private var isHovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                ZStack {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(cardTint.opacity(0.14))
                        .frame(width: 34, height: 34)
                    Image(systemName: session.isReadOnlySSHConfig ? "link" : session.protocolType.systemImage)
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(cardTint)
                }

                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 5) {
                        Text(session.name)
                            .font(.system(size: 13, weight: .semibold))
                            .lineLimit(1)
                        if session.environmentTag != .none {
                            Circle()
                                .fill(session.environmentTag.badgeColor)
                                .frame(width: 6, height: 6)
                        }
                    }
                    Text(session.subtitle)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer()
            }
            .padding(10)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(Color(nsColor: .controlBackgroundColor))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(isHovering ? Color.accentColor.opacity(0.55) : Color.primary.opacity(0.08), lineWidth: 1)
            )
            .shadow(color: Color.black.opacity(isHovering ? 0.08 : 0.02), radius: 4, y: 1)
        }
        .buttonStyle(.plain)
        .onHover { isHovering = $0 }
    }

    private var cardTint: Color {
        if session.environmentTag != .none {
            return session.environmentTag.badgeColor
        }
        return session.isReadOnlySSHConfig ? .teal : .accentColor
    }
}
