import Foundation

public enum SecretRedactor {
    /// Scrubs private keys, API keys, Bearer tokens, and inline passwords before sending excerpts to any AI service.
    public static func redact(_ text: String) -> String {
        var output = text
        let patterns: [(String, String)] = [
            (#"-----BEGIN [A-Z0-9 ]+PRIVATE KEY-----[\s\S]*?-----END [A-Z0-9 ]+PRIVATE KEY-----"#, "[REDACTED_PRIVATE_KEY]"),
            (#"(?i)(Bearer\s+)[A-Za-z0-9._\-+/=]{12,}"#, "$1[REDACTED_TOKEN]"),
            (#"\bsk-[A-Za-z0-9_\-]{16,}\b"#, "[REDACTED_API_KEY]"),
            (#"\bAKIA[0-9A-Z]{16}\b"#, "[REDACTED_AWS_KEY]"),
            (#"(?i)((?:password|passwd|pwd|secret|api_key|apikey|token)\s*[:=]\s*["']?)[^\s"'&,;]+"#, "$1[REDACTED]"),
            (#"(https?://[^:\s/@]+:)[^@\s/]+(@)"#, "$1[REDACTED]$2")
        ]
        for (pattern, template) in patterns {
            if let regex = try? NSRegularExpression(pattern: pattern, options: []) {
                output = regex.stringByReplacingMatches(
                    in: output,
                    range: NSRange(output.startIndex..., in: output),
                    withTemplate: template
                )
            }
        }
        return output
    }
}

public struct AICommandProposal: Equatable, Sendable {
    public let command: String
    public let explanation: String
    public let warning: String?

    public init(command: String, explanation: String, warning: String? = nil) {
        self.command = command
        self.explanation = explanation
        self.warning = warning
    }
}

public struct AIDiagnosisResult: Equatable, Sendable {
    public let summary: String
    public let suggestedCommand: String?
    public let steps: [String]

    public init(summary: String, suggestedCommand: String? = nil, steps: [String] = []) {
        self.summary = summary
        self.suggestedCommand = suggestedCommand
        self.steps = steps
    }
}

public enum AIAssistantError: LocalizedError, Sendable {
    case disabled
    case invalidEndpoint(String)
    case httpError(Int, String)
    case emptyResponse

    public var errorDescription: String? {
        switch self {
        case .disabled:
            return "AI 助手尚未启用，请先在「偏好设置 → 智能与 AI」中开启并配置接口"
        case .invalidEndpoint(let url):
            return "无效的 API 地址：\(url)"
        case .httpError(let code, let detail):
            return "AI 服务返回错误 (\(code))：\(detail)"
        case .emptyResponse:
            return "AI 服务未返回有效内容"
        }
    }
}

/// Optional OpenAI-compatible & local Ollama client (strictly opt-in, disabled by default).
public struct AIAssistantService: Sendable {
    public init() {}

    public func generateCommand(
        request naturalLanguage: String,
        osHint: String = "Linux",
        cwdHint: String = "",
        settings: AppSettings,
        apiKey: String?
    ) async throws -> AICommandProposal {
        guard settings.aiEnabled else { throw AIAssistantError.disabled }

        let systemPrompt = """
        你是一位资深 Linux / macOS 运维与网络工程师。用户会用自然语言描述需求，请你返回最安全、准确的一条 Shell 命令，并严格按如下 JSON 格式输出（不要附加 Markdown 代码块）：
        {"command": "...", "explanation": "简明中文解释各参数含义", "warning": "若有破坏性风险请提示，无风险则为 null"}
        目标环境：\(osHint)，当前目录：\(cwdHint.isEmpty ? "未知" : cwdHint)
        """

        let content = try await sendChatCompletion(
            systemPrompt: systemPrompt,
            userPrompt: SecretRedactor.redact(naturalLanguage),
            settings: settings,
            apiKey: apiKey
        )

        if let parsed = Self.parseJSONDict(content),
           let cmd = parsed["command"] as? String, !cmd.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let exp = (parsed["explanation"] as? String) ?? "由 AI 生成的运维命令"
            let warn = parsed["warning"] as? String
            return AICommandProposal(
                command: cmd.trimmingCharacters(in: .whitespacesAndNewlines),
                explanation: exp,
                warning: (warn?.isEmpty == false) ? warn : nil
            )
        }

        // Graceful fallback if model returned plain text / code block
        let cleaned = Self.extractCodeOrFirstLine(content)
        return AICommandProposal(command: cleaned, explanation: content)
    }

    public func diagnoseError(
        logExcerpt: String,
        lastCommand: String?,
        settings: AppSettings,
        apiKey: String?
    ) async throws -> AIDiagnosisResult {
        guard settings.aiEnabled else { throw AIAssistantError.disabled }

        let sanitizedLog = SecretRedactor.redact(logExcerpt)
        let sanitizedCmd = lastCommand.map(SecretRedactor.redact) ?? "未知"

        let systemPrompt = """
        你是一位资深运维排障专家。请分析以下终端报错日志，严格按 JSON 返回（不要附加 Markdown 代码块）：
        {"summary": "一句话根因总结", "steps": ["排查或修复步骤1", "步骤2"], "suggested_command": "可直接填入终端执行的修复命令或 null"}
        """
        let userPrompt = "执行的命令：\(sanitizedCmd)\n\n报错日志：\n\(sanitizedLog)"

        let content = try await sendChatCompletion(
            systemPrompt: systemPrompt,
            userPrompt: userPrompt,
            settings: settings,
            apiKey: apiKey
        )

        if let parsed = Self.parseJSONDict(content) {
            let summary = (parsed["summary"] as? String) ?? content
            let steps = (parsed["steps"] as? [String]) ?? []
            let suggested = parsed["suggested_command"] as? String
            return AIDiagnosisResult(
                summary: summary,
                suggestedCommand: (suggested?.isEmpty == false) ? suggested : nil,
                steps: steps
            )
        }

        return AIDiagnosisResult(summary: content, suggestedCommand: nil, steps: [])
    }

    private func sendChatCompletion(
        systemPrompt: String,
        userPrompt: String,
        settings: AppSettings,
        apiKey: String?
    ) async throws -> String {
        var base = settings.aiBaseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        while base.hasSuffix("/") { base.removeLast() }
        let endpointStr = base.hasSuffix("/chat/completions") ? base : "\(base)/chat/completions"
        guard let url = URL(string: endpointStr) else {
            throw AIAssistantError.invalidEndpoint(endpointStr)
        }

        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = 45
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if let apiKey, !apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            req.setValue("Bearer \(apiKey.trimmingCharacters(in: .whitespacesAndNewlines))", forHTTPHeaderField: "Authorization")
        }

        let body: [String: Any] = [
            "model": settings.aiModel,
            "temperature": 0.2,
            "messages": [
                ["role": "system", "content": systemPrompt],
                ["role": "user", "content": userPrompt]
            ]
        ]
        req.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (data, response) = try await URLSession.shared.data(for: req)
        if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            let errText = String(data: data, encoding: .utf8) ?? "HTTP \(http.statusCode)"
            throw AIAssistantError.httpError(http.statusCode, String(errText.prefix(240)))
        }

        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let choices = json["choices"] as? [[String: Any]],
              let message = choices.first?["message"] as? [String: Any],
              let content = message["content"] as? String,
              !content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw AIAssistantError.emptyResponse
        }
        return content.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func parseJSONDict(_ text: String) -> [String: Any]? {
        var cleaned = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if cleaned.hasPrefix("```") {
            let lines = cleaned.components(separatedBy: .newlines)
            if lines.count >= 3 {
                cleaned = lines.dropFirst().dropLast().joined(separator: "\n")
            }
        }
        if let start = cleaned.firstIndex(of: "{"), let end = cleaned.lastIndex(of: "}") {
            let jsonSlice = String(cleaned[start...end])
            if let data = jsonSlice.data(using: .utf8),
               let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                return dict
            }
        }
        return nil
    }

    private static func extractCodeOrFirstLine(_ text: String) -> String {
        if let range = text.range(of: #"```(?:bash|sh|zsh)?\n([\s\S]*?)```"#, options: .regularExpression) {
            let block = String(text[range])
            let lines = block.components(separatedBy: .newlines).dropFirst().dropLast()
            return lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return text.components(separatedBy: .newlines).first?.trimmingCharacters(in: .whitespacesAndNewlines) ?? text
    }
}
