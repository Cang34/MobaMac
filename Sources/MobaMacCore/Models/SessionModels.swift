import Foundation

public enum SessionProtocolType: String, Codable, CaseIterable, Sendable, Identifiable {
    case ssh
    case localShell
    case serial
    case telnet
    case vnc
    case rdp

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .ssh: return "SSH"
        case .localShell: return "本地终端"
        case .serial: return "串口"
        case .telnet: return "Telnet"
        case .vnc: return "VNC"
        case .rdp: return "RDP"
        }
    }

    public var systemImage: String {
        switch self {
        case .ssh: return "terminal.fill"
        case .localShell: return "apple.terminal"
        case .serial: return "cable.connector"
        case .telnet: return "network"
        case .vnc: return "display"
        case .rdp: return "rectangle.on.rectangle"
        }
    }

    public var isImplementedInPhase1: Bool {
        true
    }

    public var usesTerminalView: Bool {
        switch self {
        case .ssh, .localShell, .serial, .telnet:
            return true
        case .vnc, .rdp:
            return false
        }
    }
}

public enum EnvironmentTag: String, Codable, CaseIterable, Sendable, Identifiable {
    case none
    case production
    case staging
    case network
    case development
    case personal

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .none: return "默认"
        case .production: return "生产环境"
        case .staging: return "测试环境"
        case .network: return "网络设备"
        case .development: return "开发环境"
        case .personal: return "个人主机"
        }
    }

    public var colorHex: String {
        switch self {
        case .none: return "#8E8E93"
        case .production: return "#FF3B30"
        case .staging: return "#007AFF"
        case .network: return "#FF9500"
        case .development: return "#34C759"
        case .personal: return "#AF52DE"
        }
    }

    public var isHighRisk: Bool {
        self == .production
    }
}

public enum SSHAuthMethod: String, Codable, CaseIterable, Sendable, Identifiable {
    case password
    case privateKey
    case sshAgent

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .password: return "密码认证"
        case .privateKey: return "私钥文件"
        case .sshAgent: return "SSH Agent / 自动协商"
        }
    }
}

public enum PasswordAuthPolicy: String, Codable, CaseIterable, Sendable, Identifiable {
    /// Verify macOS Touch ID / local login password once, then auto-fill Keychain password during the unlock window.
    case cachedAfterLocalAuth
    /// Never auto-fill from Keychain; always require entering the SSH password on every new connection.
    case alwaysPrompt

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .cachedAfterLocalAuth: return "校验本机密码后免输（默认始终允许）"
        case .alwaysPrompt: return "每次连接都手动输入密码"
        }
    }

    public var shortTag: String {
        switch self {
        case .cachedAfterLocalAuth: return "本机校验免密"
        case .alwaysPrompt: return "每次输密"
        }
    }
}

public enum JumpHostMode: Codable, Equatable, Hashable, Sendable {
    case none
    case proxyJump(String)
    case linkedSession(UUID)

    private enum CodingKeys: String, CodingKey {
        case type, value
    }

    private enum Kind: String, Codable {
        case none, proxyJump, linkedSession
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let type = try container.decode(Kind.self, forKey: .type)
        switch type {
        case .none:
            self = .none
        case .proxyJump:
            let spec = try container.decode(String.self, forKey: .value)
            self = .proxyJump(spec)
        case .linkedSession:
            let id = try container.decode(UUID.self, forKey: .value)
            self = .linkedSession(id)
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .none:
            try container.encode(Kind.none, forKey: .type)
        case .proxyJump(let spec):
            try container.encode(Kind.proxyJump, forKey: .type)
            try container.encode(spec, forKey: .value)
        case .linkedSession(let id):
            try container.encode(Kind.linkedSession, forKey: .type)
            try container.encode(id, forKey: .value)
        }
    }
}

public struct SSHOptions: Codable, Equatable, Hashable, Sendable {
    public var host: String
    public var port: Int
    public var username: String
    public var authMethod: SSHAuthMethod
    public var passwordPolicy: PasswordAuthPolicy
    public var privateKeyPath: String
    public var jumpHost: JumpHostMode
    public var forwardAgent: Bool
    public var legacyCryptoEnabled: Bool
    public var compression: Bool
    public var serverAliveInterval: Int
    public var startupCommand: String
    public var extraArguments: String
    public var sftpInitialPath: String
    public var sshConfigHostAlias: String?
    public var proxyCommand: String?

