import Foundation

public enum SSHTunnelRuntimeStatus: Equatable, Sendable {
    case stopped
    case starting
    case active
    case reconnecting(Int)
    case error(String)

    public var isRunning: Bool {
        switch self {
        case .starting, .active, .reconnecting: return true
        default: return false
        }
    }

    public var label: String {
        switch self {
        case .stopped: return "已停止"
        case .starting: return "启动中..."
        case .active: return "运行中"
        case .reconnecting(let n): return "重连中 (#\(n))"
        case .error(let msg): return "异常：\(msg)"
        }
    }
}

/// Manages active SSH port-forwarding subprocesses (`ssh -N -L/-R/-D`) with ControlMaster reuse,
/// AskPass authentication, live log capture, and optional automatic reconnect.
public actor SSHTunnelManager {
    public typealias StatusCallback = @Sendable (UUID, SSHTunnelRuntimeStatus, String?) -> Void

    private final class RunningEntry: @unchecked Sendable {
        var process: Process?
        var askPass: SSHAskPassServer?
        var loopTask: Task<Void, Never>?
        var stoppedByUser: Bool = false
    }

    private var entries: [UUID: RunningEntry] = [:]
    private let commandBuilder = SSHCommandBuilder()

    public init() {}

    public func buildTunnelArguments(
        rule: SSHTunnelRule,
        session: SessionConfig,
        allSessions: [SessionConfig]
    ) -> SSHLaunchSpec {
        let base = commandBuilder.buildInteractiveCommand(for: session, allSessions: allSessions)
        // Strip target at end, insert `-N`, `-o ExitOnForwardFailure=yes`, forward flags, then target
        var args = base.arguments
        let target = args.popLast() ?? base.target
        args.append(contentsOf: [
            "-N",
            "-T",
            "-o", "ExitOnForwardFailure=yes"
        ])
        args.append(contentsOf: rule.sshForwardArguments())
        args.append(target)
        return SSHLaunchSpec(
            executable: base.executable,
            arguments: args,
            controlPath: base.controlPath,
            target: target
        )
    }

    public func startTunnel(
        rule: SSHTunnelRule,
        session: SessionConfig,
        allSessions: [SessionConfig],
        credentialStore: CredentialStore,
        localAuthAuthorizer: (@Sendable () async -> Bool)? = nil,
        interactivePromptHandler: SSHAskPassServer.InteractivePromptHandler?,
        onUpdate: @escaping StatusCallback
    ) {
        stopTunnel(id: rule.id)

        let entry = RunningEntry()
        entries[rule.id] = entry

        let spec = buildTunnelArguments(rule: rule, session: session, allSessions: allSessions)

        entry.loopTask = Task { [weak self] in
            guard let self else { return }
            var attempt = 0

            while !Task.isCancelled && !entry.stoppedByUser {
                if attempt == 0 {
                    onUpdate(rule.id, .starting, "正在建立隧道：\(rule.topologySummary(jumpName: session.name))")
                } else {
                    onUpdate(rule.id, .reconnecting(attempt), "第 \(attempt) 次尝试重连...")
                }

                var env = ProcessInfo.processInfo.environment
                var askPass: SSHAskPassServer?
                if let server = try? SSHAskPassServer(
                    sessionId: session.id,
                    sessionName: "\(session.name) [隧道]",
                    credentialStore: credentialStore,
                    passwordPolicy: session.ssh.passwordPolicy,
                    localAuthAuthorizer: localAuthAuthorizer,
                    interactiveHandler: interactivePromptHandler
                ) {
                    askPass = server
                    entry.askPass = server
                    for (k, v) in server.environmentVariables {
                        env[k] = v
                    }
                }

                let proc = Process()
                proc.executableURL = URL(fileURLWithPath: spec.executable)
                proc.arguments = spec.arguments
                proc.environment = env
                proc.standardInput = FileHandle.nullDevice
                let errPipe = Pipe()
                proc.standardOutput = errPipe
                proc.standardError = errPipe
                entry.process = proc

                let stderrBuffer = LockedLogCollector()
                errPipe.fileHandleForReading.readabilityHandler = { handle in
                    let data = handle.availableData
                    if !data.isEmpty, let line = String(data: data, encoding: .utf8) {
                        stderrBuffer.append(line)
                        let clean = line.trimmingCharacters(in: .whitespacesAndNewlines)
                        if !clean.isEmpty {
                            onUpdate(rule.id, .starting, clean)
                        }
                    }
                }

                do {
                    try proc.run()
                } catch {
                    askPass?.stop()
                    onUpdate(rule.id, .error(error.localizedDescription), error.localizedDescription)
                    break
                }

                // If process stays alive past 1.2s without exiting, mark tunnel active!
                let aliveMonitor = Task {
                    try? await Task.sleep(for: .milliseconds(1200))
                    guard !Task.isCancelled, !entry.stoppedByUser, proc.isRunning else { return }
                    onUpdate(rule.id, .active, "隧道已就绪：\(rule.topologySummary(jumpName: session.name))")
                }

                let exitStatus: Int32 = await withCheckedContinuation { cont in
                    proc.terminationHandler = { p in
                        cont.resume(returning: p.terminationStatus)
                    }
                }

                aliveMonitor.cancel()
                errPipe.fileHandleForReading.readabilityHandler = nil
                askPass?.stop()
                entry.askPass = nil
                entry.process = nil

                if entry.stoppedByUser || Task.isCancelled {
                    onUpdate(rule.id, .stopped, "隧道已停止")
                    break
                }

                let errDetail = stderrBuffer.summary()
                if !rule.autoReconnect {
                    let msg = errDetail.isEmpty ? "进程退出 (code \(exitStatus))" : errDetail
                    onUpdate(rule.id, .error(msg), msg)
                    break
                }

                attempt += 1
                let backoffSec = min(15, attempt * 2)
                onUpdate(rule.id, .reconnecting(attempt), errDetail.isEmpty ? "连接中断，\(backoffSec) 秒后重连" : "\(errDetail)（\(backoffSec)秒后重连）")
                try? await Task.sleep(for: .seconds(backoffSec))
            }

            await self.clearEntryIfMatching(id: rule.id, entry: entry)
        }
    }

    public func stopTunnel(id: UUID) {
        guard let entry = entries.removeValue(forKey: id) else { return }
        entry.stoppedByUser = true
        entry.loopTask?.cancel()
        if let proc = entry.process, proc.isRunning {
            proc.terminate()
        }
        entry.askPass?.stop()
    }

    public func stopAll() {
        for id in Array(entries.keys) {
            stopTunnel(id: id)
        }
    }

    private func clearEntryIfMatching(id: UUID, entry: RunningEntry) {
        if entries[id] === entry {
            entries.removeValue(forKey: id)
        }
    }
}

private final class LockedLogCollector: @unchecked Sendable {
    private let lock = NSLock()
    private var chunks: [String] = []

    func append(_ s: String) {
        lock.withLock {
            chunks.append(s)
            if chunks.count > 20 { chunks.removeFirst() }
        }
    }

    func summary() -> String {
        lock.withLock {
            chunks.joined().trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }
}
