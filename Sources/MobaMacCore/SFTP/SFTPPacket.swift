import Foundation

// MARK: - SFTP v3 Protocol Constants

public enum SFTPPacketType: UInt8, Sendable {
    case `init` = 1
    case version = 2
    case open = 3
    case close = 4
    case read = 5
    case write = 6
    case lstat = 7
    case fstat = 8
    case setstat = 9
    case fsetstat = 10
    case opendir = 11
    case readdir = 12
    case remove = 13
    case mkdir = 14
    case rmdir = 15
    case realpath = 16
    case stat = 17
    case rename = 18
    case readlink = 19
    case symlink = 20

    case status = 101
    case handle = 102
    case data = 103
    case name = 104
    case attrs = 105
    case extended = 200
}

public struct SFTPOpenFlags: OptionSet, Sendable {
    public let rawValue: UInt32
    public init(rawValue: UInt32) { self.rawValue = rawValue }

    public static let read   = SFTPOpenFlags(rawValue: 0x00000001)
    public static let write  = SFTPOpenFlags(rawValue: 0x00000002)
    public static let append = SFTPOpenFlags(rawValue: 0x00000004)
    public static let creat  = SFTPOpenFlags(rawValue: 0x00000008)
    public static let trunc  = SFTPOpenFlags(rawValue: 0x00000010)
    public static let excl   = SFTPOpenFlags(rawValue: 0x00000020)
}

public struct SFTPAttrFlags: OptionSet, Sendable {
    public let rawValue: UInt32
    public init(rawValue: UInt32) { self.rawValue = rawValue }

    public static let size        = SFTPAttrFlags(rawValue: 0x00000001)
    public static let uidgid      = SFTPAttrFlags(rawValue: 0x00000002)
    public static let permissions = SFTPAttrFlags(rawValue: 0x00000004)
    public static let acmodtime   = SFTPAttrFlags(rawValue: 0x00000008)
    public static let extended    = SFTPAttrFlags(rawValue: 0x80000000)
}

public enum SFTPStatusCode: UInt32, Sendable, Equatable {
    case ok = 0
    case eof = 1
    case noSuchFile = 2
    case permissionDenied = 3
    case failure = 4
    case badMessage = 5
    case noConnection = 6
    case connectionLost = 7
    case opUnsupported = 8

    public var localizedReason: String {
        switch self {
        case .ok: return "成功"
        case .eof: return "文件结束"
        case .noSuchFile: return "文件或目录不存在"
        case .permissionDenied: return "权限不足"
        case .failure: return "操作失败"
        case .badMessage: return "协议消息格式错误"
        case .noConnection: return "未连接"
        case .connectionLost: return "连接已断开"
        case .opUnsupported: return "服务端不支持该操作"
        }
    }
}

public enum SFTPError: LocalizedError, Sendable, Equatable {
    case notConnected
    case processLaunchFailed(String)
    case protocolError(String)
    case status(code: SFTPStatusCode, message: String)
    case unexpectedResponse(UInt8)
    case connectionClosed(String)
    case cancelled
    case fileTooLarge(Int)

    public var errorDescription: String? {
        switch self {
        case .notConnected:
            return "SFTP 尚未连接"
        case .processLaunchFailed(let msg):
            return "启动 SFTP 通道失败: \(msg)"
        case .protocolError(let msg):
            return "SFTP 协议解析错误: \(msg)"
        case .status(let code, let message):
            let extra = message.isEmpty ? "" : " (\(message))"
            return "\(code.localizedReason)\(extra)"
        case .unexpectedResponse(let type):
            return "收到意外的 SFTP 响应类型: \(type)"
        case .connectionClosed(let detail):
            return detail.isEmpty ? "SFTP 连接已关闭" : "SFTP 连接已关闭: \(detail)"
        case .cancelled:
            return "传输已取消"
        case .fileTooLarge(let limit):
            return "文件超过内置编辑大小限制 (\(limit / (1024 * 1024)) MB)"
        }
    }
}

// MARK: - Attributes & Entries