    public init(
        host: String = "",
        port: Int = 22,
        username: String = "",
        authMethod: SSHAuthMethod = .sshAgent,
        passwordPolicy: PasswordAuthPolicy = .cachedAfterLocalAuth,
        privateKeyPath: String = "",
        jumpHost: JumpHostMode = .none,
        forwardAgent: Bool = false,
        legacyCryptoEnabled: Bool = false,
        compression: Bool = false,
        serverAliveInterval: Int = 30,
        startupCommand: String = "",
        extraArguments: String = "",
        sftpInitialPath: String = "",
        sshConfigHostAlias: String? = nil,
        proxyCommand: String? = nil
    ) {
        self.host = host
        self.port = port
        self.username = username
        self.authMethod = authMethod
        self.passwordPolicy = passwordPolicy
        self.privateKeyPath = privateKeyPath
        self.jumpHost = jumpHost
        self.forwardAgent = forwardAgent
        self.legacyCryptoEnabled = legacyCryptoEnabled
        self.compression = compression
        self.serverAliveInterval = serverAliveInterval
        self.startupCommand = startupCommand
        self.extraArguments = extraArguments
        self.sftpInitialPath = sftpInitialPath
        self.sshConfigHostAlias = sshConfigHostAlias
        self.proxyCommand = proxyCommand
    }

    private enum CodingKeys: String, CodingKey {
        case host, port, username, authMethod, passwordPolicy, privateKeyPath
        case jumpHost, forwardAgent, legacyCryptoEnabled, compression
        case serverAliveInterval, startupCommand, extraArguments, sftpInitialPath
        case sshConfigHostAlias, proxyCommand
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.host = try c.decodeIfPresent(String.self, forKey: .host) ?? ""
        self.port = try c.decodeIfPresent(Int.self, forKey: .port) ?? 22
        self.username = try c.decodeIfPresent(String.self, forKey: .username) ?? ""
        self.authMethod = try c.decodeIfPresent(SSHAuthMethod.self, forKey: .authMethod) ?? .sshAgent
        self.passwordPolicy = try c.decodeIfPresent(PasswordAuthPolicy.self, forKey: .passwordPolicy) ?? .cachedAfterLocalAuth
        self.privateKeyPath = try c.decodeIfPresent(String.self, forKey: .privateKeyPath) ?? ""
        self.jumpHost = try c.decodeIfPresent(JumpHostMode.self, forKey: .jumpHost) ?? .none
        self.forwardAgent = try c.decodeIfPresent(Bool.self, forKey: .forwardAgent) ?? false
        self.legacyCryptoEnabled = try c.decodeIfPresent(Bool.self, forKey: .legacyCryptoEnabled) ?? false
        self.compression = try c.decodeIfPresent(Bool.self, forKey: .compression) ?? false
        self.serverAliveInterval = try c.decodeIfPresent(Int.self, forKey: .serverAliveInterval) ?? 30
        self.startupCommand = try c.decodeIfPresent(String.self, forKey: .startupCommand) ?? ""
        self.extraArguments = try c.decodeIfPresent(String.self, forKey: .extraArguments) ?? ""
        self.sftpInitialPath = try c.decodeIfPresent(String.self, forKey: .sftpInitialPath) ?? ""
        self.sshConfigHostAlias = try c.decodeIfPresent(String.self, forKey: .sshConfigHostAlias)
        self.proxyCommand = try c.decodeIfPresent(String.self, forKey: .proxyCommand)
    }

    public var displayTarget: String {
        let userPrefix = username.isEmpty ? "" : "\(username)@"
        let hostPart = host.isEmpty ? (sshConfigHostAlias ?? "") : host
        let portSuffix = port == 22 ? "" : ":\(port)"
        return "\(userPrefix)\(hostPart)\(portSuffix)"
    }
}

public struct LocalShellOptions: Codable, Equatable, Hashable, Sendable {
    public var shellPath: String
    public var workingDirectory: String
    public var startupCommand: String

    public init(
        shellPath: String = "",
        workingDirectory: String = "",
        startupCommand: String = ""
    ) {
        self.shellPath = shellPath
        self.workingDirectory = workingDirectory
        self.startupCommand = startupCommand
    }
}

public enum SerialParity: String, Codable, CaseIterable, Sendable, Identifiable {
    case none, odd, even
    public var id: String { rawValue }
    public var displayName: String {
        switch self {
        case .none: return "无 (N)"
        case .odd: return "奇校验 (O)"
        case .even: return "偶校验 (E)"
        }
    }
}

