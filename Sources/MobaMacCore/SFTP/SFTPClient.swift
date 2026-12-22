import Foundation
import Darwin

/// Pure-Swift native SFTP v3 binary protocol client communicating over an `ssh -s sftp`
/// (or `/usr/libexec/sftp-server` for tests) stdin/stdout pipe channel.
public actor SFTPClient {
    private var process: Process?
    private var stdinHandle: FileHandle?
    private var stdoutReadSource: DispatchSourceRead?
    private var stderrReadSource: DispatchSourceRead?

    private let ioQueue = DispatchQueue(label: "com.mobamac.sftp.io")
    private let writeQueue = DispatchQueue(label: "com.mobamac.sftp.write")

    private var supportsAtomicReplace = false
    private var connectionID = UUID()
    private var nextRequestId: UInt32 = 1
    private var versionContinuation: CheckedContinuation<UInt32, Error>?
    private var pendingRequests: [UInt32: CheckedContinuation<SFTPResponse, Error>] = [:]
    private var incomingBuffer = Data()
    private var stderrAccumulator = ""
    public private(set) var isConnected: Bool = false
    public private(set) var negotiatedVersion: UInt32 = 0

    public init() {}

    deinit {
        stdoutReadSource?.cancel()
        stderrReadSource?.cancel()
        if let proc = process, proc.isRunning {
            proc.terminate()
        }
    }

    public func connect(
        spec: SSHLaunchSpec,
        extraEnvironment: [String: String] = [:]
    ) async throws {
        try await connectExecutable(
            executable: spec.executable,
            arguments: spec.arguments,
            extraEnvironment: extraEnvironment
        )
    }

    public func connectExecutable(
        executable: String,
        arguments: [String] = [],
        extraEnvironment: [String: String] = [:]
    ) async throws {
        disconnect()

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: executable)
        proc.arguments = arguments

        var env = ProcessInfo.processInfo.environment
        for (k, v) in extraEnvironment {
            env[k] = v
        }
        proc.environment = env

        let stdinPipe = Pipe()
        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        proc.standardInput = stdinPipe
        proc.standardOutput = stdoutPipe
        proc.standardError = stderrPipe

        do {
            try proc.run()
        } catch {
            throw SFTPError.processLaunchFailed(error.localizedDescription)
        }

        self.process = proc
        self.stdinHandle = stdinPipe.fileHandleForWriting
        self.incomingBuffer = Data()
        self.stderrAccumulator = ""

        // Prevent SIGPIPE on stdin write
        let stdinFD = stdinPipe.fileHandleForWriting.fileDescriptor
        var noSigPipe: Int32 = 1
        _ = fcntl(stdinFD, F_SETNOSIGPIPE, &noSigPipe)

        // Setup async non-blocking stdout reader
        let stdoutFD = stdoutPipe.fileHandleForReading.fileDescriptor
        let stdoutFlags = fcntl(stdoutFD, F_GETFL)
        _ = fcntl(stdoutFD, F_SETFL, stdoutFlags | O_NONBLOCK)

        let outSource = DispatchSource.makeReadSource(fileDescriptor: stdoutFD, queue: ioQueue)
        outSource.setEventHandler { [weak self] in
            var chunk = [UInt8](repeating: 0, count: 65536)
            var collected = Data()
            while true {
                let n = Darwin.read(stdoutFD, &chunk, chunk.count)
                if n > 0 {
                    collected.append(contentsOf: chunk[0..<n])
                } else if n == 0 {
                    Task { await self?.handleStdoutChunk(collected, isEOF: true) }
                    return
                } else {
                    if errno == EAGAIN || errno == EWOULDBLOCK {
                        break
                    }
                    Task { await self?.handleStdoutChunk(collected, isEOF: true) }
                    return
                }
            }
            if !collected.isEmpty {
                Task { await self?.handleStdoutChunk(collected, isEOF: false) }
            }
        }
        outSource.setCancelHandler {
            try? stdoutPipe.fileHandleForReading.close()
        }
        self.stdoutReadSource = outSource
        outSource.resume()

        // Setup stderr reader to capture diagnostic errors
        let stderrFD = stderrPipe.fileHandleForReading.fileDescriptor
        let stderrFlags = fcntl(stderrFD, F_GETFL)
        _ = fcntl(stderrFD, F_SETFL, stderrFlags | O_NONBLOCK)

        let errSource = DispatchSource.makeReadSource(fileDescriptor: stderrFD, queue: ioQueue)
        errSource.setEventHandler { [weak self] in
            var chunk = [UInt8](repeating: 0, count: 4096)
            var collected = Data()
            while true {
                let n = Darwin.read(stderrFD, &chunk, chunk.count)
                if n > 0 {
                    collected.append(contentsOf: chunk[0..<n])
                } else {
                    break
                }
            }
            if !collected.isEmpty, let str = String(data: collected, encoding: .utf8) {
                Task { await self?.appendStderr(str) }
            }
        }
        errSource.setCancelHandler {
            try? stderrPipe.fileHandleForReading.close()
        }
        self.stderrReadSource = errSource
        errSource.resume()

        // Perform SSH_FXP_INIT -> SSH_FXP_VERSION handshake
        let version: UInt32 = try await withCheckedThrowingContinuation { cont in
            self.versionContinuation = cont
            let packet = SFTPPacketBuilder.makeInit(version: 3)
            self.writeFrame(packet)
        }

        self.negotiatedVersion = version
        self.isConnected = true
    }

    public func disconnect() {
        connectionID = UUID()
        supportsAtomicReplace = false
        isConnected = false
        stdoutReadSource?.cancel()
        stdoutReadSource = nil
        stderrReadSource?.cancel()
        stderrReadSource = nil

        try? stdinHandle?.close()
        stdinHandle = nil

        if let proc = process {
            if proc.isRunning {
                proc.terminate()
            }
            process = nil
        }

        failAllPending(with: SFTPError.connectionClosed(stderrAccumulator.trimmingCharacters(in: .whitespacesAndNewlines)))
    }

    // MARK: - Low-level Packet I/O

    private func appendStderr(_ text: String) {
        stderrAccumulator.append(text)
        if stderrAccumulator.count > 4096 {
            stderrAccumulator = String(stderrAccumulator.suffix(2048))
        }
    }

    private func handleStdoutChunk(_ data: Data, isEOF: Bool) {
        if !data.isEmpty {
            incomingBuffer.append(data)
            drainPackets()
        }
        if isEOF {
            isConnected = false
            stdoutReadSource?.cancel()
            stdoutReadSource = nil
            failAllPending(with: SFTPError.connectionClosed(stderrAccumulator.trimmingCharacters(in: .whitespacesAndNewlines)))
        }
    }

    private func drainPackets() {
        while incomingBuffer.count >= 4 {
            let b0 = UInt32(incomingBuffer[incomingBuffer.startIndex]) << 24
            let b1 = UInt32(incomingBuffer[incomingBuffer.startIndex + 1]) << 16
            let b2 = UInt32(incomingBuffer[incomingBuffer.startIndex + 2]) << 8
            let b3 = UInt32(incomingBuffer[incomingBuffer.startIndex + 3])
            let packetLength = Int(b0 | b1 | b2 | b3)

            guard packetLength > 0 && packetLength <= 16 * 1024 * 1024 else {
                let sampleBytes = Array(incomingBuffer.prefix(min(incomingBuffer.count, 32)))
                let looksLikeASCII = sampleBytes.prefix(4).allSatisfy { ($0 >= 0x20 && $0 <= 0x7E) || $0 == 0x0A || $0 == 0x0D }
                let msg: String
                if looksLikeASCII {
                    let preview = String(bytes: sampleBytes, encoding: .utf8)?
                        .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                    msg = "该设备不支持标准 SFTP 子系统（远端返回了终端横幅/CLI 文本：\"\(preview.prefix(24))\"）"
                } else {
                    msg = "无效的 SFTP 数据包长度 (\(packetLength))"
                }
                failAllPending(with: SFTPError.protocolError(msg))
                disconnect()
                return
            }

            let totalFrameLength = 4 + packetLength
            guard incomingBuffer.count >= totalFrameLength else {
                break // Wait for more bytes
            }

            let payloadStart = incomingBuffer.startIndex + 4
            let payloadEnd = incomingBuffer.startIndex + totalFrameLength
            let payload = Data(incomingBuffer[payloadStart..<payloadEnd])
            incomingBuffer.removeSubrange(incomingBuffer.startIndex..<payloadEnd)

            do {
                let response = try SFTPResponse.decode(payload: payload)
                dispatchResponse(response)
            } catch {
                failAllPending(with: error)
                disconnect()
                return
            }
        }
    }

    private func dispatchResponse(_ response: SFTPResponse) {
        if case .version(let v, let posixRename) = response {
            supportsAtomicReplace = posixRename
            if let cont = versionContinuation {
                versionContinuation = nil
                cont.resume(returning: v)
            }
            return
        }
        guard let reqId = response.requestId,
              let cont = pendingRequests.removeValue(forKey: reqId) else {
            return
        }
        cont.resume(returning: response)
    }

    private func failAllPending(with error: Error) {
        if let cont = versionContinuation {
            versionContinuation = nil
            cont.resume(throwing: error)
        }
        let pending = pendingRequests
        pendingRequests.removeAll()
        for (_, cont) in pending {
            cont.resume(throwing: error)
        }
    }

    private func allocateRequestId() -> UInt32 {
        let id = nextRequestId
        nextRequestId &+= 1
        if nextRequestId == 0 { nextRequestId = 1 }
        return id
    }

    private func writeFrame(_ frame: Data) {
        guard let handle = stdinHandle else { return }
        let fd = handle.fileDescriptor
        writeQueue.async {
            let bytes = [UInt8](frame)
            var offset = 0
            while offset < bytes.count {
                let written = bytes.withUnsafeBytes { raw in
                    Darwin.write(fd, raw.baseAddress!.advanced(by: offset), bytes.count - offset)
                }
                if written > 0 {
                    offset += written
                } else if written < 0 && errno == EINTR {
                    continue
                } else {
                    break
                }
            }
        }
    }

    private func sendRequest(_ makePacket: (UInt32) -> Data) async throws -> SFTPResponse {
        guard isConnected else {
            throw SFTPError.notConnected
        }
        let reqId = allocateRequestId()
        let packet = makePacket(reqId)
        return try await withCheckedThrowingContinuation { cont in
            pendingRequests[reqId] = cont
            writeFrame(packet)
        }
    }

    private func expectOK(_ response: SFTPResponse) throws {
        if case .status(_, let code, let message) = response {
            if code == .ok { return }
            throw SFTPError.status(code: code, message: message)
        }
        throw SFTPError.protocolError("Expected SSH_FXP_STATUS")
    }

    // MARK: - High-Level SFTP Operations

    public func realpath(_ path: String) async throws -> String {
        let resp = try await sendRequest { SFTPPacketBuilder.makeRealpath(requestId: $0, path: path) }
        switch resp {
        case .name(_, let items):
            guard let first = items.first else {
                throw SFTPError.protocolError("REALPATH returned empty list")
            }
            return first.filename
        case .status(_, let code, let msg):
            throw SFTPError.status(code: code, message: msg)
        default:
            throw SFTPError.protocolError("Unexpected response to REALPATH")
        }
    }

    public func stat(_ path: String, followSymlinks: Bool = true) async throws -> SFTPFileAttributes {
        let resp = try await sendRequest {
            SFTPPacketBuilder.makeStat(requestId: $0, path: path, followSymlinks: followSymlinks)
        }
        switch resp {
        case .attrs(_, let attrs):
            return attrs
        case .status(_, let code, let msg):
            throw SFTPError.status(code: code, message: msg)
        default:
            throw SFTPError.protocolError("Unexpected response to STAT")
        }
    }

    public func listDirectory(_ path: String) async throws -> [SFTPDirectoryEntry] {
        let normalizedBase = path == "/" ? "/" : (path.hasSuffix("/") ? String(path.dropLast()) : path)
        let openResp = try await sendRequest { SFTPPacketBuilder.makeOpenDir(requestId: $0, path: normalizedBase) }
        let handle: Data
        switch openResp {
        case .handle(_, let h):
            handle = h
        case .status(_, let code, let msg):
            throw SFTPError.status(code: code, message: msg)
        default:
            throw SFTPError.protocolError("Unexpected response to OPENDIR")
        }

        defer {
            Task {
                _ = try? await self.sendRequest { SFTPPacketBuilder.makeClose(requestId: $0, handle: handle) }
            }
        }

        var rawItems: [SFTPNameItem] = []
        while true {
            let readResp = try await sendRequest { SFTPPacketBuilder.makeReadDir(requestId: $0, handle: handle) }
            switch readResp {
            case .name(_, let items):
                rawItems.append(contentsOf: items)
            case .status(_, let code, let msg):
                if code == .eof {
                    break
                }
                throw SFTPError.status(code: code, message: msg)
            default:
                throw SFTPError.protocolError("Unexpected response to READDIR")
            }
            if case .status(_, .eof, _) = readResp {
                break
            }
        }

        var entries: [SFTPDirectoryEntry] = []
        entries.reserveCapacity(rawItems.count)
        for item in rawItems {
            if item.filename == "." || item.filename == ".." {
                continue
            }
            let fullPath = normalizedBase == "/" ? "/\(item.filename)" : "\(normalizedBase)/\(item.filename)"
            var symlinkPointsToDir = false
            if item.attributes.isSymlink {
                if let targetAttrs = try? await stat(fullPath, followSymlinks: true) {
                    symlinkPointsToDir = targetAttrs.isDirectory
                }
            }
            entries.append(
                SFTPDirectoryEntry(
                    name: item.filename,
                    longname: item.longname,
                    fullPath: fullPath,
                    attributes: item.attributes,
                    symlinkTargetIsDirectory: symlinkPointsToDir
                )
            )
        }
        return entries
    }

    public func mkdir(_ path: String, permissions: UInt32 = 0o755) async throws {
        let resp = try await sendRequest {
            SFTPPacketBuilder.makeMkdir(requestId: $0, path: path, permissions: permissions)
        }
        try expectOK(resp)
    }

    public func removeFile(_ path: String) async throws {
        let resp = try await sendRequest { SFTPPacketBuilder.makeRemove(requestId: $0, path: path) }
        try expectOK(resp)
    }

    public func removeDirectory(_ path: String) async throws {
        let resp = try await sendRequest { SFTPPacketBuilder.makeRmdir(requestId: $0, path: path) }
        try expectOK(resp)
    }

    public func removeRecursive(_ path: String) async throws {
        let attrs = try await stat(path, followSymlinks: false)
        if attrs.isDirectory {
            let children = try await listDirectory(path)
            for child in children {
                if child.attributes.isDirectory && !child.attributes.isSymlink {
                    try await removeRecursive(child.fullPath)
                } else {
                    try await removeFile(child.fullPath)
                }
            }
            try await removeDirectory(path)
        } else {
            try await removeFile(path)
        }
    }

    public func rename(from oldPath: String, to newPath: String) async throws {
        let resp = try await sendRequest {
            SFTPPacketBuilder.makeRename(requestId: $0, oldPath: oldPath, newPath: newPath)
        }
        try expectOK(resp)
    }

    public func chmod(_ path: String, permissions: UInt32) async throws {
        let attrs = SFTPFileAttributes(permissions: permissions & 0o7777)
        let resp = try await sendRequest {
            SFTPPacketBuilder.makeSetStat(requestId: $0, path: path, attributes: attrs)
        }
        try expectOK(resp)
    }

    public func createEmptyFile(_ path: String) async throws {
        let openResp = try await sendRequest {
            SFTPPacketBuilder.makeOpen(
                requestId: $0,
                path: path,
                flags: [.write, .creat, .excl],
                attributes: SFTPFileAttributes(permissions: 0o644)
            )
        }
        switch openResp {
        case .handle(_, let handle):
            let closeResp = try await sendRequest { SFTPPacketBuilder.makeClose(requestId: $0, handle: handle) }
            try expectOK(closeResp)
        case .status(_, let code, let msg):
            throw SFTPError.status(code: code, message: msg)
        default:
            throw SFTPError.protocolError("Unexpected response to OPEN")
        }
    }

    public func readFileToData(_ remotePath: String, maxBytes: Int = 8 * 1024 * 1024) async throws -> Data {
        let attrs = try await stat(remotePath)
        if let size = attrs.size, size > UInt64(maxBytes) {
            throw SFTPError.fileTooLarge(maxBytes)
        }
        let handle = try await openFile(path: remotePath, flags: [.read])
        defer {
            Task { _ = try? await self.closeHandle(handle) }
        }

        var result = Data()
        var offset: UInt64 = 0
        let chunkSize: UInt32 = 32768

        while true {
            try Task.checkCancellation()
            let resp = try await sendRequest {
                SFTPPacketBuilder.makeRead(requestId: $0, handle: handle, offset: offset, length: chunkSize)
            }
            switch resp {
            case .data(_, let payload):
                if payload.isEmpty {
                    return result
                }
                result.append(payload)
                offset += UInt64(payload.count)
                if result.count > maxBytes {
                    throw SFTPError.fileTooLarge(maxBytes)
                }
            case .status(_, .eof, _):
                return result
            case .status(_, let code, let msg):
                throw SFTPError.status(code: code, message: msg)
            default:
                throw SFTPError.protocolError("Unexpected response to READ")
            }
        }
    }

    private func metadata(at path: String) async throws -> SFTPFileAttributes? {
        do {
            var attrs = try await stat(path, followSymlinks: false)
            attrs.atime = nil
            return attrs
        } catch SFTPError.status(.noSuchFile, _) { return nil }
    }

    private func checkTransfer(_ connection: UUID) throws {
        guard !Task.isCancelled else { throw SFTPError.cancelled }
        guard connection == connectionID, isConnected else { throw SFTPError.notConnected }
    }

    // Only the final rename touches the destination. Never emulate overwrite by unlinking it.
    private func stagedWrite(to path: String, size: UInt64, body: (Data) async throws -> Void) async throws {
        let connection = connectionID
        try checkTransfer(connection)
        let original = try await metadata(at: path)
        if let original {
            guard original.isRegularFile, supportsAtomicReplace else {
                throw SFTPError.protocolError("无法安全替换远端目标，请另存为新文件。原件已保留")
            }
        }
        let parent = (path as NSString).deletingLastPathComponent
        let temp = Self.joinRemotePath(parent.isEmpty ? "." : parent, ".mobamac-\(UUID()).part")
        try checkTransfer(connection)
        let handle = try await openFile(path: temp, flags: [.write, .creat, .excl],
                                        attributes: .init(permissions: 0o600))
        var needsClose = true
        do {
            try checkTransfer(connection)
            try await body(handle)
            try checkTransfer(connection)
            needsClose = false
            try await closeHandle(handle)
            let staged = try await stat(temp, followSymlinks: false)
            guard staged.isRegularFile, staged.size == size else {
                throw SFTPError.protocolError("上传大小不一致，已保留原件")
            }
            if let original {
                if original.uid != staged.uid || original.gid != staged.gid {
                    try expectOK(await sendRequest {
                        SFTPPacketBuilder.makeSetStat(requestId: $0, path: temp,
                            attributes: .init(uid: original.uid, gid: original.gid))
                    })
                }
                if original.permissions != nil { try await chmod(temp, permissions: original.permissionBits) }
                guard try await metadata(at: path) == original else {
                    throw SFTPError.protocolError("传输期间目标文件有变化，请刷新后重试")
                }
            }
            try checkTransfer(connection)
            let response = try await sendRequest {
                SFTPPacketBuilder.makeRename(requestId: $0, oldPath: temp, newPath: path, replace: original != nil)
            }
            try expectOK(response)
        } catch {
            if connection == connectionID {
                if needsClose { try? await closeHandle(handle) }
                try? await removeFile(temp)
            }
            throw error
        }
    }

    public func writeData(_ data: Data, to remotePath: String) async throws {
        let connection = connectionID
        try await stagedWrite(to: remotePath, size: UInt64(data.count)) { handle in
            for offset in stride(from: 0, to: data.count, by: 32768) {
                try checkTransfer(connection)
                let chunk = Data(data.dropFirst(offset).prefix(32768))
                let resp = try await sendRequest {
                    SFTPPacketBuilder.makeWrite(requestId: $0, handle: handle, offset: UInt64(offset), data: chunk)
                }
                try expectOK(resp)
            }
        }
    }

    public func downloadFile(
        remotePath: String, localURL: URL,
        progress: (@Sendable (Int64, Int64) -> Void)? = nil
    ) async throws {
        let connection = connectionID
        let attrs = try await stat(remotePath)
        let total = Int64(clamping: attrs.size ?? 0)
        progress?(0, total)
        try checkTransfer(connection)
        let fm = FileManager.default
        let parent = localURL.deletingLastPathComponent()
        try fm.createDirectory(at: parent, withIntermediateDirectories: true)
        let original = try? fm.attributesOfItem(atPath: localURL.path)
        if let original, original[.type] as? FileAttributeType != .typeRegular {
            throw SFTPError.protocolError("只允许覆盖普通文件")
        }
        let temp = parent.appendingPathComponent(".mobamac-\(UUID()).part")
        let fd = Darwin.open(temp.path, O_WRONLY | O_CREAT | O_EXCL, 0o600)
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        let output = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? output.close(); try? fm.removeItem(at: temp) }
        let handle = try await openFile(path: remotePath, flags: [.read])
        var needsClose = true
        do {
            var offset: UInt64 = 0
            readLoop: while true {
                try checkTransfer(connection)
                let response = try await sendRequest {
                    SFTPPacketBuilder.makeRead(requestId: $0, handle: handle, offset: offset, length: 65536)
                }
                switch response {
                case .data(_, let payload) where !payload.isEmpty:
                    try output.write(contentsOf: payload)
                    offset += UInt64(payload.count)
                    progress?(Int64(offset), max(total, Int64(offset)))
                case .data, .status(_, .eof, _): break readLoop
                case .status(_, let code, let msg): throw SFTPError.status(code: code, message: msg)
                default: throw SFTPError.protocolError("Unexpected response to READ")
                }
            }
            try checkTransfer(connection)
            needsClose = false
            try await closeHandle(handle)
            guard attrs.size == nil || attrs.size == offset else {
                throw SFTPError.protocolError("下载大小不一致，已保留原件")
            }
            try output.synchronize()
            try output.close()
            if let perms = original?[.posixPermissions] {
                try fm.setAttributes([.posixPermissions: perms], ofItemAtPath: temp.path)
            }
            let latest = try? fm.attributesOfItem(atPath: localURL.path)
            for key: FileAttributeKey in [.systemFileNumber, .modificationDate, .size, .posixPermissions] {
                if (latest?[key] as? NSObject) != (original?[key] as? NSObject) {
                    throw SFTPError.protocolError("本地文件有变化，请刷新后重试")
                }
            }
            try checkTransfer(connection)
            guard Darwin.rename(temp.path, localURL.path) == 0 else {
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
        } catch {
            if needsClose, connection == connectionID { try? await closeHandle(handle) }
            throw error
        }
    }

    public func uploadFile(
        localURL: URL, remotePath: String,
        progress: (@Sendable (Int64, Int64) -> Void)? = nil
    ) async throws {
        let connection = connectionID
        let input = try FileHandle(forReadingFrom: localURL)
        defer { try? input.close() }
        let size = try input.seekToEnd()
        try input.seek(toOffset: 0)
        progress?(0, Int64(clamping: size))
        try await stagedWrite(to: remotePath, size: size) { handle in
            var offset: UInt64 = 0
            while let chunk = try input.read(upToCount: 65536), !chunk.isEmpty {
                try checkTransfer(connection)
                let response = try await sendRequest {
                    SFTPPacketBuilder.makeWrite(requestId: $0, handle: handle, offset: offset, data: chunk)
                }
                try expectOK(response)
                offset += UInt64(chunk.count)
                progress?(Int64(offset), Int64(clamping: size))
            }
        }
    }

    /// Recursively uploads a local file or directory into `remoteDirectoryPath`.
    public func uploadItem(
        localURL: URL,
        intoRemoteDirectory remoteDir: String,
        progress: (@Sendable (Int64, Int64) -> Void)? = nil
    ) async throws {
        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: localURL.path, isDirectory: &isDir) else {
            throw SFTPError.status(code: .noSuchFile, message: localURL.lastPathComponent)
        }

        let targetRemote = Self.joinRemotePath(remoteDir, localURL.lastPathComponent)
        if !isDir.boolValue {
            try await uploadFile(localURL: localURL, remotePath: targetRemote, progress: progress)
            return
        }

        // Calculate total byte size for recursive directory progress
        let files = collectLocalFiles(under: localURL)
        let totalSize = files.reduce(Int64(0)) { $0 + $1.size }
        var uploadedSoFar: Int64 = 0
        progress?(0, totalSize)

        // Ensure root remote directory exists
        try? await mkdir(targetRemote)

        let basePath = localURL.standardizedFileURL.path
        for item in files {
            if Task.isCancelled { throw SFTPError.cancelled }
            let itemPath = item.url.standardizedFileURL.path
            let relPath = String(itemPath.dropFirst(basePath.count)).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            let remoteItemPath = relPath.isEmpty ? targetRemote : Self.joinRemotePath(targetRemote, relPath)

            if item.isDirectory {
                try? await mkdir(remoteItemPath)
            } else {
                let before = uploadedSoFar
                try await uploadFile(localURL: item.url, remotePath: remoteItemPath) { fileSent, _ in
                    progress?(before + fileSent, max(totalSize, before + fileSent))
                }
                uploadedSoFar += item.size
                progress?(uploadedSoFar, max(totalSize, uploadedSoFar))
            }
        }
    }

    /// Recursively downloads a remote file or directory into `localDestinationURL` (the full destination path).
    public func downloadItem(
        remotePath: String,
        toLocalURL localDestinationURL: URL,
        progress: (@Sendable (Int64, Int64) -> Void)? = nil
    ) async throws {
        let attrs = try await stat(remotePath)
        if !attrs.isDirectory {
            try await downloadFile(remotePath: remotePath, localURL: localDestinationURL, progress: progress)
            return
        }

        // Walk remote tree to compute total bytes
        var remoteFiles: [(remote: String, relative: String, size: Int64, isDir: Bool)] = []
        try await walkRemoteDirectory(baseRemote: remotePath, prefix: "", into: &remoteFiles)

        let totalBytes = remoteFiles.reduce(Int64(0)) { $0 + $1.size }
        var downloadedSoFar: Int64 = 0
        progress?(0, totalBytes)

        let fm = FileManager.default
        try fm.createDirectory(at: localDestinationURL, withIntermediateDirectories: true)

        for entry in remoteFiles {
            if Task.isCancelled { throw SFTPError.cancelled }
            let dest = localDestinationURL.appendingPathComponent(entry.relative)
            if entry.isDir {
                try fm.createDirectory(at: dest, withIntermediateDirectories: true)
            } else {
                let before = downloadedSoFar
                try await downloadFile(remotePath: entry.remote, localURL: dest) { fileDone, _ in
                    progress?(before + fileDone, max(totalBytes, before + fileDone))
                }
                downloadedSoFar += entry.size
                progress?(downloadedSoFar, max(totalBytes, downloadedSoFar))
            }
        }
    }

    // MARK: - Helpers

    private func openFile(path: String, flags: SFTPOpenFlags, attributes: SFTPFileAttributes = .init()) async throws -> Data {
        let resp = try await sendRequest {
            SFTPPacketBuilder.makeOpen(requestId: $0, path: path, flags: flags, attributes: attributes)
        }
        switch resp {
        case .handle(_, let handle):
            return handle
        case .status(_, let code, let msg):
            throw SFTPError.status(code: code, message: msg)
        default:
            throw SFTPError.protocolError("Unexpected response to OPEN")
        }
    }

    private func closeHandle(_ handle: Data) async throws {
        let resp = try await sendRequest {
            SFTPPacketBuilder.makeClose(requestId: $0, handle: handle)
        }
        try expectOK(resp)
    }

    private func collectLocalFiles(under root: URL) -> [(url: URL, isDirectory: Bool, size: Int64)] {
        let fm = FileManager.default
        var results: [(url: URL, isDirectory: Bool, size: Int64)] = []
        guard let enumerator = fm.enumerator(
            at: root,
            includingPropertiesForKeys: [.isDirectoryKey, .fileSizeKey],
            options: []
        ) else {
            return results
        }
        for case let url as URL in enumerator {
            let vals = try? url.resourceValues(forKeys: [.isDirectoryKey, .fileSizeKey])
            let isDir = vals?.isDirectory ?? false
            let size = isDir ? 0 : Int64(vals?.fileSize ?? 0)
            results.append((url, isDir, size))
        }
        return results
    }

    private func walkRemoteDirectory(
        baseRemote: String,
        prefix: String,
        into items: inout [(remote: String, relative: String, size: Int64, isDir: Bool)]
    ) async throws {
        let entries = try await listDirectory(baseRemote)
        for entry in entries {
            let rel = prefix.isEmpty ? entry.name : "\(prefix)/\(entry.name)"
            if entry.attributes.isDirectory && !entry.attributes.isSymlink {
                items.append((entry.fullPath, rel, 0, true))
                try await walkRemoteDirectory(baseRemote: entry.fullPath, prefix: rel, into: &items)
            } else if !entry.attributes.isDirectory {
                items.append((entry.fullPath, rel, Int64(entry.size), false))
            }
        }
    }

    public static func joinRemotePath(_ dir: String, _ name: String) -> String {
        if dir == "/" {
            return "/\(name)"
        }
        let cleanDir = dir.hasSuffix("/") ? String(dir.dropLast()) : dir
        let cleanName = name.hasPrefix("/") ? String(name.dropFirst()) : name
        return "\(cleanDir)/\(cleanName)"
    }
}
