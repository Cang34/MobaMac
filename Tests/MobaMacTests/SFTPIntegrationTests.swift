import Foundation
import Testing
@testable import MobaMacCore

@Suite("Native SFTP v3 Binary Protocol & Integration Tests")
struct SFTPIntegrationTests {
    @Test("SFTPPacket binary encode/decode roundtrip")
    func packetBinaryCodecRoundtrip() throws {
        var writer = SFTPByteWriter()
        writer.writeUInt8(SFTPPacketType.attrs.rawValue)
        writer.writeUInt32(42)
        let originalAttrs = SFTPFileAttributes(
            size: 123_456_789,
            uid: 501,
            gid: 20,
            permissions: 0o100755,
            atime: 1_700_000_000,
            mtime: 1_700_000_123
        )
        writer.writeAttributes(originalAttrs)

        let decoded = try SFTPResponse.decode(payload: writer.buffer)
        if case .attrs(let reqId, let attrs) = decoded {
            #expect(reqId == 42)
            #expect(attrs == originalAttrs)
            #expect(attrs.isRegularFile)
            #expect(!attrs.isDirectory)
            #expect(attrs.shortOctalPermissions == "755")
            #expect(attrs.symbolicPermissions == "-rwxr-xr-x")
        } else {
            Issue.record("Expected attrs response, got \(decoded)")
        }
    }

    @Test("End-to-end SFTP client against Apple /usr/libexec/sftp-server")
    func realSFTPServerEndToEndOperations() async throws {
        let sftpServerPath = "/usr/libexec/sftp-server"
        guard FileManager.default.isExecutableFile(atPath: sftpServerPath) else {
            return
        }

        let sandboxRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("mobamac-sftp-e2e-\(UUID().uuidString)")
        let remoteWorkDir = sandboxRoot.appendingPathComponent("remote")
        let localWorkDir = sandboxRoot.appendingPathComponent("local")
        try FileManager.default.createDirectory(at: remoteWorkDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: localWorkDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: sandboxRoot) }

        let client = SFTPClient()
        try await client.connectExecutable(executable: sftpServerPath)
        defer {
            Task { await client.disconnect() }
        }

        // 1. Realpath
        let resolvedRoot = try await client.realpath(remoteWorkDir.path)
        #expect(resolvedRoot.hasSuffix(remoteWorkDir.lastPathComponent))

        // 2. Mkdir & Write/Read text
        let subDir = SFTPClient.joinRemotePath(resolvedRoot, "configs")
        try await client.mkdir(subDir)

        let nginxConf = SFTPClient.joinRemotePath(subDir, "nginx.conf")
        let sampleConfig = Data("server { listen 80; server_name mobamac.local; }\n".utf8)
        try await client.writeData(sampleConfig, to: nginxConf)
        let readBack = try await client.readFileToData(nginxConf)
        #expect(readBack == sampleConfig)

        // 3. Chmod & Stat
        try await client.chmod(nginxConf, permissions: 0o640)
        let statAfterChmod = try await client.stat(nginxConf)
        #expect(statAfterChmod.shortOctalPermissions == "640")

        // 4. Rename
        let renamedConf = SFTPClient.joinRemotePath(subDir, "site.conf")
        try await client.rename(from: nginxConf, to: renamedConf)

        // 5. List directory
        let entries = try await client.listDirectory(subDir)
        #expect(entries.map(\.name) == ["site.conf"])

        // 6. Multi-chunk binary upload & download (300 KB -> exercises chunked 64KB transfer!)
        var payloadBytes = [UInt8](repeating: 0, count: 300 * 1024)
        for i in 0..<payloadBytes.count {
            payloadBytes[i] = UInt8((i &* 31 &+ 7) & 0xFF)
        }
        let binaryData = Data(payloadBytes)
        let localSrc = localWorkDir.appendingPathComponent("blob.bin")
        try binaryData.write(to: localSrc)

        let remoteBlob = SFTPClient.joinRemotePath(resolvedRoot, "blob.bin")
        try await client.uploadFile(localURL: localSrc, remotePath: remoteBlob)

        let localDst = localWorkDir.appendingPathComponent("blob-downloaded.bin")
        try await client.downloadFile(remotePath: remoteBlob, localURL: localDst)

        let downloadedData = try Data(contentsOf: localDst)
        #expect(downloadedData == binaryData)

        // 7. Recursive directory upload & removeRecursive
        let nestedLocal = localWorkDir.appendingPathComponent("tree")
        let nestedChild = nestedLocal.appendingPathComponent("nested")
        try FileManager.default.createDirectory(at: nestedChild, withIntermediateDirectories: true)
        try Data("hello-tree".utf8).write(to: nestedChild.appendingPathComponent("a.txt"))

