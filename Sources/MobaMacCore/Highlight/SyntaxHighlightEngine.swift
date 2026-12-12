import Foundation

public enum HighlightRuleCategory: String, Codable, CaseIterable, Sendable, Identifiable {
    case generalOps
    case networkLogs
    case custom

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .generalOps: return "通用运维"
        case .networkLogs: return "网络与日志"
        case .custom: return "自定义规则"
        }
    }
}

public struct SyntaxHighlightRule: Codable, Identifiable, Equatable, Hashable, Sendable {
    public var id: UUID
    public var name: String
    public var pattern: String
    public var colorHex: String
    public var isBold: Bool
    public var isUnderline: Bool
    public var caseInsensitive: Bool
    public var category: HighlightRuleCategory
    public var isEnabled: Bool

    public init(
        id: UUID = UUID(),
        name: String,
        pattern: String,
        colorHex: String,
        isBold: Bool = false,
        isUnderline: Bool = false,
        caseInsensitive: Bool = false,
        category: HighlightRuleCategory = .custom,
        isEnabled: Bool = true
    ) {
        self.id = id
        self.name = name
        self.pattern = pattern
        self.colorHex = colorHex
        self.isBold = isBold
        self.isUnderline = isUnderline
        self.caseInsensitive = caseInsensitive
        self.category = category
        self.isEnabled = isEnabled
    }

    public static let builtInPresets: [SyntaxHighlightRule] = [
        // General Ops
        SyntaxHighlightRule(
            id: UUID(uuidString: "11111111-1111-4111-8111-000000000001")!,
            name: "严重错误 (ERROR / FATAL / FAIL)",
            pattern: #"\b(?:ERROR|FATAL|CRITICAL|PANIC|FAIL(?:ED|URE)?|EXCEPTION|DENIED|REFUSED|CRASH(?:ED)?)\b"#,
            colorHex: "#FF5C5C",
            isBold: true,
            caseInsensitive: true,
            category: .generalOps
        ),
        SyntaxHighlightRule(
            id: UUID(uuidString: "11111111-1111-4111-8111-000000000002")!,
            name: "警告 (WARN / TIMEOUT)",
            pattern: #"\b(?:WARN(?:ING)?|TIMEOUT|DEPRECATED|RETRY(?:ING)?|ALERT)\b"#,
            colorHex: "#FFB84D",
            isBold: true,
            caseInsensitive: true,
            category: .generalOps
        ),
        SyntaxHighlightRule(
            id: UUID(uuidString: "11111111-1111-4111-8111-000000000003")!,
            name: "成功与运行中 (OK / SUCCESS / UP)",
            pattern: #"\b(?:OK|SUCCESS(?:FUL)?|ACTIVE|RUNNING|HEALTHY|CONNECTED|ESTABLISHED|PASSED|UP)\b"#,
            colorHex: "#4ADE80",
            isBold: true,
            caseInsensitive: false,
            category: .generalOps
        ),
        SyntaxHighlightRule(
            id: UUID(uuidString: "11111111-1111-4111-8111-000000000004")!,
            name: "IPv4 地址",
            pattern: #"\b(?:(?:25[0-5]|2[0-4]\d|1\d\d|[1-9]?\d)\.){3}(?:25[0-5]|2[0-4]\d|1\d\d|[1-9]?\d)(?:/\d{1,2})?\b"#,
            colorHex: "#56D4DD",
            isBold: false,
            category: .generalOps
        ),
        SyntaxHighlightRule(
            id: UUID(uuidString: "11111111-1111-4111-8111-000000000005")!,
            name: "URL 链接",
            pattern: #"https?://[^\s"'<>]+"#,
            colorHex: "#60A5FA",
            isUnderline: true,
            category: .generalOps
        ),
        SyntaxHighlightRule(
            id: UUID(uuidString: "11111111-1111-4111-8111-000000000006")!,
            name: "ISO 时间戳",
            pattern: #"\b\d{4}-\d{2}-\d{2}[T ]\d{2}:\d{2}:\d{2}(?:\.\d+)?(?:Z|[+-]\d{2}:?\d{2})?\b"#,
            colorHex: "#A78BFA",
            category: .generalOps
        ),
        // Network & Logs
        SyntaxHighlightRule(
            id: UUID(uuidString: "11111111-1111-4111-8111-000000000007")!,
            name: "MAC 地址",
            pattern: #"\b(?:[0-9A-Fa-f]{2}[:-]){5}[0-9A-Fa-f]{2}\b"#,
            colorHex: "#F472B6",
            category: .networkLogs
        ),
        SyntaxHighlightRule(
            id: UUID(uuidString: "11111111-1111-4111-8111-000000000008")!,
            name: "网卡与交换机端口",
            pattern: #"\b(?:eth\d+|ens\d+\w*|enp\d+s\d+\w*|wlan\d+|bond\d+|br-\w+|docker\d+|lo|vlan\d+|(?:Gigabit|TenGigabit|Fast)Ethernet[\d/]+|GE[\d/]+)\b"#,
            colorHex: "#38BDF8",
            category: .networkLogs
        ),
        SyntaxHighlightRule(
            id: UUID(uuidString: "11111111-1111-4111-8111-000000000009")!,
            name: "HTTP 5xx / 4xx 错误码",
            pattern: #"(?<=\s)(?:50[0-9]|5[1-9]\d|40[0-9]|4[1-9]\d)(?=\s|$)"#,
            colorHex: "#FB7185",
            isBold: true,
            category: .networkLogs
        )
    ]
}

