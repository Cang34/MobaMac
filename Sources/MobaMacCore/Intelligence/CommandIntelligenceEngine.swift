import Foundation

public enum CommandSuggestionSource: String, Sendable {
    case history = "历史"
    case dictionary = "词典"
    case remotePath = "远端路径"
    case snippet = "快捷命令"
}

public struct CommandSuggestion: Identifiable, Equatable, Hashable, Sendable {
    public let id: String
    public let displayTitle: String
    public let insertText: String
    public let detail: String
    public let source: CommandSuggestionSource

    public init(displayTitle: String, insertText: String, detail: String, source: CommandSuggestionSource) {
        self.id = "\(source.rawValue):\(insertText)"
        self.displayTitle = displayTitle
        self.insertText = insertText
        self.detail = detail
        self.source = source
    }
}

public struct InlineGhostPrediction: Equatable, Sendable {
    public let suffix: String
    public let fullCommand: String
    public let source: CommandSuggestionSource

    public init(suffix: String, fullCommand: String, source: CommandSuggestionSource) {
        self.suffix = suffix
        self.fullCommand = fullCommand
        self.source = source
    }
}

public struct CommandLintWarning: Equatable, Sendable {
    public let title: String
    public let detail: String
    public let suggestedReplacement: String?

    public init(title: String, detail: String, suggestedReplacement: String? = nil) {
        self.title = title
        self.detail = detail
        self.suggestedReplacement = suggestedReplacement
    }
}

public struct HighRiskAssessment: Equatable, Sendable {
    public enum Severity: String, Sendable {
        case critical
        case high
    }

    public let severity: Severity
    public let command: String
    public let reason: String

    public init(severity: Severity, command: String, reason: String) {
        self.severity = severity
        self.command = command
        self.reason = reason
    }
}

public struct OutputErrorCapsule: Identifiable, Equatable, Sendable {
    public let id = UUID()
    public let title: String
    public let detail: String
    public let quickFixCommand: String?
    public let quickFixLabel: String?
    public let rawExcerpt: String

    public init(
        title: String,
        detail: String,
        quickFixCommand: String? = nil,
        quickFixLabel: String? = nil,
        rawExcerpt: String
    ) {
        self.title = title
        self.detail = detail
        self.quickFixCommand = quickFixCommand
        self.quickFixLabel = quickFixLabel
        self.rawExcerpt = rawExcerpt
    }
}

public struct OpsCommandSpec: Sendable {
    public let command: String
    public let summary: String
    public let templates: [(usage: String, detail: String)]

    public init(command: String, summary: String, templates: [(String, String)]) {
        self.command = command
        self.summary = summary
        self.templates = templates
    }
}

/// Extracts the active editable shell command from a live terminal screen row (before the cursor).
public enum TerminalPromptLineExtractor {
    private static let secretPromptKeywords = [
        "password:", "passwd:", "passphrase", "pin:", "verification code:", "otp:"
    ]

    /// Given the text on the active terminal line strictly to the left of the cursor,
    /// returns the user's current command text after the shell prompt, or `nil` if the line
    /// looks like a password prompt or non-prompt output.
    public static func extractActiveCommand(fromLineBeforeCursor rawLine: String) -> String? {
        let lower = rawLine.lowercased()
        for secret in secretPromptKeywords {
            if lower.contains(secret) {
                return nil
            }
        }

        // Pattern 1: Standard `user@host:dir# cmd`, `[user@host dir]# cmd`, `Prompt# cmd`, `dir $ cmd`, `zsh % cmd`, `❯ cmd`
        // Find the prompt delimiter closest to the start-of-line prompt prefix.
        let patterns = [
            // [user@host /path]# cmd  OR  user@host:/path$ cmd  OR  SamBoard:/# cmd
            #"^[^\r\n]{1,120}?[#\$%❯➜]\s+"#,
            // Bare prompt at col 0: `# cmd`, `$ cmd`, `% cmd`, `❯ cmd`
            #"^[#\$%❯➜]\s+"#,
            // Network device CLI prompt like `Switch> ` or `Router(config)# `
            #"^[A-Za-z0-9._\-\(\)/@:~]{1,48}>\s+"#
        ]

        for pattern in patterns {
            if let regex = try? NSRegularExpression(pattern: pattern),
               let match = regex.firstMatch(in: rawLine, range: NSRange(rawLine.startIndex..., in: rawLine)),
               let range = Range(match.range, in: rawLine) {
                let commandPart = String(rawLine[range.upperBound...])
                return commandPart
            }
        }

        return nil
    }
}

