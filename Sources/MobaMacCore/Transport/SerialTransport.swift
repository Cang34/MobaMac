import Darwin
import Foundation
import IOKit
import IOKit.serial

public struct SerialPortInfo: Identifiable, Equatable, Hashable, Sendable {
    public var id: String { devicePath }
    public let devicePath: String
    public let displayName: String

    public init(devicePath: String, displayName: String) {
        self.devicePath = devicePath
        self.displayName = displayName
    }
}

public enum SerialPortEnumerator {
    /// Discovers macOS `/dev/cu.*` serial devices via IOKit (with `/dev` fallback).
    public static func availablePorts() -> [SerialPortInfo] {
        var found: [SerialPortInfo] = []
        var seen = Set<String>()

        if let matching = IOServiceMatching(kIOSerialBSDServiceValue) {
            var iterator: io_iterator_t = 0
            if IOServiceGetMatchingServices(kIOMainPortDefault, matching, &iterator) == KERN_SUCCESS {
                defer { IOObjectRelease(iterator) }
                var service = IOIteratorNext(iterator)
                while service != 0 {
                    defer {
                        IOObjectRelease(service)
                        service = IOIteratorNext(iterator)
                    }
                    if let calloutRef = IORegistryEntryCreateCFProperty(
                        service,
                        kIOCalloutDeviceKey as CFString,
                        kCFAllocatorDefault,
                        0
                    )?.takeRetainedValue() as? String {
                        guard !seen.contains(calloutRef) else { continue }
                        seen.insert(calloutRef)
                        let ttyName = (IORegistryEntryCreateCFProperty(
                            service,
                            kIOTTYDeviceKey as CFString,
                            kCFAllocatorDefault,
                            0
                        )?.takeRetainedValue() as? String) ?? URL(fileURLWithPath: calloutRef).lastPathComponent
                        found.append(SerialPortInfo(devicePath: calloutRef, displayName: ttyName))
                    }
                }
            }
        }

        // Fallback scan of /dev/cu.*
        if let devItems = try? FileManager.default.contentsOfDirectory(atPath: "/dev") {
            for item in devItems where item.hasPrefix("cu.") {
                let path = "/dev/\(item)"
                if !seen.contains(path) {
                    seen.insert(path)
                    found.append(SerialPortInfo(devicePath: path, displayName: item))
                }
            }
        }

        // Prioritize USB serial adapters ahead of Bluetooth virtual ports
        return found.sorted { lhs, rhs in
            let lUSB = lhs.devicePath.lowercased().contains("usb")
            let rUSB = rhs.devicePath.lowercased().contains("usb")
            if lUSB != rUSB { return lUSB }
            return lhs.devicePath < rhs.devicePath
        }
    }
}

public enum SerialTransportError: LocalizedError, Sendable {
    case invalidDevicePath
    case openFailed(String, Int32)
    case configurationFailed(Int32)

    public var errorDescription: String? {
        switch self {
        case .invalidDevicePath:
            return "请选择有效的串口设备路径（如 /dev/cu.usbserial-*）"
        case .openFailed(let path, let err):
            return "无法打开串口 \(path)：\(String(cString: strerror(err)))"
        case .configurationFailed(let err):
            return "配置串口参数失败：\(String(cString: strerror(err)))"
        }
    }
}

/// Native POSIX termios + macOS IOSSIOSPEED serial console transport.
public final class SerialTransport: @unchecked Sendable {
    public typealias DataHandler = @Sendable (Data) -> Void
    public typealias CloseHandler = @Sendable (String?) -> Void

    private let options: SerialOptions
    private let onData: DataHandler
    private let onClose: CloseHandler
    private let queue = DispatchQueue(label: "com.mobamac.serial.io", qos: .userInteractive)
    private let lock = NSLock()

    private var fd: Int32 = -1
    private var readSource: DispatchSourceRead?
    private var isClosed = false

    // macOS IOSSIOSPEED ioctl constant: _IOW('T', 2, speed_t) where speed_t is UInt (8 bytes on arm64)
    private static let iossiospeed: UInt = 0x8008_5402

    public init(
        options: SerialOptions,
        onData: @escaping DataHandler,
        onClose: @escaping CloseHandler
    ) {
        self.options = options
        self.onData = onData
        self.onClose = onClose
    }

    deinit {
        disconnect()
    }