/// Non-intrusive ANSI stream highlighter for non-fullscreen terminal output.
/// Automatically skips alternate-screen apps (`vim`, `less`, `top`, `htop`) and preserves existing ANSI colors.
public final class SyntaxHighlightEngine: @unchecked Sendable {
    private struct CompiledRule {
        let regex: NSRegularExpression
        let ansiPrefix: String
    }

    private let lock = NSLock()
    private var compiledRules: [CompiledRule] = []
    private var enabled: Bool = true
    private var inAlternateScreen: Bool = false
    private var hasActiveColorAttribute: Bool = false

    public init(rules: [SyntaxHighlightRule] = SyntaxHighlightRule.builtInPresets, enabled: Bool = true) {
        self.enabled = enabled
        updateRules(rules)
    }

    public func setEnabled(_ isEnabled: Bool) {
        lock.withLock { enabled = isEnabled }
    }

    public func resetState() {
        lock.withLock {
            inAlternateScreen = false
            hasActiveColorAttribute = false
        }
    }

    public var isInAlternateScreen: Bool {
        lock.withLock { inAlternateScreen }
    }

    public func updateRules(_ rules: [SyntaxHighlightRule]) {
        let compiled: [CompiledRule] = rules.compactMap { rule in
            guard rule.isEnabled, !rule.pattern.isEmpty else { return nil }
            var options: NSRegularExpression.Options = []
            if rule.caseInsensitive {
                options.insert(.caseInsensitive)
            }
            guard let regex = try? NSRegularExpression(pattern: rule.pattern, options: options) else {
                return nil
            }
            let prefix = Self.buildANSIPrefix(colorHex: rule.colorHex, bold: rule.isBold, underline: rule.isUnderline)
            return CompiledRule(regex: regex, ansiPrefix: prefix)
        }
        lock.withLock {
            self.compiledRules = compiled
        }
    }

