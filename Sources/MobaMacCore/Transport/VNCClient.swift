import CommonCrypto
import CoreGraphics
import Foundation
import Network

public enum VNCClientState: Equatable, Sendable {
    case idle
    case connecting
    case authenticating
    case connected(desktopName: String, width: Int, height: Int)
    case disconnected(String?)
}

public enum VNCAuthCrypto {
    /// RFB VNC Authentication (Security Type 2): DES-ECB encrypts the 16-byte server challenge
    /// using the password padded/truncated to 8 bytes with each byte's bit order reversed per RFC 6143.
    public static func encryptChallenge(_ challenge: Data, password: String) -> Data? {
        guard challenge.count == 16 else { return nil }
        var key = [UInt8](repeating: 0, count: 8)
        let pwdBytes = Array(password.utf8)
        for i in 0..<min(8, pwdBytes.count) {
            key[i] = reverseBits(pwdBytes[i])
        }

        var output = [UInt8](repeating: 0, count: 16)
        var outLength: size_t = 0
        let status = challenge.withUnsafeBytes { inPtr in
            CCCrypt(
                CCOperation(kCCEncrypt),
                CCAlgorithm(kCCAlgorithmDES),
                CCOptions(kCCOptionECBMode),
                key,
                kCCKeySizeDES,
                nil,
                inPtr.baseAddress,
                16,
                &output,
                16,
                &outLength
            )
        }
        guard status == kCCSuccess, outLength == 16 else { return nil }
        return Data(output)
    }

    public static func reverseBits(_ byte: UInt8) -> UInt8 {
        var b = byte
        b = (b & 0xF0) >> 4 | (b & 0x0F) << 4
        b = (b & 0xCC) >> 2 | (b & 0x33) << 2
        b = (b & 0xAA) >> 1 | (b & 0x55) << 1
        return b
    }
}

/// Pure Swift RFB 3.3 / 3.8 VNC client over `Network.framework` rendering directly to a 32-bit BGRA `CGImage`.
public final class VNCClient: @unchecked Sendable {
    public typealias StateCallback = @Sendable (VNCClientState) -> Void
    public typealias FrameCallback = @Sendable (CGImage) -> Void
    public typealias ClipboardCallback = @Sendable (String) -> Void
    public typealias PasswordProvider = @Sendable () async -> String?

    private let options: VNCOptions
    private let onState: StateCallback
    private let onFrame: FrameCallback
    private let onClipboard: ClipboardCallback
    private let passwordProvider: PasswordProvider

    private let queue = DispatchQueue(label: "com.mobamac.vnc.rfb", qos: .userInteractive)
    private let lock = NSLock()
    private var connection: NWConnection?
    private var isStopped = false
    private var rfbMinorVersion = 8

    // Framebuffer (32-bit BGRA, 4 bytes per pixel)
    private var fbWidth: Int = 0
    private var fbHeight: Int = 0
    private var framebuffer: [UInt8] = []
    private var desktopName: String = ""

    public init(
        options: VNCOptions,
        passwordProvider: @escaping PasswordProvider,
        onState: @escaping StateCallback,
        onFrame: @escaping FrameCallback,
        onClipboard: @escaping ClipboardCallback
    ) {
        self.options = options
        self.passwordProvider = passwordProvider
        self.onState = onState
        self.onFrame = onFrame
        self.onClipboard = onClipboard
    }

    deinit {
        disconnect()
    }

    public func connect() {
        let host = NWEndpoint.Host(options.host.trimmingCharacters(in: .whitespacesAndNewlines))
        let port = NWEndpoint.Port(rawValue: UInt16(clamping: options.port)) ?? NWEndpoint.Port(integerLiteral: 5900)
        let conn = NWConnection(host: host, port: port, using: .tcp)

        lock.withLock {
            self.connection = conn
            self.isStopped = false
        }
        onState(.connecting)

        conn.stateUpdateHandler = { [weak self] state in
            guard let self else { return }
            switch state {
            case .ready:
                Task.detached(priority: .userInitiated) { [weak self] in
                    await self?.runRFBSession()
                }
            case .failed(let err):
                self.onState(.disconnected(err.localizedDescription))
                self.disconnect()
            case .cancelled:
                break
            default:
                break
            }
        }
        conn.start(queue: queue)
    }

