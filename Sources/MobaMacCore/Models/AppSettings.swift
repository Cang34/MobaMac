import Foundation

public enum AppearanceMode: String, Codable, CaseIterable, Sendable, Identifiable {
    case system
    case light
    case dark

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .system: return "跟随系统"
        case .light: return "浅色"
        case .dark: return "深色"
        }
    }
}

public enum SidebarViewMode: String, Codable, CaseIterable, Sendable, Identifiable {
    case sessions
    case sftp
    case split

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .sessions: return "会话"
        case .sftp: return "SFTP"
        case .split: return "分栏"
        }
    }
}

public enum RightDrawerTab: String, Codable, CaseIterable, Sendable, Identifiable {
    case snippets
    case macros
    case tunnels
    case ai

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .snippets: return "快捷命令"
        case .macros: return "宏"
        case .tunnels: return "隧道"
        case .ai: return "AI"
        }
    }

    public var systemImage: String {
        switch self {
        case .snippets: return "text.badge.star"
        case .macros: return "record.circle"
        case .tunnels: return "arrow.left.arrow.right.circle"
        case .ai: return "sparkles"
        }
    }
}

public enum ExternalEditorPreset: String, Codable, CaseIterable, Sendable, Identifiable {
    case builtIn
    case vscode
    case cursor
    case zed
    case textEdit
    case sublime
    case custom

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .builtIn: return "内置轻量编辑器"
        case .vscode: return "Visual Studio Code"
        case .cursor: return "Cursor"
        case .zed: return "Zed"
        case .textEdit: return "TextEdit（文本编辑）"
        case .sublime: return "Sublime Text"
        case .custom: return "自定义应用..."
        }
    }

    public var appBundleIdentifier: String? {
        switch self {
        case .builtIn: return nil
        case .vscode: return "com.microsoft.VSCode"
        case .cursor: return "com.todesktop.230313mzl4w4u92"
        case .zed: return "dev.zed.Zed"
        case .textEdit: return "com.apple.TextEdit"
        case .sublime: return "com.sublimetext.4"
        case .custom: return nil
        }
    }

    public var defaultAppName: String? {
        switch self {
        case .builtIn: return nil
        case .vscode: return "Visual Studio Code"
        case .cursor: return "Cursor"
        case .zed: return "Zed"
        case .textEdit: return "TextEdit"
        case .sublime: return "Sublime Text"
        case .custom: return nil
        }
    }
}

public struct RGBColor: Codable, Equatable, Hashable, Sendable {
    public let r: UInt8
    public let g: UInt8
    public let b: UInt8

    public init(_ r: UInt8, _ g: UInt8, _ b: UInt8) {
        self.r = r
        self.g = g
        self.b = b
    }

    public init(hex: UInt32) {
        self.r = UInt8((hex >> 16) & 0xFF)
        self.g = UInt8((hex >> 8) & 0xFF)
        self.b = UInt8(hex & 0xFF)
    }

    public var r16: UInt16 { UInt16(r) * 257 }
    public var g16: UInt16 { UInt16(g) * 257 }
    public var b16: UInt16 { UInt16(b) * 257 }
}

public struct TerminalColorPalette: Equatable, Sendable {
    public let background: RGBColor
    public let foreground: RGBColor
    public let cursor: RGBColor
    public let selection: RGBColor
    public let ansi: [RGBColor]
    public let isLight: Bool

    public init(
        background: RGBColor,
        foreground: RGBColor,
        cursor: RGBColor,
        selection: RGBColor,
        ansi: [RGBColor],
        isLight: Bool
    ) {
        self.background = background
        self.foreground = foreground
        self.cursor = cursor
        self.selection = selection
        self.ansi = ansi
        self.isLight = isLight
    }
}