/// Offline zero-latency inline ghost-text command completion, typo/syntax lint, high-risk command guard, and output error diagnostics.
public struct CommandIntelligenceEngine: Sendable {
    /// Commands whose arguments are strictly directories.
    private static let directoryOnlyCommands: Set<String> = [
        "cd", "pushd", "rmdir", "tree"
    ]

    /// Commands whose non-flag arguments commonly take local/remote filesystem paths.
    private static let pathAcceptingCommands: Set<String> = [
        "cd", "pushd", "rmdir", "tree",
        "ls", "ll", "la", "cat", "tac", "nl", "head", "tail", "less", "more",
        "vi", "vim", "nvim", "nano", "emacs", "code", "open",
        "grep", "egrep", "fgrep", "rg", "sed", "awk", "cut", "sort", "uniq", "wc",
        "rm", "cp", "mv", "ln", "touch", "mkdir", "chmod", "chown", "chgrp", "stat", "file", "du",
        "tar", "gzip", "gunzip", "bzip2", "xz", "zip", "unzip", "7z",
        "scp", "rsync", "sftp", "diff", "patch", "md5sum", "sha256sum", "cksum", "strings", "hexdump", "xxd",
        "sh", "bash", "zsh", "ash", "source", ".", "python", "python3", "perl", "ruby", "node", "jq", "find", "chmod"
    ]

