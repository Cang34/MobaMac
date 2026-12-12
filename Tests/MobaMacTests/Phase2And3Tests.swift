import Foundation
import Testing
@testable import MobaMacCore

@Suite("Phase 2 & Phase 3 Core Engine Tests")
struct Phase2And3Tests {

    // MARK: - Split Layout Tree

    @Test("SplitNode recursive splitting, ratio updates, four-pane grid, and collapsing removal")
    func splitLayoutOperations() {
        let p1 = UUID(), p2 = UUID(), p3 = UUID(), p4 = UUID()
        var root = SplitNode.pane(p1)
        #expect(root.allPaneIDs == [p1])

        root = root.splitting(paneId: p1, axis: .horizontal, newPaneId: p2, ratio: 0.6)
        #expect(root.allPaneIDs == [p1, p2])
        #expect(root.paneCount == 2)

        root = root.splitting(paneId: p2, axis: .vertical, newPaneId: p3, ratio: 0.4)
        #expect(root.allPaneIDs == [p1, p2, p3])

        // Removing p2 collapses its vertical split leaving p3 as sibling of p1
        let afterRemove = root.removing(paneId: p2)
        #expect(afterRemove?.allPaneIDs == [p1, p3])

        // Removing all panes returns nil
        let empty = afterRemove?.removing(paneId: p1)?.removing(paneId: p3)
        #expect(empty == nil)

        // Four-pane preset
        let grid = SplitNode.makeFourPaneGrid(topLeft: p1, topRight: p2, bottomLeft: p3, bottomRight: p4)
        #expect(grid.allPaneIDs == [p1, p2, p3, p4])
    }

    // MARK: - Syntax Highlighting Engine

    @Test("SyntaxHighlightEngine highlights logs, preserves existing ANSI colors, and skips vim alternate screen")
    func syntaxHighlightFiltering() {
        let engine = SyntaxHighlightEngine(rules: SyntaxHighlightRule.builtInPresets, enabled: true)

        // 1. Plain log gets ERROR and IPv4 highlighted
        let logLine = "2026-12-11 21:00:00 ERROR connection failed from 10.0.12.8 on eth0\r\n"
        let highlightedBytes = engine.process(Array(logLine.utf8)[...])
        let highlighted = String(decoding: highlightedBytes, as: UTF8.self)
        #expect(highlighted.contains("\u{1B}["))
        #expect(highlighted.contains("ERROR"))
        #expect(highlighted.contains("10.0.12.8"))
        #expect(CWDTracker.stripANSIEscapes(highlighted) == logLine)

        // 2. Existing ANSI-colored text is NOT clobbered
        let preColored = "\u{1B}[31mERROR already colored\u{1B}[0m plain OK\r\n"
        let out2 = String(decoding: engine.process(Array(preColored.utf8)[...]), as: UTF8.self)
        #expect(out2.hasPrefix("\u{1B}[31mERROR already colored\u{1B}[0m"))
        #expect(out2.contains("\u{1B}[1;38;2;")) // OK was highlighted after reset

        // 3. Alternate screen (vim/top/less) completely bypasses highlighting
        let enterVim = "\u{1B}[?1049hERROR inside vim 192.168.1.1"
        let vimOut = String(decoding: engine.process(Array(enterVim.utf8)[...]), as: UTF8.self)
        #expect(engine.isInAlternateScreen == true)
        #expect(vimOut == enterVim)

        let exitVim = "\u{1B}[?1049lERROR after vim"
        let afterVimOut = String(decoding: engine.process(Array(exitVim.utf8)[...]), as: UTF8.self)
        #expect(engine.isInAlternateScreen == false)
        #expect(afterVimOut.contains("38;2;"))

        // 4. Dense ANSI + Unicode QR code burst (50 rows x 90 cols) processes rapidly with zero lag
        let qrRow = String(repeating: "\u{1B}[47m\u{1B}[30m▀▄█ ", count: 24) + "\u{1B}[0m\r\n"
        let qrPayload = Array(String(repeating: qrRow, count: 50).utf8)
        let start = CFAbsoluteTimeGetCurrent()
        let qrOut = engine.process(qrPayload[...])
        let elapsedMs = (CFAbsoluteTimeGetCurrent() - start) * 1000.0
        #expect(qrOut.count == qrPayload.count)
        #expect(elapsedMs < 50.0)
    }