    /// Processes a chunk of PTY output bytes. Returns either the original bytes (fast-path)
    /// or ANSI-highlighted UTF-8 bytes without clobbering existing ANSI escape sequences.
    public func process(_ bytes: ArraySlice<UInt8>) -> [UInt8] {
        guard !bytes.isEmpty else { return [] }

        let snapshot = lock.withLock { (enabled, compiledRules, inAlternateScreen) }
        guard snapshot.0, !snapshot.1.isEmpty else {
            if let text = String(bytes: bytes, encoding: .utf8) {
                trackAltScreenOnly(in: text)
            }
            return Array(bytes)
        }

        // Fast-path: skip regex highlighting on massive raw bursts (> 12 KB, e.g. QR codes / binary dumps / huge cat)
        // while still tracking alternate-screen transitions so the UI never stutters.
        if bytes.count > 12_288 {
            if let text = String(bytes: bytes, encoding: .utf8) {
                trackAltScreenOnly(in: text)
            }
            return Array(bytes)
        }

        // Only process valid UTF-8 text chunks; pass binary/incomplete UTF-8 through untouched
        guard let text = String(bytes: bytes, encoding: .utf8) else {
            return Array(bytes)
        }

        return lock.withLock {
            let output = processTextLocked(text, rules: compiledRules)
            return Array(output.utf8)
        }
    }

    private func trackAltScreenOnly(in text: String) {
        lock.withLock {
            if text.contains("\u{1B}[?1049h") || text.contains("\u{1B}[?47h") || text.contains("\u{1B}[?1047h") {
                inAlternateScreen = true
            }
            if text.contains("\u{1B}[?1049l") || text.contains("\u{1B}[?47l") || text.contains("\u{1B}[?1047l") {
                inAlternateScreen = false
                hasActiveColorAttribute = false
            }
        }
    }

    private func processTextLocked(_ text: String, rules: [CompiledRule]) -> String {
        // Tokenize into ANSI escape sequences vs plain text runs so we NEVER break escape codes
        // or overwrite segments that the remote app already colored.
        var result = ""
        result.reserveCapacity(text.count + 64)

        var idx = text.startIndex
        let end = text.endIndex
        var plainStart = idx

        func flushPlain(_ sliceEnd: String.Index) {
            guard plainStart < sliceEnd else { return }
            let segment = String(text[plainStart..<sliceEnd])
            if inAlternateScreen || hasActiveColorAttribute {
                result.append(segment)
            } else {
                result.append(highlightPlainSegment(segment, rules: rules))
            }
        }

        while idx < end {
            if text[idx] == "\u{1B}" {
                flushPlain(idx)
                let escEnd = scanEscapeSequence(in: text, from: idx)
                let escSeq = String(text[idx..<escEnd])
                updateTerminalStateLocked(escapeSequence: escSeq)
                result.append(escSeq)
                idx = escEnd
                plainStart = idx
            } else {
                idx = text.index(after: idx)
            }
        }
        flushPlain(end)
        return result
    }

    private func scanEscapeSequence(in text: String, from start: String.Index) -> String.Index {
        let next = text.index(after: start)
        guard next < text.endIndex else { return text.endIndex }
        let ch = text[next]

        if ch == "[" {
            // CSI: ESC [ params intermediate final (0x40..0x7E)
            var i = text.index(after: next)
            while i < text.endIndex {
                let scalar = text[i].unicodeScalars.first?.value ?? 0
                i = text.index(after: i)
                if scalar >= 0x40 && scalar <= 0x7E {
                    return i
                }
            }
            return text.endIndex
        } else if ch == "]" {
            // OSC: ESC ] ... (BEL or ESC \)
            var i = text.index(after: next)
            while i < text.endIndex {
                if text[i] == "\u{07}" {
                    return text.index(after: i)
                }
                if text[i] == "\u{1B}" {
                    let afterEsc = text.index(after: i)
                    if afterEsc < text.endIndex && text[afterEsc] == "\\" {
                        return text.index(after: afterEsc)
                    }
                }
                i = text.index(after: i)
            }
            return text.endIndex
        } else {
            // 2-byte escape sequence
            return text.index(after: next)
        }
    }

