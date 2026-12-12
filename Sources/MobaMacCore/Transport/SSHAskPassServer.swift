import Foundation
import Darwin

public enum SSHPromptKind: String, Sendable, Equatable {
    case password
    case keyPassphrase
    case hostKeyConfirmation
    case generic
}

public struct SSHPromptRequest: Sendable, Identifiable {
    public let id: UUID
    public let sessionId: UUID
    public let sessionName: String
    public let prompt: String
    public let kind: SSHPromptKind
    public let isSecret: Bool
    public let allowSaveToKeychain: Bool

    public init(
        id: UUID = UUID(),
        sessionId: UUID,
        sessionName: String,
        prompt: String,
        kind: SSHPromptKind,
        allowSaveToKeychain: Bool = true
    ) {
        self.id = id
        self.sessionId = sessionId
        self.sessionName = sessionName
        self.prompt = prompt
        self.kind = kind
        self.isSecret = (kind == .password || kind == .keyPassphrase)
        self.allowSaveToKeychain = allowSaveToKeychain
    }

    public static func classify(prompt: String) -> SSHPromptKind {
        let lower = prompt.lowercased()
        if lower.contains("continue connecting") || lower.contains("fingerprint") || lower.contains("(yes/no") {
            return .hostKeyConfirmation
        }
        if lower.contains("passphrase") || lower.contains("enter pin") {
            return .keyPassphrase
        }
        if lower.contains("password") || lower.contains("passcode") || lower.contains("verification code") {
            return .password
        }
        return .generic
    }
}

public enum SSHAskPassError: LocalizedError, Sendable {
    case socketCreationFailed(Int32)
    case bindFailed(Int32)
    case listenFailed(Int32)
    case socketPathTooLong
    case connectFailed(Int32)
    case invalidResponse

    public var errorDescription: String? {
        switch self {
        case .socketCreationFailed(let err): return "AskPass socket 创建失败 (\(err))"
        case .bindFailed(let err): return "AskPass socket 绑定失败 (\(err))"
        case .listenFailed(let err): return "AskPass socket 监听失败 (\(err))"
        case .socketPathTooLong: return "AskPass socket 路径超出 Unix 限制"
        case .connectFailed(let err): return "AskPass 客户端连接失败 (\(err))"
        case .invalidResponse: return "AskPass 收到无效响应"
        }
    }
}

/// Manages a local Unix domain socket that responds to OpenSSH `SSH_ASKPASS` requests
/// without ever writing secrets to disk or exposing them in process arguments.
public final class SSHAskPassServer: @unchecked Sendable {
    public typealias InteractivePromptHandler = @Sendable (SSHPromptRequest) async -> String?

    public let socketPath: String
    public let helperScriptPath: String
    public let authToken: String

    private let sessionId: UUID
    private let sessionName: String
    private let credentialStore: CredentialStore
    private let passwordPolicy: PasswordAuthPolicy
    private let localAuthAuthorizer: (@Sendable () async -> Bool)?
    private let interactiveHandler: InteractivePromptHandler?

    private var serverFD: Int32 = -1
    private var acceptSource: DispatchSourceRead?
    private let queue = DispatchQueue(label: "com.mobamac.askpass.server", attributes: .concurrent)
    private let stateLock = NSLock()
    private var passwordAttempts = 0
    private var passphraseAttempts = 0
    private var stopped = false

    public init(
        sessionId: UUID,
        sessionName: String,
        credentialStore: CredentialStore = EncryptedVaultCredentialStore.shared,
        passwordPolicy: PasswordAuthPolicy = .cachedAfterLocalAuth,
        localAuthAuthorizer: (@Sendable () async -> Bool)? = nil,
        executablePath: String? = nil,
        interactiveHandler: InteractivePromptHandler? = nil
    ) throws {
        self.sessionId = sessionId
        self.sessionName = sessionName
        self.credentialStore = credentialStore
        self.passwordPolicy = passwordPolicy
        self.localAuthAuthorizer = localAuthAuthorizer
        self.interactiveHandler = interactiveHandler

        let shortID = String(UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(12)).lowercased()
        self.socketPath = "/tmp/mm-ap-\(getuid())-\(shortID).sock"
        self.helperScriptPath = "/tmp/mm-ap-\(getuid())-\(shortID).sh"
        self.authToken = UUID().uuidString + UUID().uuidString

        let binaryPath = executablePath ?? Bundle.main.executablePath ?? CommandLine.arguments.first ?? "/usr/bin/false"
        try writeHelperScript(binaryPath: binaryPath)
        try startServer()
    }

    deinit {
        stop()
    }