    public static let opsDictionary: [OpsCommandSpec] = [
        OpsCommandSpec(command: "systemctl", summary: "管理 systemd 系统服务", templates: [
            ("systemctl status ", "查看服务状态与最近日志"),
            ("systemctl restart ", "重启指定服务"),
            ("systemctl reload ", "平滑重载服务配置"),
            ("systemctl enable --now ", "设置开机自启并立即启动"),
            ("systemctl --failed", "列出所有失败的服务")
        ]),
        OpsCommandSpec(command: "journalctl", summary: "查询 systemd 日志", templates: [
            ("journalctl -u ", "查看指定服务的日志"),
            ("journalctl -f -n 100", "实时追踪最新 100 条系统日志"),
            ("journalctl -p err --since \"1 hour ago\"", "查看近 1 小时错误级别日志")
        ]),
        OpsCommandSpec(command: "tcpdump", summary: "网络抓包分析工具", templates: [
            ("tcpdump -i any -nn port ", "在全部网卡抓取指定端口流量"),
            ("tcpdump -i eth0 -nn host ", "抓取指定主机的原始数据包"),
            ("tcpdump -i any -nn -w /tmp/capture.pcap", "将抓包数据写入 pcap 文件")
        ]),
        OpsCommandSpec(command: "ss", summary: "现代 Socket 与端口连接查看工具", templates: [
            ("ss -tunlp", "查看所有监听中的 TCP/UDP 端口及进程"),
            ("ss -s", "统计各状态网络连接汇总"),
            ("ss -tan state established", "查看所有已建立的 TCP 连接")
        ]),
        OpsCommandSpec(command: "ip", summary: "Linux 网络接口与路由管理", templates: [
            ("ip -br addr", "简洁展示所有网卡 IP 与状态"),
            ("ip route show", "查看系统路由表"),
            ("ip neigh show", "查看 ARP 邻居缓存表")
        ]),
        OpsCommandSpec(command: "ifconfig", summary: "查看或配置网络接口", templates: [
            ("ifconfig -a", "显示所有网卡接口信息")
        ]),
        OpsCommandSpec(command: "netstat", summary: "查看网络连接与监听端口", templates: [
            ("netstat -tunlp", "查看所有监听中的 TCP/UDP 端口与进程")
        ]),
        OpsCommandSpec(command: "iptables", summary: "Netfilter 防火墙规则管理", templates: [
            ("iptables -L -n -v --line-numbers", "查看 filter 表规则及匹配计数"),
            ("iptables -t nat -L -n -v", "查看 NAT 转发规则")
        ]),
        OpsCommandSpec(command: "nft", summary: "nftables 新一代防火墙", templates: [
            ("nft list ruleset", "查看完整 nftables 规则集")
        ]),
        OpsCommandSpec(command: "docker", summary: "Docker 容器与镜像管理", templates: [
            ("docker ps -a", "列出所有容器（含已停止）"),
            ("docker logs -f --tail 100 ", "实时查看容器日志"),
            ("docker exec -it ", "进入容器交互式终端"),
            ("docker stats --no-stream", "查看容器 CPU/内存/网络快照")
        ]),
        OpsCommandSpec(command: "kubectl", summary: "Kubernetes 集群运维命令", templates: [
            ("kubectl get pods -A", "查看所有命名空间下的 Pod"),
            ("kubectl logs -f ", "实时查看 Pod 日志"),
            ("kubectl describe pod ", "查看 Pod 详情与调度事件"),
            ("kubectl top nodes", "查看各节点资源占用")
        ]),
        OpsCommandSpec(command: "tar", summary: "归档与压缩解包", templates: [
            ("tar -czvf ", "打包并用 gzip 压缩目录"),
            ("tar -xzvf ", "解压 .tar.gz 归档文件"),
            ("tar -tvf ", "预览压缩包内容不解压")
        ]),
        OpsCommandSpec(command: "rsync", summary: "增量文件同步工具", templates: [
            ("rsync -avz --progress ", "归档压缩增量同步并显示进度")
        ]),
        OpsCommandSpec(command: "find", summary: "递归文件搜索", templates: [
            ("find . -name \"", "按文件名通配符递归搜索"),
            ("find /var/log -type f -size +100M", "查找大于 100MB 的日志文件")
        ]),
        OpsCommandSpec(command: "grep", summary: "文本正则匹配搜索", templates: [
            ("grep -rnE \"", "递归扩展正则搜索并显示行号")
        ]),
        OpsCommandSpec(command: "nginx", summary: "Nginx Web 服务管理", templates: [
            ("nginx -t", "校验 Nginx 配置文件语法"),
            ("nginx -s reload", "平滑重载 Nginx 配置")
        ]),
        OpsCommandSpec(command: "chmod", summary: "修改文件权限", templates: [
            ("chmod +x ", "为脚本添加可执行权限"),
            ("chmod 600 ", "设为仅所有者可读写"),
            ("chmod 755 ", "设为 rwxr-xr-x")
        ]),
        OpsCommandSpec(command: "git", summary: "Git 版本控制", templates: [
            ("git status -sb", "简洁查看工作区状态"),
            ("git log --oneline -n 20", "查看最近 20 条提交摘要"),
            ("git diff --stat", "查看改动文件统计")
        ]),
        OpsCommandSpec(command: "curl", summary: "HTTP 接口调试与下载", templates: [
            ("curl -Iv ", "请求响应头并打印详细握手信息"),
            ("curl -sSL ", "静默跟随重定向获取内容")
        ]),
        OpsCommandSpec(command: "lsof", summary: "查看进程打开的文件与端口", templates: [
            ("lsof -i :", "查询占用指定端口的进程")
        ]),
        OpsCommandSpec(command: "df", summary: "磁盘挂载点空间使用情况", templates: [
            ("df -hT", "人性化显示各分区容量与文件系统类型")
        ]),
        OpsCommandSpec(command: "du", summary: "目录磁盘占用统计", templates: [
            ("du -sh * | sort -hr | head -n 15", "统计当前目录大文件 Top 15")
        ]),
        OpsCommandSpec(command: "tail", summary: "追踪文件末尾内容", templates: [
            ("tail -n 100 -f ", "实时追踪文件最后 100 行")
        ]),
        OpsCommandSpec(command: "dmesg", summary: "查看内核环形缓冲区日志", templates: [
            ("dmesg -T | tail -n 50", "带时间戳查看最新 50 条内核日志")
        ])
    ]