public struct SFTPFileAttributes: Equatable, Hashable, Sendable {
    public var size: UInt64?
    public var uid: UInt32?
    public var gid: UInt32?
    public var permissions: UInt32?
    public var atime: UInt32?
    public var mtime: UInt32?

    public init(
        size: UInt64? = nil,
        uid: UInt32? = nil,
        gid: UInt32? = nil,
        permissions: UInt32? = nil,
        atime: UInt32? = nil,
        mtime: UInt32? = nil
    ) {
        self.size = size
        self.uid = uid
        self.gid = gid
        self.permissions = permissions
        self.atime = atime
        self.mtime = mtime
    }

    public var fileTypeBits: UInt32 {
        (permissions ?? 0) & 0o170000
    }

    public var isDirectory: Bool {
        fileTypeBits == 0o040000
    }

    public var isSymlink: Bool {
        fileTypeBits == 0o120000
    }

    public var isRegularFile: Bool {
        let bits = fileTypeBits
        return bits == 0o100000 || bits == 0
    }

    public var permissionBits: UInt32 {
        (permissions ?? 0) & 0o7777
    }

    public var octalPermissions: String {
        String(format: "%04o", permissionBits)
    }

    public var shortOctalPermissions: String {
        String(format: "%03o", permissionBits & 0o777)
    }

    public var symbolicPermissions: String {
        let mode = permissions ?? 0
        let typeChar: Character
        switch fileTypeBits {
        case 0o040000: typeChar = "d"
        case 0o120000: typeChar = "l"
        case 0o020000: typeChar = "c"
        case 0o060000: typeChar = "b"
        case 0o010000: typeChar = "p"
        case 0o140000: typeChar = "s"
        default: typeChar = "-"
        }

        let bits: [(UInt32, Character)] = [
            (0o400, "r"), (0o200, "w"), (0o100, "x"),
            (0o040, "r"), (0o020, "w"), (0o010, "x"),
            (0o004, "r"), (0o002, "w"), (0o001, "x")
        ]
        var result = String(typeChar)
        for (mask, ch) in bits {
            result.append((mode & mask) != 0 ? ch : "-")
        }
        return result
    }

    public var modifiedDate: Date? {
        mtime.map { Date(timeIntervalSince1970: TimeInterval($0)) }
    }
}

public struct SFTPDirectoryEntry: Identifiable, Equatable, Hashable, Sendable {
    public var id: String { fullPath }
    public let name: String
    public let longname: String
    public let fullPath: String
    public let attributes: SFTPFileAttributes
    public let symlinkTargetIsDirectory: Bool

    public init(
        name: String,
        longname: String,
        fullPath: String,
        attributes: SFTPFileAttributes,
        symlinkTargetIsDirectory: Bool = false
    ) {
        self.name = name
        self.longname = longname
        self.fullPath = fullPath
        self.attributes = attributes
        self.symlinkTargetIsDirectory = symlinkTargetIsDirectory
    }

    public var isDirectory: Bool {
        attributes.isDirectory || symlinkTargetIsDirectory
    }

    public var isSymlink: Bool {
        attributes.isSymlink
    }

    public var isHidden: Bool {
        name.hasPrefix(".")
    }

    public var size: UInt64 {
        attributes.size ?? 0
    }

    public var modifiedDate: Date {
        attributes.modifiedDate ?? Date.distantPast
    }
}

// MARK: - Binary Reader & Writer

public struct SFTPByteWriter: Sendable {
    public private(set) var buffer: Data

    public init(capacity: Int = 128) {
        self.buffer = Data(capacity: capacity)
    }

    public mutating func writeUInt8(_ value: UInt8) {
        buffer.append(value)
    }

    public mutating func writeUInt32(_ value: UInt32) {
        var big = value.bigEndian
        withUnsafeBytes(of: &big) { buffer.append(contentsOf: $0) }
    }

    public mutating func writeUInt64(_ value: UInt64) {
        var big = value.bigEndian
        withUnsafeBytes(of: &big) { buffer.append(contentsOf: $0) }
    }

