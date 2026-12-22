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