    // MARK: - Remote Monitor Parser

    @Test("RemoteMonitorParser computes CPU delta, memory, load, disks, and network throughput")
    func remoteMonitorParsing() throws {
        let sample1 = """
        ---HOST---
        prod-web-01
        ---KERNEL---
        Linux 6.8.0-45-generic
        ---OS---
        PRETTY_NAME="Ubuntu 24.04.1 LTS"
        ---UPTIME---
        90061.50 180000.00
        ---LOAD---
        0.42 0.35 0.28 1/215 12345
        ---CPU---
        cpu  1000 0 500 8500 0 0 0 0 0 0
        ---MEM---
        MemTotal:       16384000 kB
        MemFree:         2048000 kB
        MemAvailable:    8192000 kB
        ---NET---
        Inter-|   Receive | Transmit
            lo: 500000 100 0 0 0 0 0 0 500000 100 0 0 0 0 0 0
          eth0: 1000000 1000 0 0 0 0 0 0 200000 500 0 0 0 0 0 0
        ---DF---
        /dev/sda1       104857600  52428800  52428800      50% /
        tmpfs             8192000      1024   8190976       1% /run
        /dev/sdb1       209715200  41943040 167772160      20% /data
        """

        let t0 = Date(timeIntervalSince1970: 1_700_000_000)
        let first = try #require(RemoteMonitorParser.parse(rawOutput: sample1, previous: nil, now: t0))
        #expect(first.snapshot.hostname == "prod-web-01")
        #expect(first.snapshot.osPrettyName == "Ubuntu 24.04.1 LTS")
        #expect(first.snapshot.load1 == 0.42)
        #expect(Int(first.snapshot.memoryPercent.rounded()) == 50)
        #expect(first.snapshot.disks.count == 2) // tmpfs skipped
        #expect(first.snapshot.rootDiskPercent == 50)
        #expect(first.snapshot.formattedUptime == "1天 1小时 1分")

        // Second sample 2 seconds later: CPU total +1000 (250 busy, 750 idle => 25%), eth0 RX +20000 B (10000 B/s), TX +4000 B (2000 B/s)
        let sample2 = sample1
            .replacingOccurrences(of: "cpu  1000 0 500 8500", with: "cpu  1200 0 550 9250")
            .replacingOccurrences(of: "eth0: 1000000 1000 0 0 0 0 0 0 200000", with: "eth0: 1020000 1010 0 0 0 0 0 0 204000")

        let t1 = t0.addingTimeInterval(2.0)
        let second = try #require(RemoteMonitorParser.parse(rawOutput: sample2, previous: first.counters, now: t1))
        #expect(abs(second.snapshot.cpuPercent - 25.0) < 0.01)
        #expect(abs(second.snapshot.netRxBytesPerSec - 10000.0) < 0.1)
        #expect(abs(second.snapshot.netTxBytesPerSec - 2000.0) < 0.1)
    }

    // MARK: - Snippets, Macros, Tunnels & Persistence

