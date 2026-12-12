import SwiftUI
import UniformTypeIdentifiers
import MobaMacCore

struct SessionTreeSidebarView: View {
    @EnvironmentObject private var appState: AppState
    @State private var searchText: String = ""
    @State private var isSSHConfigExpanded: Bool = true
    @State private var isFavoritesExpanded: Bool = true
    @State private var isRecentExpanded: Bool = false
    @State private var pendingDeleteSession: SessionConfig?
    @State private var pendingDeleteFolder: SessionFolder?
    @State private var isRootDropTargeted: Bool = false

    private var trimmedQuery: String {
        searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    private var filteredManagedSessions: [SessionConfig] {
        guard !trimmedQuery.isEmpty else { return appState.library.sessions }
        return appState.library.sessions.filter { matches($0, query: trimmedQuery) }
    }

    private var filteredSSHConfigSessions: [SessionConfig] {
        guard !trimmedQuery.isEmpty else { return appState.sshConfigSessions }
        return appState.sshConfigSessions.filter { matches($0, query: trimmedQuery) }
    }

    var body: some View {
        VStack(spacing: 0) {
            // Search + Create toolbar
            HStack(spacing: 6) {
                HStack(spacing: 5) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                    TextField("搜索会话 / 主机...", text: $searchText)
                        .textFieldStyle(.plain)
                        .font(.system(size: 12))
                    if !searchText.isEmpty {
                        Button {
                            searchText = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 7)
                .padding(.vertical, 5)
                .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 6))

                Menu {
                    Button {
                        appState.sessionEditorContext = .create(folderId: nil, protocolType: .ssh)
                    } label: {
                        Label("新建 SSH 会话", systemImage: "terminal.fill")
                    }
                    Button {
                        appState.sessionEditorContext = .create(folderId: nil, protocolType: .localShell)
                    } label: {
                        Label("新建本地终端配置", systemImage: "apple.terminal")
                    }
                    Divider()
                    Button {
                        appState.folderEditorContext = .create(parentId: nil)
                    } label: {
                        Label("新建文件夹分组", systemImage: "folder.badge.plus")
                    }
                } label: {
                    Image(systemName: "plus")
                        .font(.system(size: 12, weight: .medium))
                        .frame(width: 24, height: 24)
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .help("新建会话或文件夹")
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)

            Divider()

            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    if !trimmedQuery.isEmpty {
                        searchResultsView
                    } else {
                        // Favorites section
                        if !appState.favoriteSessions.isEmpty {
                            sectionHeader(
                                title: "收藏",
                                icon: "star.fill",
                                iconColor: .yellow,
                                count: appState.favoriteSessions.count,
                                isExpanded: $isFavoritesExpanded
                            )
                            if isFavoritesExpanded {
                                ForEach(appState.favoriteSessions) { session in
                                    sessionRow(session, indentLevel: 1)
                                }
                            }
                        }

                        // Managed Folders & Root Sessions
                        HStack {
                            Text("我的会话")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(.secondary)
                            Spacer()
                            Button {
                                appState.folderEditorContext = .create(parentId: nil)
                            } label: {
                                Image(systemName: "folder.badge.plus")
                                    .font(.system(size: 11))
                                    .foregroundStyle(.secondary)
                            }
                            .buttonStyle(.plain)
                            .help("新建分组")
                        }
                        .padding(.horizontal, 10)
                        .padding(.top, 8)
                        .padding(.bottom, 3)
                        .background(isRootDropTargeted ? Color.accentColor.opacity(0.15) : Color.clear, in: RoundedRectangle(cornerRadius: 4))
                        .dropDestination(for: String.self) { items, _ in
                            guard let raw = items.first, let id = UUID(uuidString: raw) else { return false }
                            appState.moveSession(id: id, toFolder: nil)
                            return true
                        } isTargeted: { targeted in
                            isRootDropTargeted = targeted
                        }

                        let rootFolders = childFolders(of: nil)
                        let rootSessions = childSessions(of: nil)

                        if rootFolders.isEmpty && rootSessions.isEmpty {
                            VStack(spacing: 6) {
                                Text("暂无托管会话")
                                    .font(.system(size: 11))
                                    .foregroundStyle(.secondary)
                                Button {
                                    appState.sessionEditorContext = .create(folderId: nil, protocolType: .ssh)
                                } label: {
                                    Label("添加第一个 SSH 主机", systemImage: "plus.circle")
                                        .font(.system(size: 11))
                                }
                                .buttonStyle(.link)
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 12)
                        } else {
                            ForEach(rootFolders) { folder in
                                FolderTreeNodeView(
                                    folder: folder,
                                    depth: 0,
                                    childFolders: childFolders(of:),
                                    childSessions: childSessions(of:),
                                    sessionRowBuilder: { session, indent in
                                        AnyView(sessionRow(session, indentLevel: indent))
                                    },
                                    onDeleteFolder: { pendingDeleteFolder = $0 }
                                )
                            }
                            ForEach(rootSessions) { session in
                                sessionRow(session, indentLevel: 0)
                            }
                        }

                        // ~/.ssh/config live-synced group
                        Divider()
                            .padding(.vertical, 6)
                            .padding(.horizontal, 10)

                        sectionHeader(
                            title: "~/.ssh/config",
                            icon: "link.circle.fill",
                            iconColor: .teal,
                            count: appState.sshConfigSessions.count,
                            isExpanded: $isSSHConfigExpanded,
                            trailingAction: {
                                appState.reloadSSHConfig()
                                appState.showToast("已重新加载 ~/.ssh/config", style: .info)
                            }
                        )

                        if isSSHConfigExpanded {
                            if appState.sshConfigSessions.isEmpty {
                                Text("未检测到 ~/.ssh/config 主机条目")
                                    .font(.system(size: 11))
                                    .foregroundStyle(.tertiary)
                                    .padding(.horizontal, 22)
                                    .padding(.vertical, 4)
                            } else {
                                ForEach(appState.sshConfigSessions) { session in
                                    sessionRow(session, indentLevel: 1)
                                }
                            }
                        }

                        // Recent connections
                        if !appState.recentSessions.isEmpty {
                            Divider()
                                .padding(.vertical, 6)
                                .padding(.horizontal, 10)

                            sectionHeader(
                                title: "最近连接",
                                icon: "clock.fill",
                                iconColor: .secondary,
                                count: appState.recentSessions.count,
                                isExpanded: $isRecentExpanded
                            )
                            if isRecentExpanded {
                                ForEach(appState.recentSessions) { session in
                                    sessionRow(session, indentLevel: 1)
                                }
                            }
                        }
                    }
                }
                .padding(.vertical, 4)
                .padding(.horizontal, 4)
            }
        }
        .confirmationDialog(
            "确认删除会话「\(pendingDeleteSession?.name ?? "")」？",
            isPresented: Binding(
                get: { pendingDeleteSession != nil },
                set: { if !$0 { pendingDeleteSession = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button("删除会话及关联凭据", role: .destructive) {
                if let target = pendingDeleteSession {
                    appState.deleteSession(target)
                }
                pendingDeleteSession = nil
            }
            Button("取消", role: .cancel) {
                pendingDeleteSession = nil
            }
        }
        .confirmationDialog(
            "确认删除分组「\(pendingDeleteFolder?.name ?? "")」？",
            isPresented: Binding(
                get: { pendingDeleteFolder != nil },
                set: { if !$0 { pendingDeleteFolder = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button("删除分组（分组内会话将移至上级）", role: .destructive) {
                if let target = pendingDeleteFolder {
                    appState.deleteFolder(target)
                }
                pendingDeleteFolder = nil
            }
            Button("取消", role: .cancel) {
                pendingDeleteFolder = nil
            }
        }
    }

    @ViewBuilder
    private var searchResultsView: some View {
        let managed = filteredManagedSessions
        let config = filteredSSHConfigSessions

        if managed.isEmpty && config.isEmpty {
            VStack(spacing: 8) {
                Text("未找到匹配的会话")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                Button("直接连接 \(searchText)") {
                    appState.quickConnect(searchText)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 20)
        } else {
            if !managed.isEmpty {
                Text("托管会话 (\(managed.count))")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 10)
                    .padding(.top, 4)
                ForEach(managed) { session in
                    sessionRow(session, indentLevel: 0)
                }
            }
            if !config.isEmpty {
                Text("~/.ssh/config (\(config.count))")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 10)
                    .padding(.top, 8)
                ForEach(config) { session in
                    sessionRow(session, indentLevel: 0)
                }
            }
        }
    }

    private func sectionHeader(
        title: String,
        icon: String,
        iconColor: Color,
        count: Int,
        isExpanded: Binding<Bool>,
        trailingAction: (() -> Void)? = nil
    ) -> some View {
        HStack(spacing: 5) {
            Button {
                withAnimation(.easeInOut(duration: 0.15)) {
                    isExpanded.wrappedValue.toggle()
                }
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: isExpanded.wrappedValue ? "chevron.down" : "chevron.right")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(.tertiary)
                        .frame(width: 10)
                    Image(systemName: icon)
                        .font(.system(size: 11))
                        .foregroundStyle(iconColor)
                    Text(title)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.secondary)
                    Text("\(count)")
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(.tertiary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Spacer()

            if let trailingAction {
                Button(action: trailingAction) {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .help("重新解析 ~/.ssh/config")
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
    }

    private func sessionRow(_ session: SessionConfig, indentLevel: Int) -> some View {
        SessionRowView(session: session, indentLevel: indentLevel) {
            appState.openSession(session)
        }
        .draggable(session.id.uuidString)
        .contextMenu {
            Button {
                appState.openSession(session)
            } label: {
                Label("连接", systemImage: "bolt.fill")
            }

            if session.protocolType != .rdp && appState.activeWorkspaceTab != nil {
                Button {
                    appState.openSession(session, splitAxis: .horizontal)
                } label: {
                    Label("在右侧分屏打开", systemImage: "rectangle.split.2x1")
                }

                Button {
                    appState.openSession(session, splitAxis: .vertical)
                } label: {
                    Label("在下方分屏打开", systemImage: "rectangle.split.1x2")
                }
            }

            Divider()

            if session.isReadOnlySSHConfig {
                Button {
                    appState.cloneSSHConfigSession(session)
                } label: {
                    Label("克隆为托管会话...", systemImage: "doc.on.doc")
                }
            } else {
                Button {
                    appState.sessionEditorContext = .edit(session)
                } label: {
                    Label("编辑会话...", systemImage: "pencil")
                }

                if session.protocolType == .ssh && session.ssh.authMethod == .password {
                    Menu("密码策略（当前：\(session.ssh.passwordPolicy.shortTag)）") {
                        ForEach(PasswordAuthPolicy.allCases) { policy in
                            Button {
                                appState.updateSessionPasswordPolicy(session, policy: policy)
                            } label: {
                                if session.ssh.passwordPolicy == policy {
                                    Label(policy.displayName, systemImage: "checkmark")
                                } else {
                                    Text(policy.displayName)
                                }
                            }
                        }
                    }
                }

                Button {
                    appState.toggleFavorite(session)
                } label: {
                    Label(session.isFavorite ? "取消收藏" : "添加到收藏", systemImage: session.isFavorite ? "star.slash" : "star")
                }

                Button {
                    appState.duplicateSession(session)
                } label: {
                    Label("复制会话", systemImage: "plus.square.on.square")
                }

                if !appState.library.folders.isEmpty {
                    Menu("移动到分组") {
                        Button("根目录（无分组）") {
                            appState.moveSession(id: session.id, toFolder: nil)
                        }
                        Divider()
                        ForEach(appState.library.folders) { folder in
                            Button(folder.name) {
                                appState.moveSession(id: session.id, toFolder: folder.id)
                            }
                        }
                    }
                }

                Divider()

                Button(role: .destructive) {
                    pendingDeleteSession = session
                } label: {
                    Label("删除会话", systemImage: "trash")
                }
            }
        }
    }

    private func childFolders(of parentId: UUID?) -> [SessionFolder] {
        appState.library.folders
            .filter { $0.parentId == parentId }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    private func childSessions(of folderId: UUID?) -> [SessionConfig] {
        appState.library.sessions
            .filter { $0.folderId == folderId }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    private func matches(_ session: SessionConfig, query: String) -> Bool {
        session.name.lowercased().contains(query)
            || session.ssh.host.lowercased().contains(query)
            || session.ssh.username.lowercased().contains(query)
            || session.notes.lowercased().contains(query)
            || session.environmentTag.displayName.lowercased().contains(query)
    }
}

private struct SessionRowView: View {
    let session: SessionConfig
    let indentLevel: Int
    let onConnect: () -> Void
    @State private var isHovering = false

    var body: some View {
        HStack(spacing: 7) {
            if session.environmentTag != .none {
                Circle()
                    .fill(session.environmentTag.badgeColor)
                    .frame(width: 7, height: 7)
            } else {
                Image(systemName: session.isReadOnlySSHConfig ? "link" : session.protocolType.systemImage)
                    .font(.system(size: 11))
                    .foregroundStyle(session.isReadOnlySSHConfig ? .teal : .secondary)
                    .frame(width: 12)
            }

            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 4) {
                    Text(session.name)
                        .font(.system(size: 12, weight: .medium))
                        .lineLimit(1)
                    if session.isFavorite {
                        Image(systemName: "star.fill")
                            .font(.system(size: 8))
                            .foregroundStyle(.yellow)
                    }
                }
                Text(session.subtitle)
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Spacer()

            if isHovering {
                Button(action: onConnect) {
                    Image(systemName: "play.fill")
                        .font(.system(size: 9))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .help("连接")
            }
        }
        .padding(.leading, CGFloat(indentLevel) * 14 + 10)
        .padding(.trailing, 8)
        .padding(.vertical, 5)
        .background(
            RoundedRectangle(cornerRadius: 6)
                .fill(isHovering ? Color.primary.opacity(0.07) : Color.clear)
        )
        .contentShape(Rectangle())
        .onHover { isHovering = $0 }
        .onTapGesture(count: 2) {
            onConnect()
        }
    }
}

private struct FolderTreeNodeView: View {
    @EnvironmentObject private var appState: AppState
    let folder: SessionFolder
    let depth: Int
    let childFolders: (UUID?) -> [SessionFolder]
    let childSessions: (UUID?) -> [SessionConfig]
    let sessionRowBuilder: (SessionConfig, Int) -> AnyView
    let onDeleteFolder: (SessionFolder) -> Void

    @State private var isHovering = false
    @State private var isDropTargeted = false

    var body: some View {
        let subFolders = childFolders(folder.id)
        let sessions = childSessions(folder.id)

        VStack(alignment: .leading, spacing: 1) {
            HStack(spacing: 6) {
                Image(systemName: folder.isExpanded ? "chevron.down" : "chevron.right")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(.tertiary)
                    .frame(width: 10)
                Image(systemName: folder.isExpanded ? "folder.fill" : "folder")
                    .font(.system(size: 12))
                    .foregroundStyle(Color.accentColor)
                Text(folder.name)
                    .font(.system(size: 12, weight: .medium))
                    .lineLimit(1)
                Spacer()
                Text("\(sessions.count + subFolders.count)")
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(.tertiary)
            }
            .padding(.leading, CGFloat(depth) * 14 + 8)
            .padding(.trailing, 8)
            .padding(.vertical, 5)
            .background(
                RoundedRectangle(cornerRadius: 6)
                    .fill(isDropTargeted ? Color.accentColor.opacity(0.22) : (isHovering ? Color.primary.opacity(0.06) : Color.clear))
            )
            .contentShape(Rectangle())
            .onHover { isHovering = $0 }
            .onTapGesture {
                withAnimation(.easeInOut(duration: 0.14)) {
                    appState.toggleFolderExpanded(folder.id)
                }
            }
            .dropDestination(for: String.self) { items, _ in
                guard let raw = items.first, let id = UUID(uuidString: raw) else { return false }
                appState.moveSession(id: id, toFolder: folder.id)
                return true
            } isTargeted: { targeted in
                isDropTargeted = targeted
            }
            .contextMenu {
                Button {
                    appState.sessionEditorContext = .create(folderId: folder.id, protocolType: .ssh)
                } label: {
                    Label("在此分组新建 SSH 会话", systemImage: "plus.circle")
                }
                Button {
                    appState.folderEditorContext = .create(parentId: folder.id)
                } label: {
                    Label("新建子分组", systemImage: "folder.badge.plus")
                }
                Divider()
                Button {
                    appState.folderEditorContext = .rename(folder)
                } label: {
                    Label("重命名分组", systemImage: "pencil")
                }
                Button(role: .destructive) {
                    onDeleteFolder(folder)
                } label: {
                    Label("删除分组", systemImage: "trash")
                }
            }

            if folder.isExpanded {
                ForEach(subFolders) { sub in
                    FolderTreeNodeView(
                        folder: sub,
                        depth: depth + 1,
                        childFolders: childFolders,
                        childSessions: childSessions,
                        sessionRowBuilder: sessionRowBuilder,
                        onDeleteFolder: onDeleteFolder
                    )
                }
                ForEach(sessions) { session in
                    sessionRowBuilder(session, depth + 1)
                }
            }
        }
    }
}
