import AppKit
import Foundation
import MobaMacCore

public enum SFTPConnectionState: Equatable {
    case idle
    case connecting
    case connected
    case disconnected
    case error(String)
}

public enum SFTPSortField: String, CaseIterable, Identifiable {
    case name
    case size
    case modified

    public var id: String { rawValue }
}

@MainActor
public final class SFTPBrowserViewModel: ObservableObject {
    public let tabId: UUID
    public let session: SessionConfig
    private let sshSpec: SSHLaunchSpec
    private let baseEnvironment: [String: String]
    private weak var appState: AppState?

    @Published public private(set) var connectionState: SFTPConnectionState = .idle
    @Published public var currentPath: String = "/"
    @Published public private(set) var homePath: String = "/"
    @Published public private(set) var entries: [SFTPDirectoryEntry] = []
    @Published public var sortField: SFTPSortField = .name
    @Published public var sortAscending: Bool = true
    @Published public var searchQuery: String = ""
    @Published public var selectedEntryIDs: Set<String> = []
    @Published public var autoFollowEnabled: Bool
    @Published public var showHiddenFiles: Bool
    @Published public private(set) var isLoading: Bool = false
    @Published public var errorMessage: String?

    private let client = SFTPClient()
    private let remoteEditWatcher = RemoteEditWatcher()
    private var followTask: Task<Void, Never>?
    private var lastAutoFollowedPath: String?

    public init(
        tabId: UUID,
        session: SessionConfig,
        sshSpec: SSHLaunchSpec,
        environment: [String: String],
        appState: AppState
    ) {
        self.tabId = tabId
        self.session = session
        self.sshSpec = sshSpec
        self.baseEnvironment = environment
        self.appState = appState
        self.autoFollowEnabled = appState.settings.sftpAutoFollow
        self.showHiddenFiles = appState.settings.sftpShowHiddenFiles
    }

    public var filteredAndSortedEntries: [SFTPDirectoryEntry] {
        let query = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let filtered = entries.filter { entry in
            if !showHiddenFiles && entry.isHidden {
                return false
            }
            if !query.isEmpty && !entry.name.lowercased().contains(query) {
                return false
            }
            return true
        }

        return filtered.sorted { lhs, rhs in
            // Always group directories above files
            if lhs.isDirectory != rhs.isDirectory {
                return lhs.isDirectory
            }
            let cmp: Bool
            switch sortField {
            case .name:
                cmp = lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
            case .size:
                if lhs.size == rhs.size {
                    cmp = lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
                } else {
                    cmp = lhs.size < rhs.size
                }
            case .modified:
                if lhs.modifiedDate == rhs.modifiedDate {
                    cmp = lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
                } else {
                    cmp = lhs.modifiedDate < rhs.modifiedDate
                }
            }
            return sortAscending ? cmp : !cmp
        }
    }

    public var breadcrumbSegments: [(name: String, path: String)] {
        let normalized = CWDTracker.normalizePath(currentPath)
        if normalized == "/" {
            return [("/", "/")]
        }
        var segments: [(String, String)] = [("/", "/")]
        var running = ""
        for part in normalized.split(separator: "/") {
            running += "/\(part)"
            segments.append((String(part), running))
        }
        return segments
    }

    public func connect(initialPath: String? = nil) {
        if case .connecting = connectionState { return }
        if case .connected = connectionState { return }

        connectionState = .connecting
        errorMessage = nil
        isLoading = true

        let targetInitial = initialPath ?? (session.ssh.sftpInitialPath.isEmpty ? nil : session.ssh.sftpInitialPath)
        let spec = sshSpec
        let env = baseEnvironment

        Task { [weak self] in
            guard let self else { return }
            do {
                try await self.client.connect(spec: spec, extraEnvironment: env)
                let resolvedHome = try await self.client.realpath(".")
                self.homePath = resolvedHome

                let startPath: String
                if let custom = targetInitial, !custom.isEmpty {
                    startPath = (try? await self.client.realpath(custom)) ?? resolvedHome
                } else {
                    startPath = resolvedHome
                }

                let list = try await self.client.listDirectory(startPath)
                self.currentPath = startPath
                self.entries = list
                self.connectionState = .connected
                self.isLoading = false
                self.errorMessage = nil

                // Notify owning tab of resolved home directory for relative `cd` tracking
                self.appState?.notifySFTPHomesResolved(tabId: self.tabId, homePath: resolvedHome, currentPath: startPath)
            } catch {
                self.connectionState = .error(error.localizedDescription)
                self.errorMessage = error.localizedDescription
                self.isLoading = false
            }
        }
    }