    private func updateTerminalStateLocked(escapeSequence seq: String) {
        if seq == "\u{1B}[?1049h" || seq == "\u{1B}[?47h" || seq == "\u{1B}[?1047h" {
            inAlternateScreen = true
            return
        }
        if seq == "\u{1B}[?1049l" || seq == "\u{1B}[?47l" || seq == "\u{1B}[?1047l" {
            inAlternateScreen = false
            hasActiveColorAttribute = false
            return
        }
        // Track SGR color codes (`\e[...m`)
        guard seq.hasPrefix("\u{1B}["), seq.hasSuffix("m") else { return }
        let body = seq.dropFirst(2).dropLast(1)
        if body.isEmpty || body == "0" || body == "00" || body == "39" {
            hasActiveColorAttribute = false
            return
        }
        let codes = body.split(separator: ";").compactMap { Int($0) }
        if codes.isEmpty {
            hasActiveColorAttribute = false
            return
        }
        for code in codes {
            if code == 0 || code == 39 {
                hasActiveColorAttribute = false
            } else if (30...38).contains(code) || (90...97).contains(code) || (40...48).contains(code) || (100...107).contains(code) {
                hasActiveColorAttribute = true
            }
        }
    }

    private func highlightPlainSegment(_ segment: String, rules: [CompiledRule]) -> String {
        // Fast-path: skip tiny chunks or segments without any ASCII alphanumeric chars
        // (e.g. ANSI QR codes made of spaces/block glyphs `▀▄█`, borders, whitespace padding)
        if segment.count < 2 { return segment }
        var hasAlnum = false
        for byte in segment.utf8 {
            if (byte >= 48 && byte <= 57) || (byte >= 65 && byte <= 90) || (byte >= 97 && byte <= 122) {
                hasAlnum = true
                break
            }
        }
        guard hasAlnum else { return segment }

        let nsText = segment as NSString
        let fullRange = NSRange(location: 0, length: nsText.length)

        // Collect non-overlapping matches (earlier rules have higher priority)
        struct MatchSpan {
            let range: NSRange
            let prefix: String
        }
        var accepted: [MatchSpan] = []

        for rule in rules {
            let matches = rule.regex.matches(in: segment, options: [], range: fullRange)
            for match in matches where match.range.length > 0 {
                let candidate = match.range
                let overlaps = accepted.contains { existing in
                    NSIntersectionRange(existing.range, candidate).length > 0
                }
                if !overlaps {
                    accepted.append(MatchSpan(range: candidate, prefix: rule.ansiPrefix))
                }
            }
        }

        guard !accepted.isEmpty else { return segment }
        accepted.sort { $0.range.location < $1.range.location }

        var output = ""
        output.reserveCapacity(segment.count + accepted.count * 24)
        var cursor = 0

        for span in accepted {
            if span.range.location > cursor {
                output.append(nsText.substring(with: NSRange(location: cursor, length: span.range.location - cursor)))
            }
            let matchedStr = nsText.substring(with: span.range)
            output.append(span.prefix)
            output.append(matchedStr)
            output.append("\u{1B}[0m")
            cursor = span.range.location + span.range.length
        }

        if cursor < nsText.length {
            output.append(nsText.substring(with: NSRange(location: cursor, length: nsText.length - cursor)))
        }
        return output
    }

    private static func buildANSIPrefix(colorHex: String, bold: Bool, underline: Bool) -> String {
        let cleaned = colorHex.trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
        var val: UInt64 = 0
        Scanner(string: cleaned).scanHexInt64(&val)
        let r = (val >> 16) & 0xFF
        let g = (val >> 8) & 0xFF
        let b = val & 0xFF

        var parts: [String] = []
        if bold { parts.append("1") }
        if underline { parts.append("4") }
        parts.append("38;2;\(r);\(g);\(b)")
        return "\u{1B}[\(parts.joined(separator: ";"))m"
    }
}
