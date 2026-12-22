import Foundation

/// Only submitted commands and connection events are eligible. Never record raw keystrokes or PTY output.
public final class OperationLog: Sendable {
    public let directory: URL
    private let queue = DispatchQueue(label: "com.mobamac.operations", qos: .utility)

    public init(base: URL) {
        directory = base.appendingPathComponent("Logs", isDirectory: true)
    }

    public static func safeCommand(_ command: String) -> String? {
        guard !command.isEmpty, command.utf8.count <= 4096,
              !command.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains),
              !command.contains("PRIVATE KEY"),
              command.range(of: #"(?i)(?:password|passwd|secret|token|api[_-]?key|authorization|passphrase|口令|密码|验证码)\s*(?:[:=]|\s)|(?:^|\s)(?:mysql\S*|sshpass|redis-cli|docker\s+login)\s+.*(?:-p|-a)\s*\S+"#, options: .regularExpression) == nil,
              SecretRedactor.redact(command) == command else { return nil }
        return command
    }

    public func record(host: String, command: String? = nil, event: String = "命令") {
        let now = Date()
        queue.async { [directory] in
            let stamp = ISO8601DateFormatter()
            stamp.timeZone = .current
            let time = stamp.string(from: now)
            let key = host.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? "session"
            let folder = directory.appendingPathComponent(String(key.prefix(160)), isDirectory: true)
            let path = folder.appendingPathComponent(String(time.prefix(10)) + ".log")
            let detail = command.map { Self.safeCommand($0) ?? "[已省略敏感或多行内容]" } ?? ""
            do {
                let fm = FileManager.default
                try fm.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
                let fd = Darwin.open(path.path, O_CREAT | O_NOFOLLOW | O_APPEND | O_WRONLY, 0o600)
                guard fd >= 0 else { return }
                let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
                try handle.write(contentsOf: Data("\(time)\t\(event)\t\(detail)\n".utf8))
                try handle.close()
            } catch { NSLog("MobaMac 写入操作日志失败") }
        }
    }

    public func flush() { queue.sync {} }
}
