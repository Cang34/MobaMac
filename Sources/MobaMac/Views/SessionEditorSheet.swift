import AppKit
import SwiftUI
import MobaMacCore

struct SessionEditorSheet: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.dismiss) private var dismiss
    let context: SessionEditorContext

    @State private var sessionId: UUID = UUID()
    @State private var name: String = ""
    @State private var folderId: UUID? = nil
    @State private var protocolType: SessionProtocolType = .ssh
    @State private var environmentTag: EnvironmentTag = .none
    @State private var isFavorite: Bool = false
    @State private var notes: String = ""

    // SSH fields
    @State private var host: String = ""
    @State private var port: String = "22"
    @State private var username: String = "root"
    @State private var authMethod: SSHAuthMethod = .password
    @State private var passwordPolicy: PasswordAuthPolicy = .cachedAfterLocalAuth
    @State private var privateKeyPath: String = ""
    @State private var passwordInput: String = ""
    @State private var passphraseInput: String = ""
    @State private var hasStoredPassword: Bool = false
    @State private var hasStoredPassphrase: Bool = false
    @State private var clearStoredPassword: Bool = false
    @State private var clearStoredPassphrase: Bool = false

    enum JumpSelection: String, CaseIterable, Identifiable {
        case none = "无跳板机"
        case proxyJump = "ProxyJump 地址"
        case linkedSession = "关联已有会话"
        var id: String { rawValue }
    }

    @State private var jumpSelection: JumpSelection = .none
    @State private var proxyJumpSpec: String = ""
    @State private var linkedJumpSessionId: UUID? = nil
    @State private var forwardAgent: Bool = false
    @State private var legacyCryptoEnabled: Bool = false
    @State private var compression: Bool = false
    @State private var serverAliveInterval: Int = 30
    @State private var startupCommand: String = ""
    @State private var extraArguments: String = ""
    @State private var sftpInitialPath: String = ""

    // Local shell fields
    @State private var shellPath: String = ""
    @State private var workingDirectory: String = ""
    @State private var localStartupCommand: String = ""

    // Serial fields
    @State private var discoveredSerialPorts: [SerialPortInfo] = []
    @State private var serialDevicePath: String = ""
    @State private var serialBaudRate: Int = 115200
    @State private var serialDataBits: Int = 8
    @State private var serialParity: SerialParity = .none
    @State private var serialStopBits: Int = 1
    @State private var serialFlowControl: SerialFlowControl = .none

    // Telnet fields
    @State private var telnetHost: String = ""
    @State private var telnetPort: String = "23"
    @State private var telnetLocalEcho: Bool = false

    // VNC fields
    @State private var vncHost: String = ""
    @State private var vncPort: String = "5900"
    @State private var vncSharedSession: Bool = true
    @State private var vncViewOnly: Bool = false

    // RDP fields
    @State private var rdpHost: String = ""
    @State private var rdpPort: String = "3389"
    @State private var rdpUsername: String = ""
    @State private var rdpWidth: String = "1920"
    @State private var rdpHeight: String = "1080"
    @State private var rdpFullScreen: Bool = false
    @State private var rdpDynamicResolution: Bool = true

    private var isEditing: Bool {
        if case .edit = context { return true }
        return false
    }

    private var candidateJumpSessions: [SessionConfig] {
        appState.allSessions.filter { $0.protocolType == .ssh && $0.id != sessionId }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(isEditing ? "编辑会话" : "新建会话")
                    .font(.headline)
                Spacer()
                Button("取消") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                if !isEditing {
                    Button("创建并连接") {
                        saveAndDismiss(connectAfterSave: true)
                    }
                    .disabled(!canSave)
                }
                Button(isEditing ? "保存" : "创建") {
                    saveAndDismiss(connectAfterSave: false)
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(!canSave)
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 12)
            .background(Color(nsColor: .windowBackgroundColor))

            Divider()

            Form {
                Section("基本信息") {
                    TextField("会话名称", text: $name, prompt: Text("例如：prod-web-01 / core-sw-console"))

                    Picker("协议类型", selection: $protocolType) {
                        ForEach(SessionProtocolType.allCases) { proto in
                            Text(proto.displayName).tag(proto)
                        }
                    }
                    .pickerStyle(.segmented)

                    Picker("所属文件夹", selection: $folderId) {
                        Text("根目录（无分组）").tag(UUID?.none)
                        ForEach(appState.library.folders) { folder in
                            Text(folder.name).tag(UUID?.some(folder.id))
                        }
                    }

                    Picker("环境标签", selection: $environmentTag) {
                        ForEach(EnvironmentTag.allCases) { tag in
                            HStack(spacing: 6) {
                                Circle().fill(tag.badgeColor).frame(width: 8, height: 8)
                                Text(tag.displayName)
                            }
                            .tag(tag)
                        }
                    }

                    Toggle("收藏置顶", isOn: $isFavorite)
                }

                switch protocolType {
                case .ssh:
                    sshSections
                case .localShell:
                    localShellSection
                case .serial:
                    serialSection
                case .telnet:
                    telnetSection
                case .vnc:
                    vncSection
                case .rdp:
                    rdpSection
                }

                Section("备注") {
                    TextField("备注信息", text: $notes, prompt: Text("机器用途、机房位置等"))
                }
            }
            .formStyle(.grouped)
        }
        .frame(width: 580, height: 630)
        .onAppear(perform: loadInitialValues)
    }

    @ViewBuilder
    private var sshSections: some View {
        Section("SSH 连接配置") {
            HStack {
                TextField("主机地址", text: $host, prompt: Text("192.168.1.10 或 host.example.com"))
                TextField("端口", text: $port).frame(width: 72)
            }
            TextField("用户名", text: $username, prompt: Text("root"))

            Picker("认证方式", selection: $authMethod) {
                ForEach(SSHAuthMethod.allCases) { method in
                    Text(method.displayName).tag(method)
                }
            }

            if authMethod == .password {
                Picker("密码使用方式", selection: $passwordPolicy) {
                    ForEach(PasswordAuthPolicy.allCases) { policy in
                        Text(policy.displayName).tag(policy)
                    }
                }

                if passwordPolicy == .cachedAfterLocalAuth {
                    HStack {
                        SecureField(
                            hasStoredPassword && !clearStoredPassword ? "已保存在 Keychain（留空保持不变）" : "登录密码（存入 macOS Keychain）",
                            text: $passwordInput
                        )
                        if hasStoredPassword && !clearStoredPassword {
                            Button("清除") {
                                clearStoredPassword = true
                                passwordInput = ""
                            }
                            .controlSize(.small)
                        }
                    }

                    Picker("本机校验免密有效期", selection: $appState.settings.passwordUnlockDuration) {
                        ForEach(PasswordUnlockDuration.allCases) { dur in
                            Text(dur.displayName).tag(dur)
                        }
                    }

                    Text("首次连接时验证一次 Mac 本机密码或触控 ID，在有效期内连接免密托管的主机均无需重复输入密码。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    Label("每次建立新连接或重连时都需要手动输入密码，不在本机保存密码。", systemImage: "lock.fill")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            } else if authMethod == .privateKey {
                HStack {
                    TextField("私钥路径", text: $privateKeyPath, prompt: Text("~/.ssh/id_ed25519"))
                    Button("选择...") { pickPrivateKeyFile() }.controlSize(.small)
                }
                HStack {
                    SecureField(
                        hasStoredPassphrase && !clearStoredPassphrase ? "口令已保存在 Keychain（留空不变）" : "私钥口令（可选，存入 Keychain）",
                        text: $passphraseInput
                    )
                    if hasStoredPassphrase && !clearStoredPassphrase {
                        Button("清除") {
                            clearStoredPassphrase = true
                            passphraseInput = ""
                        }
                        .controlSize(.small)
                    }
                }
            }
        }

        Section("跳板机与高级选项") {
            Picker("跳板机 (Jump Host)", selection: $jumpSelection) {
                ForEach(JumpSelection.allCases) { item in
                    Text(item.rawValue).tag(item)
                }
            }

            if jumpSelection == .proxyJump {
                TextField("ProxyJump 目标", text: $proxyJumpSpec, prompt: Text("user@bastion:22"))
            } else if jumpSelection == .linkedSession {
                Picker("选择跳板会话", selection: $linkedJumpSessionId) {
                    Text("请选择...").tag(UUID?.none)
                    ForEach(candidateJumpSessions) { candidate in
                        Text("\(candidate.name) (\(candidate.subtitle))").tag(UUID?.some(candidate.id))
                    }
                }
            }

            Toggle("兼容老旧设备加密算法（交换机/防火墙/旧版 Linux）", isOn: $legacyCryptoEnabled)
            Toggle("启用 SSH Agent 转发 (ForwardAgent)", isOn: $forwardAgent)
            Toggle("启用压缩传输 (-C)", isOn: $compression)
            Stepper("心跳保活间隔：\(serverAliveInterval) 秒", value: $serverAliveInterval, in: 0...300, step: 15)
            TextField("SFTP 默认目录", text: $sftpInitialPath, prompt: Text("留空默认打开用户主目录"))
            TextField("登录后自动执行命令", text: $startupCommand, prompt: Text("例如：cd /var/log && ls"))
            TextField("附加 SSH 参数", text: $extraArguments, prompt: Text("例如：-o StrictHostKeyChecking=accept-new"))
        }
    }

    private var localShellSection: some View {
        Section("本地 Shell 配置") {
            TextField("Shell 路径", text: $shellPath, prompt: Text("留空默认使用 $SHELL (/bin/zsh)"))
            TextField("初始工作目录", text: $workingDirectory, prompt: Text("留空默认 ~"))
            TextField("启动后执行命令", text: $localStartupCommand, prompt: Text("可选"))
        }
    }

    private var serialSection: some View {
        Section("串口设备配置 (IOKit / termios)") {
            HStack {
                Picker("发现的串口设备", selection: $serialDevicePath) {
                    Text("手动输入或选择...").tag("")
                    ForEach(discoveredSerialPorts) { p in
                        Text("\(p.displayName) (\(p.devicePath))").tag(p.devicePath)
                    }
                }
                Button("刷新") {
                    discoveredSerialPorts = SerialPortEnumerator.availablePorts()
                }
                .controlSize(.small)
            }

            TextField("设备路径", text: $serialDevicePath, prompt: Text("/dev/cu.usbserial-0001"))

            Picker("波特率 (Baud Rate)", selection: $serialBaudRate) {
                ForEach(SerialOptions.commonBaudRates, id: \.self) { rate in
                    Text("\(rate) bps").tag(rate)
                }
            }

            Picker("数据位", selection: $serialDataBits) {
                Text("8 位").tag(8)
                Text("7 位").tag(7)
                Text("6 位").tag(6)
                Text("5 位").tag(5)
            }

            Picker("校验位", selection: $serialParity) {
                ForEach(SerialParity.allCases) { p in
                    Text(p.displayName).tag(p)
                }
            }

            Picker("停止位", selection: $serialStopBits) {
                Text("1 位").tag(1)
                Text("2 位").tag(2)
            }

            Picker("流控", selection: $serialFlowControl) {
                ForEach(SerialFlowControl.allCases) { fc in
                    Text(fc.displayName).tag(fc)
                }
            }
        }
    }

    private var telnetSection: some View {
        Section("Telnet 配置 (纯 Swift RFC 854)") {
            HStack {
                TextField("主机地址", text: $telnetHost, prompt: Text("192.168.1.1"))
                TextField("端口", text: $telnetPort).frame(width: 72)
            }
            Toggle("启用本地回显 (Local Echo)", isOn: $telnetLocalEcho)
        }
    }

    private var vncSection: some View {
        Section("VNC 远程桌面配置 (原生 RFB 视图)") {
            HStack {
                TextField("VNC 主机地址", text: $vncHost, prompt: Text("192.168.1.20"))
                TextField("端口", text: $vncPort).frame(width: 72)
            }
            HStack {
                SecureField(
                    hasStoredPassword && !clearStoredPassword ? "VNC 密码已保存在 Keychain（留空不变）" : "VNC 访问密码（可选，存入 Keychain）",
                    text: $passwordInput
                )
                if hasStoredPassword && !clearStoredPassword {
                    Button("清除") {
                        clearStoredPassword = true
                        passwordInput = ""
                    }
                    .controlSize(.small)
                }
            }
            Toggle("允许共享桌面会话 (Shared)", isOn: $vncSharedSession)
            Toggle("仅查看模式（禁止键鼠输入）", isOn: $vncViewOnly)
        }
    }

    private var rdpSection: some View {
        Section("RDP 远程桌面配置（生成 .rdp 唤起 Windows App）") {
            HStack {
                TextField("Windows 主机地址", text: $rdpHost, prompt: Text("192.168.1.50"))
                TextField("端口", text: $rdpPort).frame(width: 72)
            }
            TextField("用户名", text: $rdpUsername, prompt: Text("Administrator 或 DOMAIN\\user"))
            HStack {
                TextField("宽度", text: $rdpWidth)
                Text("×")
                TextField("高度", text: $rdpHeight)
            }
            Toggle("全屏启动", isOn: $rdpFullScreen)
            Toggle("支持动态分辨率缩放", isOn: $rdpDynamicResolution)
        }
    }

    private var canSave: Bool {
        switch protocolType {
        case .ssh:
            return !host.trimmingCharacters(in: .whitespaces).isEmpty
        case .localShell:
            return true
        case .serial:
            return !serialDevicePath.trimmingCharacters(in: .whitespaces).isEmpty
        case .telnet:
            return !telnetHost.trimmingCharacters(in: .whitespaces).isEmpty
        case .vnc:
            return !vncHost.trimmingCharacters(in: .whitespaces).isEmpty
        case .rdp:
            return !rdpHost.trimmingCharacters(in: .whitespaces).isEmpty
        }
    }

    private func loadInitialValues() {
        discoveredSerialPorts = SerialPortEnumerator.availablePorts()
        switch context {
        case .create(let defaultFolder, let defaultProto):
            sessionId = UUID()
            folderId = defaultFolder
            protocolType = defaultProto
            if defaultProto == .serial, let firstPort = discoveredSerialPorts.first {
                serialDevicePath = firstPort.devicePath
            }
        case .edit(let session):
            sessionId = session.id
            name = session.name
            folderId = session.folderId
            protocolType = session.protocolType
            environmentTag = session.environmentTag
            isFavorite = session.isFavorite
            notes = session.notes

            host = session.ssh.host
            port = String(session.ssh.port)
            username = session.ssh.username
            authMethod = session.ssh.authMethod
            passwordPolicy = session.ssh.passwordPolicy
            privateKeyPath = session.ssh.privateKeyPath
            forwardAgent = session.ssh.forwardAgent
            legacyCryptoEnabled = session.ssh.legacyCryptoEnabled
            compression = session.ssh.compression
            serverAliveInterval = session.ssh.serverAliveInterval
            startupCommand = session.ssh.startupCommand
            extraArguments = session.ssh.extraArguments
            sftpInitialPath = session.ssh.sftpInitialPath

            switch session.ssh.jumpHost {
            case .none:
                jumpSelection = .none
            case .proxyJump(let spec):
                jumpSelection = .proxyJump
                proxyJumpSpec = spec
            case .linkedSession(let id):
                jumpSelection = .linkedSession
                linkedJumpSessionId = id
            }

            shellPath = session.localShell.shellPath
            workingDirectory = session.localShell.workingDirectory
            localStartupCommand = session.localShell.startupCommand

            serialDevicePath = session.serial.devicePath
            serialBaudRate = session.serial.baudRate
            serialDataBits = session.serial.dataBits
            serialParity = session.serial.parity
            serialStopBits = session.serial.stopBits
            serialFlowControl = session.serial.flowControl

            telnetHost = session.telnet.host
            telnetPort = String(session.telnet.port)
            telnetLocalEcho = session.telnet.localEcho

            vncHost = session.vnc.host
            vncPort = String(session.vnc.port)
            vncSharedSession = session.vnc.sharedSession
            vncViewOnly = session.vnc.viewOnly

            rdpHost = session.rdp.host
            rdpPort = String(session.rdp.port)
            rdpUsername = session.rdp.username
            rdpWidth = String(session.rdp.width)
            rdpHeight = String(session.rdp.height)
            rdpFullScreen = session.rdp.fullScreen
            rdpDynamicResolution = session.rdp.dynamicResolution

            hasStoredPassword = appState.credentialStore.hasSecret(for: session.id, kind: .sshPassword)
            hasStoredPassphrase = appState.credentialStore.hasSecret(for: session.id, kind: .sshKeyPassphrase)
        }
    }

    private func pickPrivateKeyFile() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.showsHiddenFiles = true
        panel.directoryURL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".ssh")
        panel.prompt = "选择私钥"
        if panel.runModal() == .OK, let url = panel.url {
            privateKeyPath = url.path
        }
    }

    private func saveAndDismiss(connectAfterSave: Bool = false) {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedName: String
        if !trimmedName.isEmpty {
            resolvedName = trimmedName
        } else {
            switch protocolType {
            case .ssh:
                let u = username.trimmingCharacters(in: .whitespaces)
                let h = host.trimmingCharacters(in: .whitespaces)
                resolvedName = u.isEmpty ? h : "\(u)@\(h)"
            case .localShell:
                resolvedName = "本地终端"
            case .serial:
                resolvedName = URL(fileURLWithPath: serialDevicePath).lastPathComponent
            case .telnet:
                resolvedName = "Telnet \(telnetHost)"
            case .vnc:
                resolvedName = "VNC \(vncHost)"
            case .rdp:
                resolvedName = "RDP \(rdpHost)"
            }
        }

        let resolvedJump: JumpHostMode
        switch jumpSelection {
        case .none: resolvedJump = .none
        case .proxyJump:
            let s = proxyJumpSpec.trimmingCharacters(in: .whitespacesAndNewlines)
            resolvedJump = s.isEmpty ? .none : .proxyJump(s)
        case .linkedSession:
            resolvedJump = linkedJumpSessionId.map { .linkedSession($0) } ?? .none
        }

        var existingCreatedAt = Date()
        var existingLastConnected: Date? = nil
        var existingSortOrder = 0
        if case .edit(let old) = context {
            existingCreatedAt = old.createdAt
            existingLastConnected = old.lastConnectedAt
            existingSortOrder = old.sortOrder
        }

        let session = SessionConfig(
            id: sessionId,
            name: resolvedName,
            folderId: folderId,
            protocolType: protocolType,
            environmentTag: environmentTag,
            isFavorite: isFavorite,
            sortOrder: existingSortOrder,
            notes: notes,
            ssh: SSHOptions(
                host: host.trimmingCharacters(in: .whitespacesAndNewlines),
                port: Int(port) ?? 22,
                username: username.trimmingCharacters(in: .whitespacesAndNewlines),
                authMethod: authMethod,
                passwordPolicy: passwordPolicy,
                privateKeyPath: privateKeyPath.trimmingCharacters(in: .whitespacesAndNewlines),
                jumpHost: resolvedJump,
                forwardAgent: forwardAgent,
                legacyCryptoEnabled: legacyCryptoEnabled,
                compression: compression,
                serverAliveInterval: serverAliveInterval,
                startupCommand: startupCommand,
                extraArguments: extraArguments,
                sftpInitialPath: sftpInitialPath
            ),
            localShell: LocalShellOptions(
                shellPath: shellPath.trimmingCharacters(in: .whitespacesAndNewlines),
                workingDirectory: workingDirectory.trimmingCharacters(in: .whitespacesAndNewlines),
                startupCommand: localStartupCommand
            ),
            serial: SerialOptions(
                devicePath: serialDevicePath.trimmingCharacters(in: .whitespacesAndNewlines),
                baudRate: serialBaudRate,
                dataBits: serialDataBits,
                parity: serialParity,
                stopBits: serialStopBits,
                flowControl: serialFlowControl
            ),
            telnet: TelnetOptions(
                host: telnetHost.trimmingCharacters(in: .whitespacesAndNewlines),
                port: Int(telnetPort) ?? 23,
                localEcho: telnetLocalEcho
            ),
            vnc: VNCOptions(
                host: vncHost.trimmingCharacters(in: .whitespacesAndNewlines),
                port: Int(vncPort) ?? 5900,
                sharedSession: vncSharedSession,
                viewOnly: vncViewOnly
            ),
            rdp: RDPOptions(
                host: rdpHost.trimmingCharacters(in: .whitespacesAndNewlines),
                port: Int(rdpPort) ?? 3389,
                username: rdpUsername.trimmingCharacters(in: .whitespacesAndNewlines),
                width: Int(rdpWidth) ?? 1920,
                height: Int(rdpHeight) ?? 1080,
                fullScreen: rdpFullScreen,
                dynamicResolution: rdpDynamicResolution
            ),
            createdAt: existingCreatedAt,
            updatedAt: Date(),
            lastConnectedAt: existingLastConnected,
            isReadOnlySSHConfig: false
        )

        appState.saveSession(
            session,
            password: passwordInput.isEmpty ? nil : passwordInput,
            keyPassphrase: passphraseInput.isEmpty ? nil : passphraseInput,
            clearPassword: clearStoredPassword,
            clearPassphrase: clearStoredPassphrase
        )
        if connectAfterSave {
            appState.openSession(session)
        }
        dismiss()
    }
}

struct FolderEditorSheet: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.dismiss) private var dismiss
    let context: FolderEditorContext

    @State private var folderName: String = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(title).font(.headline)

            TextField("文件夹名称", text: $folderName, prompt: Text("例如：生产环境 / 网络设备"))
                .textFieldStyle(.roundedBorder)
                .onSubmit(submit)

            HStack {
                Spacer()
                Button("取消") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("确定", action: submit)
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                    .disabled(folderName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(18)
        .frame(width: 340)
        .onAppear {
            if case .rename(let folder) = context {
                folderName = folder.name
            }
        }
    }

    private var title: String {
        switch context {
        case .create: return "新建文件夹"
        case .rename: return "重命名文件夹"
        }
    }

    private func submit() {
        let trimmed = folderName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        switch context {
        case .create(let parentId):
            appState.createFolder(name: trimmed, parentId: parentId)
        case .rename(let folder):
            appState.renameFolder(folder, to: trimmed)
        }
        dismiss()
    }
}