    public func disconnect() {
        followTask?.cancel()
        followTask = nil
        remoteEditWatcher.stopAll()
        connectionState = .disconnected
        Task { [client] in
            await client.disconnect()
        }
    }

    public func refresh() {
        guard case .connected = connectionState else {
            connect(initialPath: currentPath == "/" ? nil : currentPath)
            return
        }
        loadDirectory(currentPath)
    }

    public func navigate(to rawPath: String) {
        let trimmed = rawPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let resolvedInput: String
        if trimmed == "~" {
            resolvedInput = homePath
        } else if trimmed.hasPrefix("~/") {
            resolvedInput = SFTPClient.joinRemotePath(homePath, String(trimmed.dropFirst(2)))
        } else if trimmed.hasPrefix("/") {
            resolvedInput = CWDTracker.normalizePath(trimmed)
        } else {
            resolvedInput = CWDTracker.normalizePath(SFTPClient.joinRemotePath(currentPath, trimmed))
        }
        loadDirectory(resolvedInput)
    }

    public func navigateUp() {
        let normalized = CWDTracker.normalizePath(currentPath)
        guard normalized != "/" else { return }
        let parent = (normalized as NSString).deletingLastPathComponent
        loadDirectory(parent.isEmpty ? "/" : parent)
    }

    public func navigateHome() {
        loadDirectory(homePath)
    }

