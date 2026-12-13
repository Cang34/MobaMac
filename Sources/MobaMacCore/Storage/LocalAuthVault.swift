import Foundation
import LocalAuthentication

public enum PasswordUnlockDuration: String, Codable, CaseIterable, Sendable, Identifiable {
    case untilAppQuit
    case onceOnly
    case minutes15
    case minutes30
    case hour1
    case hours4

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .untilAppQuit: return "始终允许（本次启动期间免输）"
        case .onceOnly: return "允许一次（仅本次连接有效）"
        case .minutes15: return "15 分钟内免输"
        case .minutes30: return "30 分钟内免输"
        case .hour1: return "1 小时内免输"
        case .hours4: return "4 小时内免输"
        }
    }

    public var timeInterval: TimeInterval? {
        switch self {
        case .untilAppQuit: return nil
        case .onceOnly: return 0
        case .minutes15: return 15 * 60
        case .minutes30: return 30 * 60
        case .hour1: return 60 * 60
        case .hours4: return 4 * 60 * 60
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
        if duration != .onceOnly && isCurrentlyUnlocked(now: checkTime) {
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
            switch duration {
            case .onceOnly:
                // Single-use approval: do not cache unlock state for subsequent connections
                unlockedForSession = false
                unlockedUntil = nil
            case .untilAppQuit:
                unlockedForSession = true
                unlockedUntil = nil
            default:
                if let seconds = duration.timeInterval {
                    let unlockStart = now ?? Date()
                    unlockedForSession = false
                    unlockedUntil = unlockStart.addingTimeInterval(seconds)
                }
            }
        }
        return passed
    }
}