    @Test("Snippets template variables, tunnel arguments, and ProductivityPersistence roundtrip")
    func productivityEngines() async throws {
        let snippet = CommandSnippet(
            name: "抓包",
            group: "网络",
            command: "tcpdump -i {{iface}} port {{port}} -w /tmp/{{iface}}_{{port}}.pcap"
        )
        #expect(snippet.templateVariables() == ["iface", "port"])
        let rendered = snippet.render(values: ["iface": "eth0", "port": "443"])
        #expect(rendered == "tcpdump -i eth0 port 443 -w /tmp/eth0_443.pcap")

        let session = SessionConfig(name: "bastion-bj", ssh: SSHOptions(host: "1.2.3.4", username: "ops"))
        let localTunnel = SSHTunnelRule(name: "Web", sessionId: session.id, kind: .local, bindHost: "127.0.0.1", bindPort: 18080, targetHost: "10.0.0.5", targetPort: 80)
        #expect(localTunnel.sshForwardArguments() == ["-L", "127.0.0.1:18080:10.0.0.5:80"])
        #expect(localTunnel.topologySummary(jumpName: "bastion-bj") == "本机 :18080 ──▶ bastion-bj ──▶ 10.0.0.5:80")

        let socksTunnel = SSHTunnelRule(name: "SOCKS", sessionId: session.id, kind: .dynamicSOCKS5, bindHost: "127.0.0.1", bindPort: 1080)
        #expect(socksTunnel.sshForwardArguments() == ["-D", "127.0.0.1:1080"])

        let manager = SSHTunnelManager()
        let spec = await manager.buildTunnelArguments(rule: localTunnel, session: session, allSessions: [session])
        #expect(spec.arguments.contains("-N"))
        #expect(spec.arguments.contains("-L"))
        #expect(spec.arguments.contains("ExitOnForwardFailure=yes"))

        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("mobamac-prod-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tmpDir) }
        let store = ProductivityPersistence(paths: AppPaths(baseDirectory: tmpDir))
        let macro = RecordedMacro(name: "检查状态", events: [MacroKeystrokeEvent(bytes: Data("uptime\r".utf8), delayMilliseconds: 10)])
        let lib = ProductivityLibrary(snippets: [snippet], macros: [macro], tunnels: [localTunnel, socksTunnel])
        try store.save(lib)

        let loaded = store.load()
        #expect(loaded.snippets.count == 1)
        #expect(loaded.macros.count == 1)
        #expect(loaded.tunnels.count == 2)
    }

    // MARK: - SQLite Command History & Offline Intelligence

    @Test("CommandHistoryStore SQLite host-priority prediction and secret exclusion")
    func sqliteHistoryAndIntelligence() {
        let tmpDB = FileManager.default.temporaryDirectory.appendingPathComponent("mobamac-hist-\(UUID().uuidString).sqlite")
        defer { try? FileManager.default.removeItem(at: tmpDB) }

        let history = CommandHistoryStore(databaseURL: tmpDB)
        history.record(command: "systemctl restart nginx", hostKey: "ssh:root@web-1:22")
        history.record(command: "systemctl restart postgresql", hostKey: "ssh:root@db-1:22")
        history.record(command: "systemctl restart postgresql", hostKey: "ssh:root@db-1:22")
        // Secret line must NOT be saved
        history.record(command: "export DB_PASSWORD=supersecret", hostKey: "ssh:root@db-1:22")

        // Current host prioritized over higher-frequency command from another host
        let ghostWeb = history.predictGhostSuffix(prefix: "systemctl restart ", hostKey: "ssh:root@web-1:22")
        #expect(ghostWeb == "nginx")

        let ghostDB = history.predictGhostSuffix(prefix: "systemctl restart ", hostKey: "ssh:root@db-1:22")
        #expect(ghostDB == "postgresql")

        #expect(history.searchPrefix(prefix: "export DB_PASS", hostKey: "ssh:root@db-1:22").isEmpty)

        // Engine inline ghost prediction: context-aware remote paths + never dumps random files on bare space or non-path commands
        let engine = CommandIntelligenceEngine()
        let fakeEntries = [
            SFTPDirectoryEntry(name: "error.log", longname: "", fullPath: "/var/log/nginx/error.log", attributes: SFTPFileAttributes(size: 1024, permissions: 0o100644)),
            SFTPDirectoryEntry(name: "support-version.ini", longname: "", fullPath: "/support-version.ini", attributes: SFTPFileAttributes(size: 512, permissions: 0o100644)),
            SFTPDirectoryEntry(name: "lib", longname: "", fullPath: "/lib", attributes: SFTPFileAttributes(size: 4096, permissions: 0o040755)),
            SFTPDirectoryEntry(name: "log.txt", longname: "", fullPath: "/log.txt", attributes: SFTPFileAttributes(size: 256, permissions: 0o100644))
        ]

        // 1. Bare space on `ls ` or non-path command `ping ` MUST NOT dump unrelated directory files;
        //    `ifconfig ` only offers dictionary flag `-a`, NEVER remote SFTP files!
        #expect(engine.predictInlineGhost(input: "ls ", hostKey: "ssh:root@box:22", historyStore: history, remoteEntries: fakeEntries, snippets: []) == nil)
        #expect(engine.predictInlineGhost(input: "ping ", hostKey: "ssh:root@box:22", historyStore: history, remoteEntries: fakeEntries, snippets: []) == nil)
        let ifconfigPred = engine.predictInlineGhost(input: "ifconfig ", hostKey: "ssh:root@box:22", historyStore: history, remoteEntries: fakeEntries, snippets: [])
        #expect(ifconfigPred?.source != .remotePath)
        #expect(engine.predictInlineGhost(input: "ifconfig sup", hostKey: "ssh:root@box:22", historyStore: history, remoteEntries: fakeEntries, snippets: []) == nil)

        // 2. `tail -f err` ghosts `or.log` cleanly inline
        let tailPred = engine.predictInlineGhost(input: "tail -f err", hostKey: "ssh:root@box:22", historyStore: history, remoteEntries: fakeEntries, snippets: [])
        #expect(tailPred?.suffix == "or.log")
        #expect(tailPred?.source == .remotePath)

        // 3. `cd l` only suggests directories (`lib/`), skipping file `log.txt`
        let cdPred = engine.predictInlineGhost(input: "cd l", hostKey: "ssh:root@box:22", historyStore: history, remoteEntries: fakeEntries, snippets: [])
        #expect(cdPred?.suffix == "ib/")

        // 4. `cat sup` ghosts `port-version.ini`
        let catPred = engine.predictInlineGhost(input: "cat sup", hostKey: "ssh:root@box:22", historyStore: history, remoteEntries: fakeEntries, snippets: [])
        #expect(catPred?.suffix == "port-version.ini")

        // 5. Next-word chunk helper for Option+Right partial accept
        #expect(CommandIntelligenceEngine.nextWordChunk(of: " -f /var/log/nginx/error.log") == " -f ")

        // 6. Live terminal prompt extractor handles standard/embedded prompts and suppresses password prompts
        #expect(TerminalPromptLineExtractor.extractActiveCommand(fromLineBeforeCursor: "root@prod-web:/var/log# tail -f err") == "tail -f err")
        #expect(TerminalPromptLineExtractor.extractActiveCommand(fromLineBeforeCursor: "Sangfor:/# ifconfig ") == "ifconfig ")
        #expect(TerminalPromptLineExtractor.extractActiveCommand(fromLineBeforeCursor: "root@10.0.0.1's password: ") == nil)
    }

    @Test("CommandIntelligenceEngine lint, high-risk interception, error capsules, and SecretRedactor")
    func intelligenceLintRiskErrorAndRedaction() {
        let engine = CommandIntelligenceEngine()

        // Lint typos & dangerous rm syntax (without nagging mid-quote while typing!)
        let typo = engine.lint(input: "systmctl status nginx")
        #expect(typo?.suggestedReplacement == "systemctl status nginx")

        let rmMissingSpace = engine.lint(input: "rm -rf/tmp")
        #expect(rmMissingSpace != nil)

        // High risk interception
        #expect(engine.assessRisk(command: "rm -rf /")?.severity == .critical)
        #expect(engine.assessRisk(command: "rm -rf *")?.severity == .critical)
        #expect(engine.assessRisk(command: "dd if=/dev/zero of=/dev/sda")?.severity == .critical)
        #expect(engine.assessRisk(command: "iptables -F")?.severity == .high)
        #expect(engine.assessRisk(command: "sudo reboot")?.severity == .high)
        #expect(engine.assessRisk(command: "ls -la /var/log") == nil)

        // Post-execution error capsules
        let permErr = engine.diagnoseOutput("cat: /etc/shadow: Permission denied", lastCommand: "cat /etc/shadow")
        #expect(permErr?.quickFixCommand == "sudo cat /etc/shadow")

        let netstatErr = engine.diagnoseOutput("bash: netstat: command not found", lastCommand: "netstat -tulnp")
        #expect(netstatErr?.quickFixCommand == "ss -tunlp")

        // Secret redactor
        let rawLog = """
        Authorization: Bearer eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.payload.sig
        apiKey=sk-proj-1234567890abcdef123456
        curl https://admin:MySecretPass99@internal.local/api
        password=hunter2
        """
        let redacted = SecretRedactor.redact(rawLog)
        #expect(!redacted.contains("eyJhbGci"))
        #expect(!redacted.contains("sk-proj-1234567890abcdef123456"))
        #expect(!redacted.contains("MySecretPass99"))
        #expect(!redacted.contains("hunter2"))
    }

    // MARK: - Multi-Protocol Core Tests (Telnet, VNC, RDP, Serial)

    @Test("TelnetProtocolProcessor negotiates ECHO, SGA, TTYPE, NAWS, and escapes 0xFF")
    func telnetRFC854Negotiation() {
        let proc = TelnetProtocolProcessor(terminalType: "xterm-256color")

        // Server sends: IAC WILL ECHO, IAC DO TTYPE, IAC DO NAWS, followed by "login: "
        let incoming = Data([
            255, 251, 1,   // IAC WILL ECHO
            255, 253, 24,  // IAC DO TTYPE
            255, 253, 31   // IAC DO NAWS
        ]) + Data("login: ".utf8)

        let (clean, replies) = proc.processIncoming(incoming)
        #expect(String(data: clean, encoding: .utf8) == "login: ")
        // Should reply IAC DO ECHO (255,253,1), IAC WILL TTYPE (255,251,24), IAC WILL NAWS (255,251,31) + NAWS SB
        #expect(replies.prefix(6) == Data([255, 253, 1, 255, 251, 24]))
        #expect(replies.contains(31))

        // Server asks TTYPE SEND: IAC SB 24 1 IAC SE
        let ttypeReq = Data([255, 250, 24, 1, 255, 240])
        let (_, ttypeReply) = proc.processIncoming(ttypeReq)
        #expect(String(decoding: ttypeReply, as: UTF8.self).contains("xterm-256color"))

        // Window resize generates NAWS subnegotiation after negotiation agreed
        let nawsUpdate = proc.updateWindowSize(cols: 160, rows: 48)
        #expect(nawsUpdate != nil)

        // Escaping 0xFF outgoing
        #expect(TelnetProtocolProcessor.escapeOutgoing(Data([0x41, 0xFF, 0x42])) == Data([0x41, 0xFF, 0xFF, 0x42]))
    }

    @Test("VNCAuthCrypto RFB DES challenge-response, RDPLauncher .rdp file, Serial enumerator, and multi-protocol QuickConnect")
    func multiProtocolUtilities() throws {
        // VNC bit reversal & deterministic 16-byte DES challenge encryption
        #expect(VNCAuthCrypto.reverseBits(0x01) == 0x80)
        #expect(VNCAuthCrypto.reverseBits(0xF0) == 0x0F)
        let challenge = Data(0..<16)
        let encrypted1 = try #require(VNCAuthCrypto.encryptChallenge(challenge, password: "secret"))
        let encrypted2 = try #require(VNCAuthCrypto.encryptChallenge(challenge, password: "secret"))
        #expect(encrypted1.count == 16)
        #expect(encrypted1 == encrypted2)
        #expect(encrypted1 != challenge)

        // RDP file generation
        let rdpSession = SessionConfig(
            name: "Win-Jump-01",
            protocolType: .rdp,
            rdp: RDPOptions(host: "10.0.5.20", port: 3390, username: "CORP\\admin", width: 2560, height: 1440, fullScreen: true)
        )
        let rdpDir = FileManager.default.temporaryDirectory.appendingPathComponent("mobamac-rdp-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: rdpDir) }
        let launcher = RDPLauncher()
        let fileURL = try launcher.writeRDPFile(for: rdpSession, directory: rdpDir)
        let rdpText = try String(contentsOf: fileURL, encoding: .utf8)
        #expect(rdpText.contains("full address:s:10.0.5.20:3390"))
        #expect(rdpText.contains("username:s:CORP\\admin"))
        #expect(rdpText.contains("desktopwidth:i:2560"))
        #expect(rdpText.contains("screen mode id:i:2"))

        // Serial port enumeration succeeds cleanly on macOS
        _ = SerialPortEnumerator.availablePorts()

        // Multi-protocol quick connect
        #expect(SessionConfig.fromQuickConnect("telnet://192.168.1.1:2323")?.protocolType == .telnet)
        #expect(SessionConfig.fromQuickConnect("vnc://192.168.1.2:5901")?.protocolType == .vnc)
        #expect(SessionConfig.fromQuickConnect("rdp://192.168.1.3")?.protocolType == .rdp)
    }
}
