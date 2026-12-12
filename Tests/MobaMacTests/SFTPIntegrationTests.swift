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