    public static let commonTypos: [String: String] = [
        "systmctl": "systemctl",
        "systemclt": "systemctl",
        "sytemctl": "systemctl",
        "jounralctl": "journalctl",
        "jouranlctl": "journalctl",
        "gti": "git",
        "igt": "git",
        "ifconifg": "ifconfig",
        "ifconfgi": "ifconfig",
        "tcpudmp": "tcpdump",
        "tcpdmup": "tcpdump",
        "docerk": "docker",
        "dokcer": "docker",
        "kubctl": "kubectl",
        "kuebctl": "kubectl",
        "ngnix": "nginx",
        "ngxin": "nginx",
        "chmdo": "chmod",
        "chwon": "chown",
        "rsnyc": "rsync",
        "nettsa": "netstat",
        "gerp": "grep",
        "sl": "ls",
        "cd..": "cd ..",
        "suod": "sudo",
        "pyhton": "python3",
        "tra": "tar",
        "tial": "tail",
        "mkdri": "mkdir"
    ]

    public init() {}

    // MARK: - Inline Fish-Style Ghost Prediction (Single Best Suffix After Cursor)

    /// Computes a single, high-confidence inline ghost suffix to display immediately after the terminal cursor.
    /// Designed to feel like Fish Shell / zsh-autosuggestions: zero popups, zero unrelated noise.
    public func predictInlineGhost(
        input rawInput: String,
        hostKey: String,
        historyStore: CommandHistoryStore,
        remoteEntries: [SFTPDirectoryEntry],
        snippets: [CommandSnippet]
    ) -> InlineGhostPrediction? {
        // Keep exact leading/trailing spaces intact so suffix attaches cleanly to cursor
        let trimmedLeading = String(rawInput.drop(while: { $0 == " " || $0 == "\t" }))
        guard !trimmedLeading.isEmpty else { return nil }

        // 1. Per-host & global SQLite command history (highest precision — learns user's real commands!)
        if trimmedLeading.count >= 2,
           let historySuffix = historyStore.predictGhostSuffix(prefix: trimmedLeading, hostKey: hostKey),
           !historySuffix.isEmpty {
            return InlineGhostPrediction(
                suffix: historySuffix,
                fullCommand: trimmedLeading + historySuffix,
                source: .history
            )
        }

        // 2. Context-aware remote SFTP path completion:
        //    ONLY for commands that take file/dir paths AND only when user typed >= 1 char of the path token!
        if let pathPrediction = predictRemotePathGhost(input: trimmedLeading, remoteEntries: remoteEntries) {
            return pathPrediction
        }

        // 3. Built-in Ops Command & Subcommand Dictionary (requires >= 2 chars, never suggests on bare unrelated trailing space)
        if trimmedLeading.count >= 2 {
            let lower = trimmedLeading.lowercased()
            for spec in Self.opsDictionary {
                for tpl in spec.templates {
                    if tpl.usage.lowercased().hasPrefix(lower), tpl.usage.count > trimmedLeading.count {
                        let suffix = String(tpl.usage.dropFirst(trimmedLeading.count))
                        return InlineGhostPrediction(
                            suffix: suffix,
                            fullCommand: trimmedLeading + suffix,
                            source: .dictionary
                        )
                    }
                }
            }
        }

        // 4. User Snippets (exact prefix match, >= 3 chars, skips template placeholders before cursor)
        if trimmedLeading.count >= 3 {
            let lower = trimmedLeading.lowercased()
            for snippet in snippets {
                if !snippet.command.contains("{{"),
                   snippet.command.lowercased().hasPrefix(lower),
                   snippet.command.count > trimmedLeading.count {
                    let suffix = String(snippet.command.dropFirst(trimmedLeading.count))
                    return InlineGhostPrediction(
                        suffix: suffix,
                        fullCommand: trimmedLeading + suffix,
                        source: .snippet
                    )
                }
            }
        }

        return nil
    }

    /// Extracts the next word / path segment from a ghost suffix (for `⌥→` partial acceptance).
    public static func nextWordChunk(of suffix: String) -> String {
        guard !suffix.isEmpty else { return "" }
        var idx = suffix.startIndex
        // Consume leading whitespace if any
        while idx < suffix.endIndex && (suffix[idx] == " " || suffix[idx] == "\t") {
            idx = suffix.index(after: idx)
        }
        // Consume token until space or path separator `/`
        var consumedAny = false
        while idx < suffix.endIndex {
            let ch = suffix[idx]
            idx = suffix.index(after: idx)
            if ch == " " || ch == "/" {
                if consumedAny { break }
            } else {
                consumedAny = true
            }
        }
        return String(suffix[..<idx])
    }

