import AppKit
import SwiftUI
import UniformTypeIdentifiers
import MobaMacCore

/// Host view displayed in the left sidebar SFTP section; binds dynamically to the active SSH tab's `SFTPBrowserViewModel`.
struct SFTPSidebarHostView: View {
    @EnvironmentObject private var appState: AppState

    var body: some View {
        VStack(spacing: 0) {
            if let sftp = appState.activeSFTPModel {
                SFTPBrowserContentView(model: sftp)
                    .id(sftp.tabId)
            } else {
                VStack(spacing: 10) {
                    Image(systemName: "folder.badge.gearshape")
                        .font(.system(size: 28))
                        .foregroundStyle(.tertiary)
                    Text("SFTP 文件浏览器")
                        .font(.system(size: 13, weight: .semibold))
                    Text("连接到任意 SSH 会话后，此处将自动建立原生 SFTP 通道并支持目录跟随、拖拽传输与双击远程编辑。")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 18)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }

            // Sliding Transfer Queue Drawer
            if !appState.transfers.isEmpty {
                Divider()
                SFTPTransferQueueView()
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
    }
}

private struct SFTPBrowserContentView: View {
    @ObservedObject var model: SFTPBrowserViewModel
    @EnvironmentObject private var appState: AppState

    @State private var isEditingPath: Bool = false
    @State private var editablePathText: String = ""
    @State private var isDropTargeted: Bool = false

    @State private var showNewFolderSheet: Bool = false
    @State private var showNewFileSheet: Bool = false
    @State private var newItemName: String = ""

    @State private var renamingEntry: SFTPDirectoryEntry?
    @State private var renameText: String = ""

    @State private var chmodEntry: SFTPDirectoryEntry?
    @State private var pendingDeleteEntries: [SFTPDirectoryEntry] = []

    var body: some View {
        VStack(spacing: 0) {
            // SFTP Top Action Bar
            HStack(spacing: 4) {
                Button {
                    model.navigateUp()
                } label: {
                    Image(systemName: "arrow.up")
                        .font(.system(size: 11))
                        .frame(width: 22, height: 22)
                }
                .buttonStyle(.borderless)
                .disabled(model.currentPath == "/" || model.connectionState != .connected)
                .help("上级目录")

                Button {
                    model.navigateHome()
                } label: {
                    Image(systemName: "house")
                        .font(.system(size: 11))
                        .frame(width: 22, height: 22)
                }
                .buttonStyle(.borderless)
                .disabled(model.connectionState != .connected)
                .help("主目录")

                Button {
                    model.refresh()
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 11))
                        .frame(width: 22, height: 22)
                }
                .buttonStyle(.borderless)
                .help("刷新目录")

                Spacer()

                // Auto-follow toggle
                Button {
                    model.autoFollowEnabled.toggle()
                    appState.showToast(
                        model.autoFollowEnabled ? "已开启 SFTP 自动跟随终端目录" : "已暂停 SFTP 自动跟随",
                        style: .info
                    )
                } label: {
                    Image(systemName: model.autoFollowEnabled ? "location.fill" : "location.slash")
                        .font(.system(size: 11))
                        .foregroundStyle(model.autoFollowEnabled ? .green : .secondary)
                        .frame(width: 22, height: 22)
                }
                .buttonStyle(.borderless)
                .help(model.autoFollowEnabled ? "自动跟随终端目录：已开启" : "自动跟随终端目录：已关闭")

                // Show hidden files toggle
                Button {
                    model.showHiddenFiles.toggle()
                } label: {
                    Image(systemName: model.showHiddenFiles ? "eye.fill" : "eye.slash")
                        .font(.system(size: 11))
                        .foregroundStyle(model.showHiddenFiles ? Color.accentColor : .secondary)
                        .frame(width: 22, height: 22)
                }
                .buttonStyle(.borderless)
                .help(model.showHiddenFiles ? "正在显示隐藏文件" : "隐藏以 . 开头的文件")

                // Sort menu
                Menu {
                    ForEach(SFTPSortField.allCases) { field in
                        Button {
                            if model.sortField == field {
                                model.sortAscending.toggle()
                            } else {
                                model.sortField = field
                                model.sortAscending = true
                            }
                        } label: {
                            HStack {
                                Text(sortFieldTitle(field))
                                if model.sortField == field {
                                    Image(systemName: model.sortAscending ? "chevron.up" : "chevron.down")
                                }
                            }
                        }
                    }
                } label: {
                    Image(systemName: "arrow.up.arrow.down")
                        .font(.system(size: 10))
                        .frame(width: 22, height: 22)
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .help("排序方式")

                // Create / Upload menu
                Menu {
                    Button {
                        newItemName = ""
                        showNewFolderSheet = true
                    } label: {
                        Label("新建文件夹...", systemImage: "folder.badge.plus")
                    }
                    Button {
                        newItemName = ""
                        showNewFileSheet = true
                    } label: {
                        Label("新建空文件...", systemImage: "doc.badge.plus")
                    }
                    Divider()
                    Button {
                        pickAndUploadFiles()
                    } label: {
                        Label("上传文件 / 文件夹...", systemImage: "arrow.up.doc")
                    }
                } label: {
                    Image(systemName: "plus")
                        .font(.system(size: 11, weight: .semibold))
                        .frame(width: 22, height: 22)
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .disabled(model.connectionState != .connected)
                .help("新建或上传")
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)

            // Path Breadcrumb / Direct Jump Bar
            pathBarView
                .padding(.horizontal, 8)
                .padding(.bottom, 6)

            Divider()

            // Main File List / Status Body
            ZStack {
                switch model.connectionState {
                case .idle, .connecting:
                    VStack(spacing: 8) {
                        ProgressView()
                            .controlSize(.small)
                        Text("正在建立原生 SFTP 通道...")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)

                case .disconnected:
                    VStack(spacing: 8) {
                        Image(systemName: "bolt.slash")
                            .font(.system(size: 22))
                            .foregroundStyle(.secondary)
                        Text("SFTP 通道已断开")
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                        Button("重新连接 SFTP") {
                            model.connect()
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)

                case .error(let msg):
                    VStack(spacing: 8) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.system(size: 20))
                            .foregroundStyle(.orange)
                        Text(msg)
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 12)
                        Button("重试连接") {
                            model.connect()
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)

                case .connected:
                    fileListView
                }

                // Drag-and-drop upload visual highlight overlay
                if isDropTargeted && model.connectionState == .connected {
                    RoundedRectangle(cornerRadius: 8)
                        .strokeBorder(Color.accentColor, style: StrokeStyle(lineWidth: 2, dash: [6, 4]))
                        .background(Color.accentColor.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
                        .overlay {
                            VStack(spacing: 6) {
                                Image(systemName: "arrow.up.circle.fill")
                                    .font(.system(size: 24))
                                    .foregroundStyle(Color.accentColor)
                                Text("松开即可上传至 \(model.currentPath)")
                                    .font(.system(size: 11, weight: .medium))
                                    .lineLimit(1)
                                    .truncationMode(.head)
                                    .padding(.horizontal, 12)
                            }
                        }
                        .padding(6)
                        .allowsHitTesting(false)
                }
            }
            .onDrop(of: [.fileURL], isTargeted: $isDropTargeted) { providers in
                handleFileDrop(providers)
            }
        }
        // New Folder Sheet
        .sheet(isPresented: $showNewFolderSheet) {
            SimpleTextPromptSheet(
                title: "新建远程文件夹",
                placeholder: "文件夹名称",
                confirmLabel: "创建",
                text: $newItemName
            ) { name in
                model.createFolder(named: name)
            }
        }
        // New File Sheet
        .sheet(isPresented: $showNewFileSheet) {
            SimpleTextPromptSheet(
                title: "新建远程空文件",
                placeholder: "文件名（如 config.yaml）",
                confirmLabel: "创建",
                text: $newItemName
            ) { name in
                model.createFile(named: name)
            }
        }
        // Rename Sheet
        .sheet(item: $renamingEntry) { entry in
            SimpleTextPromptSheet(
                title: "重命名「\(entry.name)」",
                placeholder: "输入新名称",
                confirmLabel: "重命名",
                text: $renameText
            ) { newName in
                model.rename(entry: entry, to: newName)
            }
        }
        // Chmod Sheet
        .sheet(item: $chmodEntry) { entry in
            ChmodEditorSheet(entry: entry) { newMode in
                model.chmod(entry: entry, permissions: newMode)
            }
        }
        // Delete Confirmation
        .confirmationDialog(
            pendingDeleteEntries.count == 1
                ? "确认永久删除「\(pendingDeleteEntries[0].name)」？"
                : "确认永久删除选中的 \(pendingDeleteEntries.count) 个远程项目？",
            isPresented: Binding(
                get: { !pendingDeleteEntries.isEmpty },
                set: { if !$0 { pendingDeleteEntries = [] } }
            ),
            titleVisibility: .visible
        ) {
            Button("永久删除", role: .destructive) {
                let targets = pendingDeleteEntries
                pendingDeleteEntries = []
                model.delete(entries: targets)
            }
            Button("取消", role: .cancel) {
                pendingDeleteEntries = []
            }
        }
    }

    // MARK: - Path Breadcrumb / Direct Path Input

    @ViewBuilder
    private var pathBarView: some View {
        if isEditingPath {
            HStack(spacing: 4) {
                TextField("/path/to/dir", text: $editablePathText)
                    .textFieldStyle(.plain)
                    .font(.system(size: 11, design: .monospaced))
                    .onSubmit {
                        isEditingPath = false
                        model.navigate(to: editablePathText)
                        appState.focusActiveTerminal(forceOverTextInput: true, delayMs: 40)
                    }
                Button("跳转") {
                    isEditingPath = false
                    model.navigate(to: editablePathText)
                    appState.focusActiveTerminal(forceOverTextInput: true, delayMs: 40)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.mini)
                Button {
                    isEditingPath = false
                    appState.focusActiveTerminal(forceOverTextInput: true, delayMs: 40)
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 9))
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 7)
            .padding(.vertical, 4)
            .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 6))
            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Color.accentColor.opacity(0.6), lineWidth: 1))
        } else {
            HStack(spacing: 4) {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 2) {
                        ForEach(Array(model.breadcrumbSegments.enumerated()), id: \.offset) { idx, seg in
                            if idx > 0 {
                                Image(systemName: "chevron.right")
                                    .font(.system(size: 8))
                                    .foregroundStyle(.tertiary)
                            }
                            Button {
                                model.navigate(to: seg.path)
                            } label: {
                                Text(seg.name)
                                    .font(.system(size: 11, weight: idx == model.breadcrumbSegments.count - 1 ? .semibold : .regular, design: .monospaced))
                                    .foregroundStyle(idx == model.breadcrumbSegments.count - 1 ? .primary : .secondary)
                                    .padding(.horizontal, 3)
                                    .padding(.vertical, 2)
                                    .background(Color.primary.opacity(0.001))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                Button {
                    editablePathText = model.currentPath
                    isEditingPath = true
                } label: {
                    Image(systemName: "pencil")
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .help("输入绝对路径快速跳转")
            }
            .padding(.horizontal, 7)
            .padding(.vertical, 4)
            .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 6))
        }
    }

    // MARK: - File List

    @ViewBuilder
    private var fileListView: some View {
        let items = model.filteredAndSortedEntries

        VStack(spacing: 0) {
            if model.isLoading && items.isEmpty {
                ProgressView()
                    .controlSize(.small)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if items.isEmpty {
                VStack(spacing: 6) {
                    Image(systemName: "tray")
                        .font(.system(size: 20))
                        .foregroundStyle(.tertiary)
                    Text("空目录")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                    Text("可直接从 Finder 拖入文件上传")
                        .font(.system(size: 10))
                        .foregroundStyle(.tertiary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 1) {
                        ForEach(items) { entry in
                            let isSelected = model.selectedEntryIDs.contains(entry.id)
                            SFTPFileRowView(entry: entry, isSelected: isSelected)
                                .onTapGesture(count: 2) {
                                    if entry.isDirectory {
                                        model.navigate(to: entry.fullPath)
                                    } else {
                                        model.openForEditing(entry)
                                    }
                                }
                                .onTapGesture {
                                    if NSEvent.modifierFlags.contains(.command) {
                                        if isSelected {
                                            model.selectedEntryIDs.remove(entry.id)
                                        } else {
                                            model.selectedEntryIDs.insert(entry.id)
                                        }
                                    } else {
                                        model.selectedEntryIDs = [entry.id]
                                    }
                                }
                                .contextMenu {
                                    entryContextMenu(for: entry)
                                }
                        }
                    }
                    .padding(.vertical, 4)
                    .padding(.horizontal, 4)
                }
            }

            // Bottom subtle filter & count bar
            Divider()
            HStack(spacing: 6) {
                Text("\(items.count) 项")
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(.secondary)

                if model.isLoading {
                    ProgressView()
                        .controlSize(.mini)
                        .scaleEffect(0.6)
                }

                Spacer()

                HStack(spacing: 3) {
                    Image(systemName: "line.3.horizontal.decrease")
                        .font(.system(size: 9))
                        .foregroundStyle(.tertiary)
                    TextField("过滤...", text: $model.searchQuery)
                        .textFieldStyle(.plain)
                        .font(.system(size: 10))
                        .frame(width: 85)
                }
                .padding(.horizontal, 5)
                .padding(.vertical, 2)
                .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 4))
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
        }
    }

    @ViewBuilder
    private func entryContextMenu(for entry: SFTPDirectoryEntry) -> some View {
        let targets = selectedTargets(including: entry)

        if entry.isDirectory {
            Button {
                model.navigate(to: entry.fullPath)
            } label: {
                Label("进入目录", systemImage: "folder")
            }
        } else {
            Button {
                model.openForEditing(entry)
            } label: {
                Label("编辑（\(appState.settings.externalEditor.displayName)）", systemImage: "pencil.and.outline")
            }
            Button {
                model.openForEditing(entry, forceBuiltIn: true)
            } label: {
                Label("内置编辑器快速编辑", systemImage: "doc.text")
            }
        }

        Divider()

        Button {
            pickDestinationAndDownload(entries: targets)
        } label: {
            Label(targets.count > 1 ? "下载选中的 \(targets.count) 项到本地..." : "下载到本地...", systemImage: "arrow.down.circle")
        }

        Button {
            pickAndUploadFiles(into: entry.isDirectory ? entry.fullPath : model.currentPath)
        } label: {
            Label(entry.isDirectory ? "上传文件到此目录..." : "上传文件到当前目录...", systemImage: "arrow.up.circle")
        }

        Divider()

        Button {
            renameText = entry.name
            renamingEntry = entry
        } label: {
            Label("重命名...", systemImage: "character.cursor.ibeam")
        }

        Button {
            chmodEntry = entry
        } label: {
            Label("权限管理 (chmod \(entry.attributes.shortOctalPermissions))...", systemImage: "lock.shield")
        }

        Button {
            let pb = NSPasteboard.general
            pb.clearContents()
            pb.setString(entry.fullPath, forType: .string)
            appState.showToast("已复制路径 \(entry.fullPath)", style: .info)
        } label: {
            Label("复制完整路径", systemImage: "doc.on.clipboard")
        }

        Divider()

        Button(role: .destructive) {
            pendingDeleteEntries = targets
        } label: {
            Label(targets.count > 1 ? "删除选中的 \(targets.count) 项" : "删除", systemImage: "trash")
        }
    }

    private func selectedTargets(including clicked: SFTPDirectoryEntry) -> [SFTPDirectoryEntry] {
        if model.selectedEntryIDs.contains(clicked.id) && model.selectedEntryIDs.count > 1 {
            return model.entries.filter { model.selectedEntryIDs.contains($0.id) }
        }
        return [clicked]
    }

    private func sortFieldTitle(_ field: SFTPSortField) -> String {
        switch field {
        case .name: return "按名称排序"
        case .size: return "按大小排序"
        case .modified: return "按修改时间排序"
        }
    }

    private func pickAndUploadFiles(into remoteDir: String? = nil) {
        let panel = NSOpenPanel()
        panel.title = "选择要上传的文件或文件夹"
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        if panel.runModal() == .OK, !panel.urls.isEmpty {
            model.uploadLocalURLs(panel.urls, into: remoteDir)
        }
    }

    private func pickDestinationAndDownload(entries: [SFTPDirectoryEntry]) {
        let panel = NSOpenPanel()
        panel.title = "选择本地保存目录"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = "下载到此处"
        if panel.runModal() == .OK, let dirURL = panel.url {
            model.downloadEntries(entries, to: dirURL)
        }
    }

    private func handleFileDrop(_ providers: [NSItemProvider]) -> Bool {
        guard model.connectionState == .connected else { return false }
        let fileProviders = providers.filter { $0.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) }
        guard !fileProviders.isEmpty else { return false }

        Task {
            var urls: [URL] = []
            for provider in fileProviders {
                if let url = await loadFileURL(from: provider) {
                    urls.append(url)
                }
            }
            if !urls.isEmpty {
                model.uploadLocalURLs(urls)
            }
        }
        return true
    }

    private func loadFileURL(from provider: NSItemProvider) async -> URL? {
        await withCheckedContinuation { continuation in
            provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                if let data = item as? Data,
                   let str = String(data: data, encoding: .utf8),
                   let url = URL(string: str) {
                    continuation.resume(returning: url)
                } else if let url = item as? URL {
                    continuation.resume(returning: url)
                } else {
                    continuation.resume(returning: nil)
                }
            }
        }
    }
}

