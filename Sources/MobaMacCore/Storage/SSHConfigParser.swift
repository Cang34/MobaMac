import Foundation
import Darwin

/// Parses OpenSSH `~/.ssh/config` (including nested `Include` directives) into read-only `SessionConfig` entries.
public struct SSHConfigParser: Sendable {
    public init() {}

    public func parseDefaultUserConfig() -> [SessionConfig] {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let configURL = home.appendingPathComponent(".ssh/config")
        return parse(fileURL: configURL)
    }

    public func parse(fileURL: URL) -> [SessionConfig] {
        var visited = Set<String>()
        var rawEntries: [RawHostBlock] = []
        let sshDir = fileURL.deletingLastPathComponent()
        parseFile(url: fileURL, sshDir: sshDir, visited: &visited, into: &rawEntries)

        var seenAliases = Set<String>()
        var results: [SessionConfig] = []

        for block in rawEntries {
            for pattern in block.patterns {
                // Skip wildcard patterns or negated patterns
                if pattern.contains("*") || pattern.contains("?") || pattern.hasPrefix("!") {
                    continue
                }
                guard !seenAliases.contains(pattern) else { continue }
                seenAliases.insert(pattern)

                let hostName = block.options["hostname"] ?? pattern
                let port = block.options["port"].flatMap(Int.init) ?? 22
                let user = block.options["user"] ?? ""
                let identityFile = block.options["identityfile"] ?? ""
                let forwardAgent = (block.options["forwardagent"]?.lowercased() == "yes")
                let compression = (block.options["compression"]?.lowercased() == "yes")
                let proxyJump = block.options["proxyjump"]
                let proxyCommand = block.options["proxycommand"]
                let serverAlive = block.options["serveraliveinterval"].flatMap(Int.init) ?? 30

                let authMethod: SSHAuthMethod = identityFile.isEmpty ? .sshAgent : .privateKey
                let jumpMode: JumpHostMode
                if let pj = proxyJump, !pj.isEmpty, pj.lowercased() != "none" {
                    jumpMode = .proxyJump(pj)
                } else {
                    jumpMode = .none
                }

                // Deterministic UUID derived from alias so favorites/recent/UI identity stays stable across reloads
                let stableID = Self.deterministicUUID(for: "ssh-config:\(pattern)")

                let session = SessionConfig(
                    id: stableID,
                    name: pattern,
                    folderId: nil,
                    protocolType: .ssh,
                    environmentTag: .none,
                    isFavorite: false,
                    sortOrder: results.count,
                    notes: "来自 \(block.sourcePath)",
                    ssh: SSHOptions(
                        host: hostName,
                        port: port,
                        username: user,
                        authMethod: authMethod,
                        privateKeyPath: identityFile,
                        jumpHost: jumpMode,
                        forwardAgent: forwardAgent,
                        legacyCryptoEnabled: false,
                        compression: compression,
                        serverAliveInterval: serverAlive,
                        sshConfigHostAlias: pattern,
                        proxyCommand: proxyCommand
                    ),
                    isReadOnlySSHConfig: true,
                    sshConfigSourceFile: block.sourcePath
                )
                results.append(session)
            }
        }
        return results
    }

    private struct RawHostBlock {
        var patterns: [String]
        var options: [String: String]
        var sourcePath: String
    }

