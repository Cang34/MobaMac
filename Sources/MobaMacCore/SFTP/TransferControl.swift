import Foundation

/// Per-job state survives channel reconnects within this run. Only contiguous acknowledged
/// blocks are resumable, regardless of the order in which the server replies.
public final class TransferControl: @unchecked Sendable {
    public let hostKey: String
    private let rate: Double
    private let lock = NSLock()
    private var paused = false
    private var singleFile = true
    func markDirectory() { lock.withLock { singleFile = false } }
    private var deadline: TimeInterval = 0
    private var checkpoint: Checkpoint?
    private var blocks: [UInt64: UInt64] = [:]
    private var contiguous: UInt64 = 0

    struct Identity: Equatable {
        let local: URL
        let remote: String
        let size: UInt64?
        let modified: Date?
        let inode: UInt64?
        let attributes: SFTPFileAttributes?
        let upload: Bool

        init(local: URL, remote: String, attributes: SFTPFileAttributes?, upload: Bool) {
            self.local = local
            self.remote = remote
            let values = try? FileManager.default.attributesOfItem(atPath: local.path)
            size = (values?[.size] as? NSNumber)?.uint64Value
            modified = values?[.modificationDate] as? Date
            inode = (values?[.systemFileNumber] as? NSNumber)?.uint64Value
            var attrs = attributes
            attrs?.atime = nil
            self.attributes = attrs
            self.upload = upload
        }
    }

    struct Checkpoint {
        let identity: Identity
        let temporary: String
        let offset: UInt64
        let localInode: UInt64?
    }

    public init(hostKey: String = "", limitKiB: Int = 0) {
        self.hostKey = hostKey
        rate = Double(max(limitKiB, 0)) * 1024
    }

    public var resumeOffset: UInt64 { lock.withLock { checkpoint?.offset ?? 0 } }
    public var isPaused: Bool { lock.withLock { paused } }
    public func setPaused(_ value: Bool) { lock.withLock { paused = value } }

    func permit(bytes: Int) async throws {
        while isPaused { try await Task.sleep(for: .milliseconds(100)) }
        try Task.checkCancellation()
        guard rate > 0 else { return }
        let delay = lock.withLock {
            let now = ProcessInfo.processInfo.systemUptime
            deadline = max(deadline, now) + Double(bytes) / rate
            return deadline - now
        }
        try await Task.sleep(for: .seconds(delay))
    }

    func begin(_ identity: Identity) throws -> Checkpoint? {
        try lock.withLock {
            if let checkpoint, checkpoint.identity != identity {
                throw SFTPError.protocolError("源或目标文件已变化，不能续传。请重新发起传输")
            }
            contiguous = checkpoint?.offset ?? 0
            blocks.removeAll()
            return checkpoint
        }
    }

    func acknowledge(start: UInt64, count: Int) {
        guard count > 0 else { return }
        lock.withLock {
            blocks[start] = start + UInt64(count)
            while let next = blocks.removeValue(forKey: contiguous) { contiguous = next }
        }
    }

    func preserve(_ identity: Identity, temporary: String, error: Error) -> Bool {
        guard !Task.isCancelled, let err = error as? SFTPError else { return false }
        switch err {
        case .notConnected, .connectionClosed, .status(.connectionLost, _), .status(.noConnection, _): break
        default: return false
        }
        return lock.withLock {
            guard singleFile, contiguous > 0 else { return false }
            let attrs = identity.upload ? nil : try? FileManager.default.attributesOfItem(atPath: temporary)
            checkpoint = Checkpoint(identity: identity, temporary: temporary, offset: contiguous,
                                    localInode: (attrs?[.systemFileNumber] as? NSNumber)?.uint64Value)
            return true
        }
    }

    func reset() { lock.withLock { checkpoint = nil; blocks.removeAll(); contiguous = 0 } }

    deinit {
        if let cp = checkpoint, !cp.identity.upload, let inode = cp.localInode,
           let attrs = try? FileManager.default.attributesOfItem(atPath: cp.temporary),
           (attrs[.systemFileNumber] as? NSNumber)?.uint64Value == inode {
            try? FileManager.default.removeItem(atPath: cp.temporary)
        }
    }
}
