import Foundation
import Testing
@testable import MobaMacCore

@Suite("MobaMac Core Unit Tests")
struct CoreUnitTests {
    @Test("Scrollback accepts existing custom limits and bounds invalid settings")
    func scrollbackSettings() throws {
        let legacy = try JSONDecoder().decode(AppSettings.self, from: Data("{}".utf8))
        #expect(legacy.effectiveScrollbackLines == 10_000)
        let custom = try JSONDecoder().decode(AppSettings.self, from: Data(#"{"scrollbackLines":8192}"#.utf8))
        #expect(custom.effectiveScrollbackLines == 8192)
        #expect(AppSettings(scrollbackLines: -1).effectiveScrollbackLines == 10_000)
        #expect(AppSettings(scrollbackLines: Int.max).effectiveScrollbackLines == 100_000)
    }

    @Test("Quick Connect parses user@host:port, ssh prefix, and IPv6")
    func quickConnectParsing() {
        let s1 = SessionConfig.fromQuickConnect("root@10.0.0.5:2222")
        #expect(s1?.ssh.username == "root")
        #expect(s1?.ssh.host == "10.0.0.5")
        #expect(s1?.ssh.port == 2222)

        let s2 = SessionConfig.fromQuickConnect("ssh deploy@web.prod.internal")
        #expect(s2?.ssh.username == "deploy")
        #expect(s2?.ssh.host == "web.prod.internal")
        #expect(s2?.ssh.port == 22)

        let s3 = SessionConfig.fromQuickConnect("admin@[::1]:2022")
        #expect(s3?.ssh.username == "admin")
        #expect(s3?.ssh.host == "::1")
        #expect(s3?.ssh.port == 2022)

        #expect(SessionConfig.fromQuickConnect("   ") == nil)
    }

    @Test("SessionLibrary and AppSettings persist cleanly to JSON")
    func sessionPersistenceRoundtrip() throws {
        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("mobamac-store-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let persistence = SessionPersistence(paths: AppPaths(baseDirectory: tmpDir))
        let folder = SessionFolder(name: "生产环境")
        let bastion = SessionConfig(
            name: "bastion-bj",
            folderId: folder.id,
            environmentTag: .network,
            ssh: SSHOptions(host: "1.2.3.4", port: 2222, username: "ops", authMethod: .privateKey, privateKeyPath: "~/.ssh/id_ed25519")
        )
        let web = SessionConfig(
            name: "prod-web-01",
            folderId: folder.id,
            environmentTag: .production,
            isFavorite: true,
            ssh: SSHOptions(host: "10.0.1.10", username: "root", authMethod: .password, jumpHost: .linkedSession(bastion.id), legacyCryptoEnabled: true)
        )
        let lib = SessionLibrary(folders: [folder], sessions: [bastion, web], recentSessionIds: [web.id])
        try persistence.saveLibrary(lib)

        let loaded = persistence.loadLibrary()
        #expect(loaded.folders.count == 1)
        #expect(loaded.sessions.count == 2)
        #expect(loaded.sessions[1].ssh.jumpHost == .linkedSession(bastion.id))
        #expect(loaded.sessions[1].environmentTag == .production)
        #expect(loaded.recentSessionIds == [web.id])

        var settings = AppSettings()
        settings.terminalTheme = .dracula
        settings.fontSize = 15
        settings.externalEditor = .vscode
        try persistence.saveSettings(settings)
        let loadedSettings = persistence.loadSettings()
        #expect(loadedSettings.terminalTheme == .dracula)
        #expect(loadedSettings.fontSize == 15)
        #expect(loadedSettings.externalEditor == .vscode)
    }

    @Test("SSHConfigParser resolves Include globs, comments, and skips wildcards")
    func sshConfigParserWithIncludeAndWildcards() throws {
        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("mobamac-sshcfg-\(UUID().uuidString)")
        let confD = tmpDir.appendingPathComponent("config.d")
        try FileManager.default.createDirectory(at: confD, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let included = """
        Host prod-db
            HostName 10.20.30.40
            User postgres
            Port 54322
            ProxyJump bastion-bj
            ForwardAgent yes
        """
        try included.write(to: confD.appendingPathComponent("prod.conf"), atomically: true, encoding: .utf8)

        let mainConfig = """
        # Global defaults
        Include config.d/*.conf

        Host bastion-bj
            HostName 203.0.113.10 # inline comment
            User ops
            IdentityFile "~/.ssh/id_bastion"

        Host *
            ServerAliveInterval 60
        """
        let mainURL = tmpDir.appendingPathComponent("config")
        try mainConfig.write(to: mainURL, atomically: true, encoding: .utf8)

        let parser = SSHConfigParser()
        let parsed = parser.parse(fileURL: mainURL)
        #expect(parsed.count == 2)

        let db = try #require(parsed.first { $0.name == "prod-db" })
        #expect(db.ssh.host == "10.20.30.40")
        #expect(db.ssh.username == "postgres")
        #expect(db.ssh.port == 54322)
        #expect(db.ssh.jumpHost == .proxyJump("bastion-bj"))
        #expect(db.ssh.forwardAgent == true)
        #expect(db.isReadOnlySSHConfig == true)

        let bastion = try #require(parsed.first { $0.name == "bastion-bj" })
        #expect(bastion.ssh.host == "203.0.113.10")
        #expect(bastion.ssh.privateKeyPath == "~/.ssh/id_bastion")

        // Deterministic UUID stability across reloads
        let reparsed = parser.parse(fileURL: mainURL)
        #expect(parsed.map(\.id) == reparsed.map(\.id))
    }

    @Test("SSHCommandBuilder creates short ControlPath, linked ProxyJump, legacy algorithms, and SFTP command")
    func sshCommandBuilderControlPathLengthAndLinkedJump() {
        let builder = SSHCommandBuilder()
        let bastion = SessionConfig(
            name: "bastion",
            ssh: SSHOptions(host: "bastion.example.com", port: 2222, username: "jump")
        )
        let target = SessionConfig(
            name: "very-long-production-kubernetes-worker-node-hostname-001.internal.corp.example.com",
            ssh: SSHOptions(
                host: "very-long-production-kubernetes-worker-node-hostname-001.internal.corp.example.com",
                port: 2200,
                username: "deploy",
                authMethod: .privateKey,
                privateKeyPath: "~/.ssh/id_ed25519",
                jumpHost: .linkedSession(bastion.id),
                forwardAgent: true,
                legacyCryptoEnabled: true,
                compression: true
            )
        )

        let interactive = builder.buildInteractiveCommand(for: target, allSessions: [bastion, target])
        #expect(interactive.controlPath.utf8.count < 90)
        #expect(interactive.arguments.contains("ControlMaster=auto"))
        #expect(interactive.arguments.contains("ControlPath=\(interactive.controlPath)"))
        #expect(interactive.arguments.contains("-J"))
        #expect(interactive.arguments.contains("jump@bastion.example.com:2222"))
        #expect(interactive.arguments.contains("-A"))
        #expect(interactive.arguments.contains("-C"))
        #expect(interactive.arguments.contains(where: { $0.contains("ssh-rsa") }))
        #expect(interactive.arguments.contains("-l"))
        #expect(interactive.arguments.contains("deploy"))
        #expect(interactive.target == "very-long-production-kubernetes-worker-node-hostname-001.internal.corp.example.com")

        let sftp = builder.buildSFTPSubsystemCommand(for: target, allSessions: [bastion, target])
        #expect(sftp.controlPath == interactive.controlPath)
        #expect(sftp.arguments.contains("-T"))
        #expect(sftp.arguments.contains("-s"))
        #expect(sftp.arguments.last == "sftp")
    }

    @Test("CWDTracker handles OSC 7, cd commands, ANSI prompts, and vim alternate screen")
    func cwdTrackerOSC7AndCDAndPrompt() {
        let tracker = CWDTracker(initialDirectory: "/home/ops", homeDirectory: "/home/ops")

        // OSC 7
        #expect(tracker.handleOSC7("file://prod-web-01/var/log/nginx") == "/var/log/nginx")
        #expect(tracker.currentDirectory == "/var/log/nginx")

        // `cd ..`
        let cdUp = Array("cd ..\r".utf8)[...]
        #expect(tracker.observeUserInput(cdUp) == "/var/log")

        // `cd ~/apps`
        let cdHome = Array("cd ~/apps && ls\r".utf8)[...]
        #expect(tracker.observeUserInput(cdHome) == "/home/ops/apps")

        // Prompt heuristic with ANSI color codes
        let ansiPrompt = Array("\u{1B}[32mroot@prod-web\u{1B}[0m:\u{1B}[34m/etc/nginx/conf.d\u{1B}[0m# ".utf8)[...]
        #expect(tracker.observeTerminalOutput(ansiPrompt) == "/etc/nginx/conf.d")

        // Alternate screen suppression (vim)
        let enterVim = Array("\u{1B}[?1049hroot@prod-web:/tmp# ".utf8)[...]
        #expect(tracker.observeTerminalOutput(enterVim) == nil)
        let exitVim = Array("\u{1B}[?1049lroot@prod-web:/opt/app# ".utf8)[...]
        #expect(tracker.observeTerminalOutput(exitVim) == "/opt/app")
    }

    @Test("SSHAskPassServer returns Keychain password, falls back on retry, handles host key, rejects bad token")
    func sshAskPassServerKeychainAndFallback() throws {
        let store = InMemoryCredentialStore()
        let sessionId = UUID()
        try store.saveSecret("top-secret-pass", for: sessionId, kind: .sshPassword)

        let server = try SSHAskPassServer(
            sessionId: sessionId,
            sessionName: "test-host",
            credentialStore: store,
            interactiveHandler: { request in
                if request.kind == .hostKeyConfirmation {
                    return "yes"
                }
                return "interactive-fallback-pass"
            }
        )
        defer { server.stop() }

        let first = try SSHAskPassClient.request(
            socketPath: server.socketPath,
            token: server.authToken,
            prompt: "root@10.0.0.1's password: "
        )
        #expect(first == "top-secret-pass")

        let second = try SSHAskPassClient.request(
            socketPath: server.socketPath,
            token: server.authToken,
            prompt: "root@10.0.0.1's password: "
        )
        #expect(second == "interactive-fallback-pass")

        let hostKey = try SSHAskPassClient.request(
            socketPath: server.socketPath,
            token: server.authToken,
            prompt: "Are you sure you want to continue connecting (yes/no/[fingerprint])?"
        )
        #expect(hostKey == "yes")

        let rejected = try SSHAskPassClient.request(
            socketPath: server.socketPath,
            token: "wrong-token",
            prompt: "root@10.0.0.1's password: "
        )
        #expect(rejected == nil)
    }

    @Test("LocalAuthVault caches local unlock window, expires properly, and locks on demand")
    func localAuthVaultWindowAndLocking() async {
        final class MockEvaluator: LocalAuthEvaluating, @unchecked Sendable {
            private let lock = NSLock()
            var count = 0
            var shouldSucceed = true
            func authenticateUser(reason: String) async -> Bool {
                lock.withLock { count += 1; return shouldSucceed }
            }
        }

        let eval = MockEvaluator()
        let vault = LocalAuthVault(evaluator: eval)
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)

        let r1 = await vault.ensureUnlocked(duration: .minutes15, now: t0)
        #expect(r1 == true)
        #expect(eval.count == 1)

        // Within 15 min window: no second prompt
        let r2 = await vault.ensureUnlocked(duration: .minutes15, now: t0.addingTimeInterval(600))
        #expect(r2 == true)
        #expect(eval.count == 1)

        // After expiration: re-prompts
        let r3 = await vault.ensureUnlocked(duration: .minutes15, now: t0.addingTimeInterval(1000))
        #expect(r3 == true)
        #expect(eval.count == 2)

        // Manual lock forces re-auth immediately
        await vault.lockNow()
        #expect(await vault.isCurrentlyUnlocked(now: t0.addingTimeInterval(1005)) == false)
        let r4 = await vault.ensureUnlocked(duration: .untilAppQuit, now: t0.addingTimeInterval(1005))
        #expect(r4 == true)
        #expect(eval.count == 3)
        #expect(await vault.isCurrentlyUnlocked(now: t0.addingTimeInterval(999_999)) == true)

        // Default setting is .untilAppQuit ("始终允许")
        #expect(AppSettings().passwordUnlockDuration == .untilAppQuit)

        // .onceOnly ("允许一次") prompts every time and does not leave the vault unlocked
        let r5 = await vault.ensureUnlocked(duration: .onceOnly, now: t0.addingTimeInterval(1010))
        #expect(r5 == true)
        #expect(eval.count == 4)
        #expect(await vault.isCurrentlyUnlocked(now: t0.addingTimeInterval(1011)) == false)
        let r6 = await vault.ensureUnlocked(duration: .onceOnly, now: t0.addingTimeInterval(1012))
        #expect(r6 == true)
        #expect(eval.count == 5)
    }

    @Test("PasswordAuthPolicy enforces alwaysPrompt (no Keychain auto-fill, ControlPersist=no) vs cachedAfterLocalAuth")
    func passwordAuthPolicies() throws {
        let store = InMemoryCredentialStore()
        let sessionId = UUID()
        try store.saveSecret("saved-secret", for: sessionId, kind: .sshPassword)

        // 1. alwaysPrompt NEVER returns Keychain secret and marks allowSaveToKeychain = false
        let alwaysServer = try SSHAskPassServer(
            sessionId: sessionId,
            sessionName: "strict-prod",
            credentialStore: store,
            passwordPolicy: .alwaysPrompt,
            interactiveHandler: { req in
                #expect(req.allowSaveToKeychain == false)
                return "manual-typed-pass"
            }
        )
        defer { alwaysServer.stop() }
        let manual = try SSHAskPassClient.request(
            socketPath: alwaysServer.socketPath,
            token: alwaysServer.authToken,
            prompt: "root@prod's password: "
        )
        #expect(manual == "manual-typed-pass")

        // 2. cachedAfterLocalAuth falls back to interactive prompt if local Mac auth is cancelled
        let deniedLocalAuthServer = try SSHAskPassServer(
            sessionId: sessionId,
            sessionName: "cached-host",
            credentialStore: store,
            passwordPolicy: .cachedAfterLocalAuth,
            localAuthAuthorizer: { false },
            interactiveHandler: { req in
                #expect(req.allowSaveToKeychain == true)
                return "fallback-after-touchid-cancel"
            }
        )
        defer { deniedLocalAuthServer.stop() }
        let afterCancel = try SSHAskPassClient.request(
            socketPath: deniedLocalAuthServer.socketPath,
            token: deniedLocalAuthServer.authToken,
            prompt: "root@cached's password: "
        )
        #expect(afterCancel == "fallback-after-touchid-cancel")

        // 3. SSHCommandBuilder sets ControlPersist=no and isolates ControlPath for alwaysPrompt
        let builder = SSHCommandBuilder()
        let strictSession = SessionConfig(
            name: "strict",
            ssh: SSHOptions(host: "10.0.0.9", username: "admin", authMethod: .password, passwordPolicy: .alwaysPrompt)
        )
        let launch1 = builder.buildInteractiveCommand(for: strictSession)
        let launch2 = builder.buildInteractiveCommand(for: strictSession)
        #expect(launch1.arguments.contains("ControlPersist=no"))
        #expect(launch1.controlPath != launch2.controlPath)
    }

    @Test("EncryptedVaultCredentialStore encrypts secrets with AES-256-GCM, enforces 0600 permissions, and binds to machine")
    func encryptedVaultRoundtripAndSecurity() throws {
        let tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("mobamac-vault-test-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }
        let vaultFile = tmpDir.appendingPathComponent("credentials.vault")

        let sid = UUID()
        let plainSecret = "SuperSecret-SSH-Pass-2026!"

        let writer = EncryptedVaultCredentialStore(vaultURL: vaultFile, machineBindingOverride: "machine-A")
        #expect(writer.hasSecret(for: sid, kind: .sshPassword) == false)
        try writer.saveSecret(plainSecret, for: sid, kind: .sshPassword)
        #expect(writer.hasSecret(for: sid, kind: .sshPassword) == true)
        #expect(writer.loadSecret(for: sid, kind: .sshPassword) == plainSecret)

        // Plaintext secret must never appear on disk
        let rawOnDisk = try Data(contentsOf: vaultFile)
        let rawString = String(data: rawOnDisk, encoding: .utf8) ?? ""
        #expect(!rawString.contains(plainSecret))

        // Verify strict 0600 owner-only permissions
        let attrs = try FileManager.default.attributesOfItem(atPath: vaultFile.path)
        let perms = (attrs[.posixPermissions] as? NSNumber)?.intValue ?? 0
        #expect(perms == 0o600)

        // Reload with a fresh instance using the same machine binding
        let readerSameMachine = EncryptedVaultCredentialStore(vaultURL: vaultFile, machineBindingOverride: "machine-A")
        #expect(readerSameMachine.loadSecret(for: sid, kind: .sshPassword) == plainSecret)

        // Reload with a different machine binding must NOT decrypt the secret
        let readerOtherMachine = EncryptedVaultCredentialStore(vaultURL: vaultFile, machineBindingOverride: "machine-B")
        #expect(readerOtherMachine.loadSecret(for: sid, kind: .sshPassword) == nil)

        // Deleting removes the secret cleanly
        readerSameMachine.deleteSecret(for: sid, kind: .sshPassword)
        #expect(readerSameMachine.hasSecret(for: sid, kind: .sshPassword) == false)
        #expect(readerSameMachine.loadSecret(for: sid, kind: .sshPassword) == nil)
    }
}
