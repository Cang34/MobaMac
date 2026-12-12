import Foundation

// MARK: - Snippets (with {{variable}} template support)

public struct CommandSnippet: Codable, Identifiable, Equatable, Hashable, Sendable {
    public var id: UUID
    public var name: String
    public var group: String
    public var command: String
    public var description: String
    public var autoExecute: Bool

    public init(
        id: UUID = UUID(),
        name: String,
        group: String = "常用排查",
        command: String,
        description: String = "",
        autoExecute: Bool = true
    ) {
        self.id = id
        self.name = name
        self.group = group
        self.command = command
        self.description = description
        self.autoExecute = autoExecute
    }

    /// Extracts ordered unique placeholder names from `{{var_name}}` tokens.
    public func templateVariables() -> [String] {
        guard let regex = try? NSRegularExpression(pattern: #"\{\{\s*([A-Za-z0-9_\u4e00-\u9fff-]+)\s*\}\}"#) else {
            return []
        }
        let ns = command as NSString
        let matches = regex.matches(in: command, range: NSRange(location: 0, length: ns.length))
        var seen = Set<String>()
        var result: [String] = []
        for m in matches where m.numberOfRanges >= 2 {
            let name = ns.substring(with: m.range(at: 1))
            if !seen.contains(name) {
                seen.insert(name)
                result.append(name)
            }
        }
        return result
    }

    public func render(values: [String: String]) -> String {
        guard let regex = try? NSRegularExpression(pattern: #"\{\{\s*([A-Za-z0-9_\u4e00-\u9fff-]+)\s*\}\}"#) else {
            return command
        }
        let ns = command as NSString
        let matches = regex.matches(in: command, range: NSRange(location: 0, length: ns.length))
        var output = command
        for m in matches.reversed() where m.numberOfRanges >= 2 {
            let varName = ns.substring(with: m.range(at: 1))
            if let replacement = values[varName], let range = Range(m.range, in: output) {
                output.replaceSubrange(range, with: replacement)
            }
        }
        return output
    }

    public static let defaultSnippets: [CommandSnippet] = [
        CommandSnippet(
            id: UUID(uuidString: "22222222-2222-4222-8222-000000000001")!,
            name: "查看监听端口占用",
            group: "常用排查",
            command: "ss -tunlp",
            description: "列出所有 TCP/UDP 监听端口及对应进程"
        ),
        CommandSnippet(
            id: UUID(uuidString: "22222222-2222-4222-8222-000000000002")!,
            name: "按网卡和端口抓包",
            group: "网络排障",
            command: "tcpdump -i {{iface}} port {{port}} -nn -w /tmp/{{name}}.pcap",
            description: "抓取指定网卡与端口流量保存为 pcap 文件"
        ),
        CommandSnippet(
            id: UUID(uuidString: "22222222-2222-4222-8222-000000000003")!,
            name: "实时追踪日志文件",
            group: "日志分析",
            command: "tail -n 100 -f {{logfile}}",
            description: "输出最后 100 行并持续追踪新增日志"
        ),
        CommandSnippet(
            id: UUID(uuidString: "22222222-2222-4222-8222-000000000004")!,
            name: "定位磁盘大文件 Top 15",
            group: "常用排查",
            command: "du -xh --max-depth=2 {{path}} 2>/dev/null | sort -hr | head -n 15",
            description: "快速找出占用磁盘空间最大的目录"
        ),
        CommandSnippet(
            id: UUID(uuidString: "22222222-2222-4222-8222-000000000005")!,
            name: "查看失败的 Systemd 服务",
            group: "常用排查",
            command: "systemctl --failed",
            description: "检查异常退出的系统服务"
        ),
        CommandSnippet(
            id: UUID(uuidString: "22222222-2222-4222-8222-000000000006")!,
            name: "Docker 容器实时资源",
            group: "容器运维",
            command: "docker stats --no-stream --format 'table {{.Name}}\t{{.CPUPerc}}\t{{.MemUsage}}\t{{.NetIO}}'",
            description: "快照展示各容器 CPU、内存与网络 IO"
        )
    ]
}

// MARK: - Macros (Keystroke Recording & Replay)

public struct MacroKeystrokeEvent: Codable, Equatable, Hashable, Sendable {
    public let bytes: Data
    public let delayMilliseconds: Int

    public init(bytes: Data, delayMilliseconds: Int) {
        self.bytes = bytes
        self.delayMilliseconds = max(0, min(delayMilliseconds, 5000))
    }
}

public struct RecordedMacro: Codable, Identifiable, Equatable, Hashable, Sendable {
    public var id: UUID
    public var name: String
    public var events: [MacroKeystrokeEvent]
    public var createdAt: Date

