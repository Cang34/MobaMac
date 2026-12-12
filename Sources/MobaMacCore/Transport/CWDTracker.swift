import Foundation

/// Tracks the remote or local terminal's current working directory for SFTP auto-follow.
/// Supports:
/// 1. Standard OSC 7 escape sequences (`file://host/path`)
/// 2. Interactive `cd` / `pushd` command parsing
/// 3. ANSI-stripped shell prompt path heuristics (`user@host:/var/log/nginx# `)
public final class CWDTracker: @unchecked Sendable {
    private let lock = NSLock()
    private var currentDir: String?
    private var previousDir: String?
    private var homeDir: String?
    private var inputLineBuffer: String = ""
    private var outputLineTail: String = ""
    private var inAlternateScreen: Bool = false

    public init(initialDirectory: String? = nil, homeDirectory: String? = nil) {
        self.currentDir = initialDirectory.map(Self.normalizePath)
        self.homeDir = homeDirectory.map(Self.normalizePath)
    }

    public var currentDirectory: String? {
        lock.withLock { currentDir }
    }

    public func setHomeDirectory(_ path: String) {
        let normalized = Self.normalizePath(path)
        lock.withLock {
            self.homeDir = normalized
            if self.currentDir == nil {
                self.currentDir = normalized
            }
        }
    }

    public func setConfirmedDirectory(_ path: String) {
        let normalized = Self.normalizePath(path)
        lock.withLock {
            if self.currentDir != normalized {
                self.previousDir = self.currentDir
                self.currentDir = normalized
            }
        }
    }

    /// Parses OSC 7 URI such as `file://prod-web-01/var/log/nginx` or `file:///Users/demo/my%20dir`.
    public func handleOSC7(_ rawURI: String?) -> String? {
        guard let rawURI, !rawURI.isEmpty else { return nil }
        guard let parsed = Self.parseOSC7Path(rawURI) else { return nil }
        return updateDirectory(parsed)
    }

    /// Feeds bytes typed by the user into the terminal so we can detect `cd <dir>` commands on Enter.
    public func observeUserInput(_ bytes: ArraySlice<UInt8>) -> String? {
        lock.withLock {
            if inAlternateScreen { return nil }
            var emittedCandidate: String? = nil

            for byte in bytes {
                switch byte {
                case 0x0D, 0x0A: // CR / LF (Enter)
                    let line = inputLineBuffer.trimmingCharacters(in: .whitespacesAndNewlines)
                    inputLineBuffer = ""
                    if let target = parseCDCommandLocked(line) {
                        emittedCandidate = target
                    }
                case 0x7F, 0x08: // Backspace / DEL
                    if !inputLineBuffer.isEmpty {
                        inputLineBuffer.removeLast()
                    }
                case 0x03, 0x15: // Ctrl+C / Ctrl+U clears line
                    inputLineBuffer = ""
                case 0x20...0x7E:
                    if inputLineBuffer.count < 1024 {
                        inputLineBuffer.append(Character(UnicodeScalar(byte)))
                    }
                default:
                    // Ignore escape sequences / control chars in input buffer
                    break
                }
            }
            return emittedCandidate
        }
    }

    /// Feeds raw PTY output bytes to detect alternate screen toggles and shell prompt CWD hints.
    public func observeTerminalOutput(_ bytes: ArraySlice<UInt8>) -> String? {
        let inspectSlice = bytes.count > 384 ? bytes.suffix(384) : bytes
        guard let text = String(bytes: inspectSlice, encoding: .utf8) else { return nil }
        return lock.withLock {
            // Detect alternate screen enter/exit (vim, top, less, htop)
            var workingText = text
            if let exitRange = workingText.range(of: "\u{1B}[?1049l") ?? workingText.range(of: "\u{1B}[?47l") {
                inAlternateScreen = false
                outputLineTail = ""
                workingText = String(workingText[exitRange.upperBound...])
            } else if workingText.contains("\u{1B}[?1049h") || workingText.contains("\u{1B}[?47h") {
                inAlternateScreen = true
                outputLineTail = ""
                return nil
            }
            if inAlternateScreen || workingText.isEmpty { return nil }

            // Check embedded OSC 7 directly in raw stream as fallback
            if let osc7Path = Self.extractEmbeddedOSC7(from: workingText) {
                return applyDirectoryLocked(osc7Path)
            }

            let cleaned = Self.stripANSIEscapes(workingText)
            outputLineTail.append(cleaned)
            if outputLineTail.count > 512 {
                outputLineTail = String(outputLineTail.suffix(256))
            }

            // Look at the last line (typically the active shell prompt waiting for input)
            let lastLine = outputLineTail
                .components(separatedBy: CharacterSet(charactersIn: "\r\n"))
                .last ?? ""

            guard let promptPath = Self.extractPathFromPrompt(lastLine, homeDirectory: homeDir) else {
                return nil
            }

            // Only emit if it actually differs from currentDir
            if promptPath != currentDir {
                return applyDirectoryLocked(promptPath)
            }
            return nil
        }
    }