public enum SerialFlowControl: String, Codable, CaseIterable, Sendable, Identifiable {
    case none, hardwareRTSCTS, softwareXONXOFF
    public var id: String { rawValue }
    public var displayName: String {
        switch self {
        case .none: return "无流控"
        case .hardwareRTSCTS: return "硬件 (RTS/CTS)"
        case .softwareXONXOFF: return "软件 (XON/XOFF)"
        }
    }
}

public struct SerialOptions: Codable, Equatable, Hashable, Sendable {
    public var devicePath: String
    public var baudRate: Int
    public var dataBits: Int
    public var parity: SerialParity
    public var stopBits: Int
    public var flowControl: SerialFlowControl

    public static let commonBaudRates: [Int] = [9600, 19200, 38400, 57600, 115200, 230400, 460800, 921600]

    public init(
        devicePath: String = "",
        baudRate: Int = 115200,
        dataBits: Int = 8,
        parity: SerialParity = .none,
        stopBits: Int = 1,
        flowControl: SerialFlowControl = .none
    ) {
        self.devicePath = devicePath
        self.baudRate = baudRate
        self.dataBits = dataBits
        self.parity = parity
        self.stopBits = stopBits
        self.flowControl = flowControl
    }
}

public struct TelnetOptions: Codable, Equatable, Hashable, Sendable {
    public var host: String
    public var port: Int
    public var localEcho: Bool

    public init(host: String = "", port: Int = 23, localEcho: Bool = false) {
        self.host = host
        self.port = port
        self.localEcho = localEcho
    }
}

public struct VNCOptions: Codable, Equatable, Hashable, Sendable {
    public var host: String
    public var port: Int
    public var sharedSession: Bool
    public var viewOnly: Bool

    public init(host: String = "", port: Int = 5900, sharedSession: Bool = true, viewOnly: Bool = false) {
        self.host = host
        self.port = port
        self.sharedSession = sharedSession
        self.viewOnly = viewOnly
    }
}

public struct RDPOptions: Codable, Equatable, Hashable, Sendable {
    public var host: String
    public var port: Int
    public var username: String
    public var width: Int
    public var height: Int
    public var fullScreen: Bool
    public var dynamicResolution: Bool

    public init(
        host: String = "",
        port: Int = 3389,
        username: String = "",
        width: Int = 1920,
        height: Int = 1080,
        fullScreen: Bool = false,
        dynamicResolution: Bool = true
    ) {
        self.host = host
        self.port = port
        self.username = username
        self.width = width
        self.height = height
        self.fullScreen = fullScreen
        self.dynamicResolution = dynamicResolution
    }
}

public struct SessionFolder: Codable, Identifiable, Equatable, Hashable, Sendable {
    public var id: UUID
    public var name: String
    public var parentId: UUID?
    public var colorHex: String?
    public var sortOrder: Int
    public var isExpanded: Bool

    public init(
        id: UUID = UUID(),
        name: String,
        parentId: UUID? = nil,
        colorHex: String? = nil,
        sortOrder: Int = 0,
        isExpanded: Bool = true
    ) {
        self.id = id
        self.name = name
        self.parentId = parentId
        self.colorHex = colorHex
        self.sortOrder = sortOrder
        self.isExpanded = isExpanded
    }
}

public struct SessionConfig: Codable, Identifiable, Equatable, Hashable, Sendable {
    public var id: UUID
    public var name: String
    public var folderId: UUID?
    public var protocolType: SessionProtocolType
    public var environmentTag: EnvironmentTag
    public var isFavorite: Bool
    public var sortOrder: Int
    public var notes: String
    public var ssh: SSHOptions
    public var localShell: LocalShellOptions
    public var serial: SerialOptions
    public var telnet: TelnetOptions
    public var vnc: VNCOptions
    public var rdp: RDPOptions
    public var createdAt: Date
    public var updatedAt: Date
    public var lastConnectedAt: Date?
    public var isReadOnlySSHConfig: Bool
    public var sshConfigSourceFile: String?