    public init(
        id: UUID = UUID(),
        name: String,
        events: [MacroKeystrokeEvent],
        createdAt: Date = Date()
    ) {
        self.id = id
        self.name = name
        self.events = events
        self.createdAt = createdAt
    }

    public var previewText: String {
        let joined = events.compactMap { String(data: $0.bytes, encoding: .utf8) }.joined()
        return joined
            .replacingOccurrences(of: "\r", with: "↵ ")
            .replacingOccurrences(of: "\n", with: "↵ ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

// MARK: - SSH Tunnel / Port Forwarding Rules

public enum SSHTunnelKind: String, Codable, CaseIterable, Sendable, Identifiable {
    case local
    case remote
    case dynamicSOCKS5

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .local: return "本地转发 (-L)"
        case .remote: return "远程转发 (-R)"
        case .dynamicSOCKS5: return "SOCKS5 代理 (-D)"
        }
    }

    public var shortTag: String {
        switch self {
        case .local: return "-L"
        case .remote: return "-R"
        case .dynamicSOCKS5: return "-D"
        }
    }
}

public struct SSHTunnelRule: Codable, Identifiable, Equatable, Hashable, Sendable {
    public var id: UUID
    public var name: String
    public var sessionId: UUID
    public var kind: SSHTunnelKind
    public var bindHost: String
    public var bindPort: Int
    public var targetHost: String
    public var targetPort: Int
    public var autoReconnect: Bool

    public init(
        id: UUID = UUID(),
        name: String,
        sessionId: UUID,
        kind: SSHTunnelKind = .local,
        bindHost: String = "127.0.0.1",
        bindPort: Int = 18080,
        targetHost: String = "127.0.0.1",
        targetPort: Int = 80,
        autoReconnect: Bool = true
    ) {
        self.id = id
        self.name = name
        self.sessionId = sessionId
        self.kind = kind
        self.bindHost = bindHost
        self.bindPort = bindPort
        self.targetHost = targetHost
        self.targetPort = targetPort
        self.autoReconnect = autoReconnect
    }

    public func sshForwardArguments() -> [String] {
        let bind = bindHost.trimmingCharacters(in: .whitespaces).isEmpty ? "127.0.0.1" : bindHost
        switch kind {
        case .local:
            return ["-L", "\(bind):\(bindPort):\(targetHost):\(targetPort)"]
        case .remote:
            return ["-R", "\(bind):\(bindPort):\(targetHost):\(targetPort)"]
        case .dynamicSOCKS5:
            return ["-D", "\(bind):\(bindPort)"]
        }
    }

    public func topologySummary(jumpName: String) -> String {
        switch kind {
        case .local:
            return "本机 :\(bindPort) ──▶ \(jumpName) ──▶ \(targetHost):\(targetPort)"
        case .remote:
            return "\(jumpName) :\(bindPort) ──▶ 本机 ──▶ \(targetHost):\(targetPort)"
        case .dynamicSOCKS5:
            return "SOCKS5 :\(bindPort) ──▶ \(jumpName) ──▶ 内网/公网"
        }
    }
}

// MARK: - Productivity Persistence

public struct ProductivityLibrary: Codable, Equatable, Sendable {
    public var schemaVersion: Int
    public var snippets: [CommandSnippet]
    public var macros: [RecordedMacro]
    public var tunnels: [SSHTunnelRule]
    public var highlightRules: [SyntaxHighlightRule]

    public init(
        schemaVersion: Int = 1,
        snippets: [CommandSnippet] = CommandSnippet.defaultSnippets,
        macros: [RecordedMacro] = [],
        tunnels: [SSHTunnelRule] = [],
        highlightRules: [SyntaxHighlightRule] = SyntaxHighlightRule.builtInPresets
    ) {
        self.schemaVersion = schemaVersion
        self.snippets = snippets
        self.macros = macros
        self.tunnels = tunnels
        self.highlightRules = highlightRules
    }
}

public final class ProductivityPersistence: Sendable {
    public let fileURL: URL

    public init(paths: AppPaths = AppPaths()) {
        self.fileURL = paths.baseDirectory.appendingPathComponent("productivity.json")
    }

    public func load() -> ProductivityLibrary {
        guard let data = try? Data(contentsOf: fileURL) else {
            return ProductivityLibrary()
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return (try? decoder.decode(ProductivityLibrary.self, from: data)) ?? ProductivityLibrary()
    }

    public func save(_ library: ProductivityLibrary) throws {
        let dir = fileURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(library)
        try data.write(to: fileURL, options: [.atomic])
    }
}