    public mutating func writeBytes(_ data: Data) {
        writeUInt32(UInt32(data.count))
        buffer.append(data)
    }

    public mutating func writeString(_ string: String) {
        let data = Data(string.utf8)
        writeBytes(data)
    }

    public mutating func writeAttributes(_ attrs: SFTPFileAttributes) {
        var flags = SFTPAttrFlags()
        if attrs.size != nil { flags.insert(.size) }
        if attrs.uid != nil && attrs.gid != nil { flags.insert(.uidgid) }
        if attrs.permissions != nil { flags.insert(.permissions) }
        if attrs.atime != nil && attrs.mtime != nil { flags.insert(.acmodtime) }

        writeUInt32(flags.rawValue)
        if let size = attrs.size { writeUInt64(size) }
        if let uid = attrs.uid, let gid = attrs.gid {
            writeUInt32(uid)
            writeUInt32(gid)
        }
        if let perms = attrs.permissions { writeUInt32(perms) }
        if let atime = attrs.atime, let mtime = attrs.mtime {
            writeUInt32(atime)
            writeUInt32(mtime)
        }
    }

    /// Returns a complete length-prefixed SFTP packet frame `[UInt32 length][payload]`.
    public func framedPacket() -> Data {
        var frame = Data(capacity: 4 + buffer.count)
        var len = UInt32(buffer.count).bigEndian
        withUnsafeBytes(of: &len) { frame.append(contentsOf: $0) }
        frame.append(buffer)
        return frame
    }
}

public struct SFTPByteReader: Sendable {
    private let data: Data
    public private(set) var offset: Int

    public init(data: Data) {
        self.data = data
        self.offset = data.startIndex
    }

    public var remainingCount: Int {
        data.endIndex - offset
    }

    public mutating func readUInt8() throws -> UInt8 {
        guard remainingCount >= 1 else {
            throw SFTPError.protocolError("Unexpected EOF reading UInt8")
        }
        let val = data[offset]
        offset += 1
        return val
    }

    public mutating func readUInt32() throws -> UInt32 {
        guard remainingCount >= 4 else {
            throw SFTPError.protocolError("Unexpected EOF reading UInt32")
        }
        let b0 = UInt32(data[offset]) << 24
        let b1 = UInt32(data[offset + 1]) << 16
        let b2 = UInt32(data[offset + 2]) << 8
        let b3 = UInt32(data[offset + 3])
        offset += 4
        return b0 | b1 | b2 | b3
    }

    public mutating func readUInt64() throws -> UInt64 {
        guard remainingCount >= 8 else {
            throw SFTPError.protocolError("Unexpected EOF reading UInt64")
        }
        let hi = UInt64(try readUInt32()) << 32
        let lo = UInt64(try readUInt32())
        return hi | lo
    }

    public mutating func readBytes() throws -> Data {
        let len = Int(try readUInt32())
        guard len >= 0 && remainingCount >= len else {
            throw SFTPError.protocolError("Invalid byte string length \(len), remaining \(remainingCount)")
        }
        let slice = data[offset..<(offset + len)]
        offset += len
        return Data(slice)
    }

    public mutating func readString() throws -> String {
        let raw = try readBytes()
        if let utf8 = String(data: raw, encoding: .utf8) {
            return utf8
        }
        return String(decoding: raw, as: UTF8.self)
    }

    public mutating func readAttributes() throws -> SFTPFileAttributes {
        let rawFlags = try readUInt32()
        let flags = SFTPAttrFlags(rawValue: rawFlags)
        var attrs = SFTPFileAttributes()

        if flags.contains(.size) {
            attrs.size = try readUInt64()
        }
        if flags.contains(.uidgid) {
            attrs.uid = try readUInt32()
            attrs.gid = try readUInt32()
        }
        if flags.contains(.permissions) {
            attrs.permissions = try readUInt32()
        }
        if flags.contains(.acmodtime) {
            attrs.atime = try readUInt32()
            attrs.mtime = try readUInt32()
        }
        if flags.contains(.extended) {
            let extCount = try readUInt32()
            for _ in 0..<extCount {
                _ = try readBytes() // key
                _ = try readBytes() // value
            }
        }
        return attrs
    }
}

