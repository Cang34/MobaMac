import Foundation

public enum SFTPTransferDirection: String, Sendable {
    case upload
    case download
}

public enum SFTPTransferStatus: Equatable, Sendable {
    case queued
    case running
    case completed
    case failed(String)
    case cancelled
}

public struct SFTPTransferItem: Identifiable, Equatable, Sendable {
    public let id: UUID
    public let sessionId: UUID
    public let direction: SFTPTransferDirection
    public let fileName: String
    public let localPath: String
    public let remotePath: String
    public var isPaused = false
    public var bytesTransferred: Int64
    public var totalBytes: Int64
    public var bytesPerSecond: Double
    public var status: SFTPTransferStatus
    public let startedAt: Date

    public init(
        id: UUID = UUID(),
        sessionId: UUID,
        direction: SFTPTransferDirection,
        fileName: String,
        localPath: String,
        remotePath: String,
        bytesTransferred: Int64 = 0,
        totalBytes: Int64 = 0,
        bytesPerSecond: Double = 0,
        status: SFTPTransferStatus = .queued,
        startedAt: Date = Date()
    ) {
        self.id = id
        self.sessionId = sessionId
        self.direction = direction
        self.fileName = fileName
        self.localPath = localPath
        self.remotePath = remotePath
        self.bytesTransferred = bytesTransferred
        self.totalBytes = totalBytes
        self.bytesPerSecond = bytesPerSecond
        self.status = status
        self.startedAt = startedAt
    }

    public var progress: Double {
        if case .completed = status { return 1.0 }
        guard totalBytes > 0 else { return 0 }
        return min(1.0, Double(bytesTransferred) / Double(totalBytes))
    }

    public var isActive: Bool {
        status == .queued || status == .running
    }
}