    private func predictRemotePathGhost(
        input: String,
        remoteEntries: [SFTPDirectoryEntry]
    ) -> InlineGhostPrediction? {
        guard !remoteEntries.isEmpty else { return nil }

        // Split tokens preserving empty trailing token if input ends with space
        let rawTokens = input.split(separator: " ", omittingEmptySubsequences: false)
        guard rawTokens.count >= 1 else { return nil }

        // Handle direct executable invocation `./foo`
        if rawTokens.count == 1 {
            let single = String(rawTokens[0])
            guard single.hasPrefix("./"), single.count >= 3 else { return nil }
            let prefixName = String(single.dropFirst(2))
            if let match = bestMatchingRemoteEntry(prefix: prefixName, entries: remoteEntries, directoriesOnly: false) {
                let targetName = match.name + (match.isDirectory ? "/" : "")
                guard targetName.count > prefixName.count else { return nil }
                let suffix = String(targetName.dropFirst(prefixName.count))
                return InlineGhostPrediction(suffix: suffix, fullCommand: input + suffix, source: .remotePath)
            }
            return nil
        }

        // Determine the effective command name (skip leading `sudo`)
        var cmdIndex = 0
        while cmdIndex < rawTokens.count - 1 && (rawTokens[cmdIndex] == "sudo" || rawTokens[cmdIndex].isEmpty) {
            cmdIndex += 1
        }
        guard cmdIndex < rawTokens.count - 1 else { return nil }
        let baseCommand = String(rawTokens[cmdIndex]).lowercased()

        // Must be a command that actually accepts paths/directories!
        let dirsOnly = Self.directoryOnlyCommands.contains(baseCommand)
        guard dirsOnly || Self.pathAcceptingCommands.contains(baseCommand) else {
            return nil
        }

        // Last token MUST have at least 1 typed character (never dump random files on bare trailing space!)
        let lastToken = String(rawTokens.last ?? "")
        guard !lastToken.isEmpty, !lastToken.hasPrefix("-"), !lastToken.contains("/") || lastToken.hasPrefix("./") else {
            return nil
        }

        let namePrefix = lastToken.hasPrefix("./") ? String(lastToken.dropFirst(2)) : lastToken
        guard !namePrefix.isEmpty else { return nil }

        guard let match = bestMatchingRemoteEntry(prefix: namePrefix, entries: remoteEntries, directoriesOnly: dirsOnly) else {
            return nil
        }

        let escapedName = match.name.contains(" ") ? match.name.replacingOccurrences(of: " ", with: "\\ ") : match.name
        let completionTarget = escapedName + (match.isDirectory ? "/" : "")
        guard completionTarget.count > namePrefix.count, completionTarget.hasPrefix(namePrefix) else {
            return nil
        }

        let suffix = String(completionTarget.dropFirst(namePrefix.count))
        return InlineGhostPrediction(
            suffix: suffix,
            fullCommand: input + suffix,
            source: .remotePath
        )
    }

    private func bestMatchingRemoteEntry(
        prefix: String,
        entries: [SFTPDirectoryEntry],
        directoriesOnly: Bool
    ) -> SFTPDirectoryEntry? {
        let candidates = entries.filter { entry in
            if directoriesOnly && !entry.isDirectory { return false }
            if !prefix.hasPrefix(".") && entry.isHidden { return false }
            return entry.name.hasPrefix(prefix) && entry.name.count > prefix.count
        }
        // Prefer directories slightly for `cd` (already filtered), otherwise shortest exact name first
        return candidates.sorted { lhs, rhs in
            if lhs.name.count != rhs.name.count {
                return lhs.name.count < rhs.name.count
            }
            return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
        }.first
    }

    // Legacy multi-suggestion API retained for callers/tests
    public func suggest(
        input: String,
        hostKey: String,
        historyStore: CommandHistoryStore,
        remoteEntries: [SFTPDirectoryEntry],
        snippets: [CommandSnippet],
        limit: Int = 6
    ) -> (ghostSuffix: String?, suggestions: [CommandSuggestion]) {
        let inline = predictInlineGhost(
            input: input,
            hostKey: hostKey,
            historyStore: historyStore,
            remoteEntries: remoteEntries,
            snippets: snippets
        )
        guard let inline else { return (nil, []) }
        let single = CommandSuggestion(
            displayTitle: inline.fullCommand,
            insertText: inline.fullCommand,
            detail: inline.source.rawValue,
            source: inline.source
        )
        return (inline.suffix, [single])
    }