// MARK: - Decoded Server Responses

public struct SFTPNameItem: Equatable, Sendable {
    public let filename: String
    public let longname: String
    public let attributes: SFTPFileAttributes

    public init(filename: String, longname: String, attributes: SFTPFileAttributes) {
        self.filename = filename
        self.longname = longname
        self.attributes = attributes
    }
}

public enum SFTPResponse: Equatable, Sendable {
    case version(UInt32, posixRename: Bool = false)
    case status(requestId: UInt32, code: SFTPStatusCode, message: String)
    case handle(requestId: UInt32, handle: Data)
    case data(requestId: UInt32, payload: Data)
    case name(requestId: UInt32, items: [SFTPNameItem])
    case attrs(requestId: UInt32, attributes: SFTPFileAttributes)

    public var requestId: UInt32? {
        switch self {
        case .version: return nil
        case .status(let id, _, _): return id
        case .handle(let id, _): return id
        case .data(let id, _): return id
        case .name(let id, _): return id
        case .attrs(let id, _): return id
        }
    }

    public static func decode(payload: Data) throws -> SFTPResponse {
        var reader = SFTPByteReader(data: payload)
        let rawType = try reader.readUInt8()
        guard let type = SFTPPacketType(rawValue: rawType) else {
            throw SFTPError.unexpectedResponse(rawType)
        }

        switch type {
        case .version:
            let version = try reader.readUInt32()
            var posixRename = false
            while reader.remainingCount > 0 {
                let name = try reader.readString()
                let value = try reader.readBytes()
                if name == "posix-rename@openssh.com", value == Data("1".utf8) {
                    posixRename = true
                }
            }
            return .version(version, posixRename: posixRename)

        case .status:
            let reqId = try reader.readUInt32()
            let codeRaw = try reader.readUInt32()
            let code = SFTPStatusCode(rawValue: codeRaw) ?? .failure
            let msg = reader.remainingCount >= 4 ? (try? reader.readString()) ?? "" : ""
            return .status(requestId: reqId, code: code, message: msg)

        case .handle:
            let reqId = try reader.readUInt32()
            let handle = try reader.readBytes()
            return .handle(requestId: reqId, handle: handle)

        case .data:
            let reqId = try reader.readUInt32()
            let bytes = try reader.readBytes()
            return .data(requestId: reqId, payload: bytes)

        case .name:
            let reqId = try reader.readUInt32()
            let count = try reader.readUInt32()
            var items: [SFTPNameItem] = []
            items.reserveCapacity(Int(min(count, 4096)))
            for _ in 0..<count {
                let filename = try reader.readString()
                let longname = try reader.readString()
                let attrs = try reader.readAttributes()
                items.append(SFTPNameItem(filename: filename, longname: longname, attributes: attrs))
            }
            return .name(requestId: reqId, items: items)

        case .attrs:
            let reqId = try reader.readUInt32()
            let attrs = try reader.readAttributes()
            return .attrs(requestId: reqId, attributes: attrs)

        default:
            throw SFTPError.unexpectedResponse(rawType)
        }
    }
}

// MARK: - Packet Builders

public enum SFTPPacketBuilder {
    public static func makeInit(version: UInt32 = 3) -> Data {
        var w = SFTPByteWriter(capacity: 9)
        w.writeUInt8(SFTPPacketType.`init`.rawValue)
        w.writeUInt32(version)
        return w.framedPacket()
    }

    public static func makeRealpath(requestId: UInt32, path: String) -> Data {
        var w = SFTPByteWriter()
        w.writeUInt8(SFTPPacketType.realpath.rawValue)
        w.writeUInt32(requestId)
        w.writeString(path)
        return w.framedPacket()
    }

    public static func makeOpenDir(requestId: UInt32, path: String) -> Data {
        var w = SFTPByteWriter()
        w.writeUInt8(SFTPPacketType.opendir.rawValue)
        w.writeUInt32(requestId)
        w.writeString(path)
        return w.framedPacket()
    }