public enum TerminalThemeID: String, Codable, CaseIterable, Sendable, Identifiable {
    case modernDark
    case modernLight
    case dracula
    case oneDark
    case solarizedDark
    case solarizedLight
    case nord

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .modernDark: return "Modern Dark"
        case .modernLight: return "Modern Light"
        case .dracula: return "Dracula"
        case .oneDark: return "One Dark"
        case .solarizedDark: return "Solarized Dark"
        case .solarizedLight: return "Solarized Light"
        case .nord: return "Nord"
        }
    }

    public var palette: TerminalColorPalette {
        switch self {
        case .modernDark:
            return TerminalColorPalette(
                background: RGBColor(hex: 0x16181D),
                foreground: RGBColor(hex: 0xE6EAF2),
                cursor: RGBColor(hex: 0x56B6C2),
                selection: RGBColor(hex: 0x33445E),
                ansi: [
                    RGBColor(hex: 0x232731), RGBColor(hex: 0xFF6B6B), RGBColor(hex: 0x5AD786), RGBColor(hex: 0xF7C96B),
                    RGBColor(hex: 0x5DA9FF), RGBColor(hex: 0xC678DD), RGBColor(hex: 0x56D4DD), RGBColor(hex: 0xD0D7E5),
                    RGBColor(hex: 0x5A6378), RGBColor(hex: 0xFF8787), RGBColor(hex: 0x7AE5A1), RGBColor(hex: 0xFBD98B),
                    RGBColor(hex: 0x7EC0FF), RGBColor(hex: 0xD99BEF), RGBColor(hex: 0x7BE3EA), RGBColor(hex: 0xFFFFFF)
                ],
                isLight: false
            )
        case .modernLight:
            return TerminalColorPalette(
                background: RGBColor(hex: 0xFAFAFC),
                foreground: RGBColor(hex: 0x1F2430),
                cursor: RGBColor(hex: 0x007AFF),
                selection: RGBColor(hex: 0xCFE3FF),
                ansi: [
                    RGBColor(hex: 0x24292F), RGBColor(hex: 0xD1242F), RGBColor(hex: 0x1A7F37), RGBColor(hex: 0x9A6700),
                    RGBColor(hex: 0x0969DA), RGBColor(hex: 0x8250DF), RGBColor(hex: 0x1B7C83), RGBColor(hex: 0x6E7781),
                    RGBColor(hex: 0x57606A), RGBColor(hex: 0xCF222E), RGBColor(hex: 0x2DA44E), RGBColor(hex: 0xBF8700),
                    RGBColor(hex: 0x218BFF), RGBColor(hex: 0xA475F9), RGBColor(hex: 0x3192AA), RGBColor(hex: 0x8C959F)
                ],
                isLight: true
            )
        case .dracula:
            return TerminalColorPalette(
                background: RGBColor(hex: 0x282A36),
                foreground: RGBColor(hex: 0xF8F8F2),
                cursor: RGBColor(hex: 0xF8F8F2),
                selection: RGBColor(hex: 0x44475A),
                ansi: [
                    RGBColor(hex: 0x21222C), RGBColor(hex: 0xFF5555), RGBColor(hex: 0x50FA7B), RGBColor(hex: 0xF1FA8C),
                    RGBColor(hex: 0xBD93F9), RGBColor(hex: 0xFF79C6), RGBColor(hex: 0x8BE9FD), RGBColor(hex: 0xF8F8F2),
                    RGBColor(hex: 0x6272A4), RGBColor(hex: 0xFF6E6E), RGBColor(hex: 0x69FF94), RGBColor(hex: 0xFFFFA5),
                    RGBColor(hex: 0xD6ACFF), RGBColor(hex: 0xFF92DF), RGBColor(hex: 0xA4FFFF), RGBColor(hex: 0xFFFFFF)
                ],
                isLight: false
            )
        case .oneDark:
            return TerminalColorPalette(
                background: RGBColor(hex: 0x1E2127),
                foreground: RGBColor(hex: 0xABB2BF),
                cursor: RGBColor(hex: 0x528BFF),
                selection: RGBColor(hex: 0x3E4451),
                ansi: [
                    RGBColor(hex: 0x1E2127), RGBColor(hex: 0xE06C75), RGBColor(hex: 0x98C379), RGBColor(hex: 0xE5C07B),
                    RGBColor(hex: 0x61AFEF), RGBColor(hex: 0xC678DD), RGBColor(hex: 0x56B6C2), RGBColor(hex: 0xABB2BF),
                    RGBColor(hex: 0x5C6370), RGBColor(hex: 0xE06C75), RGBColor(hex: 0x98C379), RGBColor(hex: 0xE5C07B),
                    RGBColor(hex: 0x61AFEF), RGBColor(hex: 0xC678DD), RGBColor(hex: 0x56B6C2), RGBColor(hex: 0xFFFFFF)
                ],
                isLight: false
            )
        case .solarizedDark:
            return TerminalColorPalette(
                background: RGBColor(hex: 0x002B36),
                foreground: RGBColor(hex: 0x93A1A1),
                cursor: RGBColor(hex: 0x93A1A1),
                selection: RGBColor(hex: 0x073642),
                ansi: [
                    RGBColor(hex: 0x073642), RGBColor(hex: 0xDC322F), RGBColor(hex: 0x859900), RGBColor(hex: 0xB58900),
                    RGBColor(hex: 0x268BD2), RGBColor(hex: 0xD33682), RGBColor(hex: 0x2AA198), RGBColor(hex: 0xEEE8D5),
                    RGBColor(hex: 0x002B36), RGBColor(hex: 0xCB4B16), RGBColor(hex: 0x586E75), RGBColor(hex: 0x657B83),
                    RGBColor(hex: 0x839496), RGBColor(hex: 0x6C71C4), RGBColor(hex: 0x93A1A1), RGBColor(hex: 0xFDF6E3)
                ],
                isLight: false
            )
        case .solarizedLight:
            return TerminalColorPalette(
                background: RGBColor(hex: 0xFDF6E3),
                foreground: RGBColor(hex: 0x586E75),
                cursor: RGBColor(hex: 0x586E75),
                selection: RGBColor(hex: 0xEEE8D5),
                ansi: [
                    RGBColor(hex: 0x073642), RGBColor(hex: 0xDC322F), RGBColor(hex: 0x859900), RGBColor(hex: 0xB58900),
                    RGBColor(hex: 0x268BD2), RGBColor(hex: 0xD33682), RGBColor(hex: 0x2AA198), RGBColor(hex: 0xEEE8D5),
                    RGBColor(hex: 0x002B36), RGBColor(hex: 0xCB4B16), RGBColor(hex: 0x586E75), RGBColor(hex: 0x657B83),
                    RGBColor(hex: 0x839496), RGBColor(hex: 0x6C71C4), RGBColor(hex: 0x93A1A1), RGBColor(hex: 0xFDF6E3)
                ],
                isLight: true
            )
        case .nord:
            return TerminalColorPalette(
                background: RGBColor(hex: 0x2E3440),
                foreground: RGBColor(hex: 0xD8DEE9),
                cursor: RGBColor(hex: 0x88C0D0),
                selection: RGBColor(hex: 0x434C5E),
                ansi: [
                    RGBColor(hex: 0x3B4252), RGBColor(hex: 0xBF616A), RGBColor(hex: 0xA3BE8C), RGBColor(hex: 0xEBCB8B),
                    RGBColor(hex: 0x81A1C1), RGBColor(hex: 0xB48EAD), RGBColor(hex: 0x88C0D0), RGBColor(hex: 0xE5E9F0),
                    RGBColor(hex: 0x4C566A), RGBColor(hex: 0xBF616A), RGBColor(hex: 0xA3BE8C), RGBColor(hex: 0xEBCB8B),
                    RGBColor(hex: 0x81A1C1), RGBColor(hex: 0xB48EAD), RGBColor(hex: 0x8FBCBB), RGBColor(hex: 0xECEFF4)
                ],
                isLight: false
            )
        }
    }
}