    public init(
        id: UUID = UUID(),
        name: String,
        folderId: UUID? = nil,
        protocolType: SessionProtocolType = .ssh,
        environmentTag: EnvironmentTag = .none,
        isFavorite: Bool = false,
        sortOrder: Int = 0,
        notes: String = "",
        ssh: SSHOptions = SSHOptions(),
        localShell: LocalShellOptions = LocalShellOptions(),
        serial: SerialOptions = SerialOptions(),
        telnet: TelnetOptions = TelnetOptions(),
        vnc: VNCOptions = VNCOptions(),
        rdp: RDPOptions = RDPOptions(),
        createdAt: Date = Date(),
        updatedAt: Date = Date(),
        lastConnectedAt: Date? = nil,
        isReadOnlySSHConfig: Bool = false,
        sshConfigSourceFile: String? = nil
    ) {
        self.id = id
        self.name = name
        self.folderId = folderId
        self.protocolType = protocolType
        self.environmentTag = environmentTag
        self.isFavorite = isFavorite
        self.sortOrder = sortOrder
        self.notes = notes
        self.ssh = ssh
        self.localShell = localShell
        self.serial = serial
        self.telnet = telnet
        self.vnc = vnc
        self.rdp = rdp
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.lastConnectedAt = lastConnectedAt
        self.isReadOnlySSHConfig = isReadOnlySSHConfig
        self.sshConfigSourceFile = sshConfigSourceFile
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, folderId, protocolType, environmentTag, isFavorite, sortOrder, notes
        case ssh, localShell, serial, telnet, vnc, rdp
        case createdAt, updatedAt, lastConnectedAt, isReadOnlySSHConfig, sshConfigSourceFile
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        self.name = try c.decode(String.self, forKey: .name)
        self.folderId = try c.decodeIfPresent(UUID.self, forKey: .folderId)
        self.protocolType = try c.decodeIfPresent(SessionProtocolType.self, forKey: .protocolType) ?? .ssh
        self.environmentTag = try c.decodeIfPresent(EnvironmentTag.self, forKey: .environmentTag) ?? .none
        self.isFavorite = try c.decodeIfPresent(Bool.self, forKey: .isFavorite) ?? false
        self.sortOrder = try c.decodeIfPresent(Int.self, forKey: .sortOrder) ?? 0
        self.notes = try c.decodeIfPresent(String.self, forKey: .notes) ?? ""
        self.ssh = try c.decodeIfPresent(SSHOptions.self, forKey: .ssh) ?? SSHOptions()
        self.localShell = try c.decodeIfPresent(LocalShellOptions.self, forKey: .localShell) ?? LocalShellOptions()
        self.serial = try c.decodeIfPresent(SerialOptions.self, forKey: .serial) ?? SerialOptions()
        self.telnet = try c.decodeIfPresent(TelnetOptions.self, forKey: .telnet) ?? TelnetOptions()
        self.vnc = try c.decodeIfPresent(VNCOptions.self, forKey: .vnc) ?? VNCOptions()
        self.rdp = try c.decodeIfPresent(RDPOptions.self, forKey: .rdp) ?? RDPOptions()
        self.createdAt = try c.decodeIfPresent(Date.self, forKey: .createdAt) ?? Date()
        self.updatedAt = try c.decodeIfPresent(Date.self, forKey: .updatedAt) ?? Date()
        self.lastConnectedAt = try c.decodeIfPresent(Date.self, forKey: .lastConnectedAt)
        self.isReadOnlySSHConfig = try c.decodeIfPresent(Bool.self, forKey: .isReadOnlySSHConfig) ?? false
        self.sshConfigSourceFile = try c.decodeIfPresent(String.self, forKey: .sshConfigSourceFile)
    }

    public var subtitle: String {
        switch protocolType {
        case .ssh:
            return ssh.displayTarget
        case .localShell:
            return localShell.workingDirectory.isEmpty ? "本机 Shell" : localShell.workingDirectory
        case .serial:
            let dev = serial.devicePath.isEmpty ? "未选择设备" : URL(fileURLWithPath: serial.devicePath).lastPathComponent
            return "\(dev) @ \(serial.baudRate)"
        case .telnet:
            return "\(telnet.host):\(telnet.port)"
        case .vnc:
            return "\(vnc.host):\(vnc.port)"
        case .rdp:
            let userPrefix = rdp.username.isEmpty ? "" : "\(rdp.username)@"
            return "\(userPrefix)\(rdp.host):\(rdp.port)"
        }
    }

    public var historyHostKey: String {
        switch protocolType {
        case .ssh:
            return "ssh:\(ssh.username)@\(ssh.host):\(ssh.port)"
        case .localShell:
            return "local"
        case .serial:
            return "serial:\(serial.devicePath)"
        case .telnet:
            return "telnet:\(telnet.host):\(telnet.port)"
        default:
            return "\(protocolType.rawValue):\(id.uuidString)"
        }
    }

