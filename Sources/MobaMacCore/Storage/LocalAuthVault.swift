import Foundation
import LocalAuthentication

public enum PasswordUnlockDuration: String, Codable, CaseIterable, Sendable, Identifiable {
    case minutes15
    case minutes30
    case hour1
    case hours4
    case untilAppQuit

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .minutes15: return "15 分钟"
        case .minutes30: return "30 分钟"
        case .hour1: return "1 小时"
        case .hours4: return "4 小时"
        case .untilAppQuit: return "本次启动期间有效"
        }
    }

    public var timeInterval: TimeInterval? {
        switch self {
        case .minutes15: return 15 * 60
        case .minutes30: return 30 * 60
        case .hour1: return 60 * 60
        case .hours4: return 4 * 60 * 60
        case .untilAppQuit: return nil
        }
    }
}

public protocol LocalAuthEvaluating: Sendable {
    func authenticateUser(reason: String) async -> Bool
}

public struct SystemLocalAuthEvaluator: LocalAuthEvaluating {
    public init() {}

    public func authenticateUser(reason: String) async -> Bool {
        let context = LAContext()
        context.localizedFallbackTitle = "使用本机密码"
        var error: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error) else {
            // If system has no passcode/Touch ID configured at all, allow cleanly
            return true
        }
        return await withCheckedContinuation { continuation in
            context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason) { success, _ in
                continuation.resume(returning: success)
            }
        }
    }
}

/// Manages local macOS authentication (Touch ID / Mac login password) unlock window
/// for saved Keychain SSH passwords, coalescing concurrent unlock requests into one prompt.
public actor LocalAuthVault {
    private let evaluator: LocalAuthEvaluating
    private var unlockedUntil: Date?
    private var unlockedForSession: Bool = false
    private var inFlightTask: Task<Bool, Never>?

    public init(evaluator: LocalAuthEvaluating = SystemLocalAuthEvaluator()) {
        self.evaluator = evaluator
    }

    public func isCurrentlyUnlocked(now: Date = Date()) -> Bool {
        if unlockedForSession { return true }
        if let until = unlockedUntil, now < until {
            return true
        }
        return false
    }

    public func remainingUnlockSeconds(now: Date = Date()) -> TimeInterval? {
        if unlockedForSession { return nil }
        guard let until = unlockedUntil, until > now else { return 0 }
        return until.timeIntervalSince(now)
    }

    public func lockNow() {
        unlockedForSession = false
        unlockedUntil = nil
    }

    /// Ensures the local Mac user has verified their identity within the configured duration.
    /// Concurrent callers share the same authentication prompt.
    public func ensureUnlocked(
        duration: PasswordUnlockDuration,
        reason: String = "验证本机密码或触控 ID 以解锁已保存的 SSH 登录凭据",
        now: Date? = nil
    ) async -> Bool {
        let checkTime = now ?? Date()
        if isCurrentlyUnlocked(now: checkTime) {
            return true
        }

        if let existing = inFlightTask {
            return await existing.value
        }

        let eval = evaluator
        let task = Task<Bool, Never> {
            await eval.authenticateUser(reason: reason)
        }
        inFlightTask = task
        let passed = await task.value
        inFlightTask = nil

        if passed {
            let unlockStart = now ?? Date()
            if let seconds = duration.timeInterval {
                unlockedForSession = false
                unlockedUntil = unlockStart.addingTimeInterval(seconds)
            } else {
                unlockedForSession = true
                unlockedUntil = nil
            }
        }
        return passed
    }
}