public struct AppSettings: Codable, Equatable, Sendable {
    public var appearanceMode: AppearanceMode
    public var terminalTheme: TerminalThemeID
    public var lightTerminalTheme: TerminalThemeID
    public var autoMatchTerminalTheme: Bool
    public var fontFamily: String
    public var fontSize: Double
    public var scrollbackLines: Int
    public static let defaultScrollbackLines = 10_000
    public static let maximumScrollbackLines = 100_000

    /// Bound the allocation even when an older settings file was edited by hand.
    public var effectiveScrollbackLines: Int {
        scrollbackLines > 0 ? min(scrollbackLines, Self.maximumScrollbackLines) : Self.defaultScrollbackLines
    }

    public var copyOnSelect: Bool
    public var rightClickPaste: Bool
    public var optionAsMeta: Bool
    public var bellAudible: Bool
    public var sftpAutoFollow: Bool
    public var sftpShowHiddenFiles: Bool
    public var externalEditor: ExternalEditorPreset
    public var customEditorPath: String
    public var sidebarMode: SidebarViewMode

    // Phase 2 settings
    public var syntaxHighlightEnabled: Bool
    public var remoteMonitorEnabled: Bool
    public var rightDrawerTab: RightDrawerTab

    // Security: Local auth unlock window for cached Keychain SSH passwords
    public var passwordUnlockDuration: PasswordUnlockDuration