        try await client.uploadItem(localURL: nestedLocal, intoRemoteDirectory: resolvedRoot)
        let uploadedLeaf = SFTPClient.joinRemotePath(resolvedRoot, "tree/nested/a.txt")
        let leafData = try await client.readFileToData(uploadedLeaf)
        #expect(String(data: leafData, encoding: .utf8) == "hello-tree")

        let uploadedTreeDir = SFTPClient.joinRemotePath(resolvedRoot, "tree")
        try await client.removeRecursive(uploadedTreeDir)
        let rootEntries = try await client.listDirectory(resolvedRoot)
        #expect(!rootEntries.contains { $0.name == "tree" })
    }

    @Test("RemoteEditWatcher detects atomic save from external editors")
    func remoteEditWatcherDetectsAtomicSave() async throws {
        let baseDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("mobamac-editwatch-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: baseDir) }

        let watcher = RemoteEditWatcher()
        defer { watcher.stopAll() }

        let (watchDir, localFile) = try watcher.prepareLocalPath(
            baseDirectory: baseDir,
            sessionId: UUID(),
            remotePath: "/etc/nginx/nginx.conf"
        )
        try Data("v1".utf8).write(to: localFile)

        let session = RemoteEditSession(
            sessionName: "prod-web",
            remotePath: "/etc/nginx/nginx.conf",
            localURL: localFile,
            watchDirectoryURL: watchDir
        )

        let detectedPath: String? = await withCheckedContinuation { continuation in
            let resumed = LockedFlag()
            watcher.startWatching(session: session) { saved in
                if resumed.trySet() {
                    continuation.resume(returning: saved.remotePath)
                }
            }

            DispatchQueue.global().asyncAfter(deadline: .now() + 0.15) {
                try? Data("v2 updated content".utf8).write(to: localFile, options: [.atomic])
            }

            DispatchQueue.global().asyncAfter(deadline: .now() + 3.0) {
                if resumed.trySet() {
                    continuation.resume(returning: nil)
                }
            }
        }

        #expect(detectedPath == "/etc/nginx/nginx.conf")
    }
}

private final class LockedFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var flag = false

    func trySet() -> Bool {
        lock.withLock {
            if flag { return false }
            flag = true
            return true
        }
    }
}

extension SFTPIntegrationTests {
    @Test("Cancel keeps both same-name originals and removes only partial files", arguments: [0, 65536, 524288])
    func cancellationIsAtomic(at threshold: Int64) async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let src = root.appendingPathComponent("src")
        let dst = root.appendingPathComponent("dst")
        let original = Data(repeating: 65, count: 131072)
        let replacement = Data(repeating: 66, count: 524288)
        try original.write(to: dst)
        try replacement.write(to: src)
        try FileManager.default.setAttributes([.posixPermissions: 0o640], ofItemAtPath: dst.path)
        let client = SFTPClient()
        try await client.connectExecutable(executable: "/usr/libexec/sftp-server")
        for upload in [true, false] {
            let cancel: @Sendable (Int64, Int64) -> Void = { done, _ in
                if done >= threshold { withUnsafeCurrentTask { $0?.cancel() } }
            }
            let task = Task {
                if upload { try await client.uploadFile(localURL: src, remotePath: dst.path, progress: cancel) }
                else { try await client.downloadFile(remotePath: src.path, localURL: dst, progress: cancel) }
            }
            do { try await task.value; Issue.record("Expected cancellation") }
            catch SFTPError.cancelled {} catch is CancellationError {}
            #expect(try Data(contentsOf: dst) == original)
            #expect(try FileManager.default.contentsOfDirectory(atPath: root.path).count == 2)
        }
        try await client.uploadFile(localURL: src, remotePath: dst.path)
        #expect(try Data(contentsOf: dst) == replacement)
        try await client.writeData(original, to: dst.path)
        #expect(try await client.stat(dst.path).permissionBits == 0o640)
        try await client.downloadFile(remotePath: src.path, localURL: dst)
        #expect(try Data(contentsOf: dst) == replacement)
        #expect(try await client.stat(dst.path).permissionBits == 0o640)
        await client.disconnect()
    }

    @Test("Remote text preserves byte encoding and rejects lossy writes")
    func textRoundTrip() throws {
        let latin = Data([99, 97, 102, 233, 10])
        let source = try RemoteText(latin)
        #expect(try source.encode(source.text) == latin)
        #expect(throws: SFTPError.self) { try source.encode("中文") }
        #expect(throws: SFTPError.self) { try RemoteText(Data([0, 1])) }
    }
}