    public static func makeLocalShell(
        name: String = "本地终端",
        workingDirectory: String = ""
    ) -> SessionConfig {
        SessionConfig(
            name: name,
            protocolType: .localShell,
            environmentTag: .none,
            localShell: LocalShellOptions(workingDirectory: workingDirectory)
        )
    }

    /// Parses quick connect syntax such as `root@10.0.0.5:2222`, `telnet://10.0.0.1:23`, `vnc://10.0.0.2:5900`, or `prod-web`
    public static func fromQuickConnect(_ input: String) -> SessionConfig? {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        let lower = trimmed.lowercased()
        if lower.hasPrefix("telnet://") || lower.hasPrefix("telnet ") {
            let body = lower.hasPrefix("telnet://")
                ? String(trimmed.dropFirst(9))
                : String(trimmed.dropFirst(7)).trimmingCharacters(in: .whitespaces)
            let (host, port) = parseHostPort(body, defaultPort: 23)
            guard !host.isEmpty else { return nil }
            return SessionConfig(
                name: "Telnet \(host)",
                protocolType: .telnet,
                telnet: TelnetOptions(host: host, port: port)
            )
        }

        if lower.hasPrefix("vnc://") {
            let body = String(trimmed.dropFirst(6))
            let (host, port) = parseHostPort(body, defaultPort: 5900)
            guard !host.isEmpty else { return nil }
            return SessionConfig(
                name: "VNC \(host)",
                protocolType: .vnc,
                vnc: VNCOptions(host: host, port: port)
            )
        }

        if lower.hasPrefix("rdp://") {
            let body = String(trimmed.dropFirst(6))
            let (host, port) = parseHostPort(body, defaultPort: 3389)
            guard !host.isEmpty else { return nil }
            return SessionConfig(
                name: "RDP \(host)",
                protocolType: .rdp,
                rdp: RDPOptions(host: host, port: port)
            )
        }

        var cleaned = trimmed
        if cleaned.lowercased().hasPrefix("ssh ") {
            cleaned = String(cleaned.dropFirst(4)).trimmingCharacters(in: .whitespaces)
        }

        var username = ""
        var hostPart = cleaned
        if let atIndex = cleaned.firstIndex(of: "@") {
            username = String(cleaned[..<atIndex])
            hostPart = String(cleaned[cleaned.index(after: atIndex)...])
        }

        let (host, port) = parseHostPort(hostPart, defaultPort: 22)
        guard !host.isEmpty else { return nil }

        let displayName = username.isEmpty ? host : "\(username)@\(host)"
        return SessionConfig(
            name: displayName,
            protocolType: .ssh,
            environmentTag: .none,
            ssh: SSHOptions(
                host: host,
                port: port,
                username: username,
                authMethod: .sshAgent
            )
        )
    }

    private static func parseHostPort(_ raw: String, defaultPort: Int) -> (String, Int) {
        let hostPart = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        var host = hostPart
        var port = defaultPort
        if hostPart.hasPrefix("[") {
            if let closeBracket = hostPart.firstIndex(of: "]") {
                host = String(hostPart[hostPart.index(after: hostPart.startIndex)..<closeBracket])
                let after = hostPart[hostPart.index(after: closeBracket)...]
                if after.hasPrefix(":"), let parsedPort = Int(after.dropFirst()), (1...65535).contains(parsedPort) {
                    port = parsedPort
                }
            }
        } else if let colonIndex = hostPart.lastIndex(of: ":"),
                  hostPart.firstIndex(of: ":") == colonIndex,
                  let parsedPort = Int(hostPart[hostPart.index(after: colonIndex)...]),
                  (1...65535).contains(parsedPort) {
            host = String(hostPart[..<colonIndex])
            port = parsedPort
        }
        return (host, port)
    }
}

public struct SessionLibrary: Codable, Equatable, Sendable {
    public var schemaVersion: Int
    public var folders: [SessionFolder]
    public var sessions: [SessionConfig]
    public var recentSessionIds: [UUID]

    public init(
        schemaVersion: Int = 2,
        folders: [SessionFolder] = [],
        sessions: [SessionConfig] = [],
        recentSessionIds: [UUID] = []
    ) {
        self.schemaVersion = schemaVersion
        self.folders = folders
        self.sessions = sessions
        self.recentSessionIds = recentSessionIds
    }
}