    public var environmentVariables: [String: String] {
        [
            "SSH_ASKPASS": helperScriptPath,
            "SSH_ASKPASS_REQUIRE": "force",
            "DISPLAY": "mobamac:0",
            "MOBAMAC_ASKPASS_SOCK": socketPath,
            "MOBAMAC_ASKPASS_TOKEN": authToken
        ]
    }

    public func resetAttemptCounters() {
        stateLock.withLock {
            passwordAttempts = 0
            passphraseAttempts = 0
        }
    }

    public func stop() {
        stateLock.withLock {
            guard !stopped else { return }
            stopped = true
        }
        acceptSource?.cancel()
        acceptSource = nil
        if serverFD >= 0 {
            close(serverFD)
            serverFD = -1
        }
        unlink(socketPath)
        unlink(helperScriptPath)
    }

    private func writeHelperScript(binaryPath: String) throws {
        let escapedBinary = binaryPath.replacingOccurrences(of: "'", with: "'\\''")
        let script = """
        #!/bin/sh
        exec '\(escapedBinary)' --askpass-helper "$1"
        """
        let url = URL(fileURLWithPath: helperScriptPath)
        try script.write(to: url, atomically: true, encoding: .utf8)
        chmod(helperScriptPath, 0o700)
    }

    private func startServer() throws {
        unlink(socketPath)

        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else {
            throw SSHAskPassError.socketCreationFailed(errno)
        }

        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let pathBytes = Array(socketPath.utf8)
        let maxLen = MemoryLayout.size(ofValue: addr.sun_path)
        guard pathBytes.count < maxLen else {
            close(fd)
            throw SSHAskPassError.socketPathTooLong
        }

        withUnsafeMutablePointer(to: &addr.sun_path) { ptr in
            ptr.withMemoryRebound(to: UInt8.self, capacity: maxLen) { dst in
                for i in 0..<pathBytes.count {
                    dst[i] = pathBytes[i]
                }
                dst[pathBytes.count] = 0
            }
        }

        let bindResult = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                bind(fd, sockPtr, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard bindResult == 0 else {
            let err = errno
            close(fd)
            throw SSHAskPassError.bindFailed(err)
        }

        chmod(socketPath, 0o600)

        guard listen(fd, 8) == 0 else {
            let err = errno
            close(fd)
            unlink(socketPath)
            throw SSHAskPassError.listenFailed(err)
        }

        // Non-blocking server socket for DispatchSourceRead
        let flags = fcntl(fd, F_GETFL)
        _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK)
        self.serverFD = fd

        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        source.setEventHandler { [weak self] in
            self?.acceptPendingConnections()
        }
        source.resume()
        self.acceptSource = source
    }

