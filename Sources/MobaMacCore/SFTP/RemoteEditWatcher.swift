import Foundation
import Darwin

public struct RemoteEditSession: Identifiable, Sendable {
    public let id: UUID
    public let sessionName: String
    public let remotePath: String
    public let localURL: URL
    public let watchDirectoryURL: URL

    public init(
        id: UUID = UUID(),
        sessionName: String,
        remotePath: String,
        localURL: URL,
        watchDirectoryURL: URL
    ) {
        self.id = id
        self.sessionName = sessionName
        self.remotePath = remotePath
        self.localURL = localURL
        self.watchDirectoryURL = watchDirectoryURL
    }
}

/// Watches locally cached copies of remote SFTP files opened in external editors
/// and triggers automatic re-upload whenever the user saves (`Cmd+S`).
/// Watches the isolated per-file directory so both in-place saves AND atomic-rename saves
/// (VS Code, Cursor, Zed, TextEdit, Vim) are reliably detected.
public final class RemoteEditWatcher: @unchecked Sendable {
    public typealias SaveHandler = @Sendable (RemoteEditSession) async -> Void

    private final class WatchHandle {
        let session: RemoteEditSession
        let dirFD: CInt
        let dirSource: DispatchSourceFileSystemObject
        var fileFD: CInt
        var fileSource: DispatchSourceFileSystemObject?
        var lastModDate: Date?
        var lastFileSize: Int64
        var debounceWorkItem: DispatchWorkItem?

        init(
            session: RemoteEditSession,
            dirFD: CInt,
            dirSource: DispatchSourceFileSystemObject,
            fileFD: CInt,
            fileSource: DispatchSourceFileSystemObject?,
            lastModDate: Date?,
            lastFileSize: Int64
        ) {
            self.session = session
            self.dirFD = dirFD
            self.dirSource = dirSource
            self.fileFD = fileFD
            self.fileSource = fileSource
            self.lastModDate = lastModDate
            self.lastFileSize = lastFileSize
        }

        func cancel() {
            debounceWorkItem?.cancel()
            dirSource.cancel()
            fileSource?.cancel()
        }
    }

    private let queue = DispatchQueue(label: "com.mobamac.sftp.remoteedit")
    private let lock = NSLock()
    private var handles: [UUID: WatchHandle] = [:]

    public init() {}

    deinit {
        stopAll()
    }

    public func prepareLocalPath(
        baseDirectory: URL,
        sessionId: UUID,
        remotePath: String
    ) throws -> (watchDir: URL, localFile: URL) {
        let filename = URL(fileURLWithPath: remotePath).lastPathComponent
        let safeName = filename.isEmpty ? "remote-file" : filename
        let token = String(UUID().uuidString.prefix(8)).lowercased()
        let watchDir = baseDirectory
            .appendingPathComponent(sessionId.uuidString, isDirectory: true)
            .appendingPathComponent(token, isDirectory: true)
        try FileManager.default.createDirectory(at: watchDir, withIntermediateDirectories: true)
        return (watchDir, watchDir.appendingPathComponent(safeName))
    }

    public func startWatching(
        session: RemoteEditSession,
        onSave: @escaping SaveHandler
    ) {
        stopWatching(id: session.id)

        let dirFD = open(session.watchDirectoryURL.path, O_EVTONLY)
        guard dirFD >= 0 else { return }

        let initialMeta = Self.fileMetadata(at: session.localURL)

        let dirSource = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: dirFD,
            eventMask: [.write, .rename, .extend, .attrib],
            queue: queue
        )
        dirSource.setCancelHandler {
            close(dirFD)
        }

        let fileFD = open(session.localURL.path, O_EVTONLY)
        var fileSource: DispatchSourceFileSystemObject?
        if fileFD >= 0 {
            let fs = DispatchSource.makeFileSystemObjectSource(
                fileDescriptor: fileFD,
                eventMask: [.write, .rename, .extend, .attrib, .delete],
                queue: queue
            )
            fs.setCancelHandler {
                close(fileFD)
            }
            fileSource = fs
        }

        let handle = WatchHandle(
            session: session,
            dirFD: dirFD,
            dirSource: dirSource,
            fileFD: fileFD,
            fileSource: fileSource,
            lastModDate: initialMeta.modDate,
            lastFileSize: initialMeta.size
        )

        let triggerCheck: () -> Void = { [weak self] in
            self?.scheduleDebouncedCheck(for: session.id, onSave: onSave)
        }

        dirSource.setEventHandler(handler: triggerCheck)
        fileSource?.setEventHandler(handler: triggerCheck)

        lock.withLock {
            handles[session.id] = handle
        }

        dirSource.resume()
        fileSource?.resume()
    }

    private func scheduleDebouncedCheck(for id: UUID, onSave: @escaping SaveHandler) {
        let handle: WatchHandle? = lock.withLock { handles[id] }
        guard let handle else { return }

        handle.debounceWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.evaluateChangeAndUpload(for: id, onSave: onSave)
        }
        handle.debounceWorkItem = work
        queue.asyncAfter(deadline: .now() + 0.30, execute: work)
    }

    private func evaluateChangeAndUpload(for id: UUID, onSave: @escaping SaveHandler) {
        let sessionToUpload: RemoteEditSession? = lock.withLock {
            guard let handle = handles[id] else { return nil }
            guard FileManager.default.fileExists(atPath: handle.session.localURL.path) else {
                return nil
            }
            let current = Self.fileMetadata(at: handle.session.localURL)
            let changed = (current.modDate != handle.lastModDate) || (current.size != handle.lastFileSize)
            guard changed else { return nil }
            handle.lastModDate = current.modDate
            handle.lastFileSize = current.size
            return handle.session
        }

        guard let session = sessionToUpload else { return }

        // Re-attach direct file descriptor if the editor performed an atomic rename
        reattachFileSourceIfNeeded(for: id, onSave: onSave)

        Task.detached {
            await onSave(session)
        }
    }

    private func reattachFileSourceIfNeeded(for id: UUID, onSave: @escaping SaveHandler) {
        lock.withLock {
            guard let handle = handles[id] else { return }
            handle.fileSource?.cancel()
            let newFD = open(handle.session.localURL.path, O_EVTONLY)
            handle.fileFD = newFD
            if newFD >= 0 {
                let fs = DispatchSource.makeFileSystemObjectSource(
                    fileDescriptor: newFD,
                    eventMask: [.write, .rename, .extend, .attrib, .delete],
                    queue: queue
                )
                fs.setEventHandler { [weak self] in
                    self?.scheduleDebouncedCheck(for: id, onSave: onSave)
                }
                fs.setCancelHandler {
                    close(newFD)
                }
                handle.fileSource = fs
                fs.resume()
            } else {
                handle.fileSource = nil
            }
        }
    }

    public func stopWatching(id: UUID) {
        let removed: WatchHandle? = lock.withLock {
            handles.removeValue(forKey: id)
        }
        removed?.cancel()
    }

    public func stopAll() {
        let all: [WatchHandle] = lock.withLock {
            let values = Array(handles.values)
            handles.removeAll()
            return values
        }
        for handle in all {
            handle.cancel()
        }
    }

    private static func fileMetadata(at url: URL) -> (modDate: Date?, size: Int64) {
        let attrs = try? FileManager.default.attributesOfItem(atPath: url.path)
        let mod = attrs?[.modificationDate] as? Date
        let size = (attrs?[.size] as? NSNumber)?.int64Value ?? 0
        return (mod, size)
    }
}