private struct SFTPFileRowView: View {
    let entry: SFTPDirectoryEntry
    let isSelected: Bool
    @State private var isHovering = false

    var body: some View {
        let iconInfo = Formatters.iconName(for: entry)

        HStack(spacing: 6) {
            Image(systemName: iconInfo.name)
                .font(.system(size: 12))
                .foregroundStyle(iconInfo.color)
                .frame(width: 16)

            VStack(alignment: .leading, spacing: 1) {
                Text(entry.name)
                    .font(.system(size: 12))
                    .foregroundStyle(entry.isHidden ? .secondary : .primary)
                    .lineLimit(1)
                    .truncationMode(.middle)

                HStack(spacing: 6) {
                    if !entry.isDirectory {
                        Text(Formatters.fileSize(entry.size))
                    } else {
                        Text("目录")
                    }
                    Text(entry.attributes.shortOctalPermissions)
                    if let mod = entry.attributes.modifiedDate {
                        Text(Formatters.shortDate.string(from: mod))
                    }
                }
                .font(.system(size: 9.5, design: .monospaced))
                .foregroundStyle(.tertiary)
                .lineLimit(1)
            }

            Spacer(minLength: 0)
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 4)
        .background(
            RoundedRectangle(cornerRadius: 5)
                .fill(isSelected ? Color.accentColor.opacity(0.22) : (isHovering ? Color.primary.opacity(0.06) : Color.clear))
        )
        .contentShape(Rectangle())
        .onHover { isHovering = $0 }
    }
}

