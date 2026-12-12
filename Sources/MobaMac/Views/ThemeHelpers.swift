import AppKit
import SwiftUI
import SwiftTerm
import MobaMacCore

extension MobaMacCore.RGBColor {
    var nsColor: NSColor {
        NSColor(
            srgbRed: CGFloat(r) / 255.0,
            green: CGFloat(g) / 255.0,
            blue: CGFloat(b) / 255.0,
            alpha: 1.0
        )
    }

    var swiftUIColor: SwiftUI.Color {
        SwiftUI.Color(
            red: Double(r) / 255.0,
            green: Double(g) / 255.0,
            blue: Double(b) / 255.0
        )
    }

    var swiftTermColor: SwiftTerm.Color {
        SwiftTerm.Color(red: r16, green: g16, blue: b16)
    }
}

extension NSColor {
    convenience init(rgb: MobaMacCore.RGBColor) {
        self.init(
            srgbRed: CGFloat(rgb.r) / 255.0,
            green: CGFloat(rgb.g) / 255.0,
            blue: CGFloat(rgb.b) / 255.0,
            alpha: 1.0
        )
    }
}

extension SwiftUI.Color {
    init(hexString: String) {
        let cleaned = hexString.trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
        var value: UInt64 = 0
        Scanner(string: cleaned).scanHexInt64(&value)
        let r = Double((value >> 16) & 0xFF) / 255.0
        let g = Double((value >> 8) & 0xFF) / 255.0
        let b = Double(value & 0xFF) / 255.0
        self.init(red: r, green: g, blue: b)
    }
}

extension EnvironmentTag {
    var badgeColor: SwiftUI.Color {
        SwiftUI.Color(hexString: colorHex)
    }
}

enum Formatters {
    nonisolated(unsafe) static let byteCount: ByteCountFormatter = {
        let f = ByteCountFormatter()
        f.countStyle = .file
        f.allowedUnits = [.useBytes, .useKB, .useMB, .useGB, .useTB]
        return f
    }()

    static let timeOnly: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss"
        return f
    }()

    static let shortDate: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH:mm"
        return f
    }()

    static func fileSize(_ bytes: UInt64) -> String {
        byteCount.string(fromByteCount: Int64(min(bytes, UInt64(Int64.max))))
    }

    static func transferSpeed(_ bytesPerSecond: Double) -> String {
        guard bytesPerSecond > 1 else { return "—" }
        return "\(byteCount.string(fromByteCount: Int64(bytesPerSecond)))/s"
    }

    static func iconName(for entry: SFTPDirectoryEntry) -> (name: String, color: SwiftUI.Color) {
        if entry.isDirectory {
            return (entry.isSymlink ? "folder.badge.questionmark" : "folder.fill", .accentColor)
        }
        if entry.isSymlink {
            return ("link", .teal)
        }
        let ext = URL(fileURLWithPath: entry.name).pathExtension.lowercased()
        switch ext {
        case "sh", "zsh", "bash", "py", "rb", "pl", "go", "rs", "swift", "js", "ts", "c", "cpp", "h", "java":
            return ("chevron.left.forwardslash.chevron.right", .orange)
        case "json", "yaml", "yml", "toml", "xml", "conf", "cfg", "ini", "env", "properties":
            return ("gearshape.2", .purple)
        case "log", "txt", "md", "csv":
            return ("doc.text", .secondary)
        case "zip", "tar", "gz", "tgz", "bz2", "xz", "7z", "rar":
            return ("doc.zipper", .brown)
        case "png", "jpg", "jpeg", "gif", "webp", "svg", "ico":
            return ("photo", .pink)
        case "pdf":
            return ("doc.richtext", .red)
        case "pem", "key", "crt", "cer", "pub":
            return ("key.fill", .yellow)
        case "sql", "db", "sqlite":
            return ("cylinder.split.1x2", .indigo)
        default:
            if ((entry.attributes.permissions ?? 0) & 0o111) != 0 {
                return ("terminal", .green)
            }
            return ("doc", .secondary)
        }
    }

    static func resolveTerminalFont(family: String, size: Double) -> NSFont {
        let cgSize = CGFloat(max(9, min(32, size)))
        if family == "SF Mono" {
            return NSFont.monospacedSystemFont(ofSize: cgSize, weight: .regular)
        }
        if let custom = NSFont(name: family, size: cgSize) {
            return custom
        }
        if let menlo = NSFont(name: "Menlo", size: cgSize) {
            return menlo
        }
        return NSFont.monospacedSystemFont(ofSize: cgSize, weight: .regular)
    }

    static let recommendedMonospaceFonts: [String] = [
        "SF Mono",
        "Menlo",
        "Monaco",
        "JetBrains Mono",
        "Fira Code",
        "MesloLGS NF",
        "Cascadia Mono",
        "Courier New"
    ]
}