    public func disconnect() {
        let conn: NWConnection? = lock.withLock {
            if isStopped { return nil }
            isStopped = true
            let c = connection
            connection = nil
            return c
        }
        conn?.stateUpdateHandler = nil
        conn?.cancel()
    }

    // MARK: - Client Input Events

    public func sendPointerEvent(x: Int, y: Int, buttonMask: UInt8) {
        guard !options.viewOnly else { return }
        let clampedX = UInt16(clamping: max(0, min(max(0, fbWidth - 1), x)))
        let clampedY = UInt16(clamping: max(0, min(max(0, fbHeight - 1), y)))
        var packet = Data(capacity: 6)
        packet.append(5) // PointerEvent
        packet.append(buttonMask)
        packet.append(UInt8((clampedX >> 8) & 0xFF))
        packet.append(UInt8(clampedX & 0xFF))
        packet.append(UInt8((clampedY >> 8) & 0xFF))
        packet.append(UInt8(clampedY & 0xFF))
        sendAsync(packet)
    }

    public func sendKeyEvent(keysym: UInt32, isDown: Bool) {
        guard !options.viewOnly else { return }
        var packet = Data(capacity: 8)
        packet.append(4) // KeyEvent
        packet.append(isDown ? 1 : 0)
        packet.append(contentsOf: [0, 0])
        packet.append(UInt8((keysym >> 24) & 0xFF))
        packet.append(UInt8((keysym >> 16) & 0xFF))
        packet.append(UInt8((keysym >> 8) & 0xFF))
        packet.append(UInt8(keysym & 0xFF))
        sendAsync(packet)
    }

    public func sendClientCutText(_ text: String) {
        guard !options.viewOnly else { return }
        let bytes = Array(text.data(using: .isoLatin1) ?? Data(text.utf8))
        let len = UInt32(bytes.count)
        var packet = Data(capacity: 8 + bytes.count)
        packet.append(6) // ClientCutText
        packet.append(contentsOf: [0, 0, 0])
        packet.append(UInt8((len >> 24) & 0xFF))
        packet.append(UInt8((len >> 16) & 0xFF))
        packet.append(UInt8((len >> 8) & 0xFF))
        packet.append(UInt8(len & 0xFF))
        packet.append(contentsOf: bytes)
        sendAsync(packet)
    }

    // MARK: - RFB Session Loop

