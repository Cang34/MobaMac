import Foundation
import Darwin

public struct SSHLaunchSpec: Sendable, Equatable {
    public let executable: String
    public let arguments: [String]
    public let controlPath: String
    public let target: String

    public init(executable: String, arguments: [String], controlPath: String, target: String) {
        self.executable = executable
        self.arguments = arguments
        self.controlPath = controlPath
        self.target = target
    }
}

public struct SSHCommandBuilder: Sendable {
    public let sshExecutable: String

    public init(sshExecutable: String = "/usr/bin/ssh") {
        self.sshExecutable = sshExecutable
    }

    /// Computes a short deterministic ControlPath under `/tmp` that stays well within macOS's 104-byte `sun_path` limit.
    /// When `connectionNonce` is supplied (e.g. for `alwaysPrompt` password policy), each launch gets an isolated socket.
    public func controlPath(for session: SessionConfig, connectionNonce: String? = nil) -> String {
        var key: String
        if let alias = session.ssh.sshConfigHostAlias, !alias.isEmpty, session.isReadOnlySSHConfig {
            key = "alias:\(alias)"
        } else {
            key = "\(session.id.uuidString):\(session.ssh.username)@\(session.ssh.host):\(session.ssh.port)"
        }
        if let connectionNonce, !connectionNonce.isEmpty {
            key += ":\(connectionNonce)"
        }
        let hashHex = Self.fnv1a64Hex(key)
        return "/tmp/mm-\(getuid())-\(hashHex).sock"
    }

    /// Resolves `-J` ProxyJump string, recursively expanding linked sessions while preventing cycles.
    public func resolveProxyJump(
        for session: SessionConfig,
        allSessions: [SessionConfig]
    ) -> String? {
        var visited = Set<UUID>([session.id])
        return resolveJumpChain(mode: session.ssh.jumpHost, allSessions: allSessions, visited: &visited)
    }

    private func resolveJumpChain(
        mode: JumpHostMode,
        allSessions: [SessionConfig],
        visited: inout Set<UUID>
    ) -> String? {
        switch mode {
        case .none:
            return nil
        case .proxyJump(let raw):
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        case .linkedSession(let targetId):
            guard !visited.contains(targetId),
                  let jumpSession = allSessions.first(where: { $0.id == targetId }),
                  jumpSession.protocolType == .ssh else {
                return nil
            }
            visited.insert(targetId)

            let thisHop: String
            if let alias = jumpSession.ssh.sshConfigHostAlias, !alias.isEmpty, jumpSession.isReadOnlySSHConfig {
                thisHop = alias
            } else {
                let userPrefix = jumpSession.ssh.username.isEmpty ? "" : "\(jumpSession.ssh.username)@"
                let portSuffix = jumpSession.ssh.port == 22 ? "" : ":\(jumpSession.ssh.port)"
                thisHop = "\(userPrefix)\(jumpSession.ssh.host)\(portSuffix)"
            }

            if let upstream = resolveJumpChain(mode: jumpSession.ssh.jumpHost, allSessions: allSessions, visited: &visited) {
                return "\(upstream),\(thisHop)"
            }
            return thisHop
        }
    }

    /// Common base flags shared between interactive SSH terminal and multiplexed SFTP subsystem.
    private func commonOptions(
        for session: SessionConfig,
        allSessions: [SessionConfig],
        controlPath: String,
        enableControlMaster: Bool
    ) -> (options: [String], target: String) {
        var args: [String] = []
        let ssh = session.ssh

        if enableControlMaster {
            let persistValue = (ssh.authMethod == .password && ssh.passwordPolicy == .alwaysPrompt) ? "no" : "10m"
            args.append(contentsOf: ["-o", "ControlMaster=auto"])
            args.append(contentsOf: ["-o", "ControlPath=\(controlPath)"])
            args.append(contentsOf: ["-o", "ControlPersist=\(persistValue)"])
        }

        if ssh.serverAliveInterval > 0 {
            args.append(contentsOf: ["-o", "ServerAliveInterval=\(ssh.serverAliveInterval)"])
            args.append(contentsOf: ["-o", "ServerAliveCountMax=3"])
        }

        // Keep standard host key checking on, allowing AskPass to prompt on unknown keys
        args.append(contentsOf: ["-o", "StrictHostKeyChecking=ask"])

        if ssh.legacyCryptoEnabled {
            args.append(contentsOf: [
                "-o", "KexAlgorithms=+diffie-hellman-group14-sha1,diffie-hellman-group1-sha1,diffie-hellman-group-exchange-sha1",
                "-o", "HostKeyAlgorithms=+ssh-rsa",
                "-o", "PubkeyAcceptedAlgorithms=+ssh-rsa",
                "-o", "Ciphers=+aes128-cbc,3des-cbc"
            ])
        }

        // If connecting via a read-only ~/.ssh/config entry, pass the alias directly so OpenSSH uses all config directives
        if session.isReadOnlySSHConfig, let alias = ssh.sshConfigHostAlias, !alias.isEmpty {
            return (args, alias)
        }

        if ssh.port != 22 && (1...65535).contains(ssh.port) {
            args.append(contentsOf: ["-p", String(ssh.port)])
        }

        if !ssh.username.isEmpty {
            args.append(contentsOf: ["-l", ssh.username])
        }

        switch ssh.authMethod {
        case .privateKey:
            let expandedKey = NSString(string: ssh.privateKeyPath).expandingTildeInPath
            if !expandedKey.isEmpty {
                args.append(contentsOf: ["-i", expandedKey])
                args.append(contentsOf: ["-o", "IdentitiesOnly=yes"])
            }
        case .password:
            args.append(contentsOf: ["-o", "PreferredAuthentications=keyboard-interactive,password,publickey"])
        case .sshAgent:
            break
        }

        if ssh.forwardAgent {
            args.append("-A")
        }

        if ssh.compression {
            args.append("-C")
        }

        if let proxyJump = resolveProxyJump(for: session, allSessions: allSessions) {
            args.append(contentsOf: ["-J", proxyJump])
        } else if let proxyCommand = ssh.proxyCommand, !proxyCommand.isEmpty {
            args.append(contentsOf: ["-o", "ProxyCommand=\(proxyCommand)"])
        }

        if !ssh.extraArguments.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            args.append(contentsOf: Self.splitArguments(ssh.extraArguments))
        }