    private func acceptPendingConnections() {
        while serverFD >= 0 {
            let clientFD = accept(serverFD, nil, nil)
            if clientFD < 0 {
                break
            }
            // Prevent SIGPIPE when writing to closed client
            var one: Int32 = 1
            setsockopt(clientFD, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))

            Task.detached { [weak self] in
                await self?.handleClient(fd: clientFD)
            }
        }
    }

    private func handleClient(fd: Int32) async {
        defer { close(fd) }

        guard let payload = Self.readAllData(from: fd, maxBytes: 8192),
              let text = String(data: payload, encoding: .utf8) else {
            Self.writeString("CANCEL\n", to: fd)
            return
        }

        // Protocol: line 1 = authToken, remaining text = OpenSSH prompt
        guard let newlineIdx = text.firstIndex(of: "\n") else {
            Self.writeString("CANCEL\n", to: fd)
            return
        }
        let receivedToken = String(text[..<newlineIdx])
        guard receivedToken == authToken else {
            Self.writeString("CANCEL\n", to: fd)
            return
        }

        let prompt = String(text[text.index(after: newlineIdx)...])
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let kind = SSHPromptRequest.classify(prompt: prompt)

        if let stored = await resolveStoredCredential(kind: kind) {
            Self.writeString("OK:\(stored)\n", to: fd)
            return
        }

        if let handler = interactiveHandler {
            let allowSave = (kind == .password) ? (passwordPolicy != .alwaysPrompt) : true
            let request = SSHPromptRequest(
                sessionId: sessionId,
                sessionName: sessionName,
                prompt: prompt,
                kind: kind,
                allowSaveToKeychain: allowSave
            )
            if let answer = await handler(request) {
                Self.writeString("OK:\(answer)\n", to: fd)
                return
            }
        }

        Self.writeString("CANCEL\n", to: fd)
    }

    private func resolveStoredCredential(kind: SSHPromptKind) async -> String? {
        switch kind {
        case .password:
            guard passwordPolicy != .alwaysPrompt else {
                return nil
            }
            let attempt: Int = stateLock.withLock {
                let current = passwordAttempts
                passwordAttempts += 1
                return current
            }
            guard attempt == 0,
                  let secret = credentialStore.loadSecret(for: sessionId, kind: .sshPassword),
                  !secret.isEmpty else {
                return nil
            }
            if let authorizer = localAuthAuthorizer {
                let unlocked = await authorizer()
                guard unlocked else { return nil }
            }
            return secret
        case .keyPassphrase:
            let attempt: Int = stateLock.withLock {
                let current = passphraseAttempts
                passphraseAttempts += 1
                return current
            }
            guard attempt == 0,
                  let secret = credentialStore.loadSecret(for: sessionId, kind: .sshKeyPassphrase),
                  !secret.isEmpty else {
                return nil
            }
            if let authorizer = localAuthAuthorizer {
                let unlocked = await authorizer()
                guard unlocked else { return nil }
            }
            return secret
        case .hostKeyConfirmation, .generic:
            return nil
        }
    }

    private static func readAllData(from fd: Int32, maxBytes: Int) -> Data? {
        var buffer = [UInt8](repeating: 0, count: 1024)
        var collected = Data()
        while collected.count < maxBytes {
            let n = read(fd, &buffer, buffer.count)
            if n > 0 {
                collected.append(contentsOf: buffer[0..<n])
            } else if n == 0 {
                break
            } else if errno == EINTR {
                continue
            } else {
                break
            }
        }
        return collected.isEmpty ? nil : collected
    }

    private static func writeString(_ str: String, to fd: Int32) {
        let bytes = Array(str.utf8)
        var offset = 0
        while offset < bytes.count {
            let written = bytes.withUnsafeBytes { rawBuf in
                write(fd, rawBuf.baseAddress!.advanced(by: offset), bytes.count - offset)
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

/// Client used by `MobaMac --askpass-helper <prompt>` (and unit tests) to talk to `SSHAskPassServer`.
public enum SSHAskPassClient {
    public static func request(socketPath: String, token: String, prompt: String) throws -> String? {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else {
            throw SSHAskPassError.socketCreationFailed(errno)
        }
        defer { close(fd) }

        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let pathBytes = Array(socketPath.utf8)
        let maxLen = MemoryLayout.size(ofValue: addr.sun_path)
        guard pathBytes.count < maxLen else {
            throw SSHAskPassError.socketPathTooLong
        }

        withUnsafeMutablePointer(to: &addr.sun_path) { ptr in
            ptr.withMemoryRebound(to: UInt8.self, capacity: maxLen) { dst in
                for i in 0..<pathBytes.count {
                    dst[i] = pathBytes[i]
                }
                dst[pathBytes.count] = 0
            }
        }

        let connectRes = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                connect(fd, sockPtr, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard connectRes == 0 else {
            throw SSHAskPassError.connectFailed(errno)
        }

        let message = "\(token)\n\(prompt)"
        let sendBytes = Array(message.utf8)
        var offset = 0
        while offset < sendBytes.count {
            let n = sendBytes.withUnsafeBytes { rawBuf in
                write(fd, rawBuf.baseAddress!.advanced(by: offset), sendBytes.count - offset)
            }
            if n > 0 {
                offset += n
            } else if n < 0 && errno == EINTR {
                continue
            } else {
                break
            }
        }
        // Signal EOF to server so it finishes reading request
        shutdown(fd, SHUT_WR)

        var buf = [UInt8](repeating: 0, count: 1024)
        var respData = Data()
        while true {
            let n = read(fd, &buf, buf.count)
            if n > 0 {
                respData.append(contentsOf: buf[0..<n])
            } else if n == 0 {
                break
            } else if errno == EINTR {
                continue
            } else {
                break
            }
        }

        guard let resp = String(data: respData, encoding: .utf8) else {
            throw SSHAskPassError.invalidResponse
        }

        if resp.hasPrefix("OK:") {
            var secret = String(resp.dropFirst(3))
            if secret.hasSuffix("\n") {
                secret.removeLast()
            }
            return secret
        }
        return nil
    }

    /// Invoked from `main` when launched as `MobaMac --askpass-helper <prompt>`.
    public static func runFromProcessArgs(_ args: [String]) -> Int32 {
        let env = ProcessInfo.processInfo.environment
        guard let sockPath = env["MOBAMAC_ASKPASS_SOCK"],
              let token = env["MOBAMAC_ASKPASS_TOKEN"] else {
            return 1
        }
        let prompt = args.count > 2 ? args[2] : ""
        do {
            if let answer = try request(socketPath: sockPath, token: token, prompt: prompt) {
                if let data = (answer + "\n").data(using: .utf8) {
                    FileHandle.standardOutput.write(data)
                }
                return 0
            }
            return 1
        } catch {
            return 1
        }
    }
}