    private func updateDirectory(_ path: String) -> String? {
        lock.withLock {
            applyDirectoryLocked(path)
        }
    }

    private func applyDirectoryLocked(_ path: String) -> String? {
        let normalized = Self.normalizePath(path)
        guard normalized != currentDir else { return nil }
        previousDir = currentDir
        currentDir = normalized
        return normalized
    }

    private func parseCDCommandLocked(_ line: String) -> String? {
        // Handle compound commands like `cd /var/log && ls` -> take the last cd segment or simple single command
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return nil }

        // Only handle simple `cd` or `pushd` invocations cleanly
        let parts = trimmed.split(maxSplits: 1, omittingEmptySubsequences: true, whereSeparator: { $0 == " " || $0 == "\t" })
        guard let cmd = parts.first else { return nil }
        guard cmd == "cd" || cmd == "pushd" else { return nil }

        if parts.count == 1 {
            return homeDir
        }

        var arg = String(parts[1]).trimmingCharacters(in: .whitespaces)
        // Strip trailing chained command (`;`, `&&`, `||`)
        for sep in ["&&", "||", ";"] {
            if let range = arg.range(of: sep) {
                arg = String(arg[..<range.lowerBound]).trimmingCharacters(in: .whitespaces)
            }
        }
        // Strip surrounding quotes
        if arg.count >= 2 && ((arg.hasPrefix("\"") && arg.hasSuffix("\"")) || (arg.hasPrefix("'") && arg.hasSuffix("'"))) {
            arg = String(arg.dropFirst().dropLast())
        }
        // Ignore shell variables or command substitutions we cannot resolve locally
        if arg.contains("$") || arg.contains("`") || arg.contains("*") {
            return nil
        }
        if arg == "-" {
            return previousDir
        }
        if arg == "~" {
            return homeDir
        }
        if arg.hasPrefix("~/") {
            guard let home = homeDir else { return nil }
            let suffix = String(arg.dropFirst(2))
            return Self.normalizePath(SFTPClient.joinRemotePath(home, suffix))
        }
        if arg.hasPrefix("/") {
            return Self.normalizePath(arg)
        }
        guard let base = currentDir ?? homeDir else { return nil }
        return Self.normalizePath(SFTPClient.joinRemotePath(base, arg))
    }

    // MARK: - Static Parsing Utilities

    public static func parseOSC7Path(_ rawURI: String) -> String? {
        let trimmed = rawURI.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("/") {
            return normalizePath(trimmed)
        }
        if let url = URL(string: trimmed), url.scheme?.lowercased() == "file" {
            let path = url.path
            guard !path.isEmpty else { return nil }
            return normalizePath(path)
        }
        // Manual fallback for `file://host/path` with unescaped characters
        if trimmed.lowercased().hasPrefix("file://") {
            let afterScheme = trimmed.dropFirst(7)
            if let slashIdx = afterScheme.firstIndex(of: "/") {
                let rawPath = String(afterScheme[slashIdx...])
                let decoded = rawPath.removingPercentEncoding ?? rawPath
                return normalizePath(decoded)
            }
        }
        return nil
    }

    public static func extractEmbeddedOSC7(from text: String) -> String? {
        guard let startRange = text.range(of: "\u{1B}]7;") else { return nil }
        let rest = text[startRange.upperBound...]
        let endIdx: String.Index?
        if let bel = rest.firstIndex(of: "\u{07}") {
            endIdx = bel
        } else if let st = rest.range(of: "\u{1B}\\") {
            endIdx = st.lowerBound
        } else {
            endIdx = nil
        }
        guard let endIdx else { return nil }
        let uri = String(rest[..<endIdx])
        return parseOSC7Path(uri)
    }

    private static let promptRegex1 = try? NSRegularExpression(pattern: #"[A-Za-z0-9._-]+@[A-Za-z0-9._-]+:((?:/|~)[^\s\]$#%❯]*)[$#%❯]$"#)
    private static let promptRegex2 = try? NSRegularExpression(pattern: #"\[[A-Za-z0-9._-]+@[A-Za-z0-9._-]+\s+((?:/|~)[^\s\]]*)\][$#%]$"#)
    private static let oscEscapeRegex = try? NSRegularExpression(pattern: #"\x1B\][^\x07\x1B]*(?:\x07|\x1B\\)"#)
    private static let csiEscapeRegex = try? NSRegularExpression(pattern: #"\x1B\[[0-9;?]*[ -/]*[@-~]"#)

    /// Extracts path from common bash/zsh prompts like:
    /// - `root@prod-web-01:/var/log/nginx# `
    /// - `ubuntu@app:~/projects/demo$ `
    /// - `[root@centos /etc/nginx]# `
    public static func extractPathFromPrompt(_ line: String, homeDirectory: String?) -> String? {
        var endIdx = line.endIndex
        while endIdx > line.startIndex {
            let prev = line.index(before: endIdx)
            if line[prev].isWhitespace {
                endIdx = prev
            } else {
                break
            }
        }
        let trimmedRight = String(line[..<endIdx])
        guard trimmedRight.count >= 4, trimmedRight.count <= 240 else { return nil }

        // Must end with a standard shell prompt terminator (`$`, `#`, `%`, `❯`)
        guard let lastChar = trimmedRight.last, "$#%❯".contains(lastChar) else {
            return nil
        }

        // Pattern 1: user@host:/abs/path$ or user@host:~/rel$
        if let regex = Self.promptRegex1,
           let match = regex.firstMatch(in: trimmedRight, range: NSRange(trimmedRight.startIndex..., in: trimmedRight)),
           let pathRange = Range(match.range(at: 1), in: trimmedRight) {
            let raw = String(trimmedRight[pathRange])
            return resolveTilde(raw, homeDirectory: homeDirectory)
        }

        // Pattern 2: [user@host /abs/path]# or [user@host ~/path]$
        if let regex = Self.promptRegex2,
           let match = regex.firstMatch(in: trimmedRight, range: NSRange(trimmedRight.startIndex..., in: trimmedRight)),
           let pathRange = Range(match.range(at: 1), in: trimmedRight) {
            let raw = String(trimmedRight[pathRange])
            return resolveTilde(raw, homeDirectory: homeDirectory)
        }

        return nil
    }

    private static func resolveTilde(_ raw: String, homeDirectory: String?) -> String? {
        if raw == "~" {
            return homeDirectory.map(normalizePath)
        }
        if raw.hasPrefix("~/") {
            guard let home = homeDirectory else { return nil }
            return normalizePath(SFTPClient.joinRemotePath(home, String(raw.dropFirst(2))))
        }
        if raw.hasPrefix("/") {
            return normalizePath(raw)
        }
        return nil
    }

    public static func stripANSIEscapes(_ input: String) -> String {
        guard input.contains("\u{1B}") else { return input }
        var result = input
        if let oscRegex = Self.oscEscapeRegex {
            result = oscRegex.stringByReplacingMatches(in: result, range: NSRange(result.startIndex..., in: result), withTemplate: "")
        }
        if let csiRegex = Self.csiEscapeRegex {
            result = csiRegex.stringByReplacingMatches(in: result, range: NSRange(result.startIndex..., in: result), withTemplate: "")
        }
        return result
    }

    public static func normalizePath(_ path: String) -> String {
        if path.isEmpty { return "/" }
        let isAbsolute = path.hasPrefix("/")
        var stack: [String] = []
        for component in path.split(separator: "/") {
            switch component {
            case "", ".":
                continue
            case "..":
                if !stack.isEmpty {
                    stack.removeLast()
                }
            default:
                stack.append(String(component))
            }
        }
        if isAbsolute {
            return "/" + stack.joined(separator: "/")
        }
        return stack.isEmpty ? "." : stack.joined(separator: "/")
    }
}
