import CryptoKit
import Foundation
import Darwin

public struct AppRelease: Equatable, Sendable {
    public let version: String
    public let page: URL
    public let download: URL
    public let digest: String
    public let size: Int
    public let notes: String

    public enum Failure: String, LocalizedError {
        case invalid = "无法验证发布信息或版本号"
        case download = "无法从 GitHub 取得更新"
        case integrity = "安装包大小或 SHA-256 不匹配，未安装"
        case target = "当前应用位置不可写，请从发布页手动安装"
        case image = "无法挂载或验证安装包，原应用已保留"
        public var errorDescription: String? { rawValue }
    }

    private struct Release: Decodable {
        struct Asset: Decodable {
            let name: String
            let size: Int
            let digest: String?
            let browser_download_url: String
        }
        let tag_name: String
        let draft: Bool
        let prerelease: Bool
        let assets: [Asset]
        let body: String?
    }

    public static func newer(_ version: String, than current: String) -> Bool {
        func parts(_ value: String) -> [Int]? {
            let parts = value.split(separator: ".", omittingEmptySubsequences: false)
            let numbers = parts.compactMap { Int($0) }
            guard numbers.count == 3, numbers.allSatisfy({ $0 >= 0 }),
                  numbers.map(String.init).joined(separator: ".") == value else { return nil }
            return numbers
        }
        guard let lhs = parts(version), let rhs = parts(current) else { return false }
        return rhs.lexicographicallyPrecedes(lhs)
    }

    public static func parse(_ data: Data) throws -> Self {
        let release = try JSONDecoder().decode(Release.self, from: data)
        let version = String(release.tag_name.dropFirst())
        let name = "MobaMac-\(version).dmg"
        let base = "https://github.com/Cang34/MobaMac/releases"
        guard !release.draft, !release.prerelease, release.tag_name.hasPrefix("v"),
              newer(version, than: "0.0.0"),
              let page = URL(string: "\(base)/tag/v\(version)"),
              let url = URL(string: "\(base)/download/v\(version)/\(name)"),
              let asset = release.assets.first(where: { $0.name == name }),
              (1...200_000_000).contains(asset.size), asset.browser_download_url == url.absoluteString,
              let digest = asset.digest, digest.hasPrefix("sha256:"), digest.utf8.count == 71,
              digest.dropFirst(7).allSatisfy(\.isHexDigit) else { throw Failure.invalid }
        return Self(version: version, page: page, download: url, digest: String(digest.dropFirst(7)).lowercased(),
                    size: asset.size, notes: release.body ?? "")
    }

    public static func latest() async throws -> Self {
        let url = URL(string: "https://api.github.com/repos/Cang34/MobaMac/releases/latest")!
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        request.setValue("MobaMac-Updater", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200, http.url == url else {
            throw Failure.download
        }
        return try parse(data)
    }

    public func downloadAndInstall(at target: URL) async throws {
        let (image, response) = try await URLSession.shared.download(from: download)
        defer { try? FileManager.default.removeItem(at: image) }
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw Failure.download }
        try Task.checkCancellation()
        try install(image: image, at: target)
    }

    func verify(_ image: URL) throws {
        guard try image.resourceValues(forKeys: [.fileSizeKey]).fileSize == size else { throw Failure.integrity }
        let data = try Data(contentsOf: image, options: .mappedIfSafe)
        let hash = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        guard hash == digest else { throw Failure.integrity }
    }

    private func run(_ path: String, _ args: [String]) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = args
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw Failure.image }
    }

    private func bundleVersion(at app: URL) throws -> String {
        let values = try app.resourceValues(forKeys: [.isSymbolicLinkKey, .isDirectoryKey])
        guard values.isDirectory == true, values.isSymbolicLink != true,
              let info = try PropertyListSerialization.propertyList(from: Data(contentsOf: app.appendingPathComponent("Contents/Info.plist")),
                                                                    format: nil) as? [String: Any],
              info["CFBundleIdentifier"] as? String == "com.mobamac.app",
              info["CFBundleExecutable"] as? String == "MobaMac",
              let version = info["CFBundleShortVersionString"] as? String else { throw Failure.image }
        return version
    }

    // Stage beside the installed app. Swap only after both the release digest and the staged bundle pass.
    public func install(image: URL, at target: URL) throws {
        try verify(image)
        let fm = FileManager.default
        let parent = target.deletingLastPathComponent()
        guard target.pathExtension == "app", fm.isWritableFile(atPath: parent.path),
              Self.newer(version, than: try bundleVersion(at: target)) else { throw Failure.target }
        let staging = parent.appendingPathComponent(".mobamac-install-\(UUID())")
        let mount = fm.temporaryDirectory.appendingPathComponent("mobamac-release-\(UUID())")
        try fm.createDirectory(at: staging, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: staging) }
        try fm.createDirectory(at: mount, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { _ = Darwin.rmdir(mount.path) }
        try run("/usr/bin/hdiutil", ["attach", "-readonly", "-nobrowse", "-noautoopen", "-mountpoint", mount.path, image.path])
        defer { try? run("/usr/bin/hdiutil", ["detach", mount.path]) }
        let source = mount.appendingPathComponent("MobaMac.app")
        guard try bundleVersion(at: source) == version else { throw Failure.image }
        let candidate = staging.appendingPathComponent("MobaMac.app")
        try fm.copyItem(at: source, to: candidate)
        try run("/usr/bin/codesign", ["--verify", "--deep", "--strict", candidate.path])
        guard try bundleVersion(at: candidate) == version,
              Self.newer(version, than: try bundleVersion(at: target)),
              renamex_np(candidate.path, target.path, UInt32(RENAME_SWAP)) == 0 else { throw Failure.target }
    }
}