    public static func makeReadDir(requestId: UInt32, handle: Data) -> Data {
        var w = SFTPByteWriter()
        w.writeUInt8(SFTPPacketType.readdir.rawValue)
        w.writeUInt32(requestId)
        w.writeBytes(handle)
        return w.framedPacket()
    }

    public static func makeClose(requestId: UInt32, handle: Data) -> Data {
        var w = SFTPByteWriter()
        w.writeUInt8(SFTPPacketType.close.rawValue)
        w.writeUInt32(requestId)
        w.writeBytes(handle)
        return w.framedPacket()
    }

    public static func makeStat(requestId: UInt32, path: String, followSymlinks: Bool = true) -> Data {
        var w = SFTPByteWriter()
        w.writeUInt8((followSymlinks ? SFTPPacketType.stat : SFTPPacketType.lstat).rawValue)
        w.writeUInt32(requestId)
        w.writeString(path)
        return w.framedPacket()
    }

    public static func makeSetStat(requestId: UInt32, path: String, attributes: SFTPFileAttributes) -> Data {
        var w = SFTPByteWriter()
        w.writeUInt8(SFTPPacketType.setstat.rawValue)
        w.writeUInt32(requestId)
        w.writeString(path)
        w.writeAttributes(attributes)
        return w.framedPacket()
    }

    public static func makeMkdir(requestId: UInt32, path: String, permissions: UInt32 = 0o755) -> Data {
        var w = SFTPByteWriter()
        w.writeUInt8(SFTPPacketType.mkdir.rawValue)
        w.writeUInt32(requestId)
        w.writeString(path)
        w.writeAttributes(SFTPFileAttributes(permissions: permissions))
        return w.framedPacket()
    }

    public static func makeRemove(requestId: UInt32, path: String) -> Data {
        var w = SFTPByteWriter()
        w.writeUInt8(SFTPPacketType.remove.rawValue)
        w.writeUInt32(requestId)
        w.writeString(path)
        return w.framedPacket()
    }

    public static func makeRmdir(requestId: UInt32, path: String) -> Data {
        var w = SFTPByteWriter()
        w.writeUInt8(SFTPPacketType.rmdir.rawValue)
        w.writeUInt32(requestId)
        w.writeString(path)
        return w.framedPacket()
    }

    public static func makeRename(requestId: UInt32, oldPath: String, newPath: String, replace: Bool = false) -> Data {
        var w = SFTPByteWriter()
        w.writeUInt8(replace ? SFTPPacketType.extended.rawValue : SFTPPacketType.rename.rawValue)
        w.writeUInt32(requestId)
        if replace { w.writeString("posix-rename@openssh.com") }
        w.writeString(oldPath)
        w.writeString(newPath)
        return w.framedPacket()
    }

    public static func makeOpen(
        requestId: UInt32,
        path: String,
        flags: SFTPOpenFlags,
        attributes: SFTPFileAttributes = SFTPFileAttributes()
    ) -> Data {
        var w = SFTPByteWriter()
        w.writeUInt8(SFTPPacketType.open.rawValue)
        w.writeUInt32(requestId)
        w.writeString(path)
        w.writeUInt32(flags.rawValue)
        w.writeAttributes(attributes)
        return w.framedPacket()
    }

    public static func makeRead(requestId: UInt32, handle: Data, offset: UInt64, length: UInt32) -> Data {
        var w = SFTPByteWriter()
        w.writeUInt8(SFTPPacketType.read.rawValue)
        w.writeUInt32(requestId)
        w.writeBytes(handle)
        w.writeUInt64(offset)
        w.writeUInt32(length)
        return w.framedPacket()
    }

    public static func makeWrite(requestId: UInt32, handle: Data, offset: UInt64, data: Data) -> Data {
        var w = SFTPByteWriter(capacity: 32 + data.count)
        w.writeUInt8(SFTPPacketType.write.rawValue)
        w.writeUInt32(requestId)
        w.writeBytes(handle)
        w.writeUInt64(offset)
        w.writeBytes(data)
        return w.framedPacket()
    }
}