    public func connect() throws {
        let path = options.devicePath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !path.isEmpty else { throw SerialTransportError.invalidDevicePath }

        let opened = open(path, O_RDWR | O_NOCTTY | O_NONBLOCK)
        guard opened >= 0 else {
            throw SerialTransportError.openFailed(path, errno)
        }

        // Exclusive access where supported
        _ = ioctl(opened, UInt(TIOCEXCL))

        var tio = termios()
        guard tcgetattr(opened, &tio) == 0 else {
            let e = errno
            close(opened)
            throw SerialTransportError.configurationFailed(e)
        }

        cfmakeraw(&tio)
        tio.c_cflag |= tcflag_t(CREAD | CLOCAL)

        // Data bits
        tio.c_cflag &= ~tcflag_t(CSIZE)
        switch options.dataBits {
        case 5: tio.c_cflag |= tcflag_t(CS5)
        case 6: tio.c_cflag |= tcflag_t(CS6)
        case 7: tio.c_cflag |= tcflag_t(CS7)
        default: tio.c_cflag |= tcflag_t(CS8)
        }

        // Parity
        switch options.parity {
        case .none:
            tio.c_cflag &= ~tcflag_t(PARENB | PARODD)
        case .even:
            tio.c_cflag |= tcflag_t(PARENB)
            tio.c_cflag &= ~tcflag_t(PARODD)
        case .odd:
            tio.c_cflag |= tcflag_t(PARENB | PARODD)
        }

        // Stop bits
        if options.stopBits == 2 {
            tio.c_cflag |= tcflag_t(CSTOPB)
        } else {
            tio.c_cflag &= ~tcflag_t(CSTOPB)
        }

        // Flow control
        tio.c_cflag &= ~tcflag_t(CRTSCTS)
        tio.c_iflag &= ~tcflag_t(IXON | IXOFF | IXANY)
        switch options.flowControl {
        case .none:
            break
        case .hardwareRTSCTS:
            tio.c_cflag |= tcflag_t(CRTSCTS)
        case .softwareXONXOFF:
            tio.c_iflag |= tcflag_t(IXON | IXOFF)
        }

        // Standard baud rate first (fallback to 115200 then override with IOSSIOSPEED)
        let standardSpeed = speed_t(min(options.baudRate, 230400))
        _ = cfsetspeed(&tio, standardSpeed)

        guard tcsetattr(opened, TCSANOW, &tio) == 0 else {
            let e = errno
            close(opened)
            throw SerialTransportError.configurationFailed(e)
        }

        // Set exact baud rate (supports 460800, 921600, custom rates on macOS)
        var customSpeed = speed_t(options.baudRate)
        _ = ioctl(opened, Self.iossiospeed, &customSpeed)

        lock.withLock {
            self.fd = opened
            self.isClosed = false
        }

        let source = DispatchSource.makeReadSource(fileDescriptor: opened, queue: queue)
        source.setEventHandler { [weak self] in
            self?.readAvailableBytes()
        }
        source.setCancelHandler {
            close(opened)
        }
        source.resume()

        lock.withLock {
            self.readSource = source
        }
    }

    public func send(_ data: Data) {
        let currentFD = lock.withLock { fd }
        guard currentFD >= 0, !data.isEmpty else { return }
        queue.async {
            data.withUnsafeBytes { raw in
                guard let base = raw.baseAddress else { return }
                var offset = 0
                while offset < data.count {
                    let n = write(currentFD, base.advanced(by: offset), data.count - offset)
                    if n > 0 {
                        offset += n
                    } else if n < 0 && (errno == EINTR || errno == EAGAIN) {
                        usleep(1000)
                    } else {
                        break
                    }
                }
            }
        }
    }

    public func disconnect() {
        let sourceToCancel: DispatchSourceRead? = lock.withLock {
            if isClosed { return nil }
            isClosed = true
            fd = -1
            let s = readSource
            readSource = nil
            return s
        }
        sourceToCancel?.cancel()
    }

    private func readAvailableBytes() {
        let currentFD = lock.withLock { fd }
        guard currentFD >= 0 else { return }

        var buffer = [UInt8](repeating: 0, count: 4096)
        while true {
            let n = read(currentFD, &buffer, buffer.count)
            if n > 0 {
                onData(Data(buffer[0..<n]))
            } else if n == 0 {
                disconnect()
                onClose("串口设备已断开")
                return
            } else {
                if errno == EAGAIN || errno == EWOULDBLOCK {
                    return
                }
                if errno == EINTR { continue }
                let msg = String(cString: strerror(errno))
                disconnect()
                onClose(msg)
                return
            }
        }
    }
}