// MARK: - Transfer Queue Drawer

private struct SFTPTransferQueueView: View {
    @EnvironmentObject private var appState: AppState
    @State private var isExpanded: Bool = true

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Button {
                    withAnimation(.easeInOut(duration: 0.15)) {
                        isExpanded.toggle()
                    }
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: isExpanded ? "chevron.down" : "chevron.up")
                            .font(.system(size: 9, weight: .bold))
                        Text("传输队列 (\(appState.transfers.count))")
                            .font(.system(size: 11, weight: .semibold))
                        if appState.activeTransfersCount > 0 {
                            ProgressView()
                                .controlSize(.mini)
                                .scaleEffect(0.6)
                        }
                    }
                }
                .buttonStyle(.plain)

                Spacer()

                if appState.transfers.contains(where: { !$0.isActive }) {
                    Button("清空已完成") {
                        appState.clearFinishedTransfers()
                    }
                    .buttonStyle(.link)
                    .font(.system(size: 10))
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(Color.primary.opacity(0.04))

            if isExpanded {
                ScrollView {
                    LazyVStack(spacing: 6) {
                        ForEach(appState.transfers) { item in
                            transferRow(item)
                        }
                    }
                    .padding(8)
                }
                .frame(maxHeight: 150)
            }
        }
    }

    private func transferRow(_ item: SFTPTransferItem) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 5) {
                Image(systemName: item.direction == .upload ? "arrow.up.circle.fill" : "arrow.down.circle.fill")
                    .font(.system(size: 11))
                    .foregroundStyle(item.direction == .upload ? .blue : .green)

                Text(item.fileName)
                    .font(.system(size: 11, weight: .medium))
                    .lineLimit(1)
                    .truncationMode(.middle)

                Spacer()

                statusAccessory(item)
            }

            if item.isActive {
                ProgressView(value: item.progress)
                    .progressViewStyle(.linear)
                    .controlSize(.small)

                HStack {
                    Text("\(Formatters.fileSize(UInt64(max(0, item.bytesTransferred)))) / \(Formatters.fileSize(UInt64(max(0, item.totalBytes))))")
                    Spacer()
                    Text(item.isPaused ? "已暂停" : Formatters.transferSpeed(item.bytesPerSecond))
                }
                .font(.system(size: 9.5, design: .monospaced))
                .foregroundStyle(.secondary)
            } else if case .failed(let err) = item.status {
                Text(err)
                    .font(.system(size: 9.5))
                    .foregroundStyle(.red)
                    .lineLimit(1)
            }
        }
        .padding(6)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 6))
    }

    @ViewBuilder
    private func statusAccessory(_ item: SFTPTransferItem) -> some View {
        switch item.status {
        case .queued, .running:
            Button { appState.pauseOrResume(item.id) } label: {
                Image(systemName: item.isPaused ? "play.circle.fill" : "pause.circle.fill")
                    .font(.system(size: 16)).frame(width: 22, height: 22)
            }
            .buttonStyle(.plain)
            .help(item.isPaused ? "继续传输" : "暂停传输")
            Button {
                appState.cancelTransfer(id: item.id)
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .font(.system(size: 16)).frame(width: 22, height: 22)
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .help("取消传输")
        case .completed:
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 11))
                .foregroundStyle(.green)
        case .cancelled:
            Text("已取消")
                .font(.system(size: 9.5))
                .foregroundStyle(.secondary)
        case .failed:
            Button(appState.canResume(item.id) ? "续传" : "重试") { appState.retryTransfer(item) }
                .controlSize(.small)
        }
    }
}

