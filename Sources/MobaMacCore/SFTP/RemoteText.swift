import Foundation

/// The editor must be able to round-trip the source bytes before offering a save.
public struct RemoteText: Sendable {
    public let text: String
    public let encoding: String.Encoding
    public var label: String { encoding == .utf8 ? "UTF-8" : "ISO-8859-1（推测）" }

    public init(_ data: Data) throws {
        let encoding: String.Encoding = String(data: data, encoding: .utf8) == nil ? .isoLatin1 : .utf8
        guard !data.contains(0), let text = String(data: data, encoding: encoding),
              text.data(using: encoding) == data else {
            throw SFTPError.protocolError("文件编码无法无损读取，请下载后编辑")
        }
        self.text = text
        self.encoding = encoding
    }

    public func encode(_ newText: String) throws -> Data {
        guard let data = newText.data(using: encoding, allowLossyConversion: false) else {
            throw SFTPError.protocolError("修改包含原编码无法表示的字符，未覆盖远端文件")
        }
        return data
    }
}

/// Check the bytes as well as metadata. Two saves may share the same SFTP v3 timestamp.
public actor RemoteTextRevision {
    private var original: Data
    public init(original: Data) { self.original = original }

    public func save(_ data: Data, to path: String, using client: SFTPClient) async throws {
        guard data != original else { return }
        let attrs = try await client.stat(path, followSymlinks: false)
        guard try await client.readFileToData(path) == original else {
            throw SFTPError.protocolError("远端文件已修改。请先复制当前修改并重新打开文件")
        }
        try await client.writeData(data, to: path, expected: attrs)
        original = data
    }
}

/// Serialize external saves for one document. If the editor saves again, send its latest contents next.
public actor RemoteEditUploader {
    private var baseline: SFTPFileAttributes
    private var busy = false
    private var changedAgain = false

    public init(original: SFTPFileAttributes) { baseline = original }

    public func upload(_ session: RemoteEditSession, using client: SFTPClient) async throws -> Bool {
        if busy { changedAgain = true; return false }
        busy = true
        defer { busy = false }
        repeat {
            changedAgain = false
            try await client.uploadFile(localURL: session.localURL, remotePath: session.remotePath, expected: baseline)
            baseline = try await client.stat(session.remotePath, followSymlinks: false)
        } while changedAgain
        return true
    }
}