    // MARK: - Pre-execution Spelling & Syntax Lint

    public func lint(input: String) -> CommandLintWarning? {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        // 1. Typo on primary command token (only check once user finishes typing the first word with a space, or exact typo match >= 3 chars)
        let parts = trimmed.split(whereSeparator: { $0 == " " || $0 == "\t" })
        let firstToken = String(parts.first ?? "")
        if (parts.count >= 2 || firstToken.count >= 3),
           let fixed = Self.commonTypos[firstToken.lowercased()] {
            let rest = String(trimmed.dropFirst(firstToken.count))
            return CommandLintWarning(
                title: "疑似拼写错误：「\(firstToken)」→「\(fixed)」",
                detail: "点击一键纠正命令拼写",
                suggestedReplacement: fixed + rest
            )
        }

        // 2. Dangerous missing space like `rm -rf/`
        if trimmed.range(of: #"\brm\s+-[A-Za-z]*[rf][A-Za-z]*/"#, options: .regularExpression) != nil {
            return CommandLintWarning(
                title: "语法异常：rm 参数与路径间缺少空格",
                detail: "检测到类似 rm -rf/ 的写法，请检查目标路径避免误删",
                suggestedReplacement: nil
            )
        }

        return nil
    }

    // MARK: - High-Risk Command Interception