    private func runRFBSession() async {
        do {
            // 1. ProtocolVersion (12 bytes: "RFB 003.008\n")
            let serverVersionData = try await readExact(12)
            let versionStr = String(data: serverVersionData, encoding: .ascii) ?? ""
            guard versionStr.hasPrefix("RFB ") else {
                throw NSError(domain: "VNC", code: 1, userInfo: [NSLocalizedDescriptionKey: "无效的 RFB 协议握手"])
            }
            if versionStr.contains("003.003") {
                rfbMinorVersion = 3
                try await writeExact(Data("RFB 003.003\n".utf8))
            } else {
                rfbMinorVersion = 8
                try await writeExact(Data("RFB 003.008\n".utf8))
            }

            // 2. Security Negotiation
            onState(.authenticating)
            let chosenSecurity: UInt8
            if rfbMinorVersion >= 7 {
                let countData = try await readExact(1)
                let count = Int(countData[0])
                if count == 0 {
                    let reason = try await readReasonString()
                    throw NSError(domain: "VNC", code: 2, userInfo: [NSLocalizedDescriptionKey: reason])
                }
                let types = Array(try await readExact(count))
                if types.contains(1) {
                    chosenSecurity = 1 // None
                } else if types.contains(2) {
                    chosenSecurity = 2 // VNC Authentication
                } else {
                    throw NSError(domain: "VNC", code: 3, userInfo: [NSLocalizedDescriptionKey: "服务器仅支持不兼容的 VNC 安全类型：\(types)"])
                }
                try await writeExact(Data([chosenSecurity]))
            } else {
                let secType = readUInt32BE(try await readExact(4))
                if secType == 0 {
                    let reason = try await readReasonString()
                    throw NSError(domain: "VNC", code: 2, userInfo: [NSLocalizedDescriptionKey: reason])
                }
                chosenSecurity = UInt8(clamping: secType)
            }

            if chosenSecurity == 2 {
                let challenge = try await readExact(16)
                guard let pwd = await passwordProvider(),
                      let encrypted = VNCAuthCrypto.encryptChallenge(challenge, password: pwd) else {
                    throw NSError(domain: "VNC", code: 4, userInfo: [NSLocalizedDescriptionKey: "已取消 VNC 密码认证"])
                }
                try await writeExact(encrypted)
            }

            if rfbMinorVersion >= 8 || chosenSecurity == 2 {
                let resultCode = readUInt32BE(try await readExact(4))
                if resultCode != 0 {
                    let reason = (rfbMinorVersion >= 8) ? (try? await readReasonString()) ?? "认证失败" : "VNC 密码错误"
                    throw NSError(domain: "VNC", code: 5, userInfo: [NSLocalizedDescriptionKey: reason])
                }
            }

            // 3. ClientInit & ServerInit
            try await writeExact(Data([options.sharedSession ? 1 : 0]))
            let serverInitHeader = try await readExact(24)
            let width = Int(readUInt16BE(serverInitHeader, offset: 0))
            let height = Int(readUInt16BE(serverInitHeader, offset: 2))
            let nameLen = Int(readUInt32BE(serverInitHeader, offset: 20))
            let nameData = nameLen > 0 ? try await readExact(min(nameLen, 4096)) : Data()
            let name = String(data: nameData, encoding: .utf8) ?? options.host

            allocateFramebuffer(width: width, height: height, name: name)
            onState(.connected(desktopName: name, width: width, height: height))

            // 4. SetPixelFormat: 32-bit BGRA little-endian (matches CoreGraphics byteOrder32Little + premultipliedFirst/noneSkipFirst)
            var setPF = Data(capacity: 20)
            setPF.append(contentsOf: [0, 0, 0, 0]) // msgType=0 + 3 padding
            setPF.append(32) // bits-per-pixel
            setPF.append(24) // depth
            setPF.append(0)  // big-endian-flag = 0 (little-endian)
            setPF.append(1)  // true-colour-flag = 1
            setPF.append(contentsOf: [0, 255, 0, 255, 0, 255]) // red/green/blue max = 255
            setPF.append(16) // red-shift (B=0, G=8, R=16, X=24 in little-endian => BGRA bytes)
            setPF.append(8)  // green-shift
            setPF.append(0)  // blue-shift
            setPF.append(contentsOf: [0, 0, 0]) // padding
            try await writeExact(setPF)

            // 5. SetEncodings: CopyRect(1), Raw(0), DesktopSize(-223)
            let encodings: [Int32] = [1, 0, -223]
            var setEnc = Data(capacity: 4 + encodings.count * 4)
            setEnc.append(contentsOf: [2, 0, 0, UInt8(encodings.count)])
            for enc in encodings {
                let u = UInt32(bitPattern: enc)
                setEnc.append(UInt8((u >> 24) & 0xFF))
                setEnc.append(UInt8((u >> 16) & 0xFF))
                setEnc.append(UInt8((u >> 8) & 0xFF))
                setEnc.append(UInt8(u & 0xFF))
            }
            try await writeExact(setEnc)

            // 6. Request full initial framebuffer, then loop incremental updates
            try await sendFramebufferUpdateRequest(incremental: false)

            while !lock.withLock({ isStopped }) {
                let msgType = (try await readExact(1))[0]
                switch msgType {
                case 0: // FramebufferUpdate
                    _ = try await readExact(1) // padding
                    let rectCount = Int(readUInt16BE(try await readExact(2), offset: 0))
                    var dirty = false
                    for _ in 0..<rectCount {
                        let rectHdr = try await readExact(12)
                        let rx = Int(readUInt16BE(rectHdr, offset: 0))
                        let ry = Int(readUInt16BE(rectHdr, offset: 2))
                        let rw = Int(readUInt16BE(rectHdr, offset: 4))
                        let rh = Int(readUInt16BE(rectHdr, offset: 6))
                        let encoding = Int32(bitPattern: readUInt32BE(rectHdr, offset: 8))

                        if encoding == -223 {
                            // DesktopSize pseudo-encoding
                            allocateFramebuffer(width: rw, height: rh, name: desktopName)
                            onState(.connected(desktopName: desktopName, width: rw, height: rh))
                            dirty = true
                        } else if encoding == 0 {
                            // Raw encoding (4 bytes per pixel)
                            let byteCount = rw * rh * 4
                            let pixels = try await readExact(byteCount)
                            blitRawRect(x: rx, y: ry, w: rw, h: rh, data: pixels)
                            dirty = true
                        } else if encoding == 1 {
                            // CopyRect
                            let src = try await readExact(4)
                            let sx = Int(readUInt16BE(src, offset: 0))
                            let sy = Int(readUInt16BE(src, offset: 2))
                            copyRect(srcX: sx, srcY: sy, dstX: rx, dstY: ry, w: rw, h: rh)
                            dirty = true
                        }
                    }
                    if dirty, let image = makeCGImage() {
                        onFrame(image)
                    }
                    try await sendFramebufferUpdateRequest(incremental: true)

                case 1: // SetColourMapEntries (skip)
                    let hdr = try await readExact(5)
                    let count = Int(readUInt16BE(hdr, offset: 3))
                    _ = try await readExact(count * 6)

                case 2: // Bell
                    break

                case 3: // ServerCutText
                    let hdr = try await readExact(7)
                    let len = Int(readUInt32BE(hdr, offset: 3))
                    if len > 0 && len < 1_048_576 {
                        let textData = try await readExact(len)
                        if let text = String(data: textData, encoding: .utf8) ?? String(data: textData, encoding: .isoLatin1) {
                            onClipboard(text)
                        }
                    }

                default:
                    throw NSError(domain: "VNC", code: 6, userInfo: [NSLocalizedDescriptionKey: "未知的 RFB 服务器消息类型：\(msgType)"])
                }
            }
        } catch {
            if !lock.withLock({ isStopped }) {
                onState(.disconnected(error.localizedDescription))
                disconnect()
            }
        }
    }