extension SFTPIntegrationTests {
    @Test("Pipelined transfers preserve offsets including a partial final block", arguments: [1, 8])
    func pipeline(window: Int) async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let client = SFTPClient(windowSize: window)
        try await client.connectExecutable(executable: "/usr/libexec/sftp-server")
        let src = dir.appendingPathComponent("src")
        let remote = dir.appendingPathComponent("remote")
        let dst = dir.appendingPathComponent("dst")
        var data = Data()
        for i in 0..<40 { data.append(Data(repeating: UInt8(i), count: 65536)) }
        data.append(contentsOf: [7, 5, 2])
        try data.write(to: src)
        try await client.uploadFile(localURL: src, remotePath: remote.path)
        try await client.downloadFile(remotePath: remote.path, localURL: dst)
        #expect(try Data(contentsOf: dst) == data)
        await client.disconnect()
    }

    @Test("Editor rejects same-size changes made by another writer and advances its own baseline")
    func conflict() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        let client = SFTPClient()
        try await client.connectExecutable(executable: "/usr/libexec/sftp-server")
        let a = Data("AAA".utf8), b = Data("BBB".utf8), c = Data("CCC".utf8)
        try a.write(to: url)
        let revision = RemoteTextRevision(original: a)
        try await revision.save(b, to: url.path, using: client)
        try await revision.save(c, to: url.path, using: client)
        try b.write(to: url)
        await #expect(throws: SFTPError.self) { try await revision.save(a, to: url.path, using: client) }
        #expect(try Data(contentsOf: url) == b)
        await client.disconnect()
    }
}

extension SFTPIntegrationTests {
    @Test("Interrupted transfers resume at a confirmed prefix on a new channel", arguments: [true, false])
    func resume(upload: Bool) async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let src = root.appendingPathComponent("source")
        let dst = root.appendingPathComponent("target")
        var data = Data()
        for i in 0..<16 { data.append(Data(repeating: UInt8(i), count: 65536)) }
        let original = Data("prior contents".utf8)
        try data.write(to: src)
        try original.write(to: dst)
        let client = SFTPClient(windowSize: 2)
        let control = TransferControl(limitKiB: 2048)
        try await client.connectExecutable(executable: "/usr/libexec/sftp-server")
        let interrupt: @Sendable (Int64, Int64) -> Void = { bytes, _ in
            if bytes == 262144 { Task { await client.disconnect() } }
        }
        do {
            if upload { try await client.uploadFile(localURL: src, remotePath: dst.path, control: control, progress: interrupt) }
            else { try await client.downloadFile(remotePath: src.path, localURL: dst, control: control, progress: interrupt) }
            Issue.record("Expected interruption")
        } catch is SFTPError {}
        #expect(try Data(contentsOf: dst) == original)
        #expect(control.resumeOffset >= 262144 && control.resumeOffset < 1048576)
        let confirmed = control.resumeOffset
        let resumed = SFTPClient()
        try await resumed.connectExecutable(executable: "/usr/libexec/sftp-server")
        let check: @Sendable (Int64, Int64) -> Void = { done, _ in
            if done > 0 { #expect(done >= confirmed) }
        }
        if upload { try await resumed.uploadFile(localURL: src, remotePath: dst.path, control: control, progress: check) }
        else { try await resumed.downloadFile(remotePath: src.path, localURL: dst, control: control, progress: check) }
        #expect(control.resumeOffset == 0)
        #expect(try Data(contentsOf: dst) == data)
        #expect(try FileManager.default.contentsOfDirectory(atPath: root.path).count == 2)
        await resumed.disconnect()
    }

    @Test("Rate limit, pause cancellation and out-of-order acknowledgement")
    func transferControl() async throws {
        let control = TransferControl(limitKiB: 1024)
        control.setPaused(true)
        let task = Task { try await control.permit(bytes: 1024) }
        try await Task.sleep(for: .milliseconds(40))
        task.cancel()
        do { try await task.value; Issue.record("A paused transfer should not finish") } catch is CancellationError {}
        control.setPaused(false)
        let start = ContinuousClock.now
        try await control.permit(bytes: 131072)
        #expect(ContinuousClock.now - start >= .milliseconds(110))
        let sample = TransferControl.Identity(local: URL(fileURLWithPath: "/dev/null"), remote: "sample", attributes: nil, upload: true)
        _ = try control.begin(sample)
        control.acknowledge(start: 65536, count: 65536)
        #expect(!control.preserve(sample, temporary: "test", error: SFTPError.notConnected))
        control.acknowledge(start: 0, count: 65536)
        #expect(control.preserve(sample, temporary: "test", error: SFTPError.notConnected))
        #expect(control.resumeOffset == 131072)
    }
}
