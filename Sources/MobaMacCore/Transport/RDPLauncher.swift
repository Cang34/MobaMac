import AppKit
import Foundation

public enum RDPLaunchError: LocalizedError, Sendable {
    case emptyHost
    case appNotInstalled(rdpFilePath: String)

    public var errorDescription: String? {
        switch self {
        case .emptyHost:
            return "RDP 主机地址不能为空"
        case .appNotInstalled(let path):
            return "未检测到 macOS 官方「Windows App」，已生成配置文件：\(path)。请从 App Store 安装 Windows App 后重试。"
        }
    }
}

/// Generates a standard `.rdp` configuration file and launches macOS Windows App (formerly Microsoft Remote Desktop).
public struct RDPLauncher: Sendable {
    public static let knownBundleIdentifiers = [
        "com.microsoft.rdc.macos",
        "com.microsoft.rdc.osx.beta"
    ]

    public init() {}

    public func buildRDPFileContents(for session: SessionConfig) -> String {
        let rdp = session.rdp
        let address = rdp.port == 3389 ? rdp.host : "\(rdp.host):\(rdp.port)"
        var lines: [String] = [
            "full address:s:\(address)",
            "screen mode id:i:\(rdp.fullScreen ? 2 : 1)",
            "desktopwidth:i:\(max(800, rdp.width))",
            "desktopheight:i:\(max(600, rdp.height))",
            "dynamic resolution:i:\(rdp.dynamicResolution ? 1 : 0)",
            "smart sizing:i:1",
            "redirectclipboard:i:1",
            "prompt for credentials:i:1",
            "authentication level:i:2"
        ]
        let user = rdp.username.trimmingCharacters(in: .whitespacesAndNewlines)
        if !user.isEmpty {
            lines.append("username:s:\(user)")
        }
        return lines.joined(separator: "\r\n") + "\r\n"
    }

    public func writeRDPFile(for session: SessionConfig, directory: URL? = nil) throws -> URL {
        let host = session.rdp.host.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !host.isEmpty else { throw RDPLaunchError.emptyHost }

        let targetDir: URL
        if let directory {
            targetDir = directory
        } else {
            let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
                ?? URL(fileURLWithPath: NSTemporaryDirectory())
            targetDir = caches.appendingPathComponent("MobaMac/RDP", isDirectory: true)
        }
        try FileManager.default.createDirectory(at: targetDir, withIntermediateDirectories: true)

        let safeName = session.name
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ":", with: "-")
        let fileURL = targetDir.appendingPathComponent("\(safeName)-\(session.id.uuidString.prefix(8)).rdp")
        let content = buildRDPFileContents(for: session)
        try content.write(to: fileURL, atomically: true, encoding: .utf8)
        return fileURL
    }

    @MainActor
    public func launch(session: SessionConfig) throws -> URL {
        let fileURL = try writeRDPFile(for: session)
        let workspace = NSWorkspace.shared

        for bundleId in Self.knownBundleIdentifiers {
            if let appURL = workspace.urlForApplication(withBundleIdentifier: bundleId) {
                workspace.open([fileURL], withApplicationAt: appURL, configuration: NSWorkspace.OpenConfiguration())
                return fileURL
            }
        }

        let fallbackApps = [
            "/Applications/Windows App.app",
            "/Applications/Microsoft Remote Desktop.app"
        ]
        for path in fallbackApps where FileManager.default.fileExists(atPath: path) {
            workspace.open([fileURL], withApplicationAt: URL(fileURLWithPath: path), configuration: NSWorkspace.OpenConfiguration())
            return fileURL
        }

        if workspace.urlForApplication(toOpen: fileURL) != nil {
            workspace.open(fileURL)
            return fileURL
        }

        throw RDPLaunchError.appNotInstalled(rdpFilePath: fileURL.path)
    }
}