// MARK: - Helper Sheets (Rename / Create / Chmod)

private struct SimpleTextPromptSheet: View {
    @Environment(\.dismiss) private var dismiss
    let title: String
    let placeholder: String
    let confirmLabel: String
    @Binding var text: String
    let onConfirm: (String) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(title)
                .font(.system(size: 14, weight: .semibold))
            TextField(placeholder, text: $text)
                .textFieldStyle(.roundedBorder)
                .onSubmit { submit() }
            HStack {
                Spacer()
                Button("取消") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(confirmLabel) { submit() }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                    .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(18)
        .frame(width: 340)
    }

    private func submit() {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        onConfirm(trimmed)
        dismiss()
    }
}

private struct ChmodEditorSheet: View {
    @Environment(\.dismiss) private var dismiss
    let entry: SFTPDirectoryEntry
    let onApply: (UInt32) -> Void

    @State private var mode: UInt32 = 0o644

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Image(systemName: "lock.shield.fill")
                    .foregroundStyle(Color.accentColor)
                VStack(alignment: .leading, spacing: 1) {
                    Text("修改文件权限 (chmod)")
                        .font(.system(size: 14, weight: .semibold))
                    Text(entry.name)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(.secondary)
                }
            }

            Grid(alignment: .leading, horizontalSpacing: 18, verticalSpacing: 10) {
                GridRow {
                    Text("").frame(width: 70)
                    Text("读取 (r)").font(.caption.weight(.semibold))
                    Text("写入 (w)").font(.caption.weight(.semibold))
                    Text("执行 (x)").font(.caption.weight(.semibold))
                }
                permissionRow(label: "所有者", rBit: 0o400, wBit: 0o200, xBit: 0o100)
                permissionRow(label: "用户组", rBit: 0o040, wBit: 0o020, xBit: 0o010)
                permissionRow(label: "其他用户", rBit: 0o004, wBit: 0o002, xBit: 0o001)
            }
            .padding(12)
            .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 8))

            HStack {
                Text("八进制值：")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                Text(String(format: "%03o", mode & 0o777))
                    .font(.system(size: 14, weight: .bold, design: .monospaced))
                    .foregroundStyle(Color.accentColor)
                Text("(\(symbolicPreview))")
                    .font(.system(size: 12, design: .monospaced))
                    .foregroundStyle(.secondary)
                Spacer()
            }

            HStack {
                Spacer()
                Button("取消") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("应用权限") {
                    onApply(mode & 0o777)
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(18)
        .frame(width: 360)
        .onAppear {
            mode = (entry.attributes.permissions ?? 0o644) & 0o777
        }
    }

    private func permissionRow(label: String, rBit: UInt32, wBit: UInt32, xBit: UInt32) -> some View {
        GridRow {
            Text(label)
                .font(.system(size: 12))
                .frame(width: 70, alignment: .leading)
            Toggle("", isOn: bitBinding(rBit)).labelsHidden()
            Toggle("", isOn: bitBinding(wBit)).labelsHidden()
            Toggle("", isOn: bitBinding(xBit)).labelsHidden()
        }
    }

    private func bitBinding(_ bit: UInt32) -> Binding<Bool> {
        Binding(
            get: { (mode & bit) != 0 },
            set: { enabled in
                if enabled {
                    mode |= bit
                } else {
                    mode &= ~bit
                }
            }
        )
    }

    private var symbolicPreview: String {
        let bits: [(UInt32, Character)] = [
            (0o400, "r"), (0o200, "w"), (0o100, "x"),
            (0o040, "r"), (0o020, "w"), (0o010, "x"),
            (0o004, "r"), (0o002, "w"), (0o001, "x")
        ]
        return String(bits.map { (mode & $0.0) != 0 ? $0.1 : "-" })
    }
}
