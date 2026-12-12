import Foundation

public struct AppPaths: Sendable {
    public let baseDirectory: URL
    public let sessionsFile: URL
    public let settingsFile: URL
    public let remoteEditDirectory: URL

    public init(baseDirectory: URL? = nil) {
        let fm = FileManager.default
        let resolvedBase: URL
        if let baseDirectory {
            resolvedBase = baseDirectory
        } else {
            let appSupport = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? fm.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support")
            resolvedBase = appSupport.appendingPathComponent("MobaMac", isDirectory: true)
        }
        self.baseDirectory = resolvedBase
        self.sessionsFile = resolvedBase.appendingPathComponent("sessions.json")
        self.settingsFile = resolvedBase.appendingPathComponent("settings.json")

        let caches = fm.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory())
        self.remoteEditDirectory = caches.appendingPathComponent("MobaMac/RemoteEdit", isDirectory: true)
    }

    public func ensureDirectoriesExist() throws {
        let fm = FileManager.default
        try fm.createDirectory(at: baseDirectory, withIntermediateDirectories: true)
        try fm.createDirectory(at: remoteEditDirectory, withIntermediateDirectories: true)
    }
}

public final class SessionPersistence: Sendable {
    public let paths: AppPaths

    public init(paths: AppPaths = AppPaths()) {
        self.paths = paths
    }

    public func loadLibrary() -> SessionLibrary {
        guard let data = try? Data(contentsOf: paths.sessionsFile) else {
            return SessionLibrary()
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return (try? decoder.decode(SessionLibrary.self, from: data)) ?? SessionLibrary()
    }

    public func saveLibrary(_ library: SessionLibrary) throws {
        try paths.ensureDirectoriesExist()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(library)
        try data.write(to: paths.sessionsFile, options: [.atomic])
    }

    public func loadSettings() -> AppSettings {
        guard let data = try? Data(contentsOf: paths.settingsFile) else {
            return AppSettings()
        }
        let decoder = JSONDecoder()
        return (try? decoder.decode(AppSettings.self, from: data)) ?? AppSettings()
    }

    public func saveSettings(_ settings: AppSettings) throws {
        try paths.ensureDirectoriesExist()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(settings)
        try data.write(to: paths.settingsFile, options: [.atomic])
    }
}