    public func assessRisk(command raw: String) -> HighRiskAssessment? {
        let cmd = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cmd.isEmpty else { return nil }

        let patterns: [(regex: String, severity: HighRiskAssessment.Severity, reason: String)] = [
            (#"\brm\s+.*-[A-Za-z]*r[A-Za-z]*f[A-Za-z]*\s+(?:/\s*$|/\*|~|\.\.|/etc|/usr|/var|/boot|/bin|/lib|\*\s*$)"#, .critical, "递归强制删除根目录、通配符或关键系统目录"),
            (#"\brm\s+.*-[A-Za-z]*f[A-Za-z]*r[A-Za-z]*\s+(?:/\s*$|/\*|~|\.\.|/etc|/usr|/var|/boot|/bin|/lib|\*\s*$)"#, .critical, "递归强制删除根目录、通配符或关键系统目录"),
            (#"\brm\s+-[A-Za-z]*r[A-Za-z]*f[A-Za-z]*\s+\*"#, .critical, "递归强制删除当前目录下所有文件 (rm -rf *)"),
            (#"\bmkfs(?:\.[a-z0-9]+)?\b"#, .critical, "格式化磁盘分区，将清空全部数据"),
            (#"\bdd\b.*\bof=/dev/"#, .critical, "直接向块设备写入原始数据，极易破坏磁盘分区表"),
            (#"(?:^|\s)>\s*/etc/"#, .critical, "重定向截断覆盖 /etc 下系统关键配置文件"),
            (#"\biptables\s+.*(?:-F|--flush)\b"#, .high, "清空防火墙规则（若默认策略为 DROP 将导致 SSH 断连失联）"),
            (#"\bnft\s+flush\s+ruleset\b"#, .high, "清空全部 nftables 防火墙规则"),
            (#"(?:^|[;&|]\s*)(?:sudo\s+)?(?:reboot|poweroff|halt|shutdown|init\s+[06])\b"#, .high, "将立即重启或关闭服务器"),
            (#"\bchmod\s+.*-R\s+777\s+/(?:\s|$)"#, .critical, "递归修改根目录权限为 777 将导致系统与 SSH 不可用"),
            (#"\bDROP\s+(?:DATABASE|SCHEMA|TABLE)\b"#, .critical, "不可逆删除数据库或数据表"),
            (#":\(\)\s*\{\s*:\s*\|\s*:\s*&\s*\}\s*;\s*:"#, .critical, "Fork 炸弹将瞬间耗尽系统进程表")
        ]

        for item in patterns {
            if cmd.range(of: item.regex, options: [.regularExpression, .caseInsensitive]) != nil {
                return HighRiskAssessment(severity: item.severity, command: cmd, reason: item.reason)
            }
        }
        return nil
    }

    // MARK: - Post-Execution Error Diagnosis

    public func diagnoseOutput(_ rawOutput: String, lastCommand: String?) -> OutputErrorCapsule? {
        let cleaned = CWDTracker.stripANSIEscapes(rawOutput)
        guard cleaned.count >= 8 else { return nil }
        let lower = cleaned.lowercased()
        let excerpt = String(cleaned.suffix(600)).trimmingCharacters(in: .whitespacesAndNewlines)

        if lower.contains("permission denied") || lower.contains("operation not permitted") || lower.contains("must be root") {
            let fixCmd: String
            if let last = lastCommand, !last.isEmpty, !last.hasPrefix("sudo ") {
                fixCmd = "sudo \(last)"
            } else {
                fixCmd = "sudo !!"
            }
            return OutputErrorCapsule(
                title: "权限不足 (Permission denied)",
                detail: "当前用户无权执行此操作，可尝试提权运行",
                quickFixCommand: fixCmd,
                quickFixLabel: "一键 sudo 执行",
                rawExcerpt: excerpt
            )
        }

        if lower.contains("netstat: command not found") || lower.contains("command not found: netstat") {
            return OutputErrorCapsule(
                title: "未安装 netstat 命令",
                detail: "现代 Linux 默认提供更高效的 ss 工具",
                quickFixCommand: "ss -tunlp",
                quickFixLabel: "改用 ss -tunlp",
                rawExcerpt: excerpt
            )
        }

        if lower.contains("ifconfig: command not found") || lower.contains("command not found: ifconfig") {
            return OutputErrorCapsule(
                title: "未安装 ifconfig 命令",
                detail: "可使用 iproute2 工具集查看网卡地址",
                quickFixCommand: "ip -br addr",
                quickFixLabel: "改用 ip -br addr",
                rawExcerpt: excerpt
            )
        }

        if lower.contains("command not found") {
            if let last = lastCommand,
               let firstWord = last.split(whereSeparator: { $0 == " " || $0 == "\t" }).first,
               let fixed = Self.commonTypos[String(firstWord).lowercased()] {
                let rest = String(last.dropFirst(firstWord.count))
                return OutputErrorCapsule(
                    title: "命令不存在：\(firstWord)",
                    detail: "您是不是想输入「\(fixed)」？",
                    quickFixCommand: fixed + rest,
                    quickFixLabel: "改用 \(fixed)",
                    rawExcerpt: excerpt
                )
            }
            return OutputErrorCapsule(
                title: "命令未找到 (command not found)",
                detail: "请检查命令拼写、$PATH 环境变量或是否需安装对应软件包",
                quickFixCommand: nil,
                quickFixLabel: nil,
                rawExcerpt: excerpt
            )
        }

        if lower.contains("address already in use") {
            return OutputErrorCapsule(
                title: "端口已被占用 (Address already in use)",
                detail: "可立即查看当前监听端口与占用进程 PID",
                quickFixCommand: "ss -tunlp",
                quickFixLabel: "查看端口占用",
                rawExcerpt: excerpt
            )
        }

        if lower.contains("no space left on device") {
            return OutputErrorCapsule(
                title: "磁盘空间已满 (No space left on device)",
                detail: "建议立即排查分区容量与大文件目录",
                quickFixCommand: "df -h && du -xh --max-depth=2 /var 2>/dev/null | sort -hr | head -n 10",
                quickFixLabel: "排查磁盘占用",
                rawExcerpt: excerpt
            )
        }

        if lower.contains("connection refused") {
            return OutputErrorCapsule(
                title: "连接被拒绝 (Connection refused)",
                detail: "目标端口未监听或被防火墙拦截，建议检查服务与端口监听状态",
                quickFixCommand: "ss -tunlp",
                quickFixLabel: "检查本地监听",
                rawExcerpt: excerpt
            )
        }

        if lower.contains("read-only file system") {
            return OutputErrorCapsule(
                title: "文件系统处于只读状态",
                detail: "磁盘可能发生 I/O 异常触发只读保护，建议查看内核日志",
                quickFixCommand: "dmesg | tail -n 30",
                quickFixLabel: "查看 dmesg 日志",
                rawExcerpt: excerpt
            )
        }

        return nil
    }
}