        let target = ssh.host.isEmpty ? (ssh.sshConfigHostAlias ?? "") : ssh.host
        return (args, target)
    }

    public func buildInteractiveCommand(
        for session: SessionConfig,
        allSessions: [SessionConfig] = [],
        connectionNonce: String? = nil
    ) -> SSHLaunchSpec {
        let shouldIsolate = (session.ssh.authMethod == .password && session.ssh.passwordPolicy == .alwaysPrompt)
        let effectiveNonce = shouldIsolate ? (connectionNonce ?? UUID().uuidString) : nil
        let sock = controlPath(for: session, connectionNonce: effectiveNonce)
        let (opts, target) = commonOptions(
            for: session,
            allSessions: allSessions,
            controlPath: sock,
            enableControlMaster: true
        )
        var args = opts
        args.append(target)
        return SSHLaunchSpec(
            executable: sshExecutable,
            arguments: args,
            controlPath: sock,
            target: target
        )
    }

    /// Builds `ssh ... -T -s <target> sftp` reusing the ControlMaster socket.
    public func buildSFTPSubsystemCommand(
        for session: SessionConfig,
        allSessions: [SessionConfig] = [],
        controlPath overridePath: String? = nil
    ) -> SSHLaunchSpec {
        let sock = overridePath ?? controlPath(for: session)
        let (opts, target) = commonOptions(
            for: session,
            allSessions: allSessions,
            controlPath: sock,
            enableControlMaster: true
        )
        var args = opts
        args.append(contentsOf: ["-T", "-s", target, "sftp"])
        return SSHLaunchSpec(
            executable: sshExecutable,
            arguments: args,
            controlPath: sock,
            target: target
        )
    }

    public func buildControlCommand(
        _ verb: String,
        controlPath: String,
        target: String
    ) -> [String] {
        ["-O", verb, "-S", controlPath, target]
    }

    /// Checks whether the ControlMaster socket is currently live (`ssh -O check`).
    public func isControlMasterAlive(controlPath: String, target: String) -> Bool {
        guard FileManager.default.fileExists(atPath: controlPath) else { return false }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: sshExecutable)
        process.arguments = buildControlCommand("check", controlPath: controlPath, target: target)
        process.standardOutput = Pipe()
        process.standardError = Pipe()
        do {
            try process.run()
            process.waitUntilExit()
            return process.terminationStatus == 0
        } catch {
            return false
        }
    }

    /// Cleanly terminates a ControlMaster background socket (`ssh -O exit`).
    public func closeControlMaster(controlPath: String, target: String) {
        guard FileManager.default.fileExists(atPath: controlPath) else { return }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: sshExecutable)
        process.arguments = buildControlCommand("exit", controlPath: controlPath, target: target)
        process.standardOutput = Pipe()
        process.standardError = Pipe()
        try? process.run()
        process.waitUntilExit()
    }

    public static func splitArguments(_ commandLine: String) -> [String] {
        var result: [String] = []
        var current = ""
        var inSingle = false
        var inDouble = false
        var escaped = false

        for ch in commandLine {
            if escaped {
                current.append(ch)
                escaped = false
                continue
            }
            if ch == "\\" && !inSingle {
                escaped = true
                continue
            }
            if ch == "'" && !inDouble {
                inSingle.toggle()
                continue
            }
            if ch == "\"" && !inSingle {
                inDouble.toggle()
                continue
            }
            if (ch == " " || ch == "\t") && !inSingle && !inDouble {
                if !current.isEmpty {
                    result.append(current)
                    current = ""
                }
                continue
            }
            current.append(ch)
        }
        if !current.isEmpty {
            result.append(current)
        }
        return result
    }

    private static func fnv1a64Hex(_ input: String) -> String {
        var hash: UInt64 = 0xcbf29ce484222325
        for byte in input.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x100000001b3
        }
        return String(format: "%016llx", hash)
    }
}