    private func parseFile(
        url: URL,
        sshDir: URL,
        visited: inout Set<String>,
        into blocks: inout [RawHostBlock]
    ) {
        let standardized = url.standardizedFileURL.path
        guard !visited.contains(standardized) else { return }
        visited.insert(standardized)

        guard let content = try? String(contentsOf: url, encoding: .utf8) else {
            return
        }

        var currentIndex: Int? = nil

        for rawLine in content.components(separatedBy: .newlines) {
            let trimmed = stripComments(from: rawLine).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }

            guard let (keywordRaw, valueRaw) = splitKeywordAndValue(trimmed) else { continue }
            let keyword = keywordRaw.lowercased()

            if keyword == "include" {
                let patterns = tokenizeShellWords(valueRaw)
                for pat in patterns {
                    let expandedFiles = expandIncludePattern(pat, sshDir: sshDir)
                    for includedURL in expandedFiles {
                        parseFile(url: includedURL, sshDir: sshDir, visited: &visited, into: &blocks)
                    }
                }
                continue
            }

            if keyword == "host" {
                let patterns = tokenizeShellWords(valueRaw)
                guard !patterns.isEmpty else { continue }
                blocks.append(RawHostBlock(patterns: patterns, options: [:], sourcePath: standardized))
                currentIndex = blocks.count - 1
                continue
            }

            if keyword == "match" {
                // Stop applying subsequent options to the previous Host block
                currentIndex = nil
                continue
            }

            if let idx = currentIndex {
                // OpenSSH uses first-obtained value for each parameter
                if blocks[idx].options[keyword] == nil {
                    blocks[idx].options[keyword] = unquote(valueRaw)
                }
            }
        }
    }

    private func stripComments(from line: String) -> String {
        var inSingleQuote = false
        var inDoubleQuote = false
        var result = ""
        for ch in line {
            if ch == "'" && !inDoubleQuote {
                inSingleQuote.toggle()
            } else if ch == "\"" && !inSingleQuote {
                inDoubleQuote.toggle()
            } else if ch == "#" && !inSingleQuote && !inDoubleQuote {
                break
            }
            result.append(ch)
        }
        return result
    }

    private func splitKeywordAndValue(_ line: String) -> (String, String)? {
        // OpenSSH allows `Keyword Value` or `Keyword=Value`
        var idx = line.startIndex
        while idx < line.endIndex {
            let ch = line[idx]
            if ch == " " || ch == "\t" || ch == "=" {
                break
            }
            idx = line.index(after: idx)
        }
        let keyword = String(line[..<idx])
        guard !keyword.isEmpty, idx < line.endIndex else { return nil }

        var valIdx = idx
        while valIdx < line.endIndex && (line[valIdx] == " " || line[valIdx] == "\t" || line[valIdx] == "=") {
            valIdx = line.index(after: valIdx)
        }
        let value = String(line[valIdx...]).trimmingCharacters(in: .whitespaces)
        guard !value.isEmpty else { return nil }
        return (keyword, value)
    }

    private func tokenizeShellWords(_ str: String) -> [String] {
        var tokens: [String] = []
        var current = ""
        var inDouble = false
        var inSingle = false

        for ch in str {
            if ch == "\"" && !inSingle {
                inDouble.toggle()
            } else if ch == "'" && !inDouble {
                inSingle.toggle()
            } else if (ch == " " || ch == "\t") && !inDouble && !inSingle {
                if !current.isEmpty {
                    tokens.append(current)
                    current = ""
                }
            } else {
                current.append(ch)
            }
        }
        if !current.isEmpty {
            tokens.append(current)
        }
        return tokens
    }

    private func unquote(_ s: String) -> String {
        let trimmed = s.trimmingCharacters(in: .whitespaces)
        if trimmed.count >= 2 &&
            ((trimmed.hasPrefix("\"") && trimmed.hasSuffix("\"")) ||
             (trimmed.hasPrefix("'") && trimmed.hasSuffix("'"))) {
            return String(trimmed.dropFirst().dropLast())
        }
        return trimmed
    }

    private func expandIncludePattern(_ pattern: String, sshDir: URL) -> [URL] {
        let expandedPath: String
        if pattern.hasPrefix("~") {
            expandedPath = NSString(string: pattern).expandingTildeInPath
        } else if pattern.hasPrefix("/") {
            expandedPath = pattern
        } else {
            expandedPath = sshDir.appendingPathComponent(pattern).path
        }

        var gt = glob_t()
        defer { globfree(&gt) }

        let flags = GLOB_TILDE | GLOB_BRACE
        guard glob(expandedPath, flags, nil, &gt) == 0 else {
            return []
        }

        var urls: [URL] = []
        let count = Int(gt.gl_matchc)
        if let paths = gt.gl_pathv {
            for i in 0..<count {
                if let cstr = paths[i] {
                    let p = String(cString: cstr)
                    var isDir: ObjCBool = false
                    if FileManager.default.fileExists(atPath: p, isDirectory: &isDir), !isDir.boolValue {
                        urls.append(URL(fileURLWithPath: p))
                    }
                }
            }
        }
        return urls.sorted { $0.path < $1.path }
    }

    public static func deterministicUUID(for input: String) -> UUID {
        // Simple FNV-1a 128-bit style deterministic hash into a valid v5-like UUID
        var h1: UInt64 = 0xcbf29ce484222325
        var h2: UInt64 = 0x84222325cbf29ce4
        for byte in input.utf8 {
            h1 ^= UInt64(byte)
            h1 = h1 &* 0x100000001b3
            h2 ^= UInt64(byte) &+ 0x9e3779b9
            h2 = h2 &* 0x100000001b3
        }
        var bytes: [UInt8] = Array(repeating: 0, count: 16)
        for i in 0..<8 {
            bytes[i] = UInt8((h1 >> (i * 8)) & 0xFF)
            bytes[i + 8] = UInt8((h2 >> (i * 8)) & 0xFF)
        }
        bytes[6] = (bytes[6] & 0x0F) | 0x50
        bytes[8] = (bytes[8] & 0x3F) | 0x80
        return UUID(uuid: (
            bytes[0], bytes[1], bytes[2], bytes[3],
            bytes[4], bytes[5], bytes[6], bytes[7],
            bytes[8], bytes[9], bytes[10], bytes[11],
            bytes[12], bytes[13], bytes[14], bytes[15]
        ))
    }
}

/// Watches `~/.ssh` directory for changes to `~/.ssh/config` and notifies caller.
public final class SSHConfigWatcher: @unchecked Sendable {
    private var fileDescriptor: CInt = -1
    private var source: DispatchSourceFileSystemObject?
    private let queue = DispatchQueue(label: "com.mobamac.sshconfig.watcher")
    private let onChange: @Sendable () -> Void

    public init(directoryURL: URL? = nil, onChange: @escaping @Sendable () -> Void) {
        self.onChange = onChange
        let dir = directoryURL ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".ssh")
        startWatching(directory: dir)
    }

    private func startWatching(directory: URL) {
        let fd = open(directory.path, O_EVTONLY)
        guard fd >= 0 else { return }
        self.fileDescriptor = fd

        let src = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fd,
            eventMask: [.write, .rename, .delete, .extend, .attrib],
            queue: queue
        )
        src.setEventHandler { [weak self] in
            self?.onChange()
        }
        src.setCancelHandler {
            close(fd)
        }
        src.resume()
        self.source = src
    }

    deinit {
        source?.cancel()
    }
}