    private func sendFramebufferUpdateRequest(incremental: Bool) async throws {
        var pkt = Data(capacity: 10)
        pkt.append(3)
        pkt.append(incremental ? 1 : 0)
        pkt.append(contentsOf: [0, 0, 0, 0])
        let w = UInt16(clamping: fbWidth)
        let h = UInt16(clamping: fbHeight)
        pkt.append(UInt8((w >> 8) & 0xFF))
        pkt.append(UInt8(w & 0xFF))
        pkt.append(UInt8((h >> 8) & 0xFF))
        pkt.append(UInt8(h & 0xFF))
        try await writeExact(pkt)
    }

    private func allocateFramebuffer(width: Int, height: Int, name: String) {
        let safeW = max(1, min(width, 7680))
        let safeH = max(1, min(height, 4320))
        fbWidth = safeW
        fbHeight = safeH
        desktopName = name
        framebuffer = [UInt8](repeating: 0, count: safeW * safeH * 4)
    }

    private func blitRawRect(x: Int, y: Int, w: Int, h: Int, data: Data) {
        guard w > 0, h > 0, x >= 0, y >= 0, x + w <= fbWidth, y + h <= fbHeight else { return }
        data.withUnsafeBytes { raw in
            guard let srcBase = raw.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return }
            framebuffer.withUnsafeMutableBufferPointer { dstBuf in
                guard let dstBase = dstBuf.baseAddress else { return }
                let rowBytes = w * 4
                let stride = fbWidth * 4
                for row in 0..<h {
                    let dstOffset = (y + row) * stride + x * 4
                    let srcOffset = row * rowBytes
                    memcpy(dstBase.advanced(by: dstOffset), srcBase.advanced(by: srcOffset), rowBytes)
                }
            }
        }
    }

    private func copyRect(srcX: Int, srcY: Int, dstX: Int, dstY: Int, w: Int, h: Int) {
        guard w > 0, h > 0,
              srcX >= 0, srcY >= 0, srcX + w <= fbWidth, srcY + h <= fbHeight,
              dstX >= 0, dstY >= 0, dstX + w <= fbWidth, dstY + h <= fbHeight else { return }
        let stride = fbWidth * 4
        let rowBytes = w * 4
        var scratch = [UInt8](repeating: 0, count: rowBytes * h)
        framebuffer.withUnsafeBufferPointer { src in
            guard let srcBase = src.baseAddress else { return }
            for row in 0..<h {
                let sOff = (srcY + row) * stride + srcX * 4
                memcpy(&scratch[row * rowBytes], srcBase.advanced(by: sOff), rowBytes)
            }
        }
        framebuffer.withUnsafeMutableBufferPointer { dst in
            guard let dstBase = dst.baseAddress else { return }
            for row in 0..<h {
                let dOff = (dstY + row) * stride + dstX * 4
                memcpy(dstBase.advanced(by: dOff), &scratch[row * rowBytes], rowBytes)
            }
        }
    }

    private func makeCGImage() -> CGImage? {
        guard fbWidth > 0, fbHeight > 0 else { return nil }
        let data = Data(framebuffer)
        guard let provider = CGDataProvider(data: data as CFData) else { return nil }
        let bitmapInfo = CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        return CGImage(
            width: fbWidth,
            height: fbHeight,
            bitsPerComponent: 8,
            bitsPerPixel: 32,
            bytesPerRow: fbWidth * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: bitmapInfo,
            provider: provider,
            decode: nil,
            shouldInterpolate: true,
            intent: .defaultIntent
        )
    }

    // MARK: - Socket Stream Helpers

    private func readExact(_ length: Int) async throws -> Data {
        guard length > 0 else { return Data() }
        var collected = Data()
        collected.reserveCapacity(length)

        while collected.count < length {
            let remaining = length - collected.count
            let chunk: Data = try await withCheckedThrowingContinuation { cont in
                guard let conn = self.lock.withLock({ self.connection }) else {
                    cont.resume(throwing: NSError(domain: "VNC", code: 10, userInfo: [NSLocalizedDescriptionKey: "连接已关闭"]))
                    return
                }
                conn.receive(minimumIncompleteLength: 1, maximumLength: remaining) { data, _, isComplete, error in
                    if let error {
                        cont.resume(throwing: error)
                    } else if let data, !data.isEmpty {
                        cont.resume(returning: data)
                    } else if isComplete {
                        cont.resume(throwing: NSError(domain: "VNC", code: 11, userInfo: [NSLocalizedDescriptionKey: "远程主机关闭了 VNC 连接"]))
                    } else {
                        cont.resume(returning: Data())
                    }
                }
            }
            collected.append(chunk)
        }
        return collected
    }

    private func writeExact(_ data: Data) async throws {
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            guard let conn = self.lock.withLock({ self.connection }) else {
                cont.resume(throwing: NSError(domain: "VNC", code: 10, userInfo: [NSLocalizedDescriptionKey: "连接已关闭"]))
                return
            }
            conn.send(content: data, completion: .contentProcessed { error in
                if let error {
                    cont.resume(throwing: error)
                } else {
                    cont.resume()
                }
            })
        }
    }

    private func sendAsync(_ data: Data) {
        let conn = lock.withLock { connection }
        conn?.send(content: data, completion: .contentProcessed { _ in })
    }

    private func readReasonString() async throws -> String {
        let len = Int(readUInt32BE(try await readExact(4)))
        guard len > 0, len < 8192 else { return "VNC 握手失败" }
        let d = try await readExact(len)
        return String(data: d, encoding: .utf8) ?? "VNC 握手失败"
    }

    private func readUInt16BE(_ data: Data, offset: Int = 0) -> UInt16 {
        UInt16(data[data.startIndex + offset]) << 8 | UInt16(data[data.startIndex + offset + 1])
    }

    private func readUInt32BE(_ data: Data, offset: Int = 0) -> UInt32 {
        let s = data.startIndex + offset
        return (UInt32(data[s]) << 24) | (UInt32(data[s + 1]) << 16) | (UInt32(data[s + 2]) << 8) | UInt32(data[s + 3])
    }
}