    /// Called by terminal CWD tracking when Auto-Follow is active.
    public func followTerminalDirectory(_ candidatePath: String) {
        guard autoFollowEnabled else { return }
        guard case .connected = connectionState else { return }

        let normalized = CWDTracker.normalizePath(candidatePath)
        guard normalized != currentPath, normalized != lastAutoFollowedPath else { return }

        followTask?.cancel()
        followTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(220))
            guard !Task.isCancelled, let self else { return }
            do {
                let real = try await self.client.realpath(normalized)
                guard !Task.isCancelled, real != self.currentPath else { return }
                let attrs = try await self.client.stat(real, followSymlinks: true)
                guard attrs.isDirectory else { return }
                let list = try await self.client.listDirectory(real)
                guard !Task.isCancelled else { return }
                self.lastAutoFollowedPath = real
                self.currentPath = real
                self.entries = list
                self.selectedEntryIDs.removeAll()
                self.errorMessage = nil
            } catch {
                // Silent ignore for speculative prompt/cd candidates that do not exist remotely
            }
        }
    }

    private func loadDirectory(_ path: String) {
        guard case .connected = connectionState else { return }
        isLoading = true
        errorMessage = nil

        Task { [weak self] in
            guard let self else { return }
            do {
                let real = try await self.client.realpath(path)
                let list = try await self.client.listDirectory(real)
                self.currentPath = real
                self.entries = list
                self.selectedEntryIDs.removeAll()
                self.isLoading = false
            } catch {
                self.errorMessage = error.localizedDescription
                self.isLoading = false
                self.appState?.showToast(error.localizedDescription, style: .error)
            }
        }
    }

    // MARK: - File Operations

    public func createFolder(named name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.contains("/") else { return }
        let remotePath = SFTPClient.joinRemotePath(currentPath, trimmed)
        Task { [weak self] in
            guard let self else { return }
            do {
                try await self.client.mkdir(remotePath)
                self.appState?.showToast("已创建目录 \(trimmed)", style: .success)
                self.refresh()
            } catch {
                self.appState?.showToast(error.localizedDescription, style: .error)
            }
        }
    }

    public func createFile(named name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.contains("/") else { return }
        let remotePath = SFTPClient.joinRemotePath(currentPath, trimmed)
        Task { [weak self] in
            guard let self else { return }
            do {
                try await self.client.createEmptyFile(remotePath)
                self.appState?.showToast("已创建文件 \(trimmed)", style: .success)
                self.refresh()
            } catch {
                self.appState?.showToast(error.localizedDescription, style: .error)
            }
        }
    }

    public func rename(entry: SFTPDirectoryEntry, to newName: String) {
        let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != entry.name, !trimmed.contains("/") else { return }
        let parent = (entry.fullPath as NSString).deletingLastPathComponent
        let targetPath = SFTPClient.joinRemotePath(parent.isEmpty ? "/" : parent, trimmed)

        Task { [weak self] in
            guard let self else { return }
            do {
                try await self.client.rename(from: entry.fullPath, to: targetPath)
                self.appState?.showToast("已重命名为 \(trimmed)", style: .success)
                self.refresh()
            } catch {
                self.appState?.showToast(error.localizedDescription, style: .error)
            }
        }
    }

    public func delete(entries targets: [SFTPDirectoryEntry]) {
        guard !targets.isEmpty else { return }
        Task { [weak self] in
            guard let self else { return }
            var deletedCount = 0
            for entry in targets {
                do {
                    if entry.attributes.isDirectory {
                        try await self.client.removeRecursive(entry.fullPath)
                    } else {
                        try await self.client.removeFile(entry.fullPath)
                    }
                    deletedCount += 1
                } catch {
                    self.appState?.showToast("删除 \(entry.name) 失败：\(error.localizedDescription)", style: .error)
                }
            }
            if deletedCount > 0 {
                self.appState?.showToast("已删除 \(deletedCount) 项", style: .success)
                self.refresh()
            }
        }
    }

    public func chmod(entry: SFTPDirectoryEntry, permissions: UInt32) {
        Task { [weak self] in
            guard let self else { return }
            do {
                try await self.client.chmod(entry.fullPath, permissions: permissions)
                let octal = String(format: "%03o", permissions & 0o777)
                self.appState?.showToast("已将 \(entry.name) 权限修改为 \(octal)", style: .success)
                self.refresh()
            } catch {
                self.appState?.showToast("修改权限失败：\(error.localizedDescription)", style: .error)
            }
        }
    }

    // MARK: - Uploads & Downloads

    public func uploadLocalURLs(_ urls: [URL], into targetRemoteDir: String? = nil) {
        guard case .connected = connectionState, !urls.isEmpty else { return }
        let destDir = targetRemoteDir ?? currentPath
        guard let appState else { return }

        for url in urls {
            let fileName = url.lastPathComponent
            let remoteDest = SFTPClient.joinRemotePath(destDir, fileName)
            let localSize = Self.computeLocalSize(url)

            let transfer = SFTPTransferItem(
                sessionId: session.id,
                direction: .upload,
                fileName: fileName,
                localPath: url.path,
                remotePath: remoteDest,
                bytesTransferred: 0,
                totalBytes: localSize,
                status: .running
            )
            let transferId = transfer.id
            let startTime = Date()

            let task = Task { [weak self, weak appState] in
                guard let self, let appState else { return }
                do {
                    try await self.client.uploadItem(localURL: url, intoRemoteDirectory: destDir) { [weak appState] sent, total in
                        let elapsed = max(0.1, Date().timeIntervalSince(startTime))
                        let speed = Double(sent) / elapsed
                        Task { @MainActor in
                            appState?.updateTransfer(
                                id: transferId,
                                bytesTransferred: sent,
                                totalBytes: max(total, localSize),
                                speed: speed
                            )
                        }
                    }
                    appState.finishTransfer(id: transferId, status: .completed)
                    appState.showToast("已上传 \(fileName)", style: .success)
                    if destDir == self.currentPath {
                        self.refresh()
                    }
                } catch is CancellationError {
                    appState.finishTransfer(id: transferId, status: .cancelled)
                } catch {
                    if let sftpErr = error as? SFTPError, sftpErr == .cancelled {
                        appState.finishTransfer(id: transferId, status: .cancelled)
                    } else {
                        appState.finishTransfer(id: transferId, status: .failed(error.localizedDescription))
                        appState.showToast("上传 \(fileName) 失败：\(error.localizedDescription)", style: .error)
                    }
                }
            }

            appState.registerTransfer(transfer, task: task)
        }
    }

    public func downloadEntries(_ entries: [SFTPDirectoryEntry], to destinationDirectory: URL) {
        guard case .connected = connectionState, !entries.isEmpty else { return }
        guard let appState else { return }

        for entry in entries {
            let localDest = destinationDirectory.appendingPathComponent(entry.name)
            let transfer = SFTPTransferItem(
                sessionId: session.id,
                direction: .download,
                fileName: entry.name,
                localPath: localDest.path,
                remotePath: entry.fullPath,
                bytesTransferred: 0,
                totalBytes: Int64(entry.size),
                status: .running
            )
            let transferId = transfer.id
            let startTime = Date()

            let task = Task { [weak self, weak appState] in
                guard let self, let appState else { return }
                do {
                    try await self.client.downloadItem(
                        remotePath: entry.fullPath,
                        toLocalURL: localDest
                    ) { [weak appState] received, total in
                        let elapsed = max(0.1, Date().timeIntervalSince(startTime))
                        let speed = Double(received) / elapsed
                        Task { @MainActor in
                            appState?.updateTransfer(
                                id: transferId,
                                bytesTransferred: received,
                                totalBytes: max(total, Int64(entry.size)),
                                speed: speed
                            )
                        }
                    }
                    appState.finishTransfer(id: transferId, status: .completed)
                    appState.showToast("已下载 \(entry.name)", style: .success)
                } catch is CancellationError {
                    appState.finishTransfer(id: transferId, status: .cancelled)
                } catch {
                    if let sftpErr = error as? SFTPError, sftpErr == .cancelled {
                        appState.finishTransfer(id: transferId, status: .cancelled)
                    } else {
                        appState.finishTransfer(id: transferId, status: .failed(error.localizedDescription))
                        appState.showToast("下载 \(entry.name) 失败：\(error.localizedDescription)", style: .error)
                    }
                }
            }

            appState.registerTransfer(transfer, task: task)
        }
    }

    // MARK: - Remote File Editing (Built-in & External Editor with Auto-Upload)

    public func openForEditing(_ entry: SFTPDirectoryEntry, forceBuiltIn: Bool = false) {
        guard !entry.isDirectory else {
            navigate(to: entry.fullPath)
            return
        }
        guard let appState else { return }

        if forceBuiltIn || appState.settings.externalEditor == .builtIn {
            openInBuiltInEditor(entry)
        } else {
            openInExternalEditor(entry, settings: appState.settings)
        }
    }

    public func openInBuiltInEditor(_ entry: SFTPDirectoryEntry) {
        guard let appState else { return }
        if entry.size > 4 * 1024 * 1024 {
            appState.showToast("文件超过 4 MB，请使用外部编辑器或下载后查看", style: .warning)
            return
        }

        Task { [weak self, weak appState] in
            guard let self, let appState else { return }
            do {
                let data = try await self.client.readFileToData(entry.fullPath, maxBytes: 4 * 1024 * 1024)
                guard let content = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) else {
                    appState.showToast("该文件不是可编辑的文本文件", style: .warning)
                    return
                }
                let doc = BuiltInEditorDocument(
                    tabId: self.tabId,
                    sessionName: self.session.name,
                    remotePath: entry.fullPath,
                    fileName: entry.name,
                    content: content,
                    onSave: { [weak self] newText in
                        guard let self else { throw SFTPError.notConnected }
                        let outData = Data(newText.utf8)
                        try await self.client.writeData(outData, to: entry.fullPath)
                        await MainActor.run {
                            self.refresh()
                        }
                    }
                )
                appState.builtInEditor = doc
            } catch {
                appState.showToast("读取远程文件失败：\(error.localizedDescription)", style: .error)
            }
        }
    }

    public func openInExternalEditor(_ entry: SFTPDirectoryEntry, settings: AppSettings) {
        guard let appState else { return }
        let baseDir = appState.persistence.paths.remoteEditDirectory
        let sessionName = session.name
        let sessionId = session.id

        Task { [weak self, weak appState] in
            guard let self, let appState else { return }
            do {
                let (watchDir, localFile) = try self.remoteEditWatcher.prepareLocalPath(
                    baseDirectory: baseDir,
                    sessionId: sessionId,
                    remotePath: entry.fullPath
                )
                try await self.client.downloadFile(remotePath: entry.fullPath, localURL: localFile)

                let editSession = RemoteEditSession(
                    sessionName: sessionName,
                    remotePath: entry.fullPath,
                    localURL: localFile,
                    watchDirectoryURL: watchDir
                )

                self.remoteEditWatcher.startWatching(session: editSession) { [weak self, weak appState] changedSession in
                    guard let self else { return }
                    Task { [weak self, weak appState] in
                        guard let self else { return }
                        do {
                            try await self.client.uploadFile(
                                localURL: changedSession.localURL,
                                remotePath: changedSession.remotePath
                            )
                            await MainActor.run {
                                appState?.showToast(
                                    "已自动回传 \(changedSession.localURL.lastPathComponent) 到 \(changedSession.sessionName)",
                                    style: .success
                                )
                                self.refresh()
                            }
                        } catch {
                            await MainActor.run {
                                appState?.showToast(
                                    "自动回传 \(changedSession.localURL.lastPathComponent) 失败：\(error.localizedDescription)",
                                    style: .error
                                )
                            }
                        }
                    }
                }

                Self.launchExternalEditor(for: localFile, settings: settings)
                appState.showToast("已打开 \(entry.name)（保存后将自动回传服务器）", style: .info)
            } catch {
                appState.showToast("打开远程文件失败：\(error.localizedDescription)", style: .error)
            }
        }
    }

    private static func launchExternalEditor(for fileURL: URL, settings: AppSettings) {
        let workspace = NSWorkspace.shared
        var appURL: URL?

        switch settings.externalEditor {
        case .builtIn:
            break
        case .custom:
            let path = settings.customEditorPath.trimmingCharacters(in: .whitespacesAndNewlines)
            if !path.isEmpty && FileManager.default.fileExists(atPath: path) {
                appURL = URL(fileURLWithPath: path)
            }
        default:
            if let bundleId = settings.externalEditor.appBundleIdentifier {
                appURL = workspace.urlForApplication(withBundleIdentifier: bundleId)
            }
            if appURL == nil, let appName = settings.externalEditor.defaultAppName {
                let candidate = URL(fileURLWithPath: "/Applications/\(appName).app")
                if FileManager.default.fileExists(atPath: candidate.path) {
                    appURL = candidate
                }
            }
        }

        if let appURL {
            let config = NSWorkspace.OpenConfiguration()
            workspace.open([fileURL], withApplicationAt: appURL, configuration: config)
        } else {
            workspace.open(fileURL)
        }
    }

    private static func computeLocalSize(_ url: URL) -> Int64 {
        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: url.path, isDirectory: &isDir) else { return 0 }
        if !isDir.boolValue {
            let attrs = try? fm.attributesOfItem(atPath: url.path)
            return (attrs?[.size] as? NSNumber)?.int64Value ?? 0
        }
        var total: Int64 = 0
        if let enumerator = fm.enumerator(at: url, includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey]) {
            for case let fileURL as URL in enumerator {
                if let values = try? fileURL.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey]),
                   values.isRegularFile == true {
                    total += Int64(values.fileSize ?? 0)
                }
            }
        }
        return total
    }
}