    // Phase 3 settings
    public var commandIntelligenceEnabled: Bool
    public var highRiskGuardForProductionOnly: Bool
    public var aiEnabled: Bool
    public var aiBaseURL: String
    public var aiModel: String
    public var restoreWorkspace: Bool = true
    public var checkForUpdates: Bool = true
    public var operationLogs: Bool = false
    public var historyShortcut: Bool = true
    public var transferLimitKiB: Int = 0

    public static let aiKeychainIdentifier = UUID(uuidString: "99999999-9999-4999-8999-999999999999")!

    public init(
        appearanceMode: AppearanceMode = .system,
        terminalTheme: TerminalThemeID = .modernDark,
        lightTerminalTheme: TerminalThemeID = .modernLight,
        autoMatchTerminalTheme: Bool = false,
        fontFamily: String = "SF Mono",
        fontSize: Double = 13.0,
        scrollbackLines: Int = AppSettings.defaultScrollbackLines,
        copyOnSelect: Bool = false,
        rightClickPaste: Bool = true,
        optionAsMeta: Bool = true,
        bellAudible: Bool = false,
        sftpAutoFollow: Bool = true,
        sftpShowHiddenFiles: Bool = false,
        externalEditor: ExternalEditorPreset = .builtIn,
        customEditorPath: String = "",
        sidebarMode: SidebarViewMode = .split,
        syntaxHighlightEnabled: Bool = true,
        remoteMonitorEnabled: Bool = true,
        rightDrawerTab: RightDrawerTab = .snippets,
        passwordUnlockDuration: PasswordUnlockDuration = .untilAppQuit,
        commandIntelligenceEnabled: Bool = true,
        highRiskGuardForProductionOnly: Bool = false,
        aiEnabled: Bool = false,
        aiBaseURL: String = "http://127.0.0.1:11434/v1",
        aiModel: String = "qwen2.5-coder:7b"
    ) {
        self.appearanceMode = appearanceMode
        self.terminalTheme = terminalTheme
        self.lightTerminalTheme = lightTerminalTheme
        self.autoMatchTerminalTheme = autoMatchTerminalTheme
        self.fontFamily = fontFamily
        self.fontSize = fontSize
        self.scrollbackLines = scrollbackLines
        self.copyOnSelect = copyOnSelect
        self.rightClickPaste = rightClickPaste
        self.optionAsMeta = optionAsMeta
        self.bellAudible = bellAudible
        self.sftpAutoFollow = sftpAutoFollow
        self.sftpShowHiddenFiles = sftpShowHiddenFiles
        self.externalEditor = externalEditor
        self.customEditorPath = customEditorPath
        self.sidebarMode = sidebarMode
        self.syntaxHighlightEnabled = syntaxHighlightEnabled
        self.remoteMonitorEnabled = remoteMonitorEnabled
        self.rightDrawerTab = rightDrawerTab
        self.passwordUnlockDuration = passwordUnlockDuration
        self.commandIntelligenceEnabled = commandIntelligenceEnabled
        self.highRiskGuardForProductionOnly = highRiskGuardForProductionOnly
        self.aiEnabled = aiEnabled
        self.aiBaseURL = aiBaseURL
        self.aiModel = aiModel
    }

    private enum CodingKeys: String, CodingKey {
        case appearanceMode, terminalTheme, lightTerminalTheme, autoMatchTerminalTheme
        case fontFamily, fontSize, scrollbackLines, copyOnSelect, rightClickPaste
        case optionAsMeta, bellAudible, sftpAutoFollow, sftpShowHiddenFiles
        case externalEditor, customEditorPath, sidebarMode
        case syntaxHighlightEnabled, remoteMonitorEnabled, rightDrawerTab, passwordUnlockDuration
        case commandIntelligenceEnabled, highRiskGuardForProductionOnly
        case aiEnabled, aiBaseURL, aiModel
        case restoreWorkspace, checkForUpdates, operationLogs, historyShortcut, transferLimitKiB
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = AppSettings()
        self.appearanceMode = try c.decodeIfPresent(AppearanceMode.self, forKey: .appearanceMode) ?? d.appearanceMode
        self.terminalTheme = try c.decodeIfPresent(TerminalThemeID.self, forKey: .terminalTheme) ?? d.terminalTheme
        self.lightTerminalTheme = try c.decodeIfPresent(TerminalThemeID.self, forKey: .lightTerminalTheme) ?? d.lightTerminalTheme
        self.autoMatchTerminalTheme = try c.decodeIfPresent(Bool.self, forKey: .autoMatchTerminalTheme) ?? d.autoMatchTerminalTheme
        self.fontFamily = try c.decodeIfPresent(String.self, forKey: .fontFamily) ?? d.fontFamily
        self.fontSize = try c.decodeIfPresent(Double.self, forKey: .fontSize) ?? d.fontSize
        self.scrollbackLines = try c.decodeIfPresent(Int.self, forKey: .scrollbackLines) ?? d.scrollbackLines
        self.copyOnSelect = try c.decodeIfPresent(Bool.self, forKey: .copyOnSelect) ?? d.copyOnSelect
        self.rightClickPaste = try c.decodeIfPresent(Bool.self, forKey: .rightClickPaste) ?? d.rightClickPaste
        self.optionAsMeta = try c.decodeIfPresent(Bool.self, forKey: .optionAsMeta) ?? d.optionAsMeta
        self.bellAudible = try c.decodeIfPresent(Bool.self, forKey: .bellAudible) ?? d.bellAudible
        self.sftpAutoFollow = try c.decodeIfPresent(Bool.self, forKey: .sftpAutoFollow) ?? d.sftpAutoFollow
        self.sftpShowHiddenFiles = try c.decodeIfPresent(Bool.self, forKey: .sftpShowHiddenFiles) ?? d.sftpShowHiddenFiles
        self.externalEditor = try c.decodeIfPresent(ExternalEditorPreset.self, forKey: .externalEditor) ?? d.externalEditor
        self.customEditorPath = try c.decodeIfPresent(String.self, forKey: .customEditorPath) ?? d.customEditorPath
        self.sidebarMode = try c.decodeIfPresent(SidebarViewMode.self, forKey: .sidebarMode) ?? d.sidebarMode
        self.syntaxHighlightEnabled = try c.decodeIfPresent(Bool.self, forKey: .syntaxHighlightEnabled) ?? d.syntaxHighlightEnabled
        self.remoteMonitorEnabled = try c.decodeIfPresent(Bool.self, forKey: .remoteMonitorEnabled) ?? d.remoteMonitorEnabled
        self.rightDrawerTab = try c.decodeIfPresent(RightDrawerTab.self, forKey: .rightDrawerTab) ?? d.rightDrawerTab
        self.passwordUnlockDuration = try c.decodeIfPresent(PasswordUnlockDuration.self, forKey: .passwordUnlockDuration) ?? d.passwordUnlockDuration
        self.commandIntelligenceEnabled = try c.decodeIfPresent(Bool.self, forKey: .commandIntelligenceEnabled) ?? d.commandIntelligenceEnabled
        self.highRiskGuardForProductionOnly = try c.decodeIfPresent(Bool.self, forKey: .highRiskGuardForProductionOnly) ?? d.highRiskGuardForProductionOnly
        self.aiEnabled = try c.decodeIfPresent(Bool.self, forKey: .aiEnabled) ?? d.aiEnabled
        self.aiBaseURL = try c.decodeIfPresent(String.self, forKey: .aiBaseURL) ?? d.aiBaseURL
        self.aiModel = try c.decodeIfPresent(String.self, forKey: .aiModel) ?? d.aiModel
        self.restoreWorkspace = try c.decodeIfPresent(Bool.self, forKey: .restoreWorkspace) ?? d.restoreWorkspace
        self.checkForUpdates = try c.decodeIfPresent(Bool.self, forKey: .checkForUpdates) ?? d.checkForUpdates
        self.operationLogs = try c.decodeIfPresent(Bool.self, forKey: .operationLogs) ?? d.operationLogs
        self.historyShortcut = try c.decodeIfPresent(Bool.self, forKey: .historyShortcut) ?? d.historyShortcut
        self.transferLimitKiB = try c.decodeIfPresent(Int.self, forKey: .transferLimitKiB) ?? d.transferLimitKiB
    }

    public func effectiveTheme(isSystemDark: Bool) -> TerminalThemeID {
        guard autoMatchTerminalTheme else { return terminalTheme }
        switch appearanceMode {
        case .dark: return terminalTheme
        case .light: return lightTerminalTheme
        case .system: return isSystemDark ? terminalTheme : lightTerminalTheme
        }
    }
}
