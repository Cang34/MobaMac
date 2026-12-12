import Foundation
import Network

/// Pure Swift RFC 854 Telnet protocol parser & responder supporting ECHO, SGA, TTYPE, and NAWS.
public final class TelnetProtocolProcessor: @unchecked Sendable {
    public static let iac: UInt8 = 255
    public static let dont: UInt8 = 254
    public static let `do`: UInt8 = 253
    public static let wont: UInt8 = 252
    public static let will: UInt8 = 251
    public static let sb: UInt8 = 250
    public static let se: UInt8 = 240

    public static let optEcho: UInt8 = 1
    public static let optSGA: UInt8 = 3
    public static let optTTYPE: UInt8 = 24
    public static let optNAWS: UInt8 = 31

    private enum ParseState {
        case data
        case iac
        case command(UInt8)
        case subnegotiation
        case subnegotiationIAC
    }

    private let lock = NSLock()
    private var state: ParseState = .data
    private var sbBuffer: [UInt8] = []
    private var terminalType: String
    private var cols: UInt16 = 120
    private var rows: UInt16 = 36
    private var nawsAgreed: Bool = false

    public init(terminalType: String = "xterm-256color") {
        self.terminalType = terminalType
    }

    public func updateWindowSize(cols: Int, rows: Int) -> Data? {
        lock.withLock {
            self.cols = UInt16(clamping: max(20, cols))
            self.rows = UInt16(clamping: max(5, rows))
            guard nawsAgreed else { return nil }
            return Self.buildNAWSPacket(cols: self.cols, rows: self.rows)
        }
    }

    /// Processes raw incoming bytes from the TCP socket.
    /// Returns `(cleanTerminalData, telnetControlRepliesToSend)`.
    public func processIncoming(_ raw: Data) -> (output: Data, replies: Data) {
        lock.withLock {
            var output = Data()
            var replies = Data()
            output.reserveCapacity(raw.count)

            for byte in raw {
                switch state {
                case .data:
                    if byte == Self.iac {
                        state = .iac
                    } else {
                        output.append(byte)
                    }

                case .iac:
                    switch byte {
                    case Self.iac:
                        output.append(Self.iac)
                        state = .data
                    case Self.will, Self.wont, Self.do, Self.dont:
                        state = .command(byte)
                    case Self.sb:
                        sbBuffer.removeAll(keepingCapacity: true)
                        state = .subnegotiation
                    default:
                        state = .data
                    }

                case .command(let cmd):
                    handleOptionCommand(cmd: cmd, option: byte, replies: &replies)
                    state = .data

                case .subnegotiation:
                    if byte == Self.iac {
                        state = .subnegotiationIAC
                    } else if sbBuffer.count < 512 {
                        sbBuffer.append(byte)
                    }

                case .subnegotiationIAC:
                    if byte == Self.se {
                        handleSubnegotiation(sbBuffer, replies: &replies)
                        sbBuffer.removeAll(keepingCapacity: true)
                        state = .data
                    } else if byte == Self.iac {
                        sbBuffer.append(Self.iac)
                        state = .subnegotiation
                    } else {
                        state = .data
                    }
                }
            }

            return (output, replies)
        }
    }

    /// Escapes outgoing `0xFF` bytes as `IAC IAC` per RFC 854.
    public static func escapeOutgoing(_ data: Data) -> Data {
        guard data.contains(iac) else { return data }
        var escaped = Data()
        escaped.reserveCapacity(data.count + 4)
        for b in data {
            escaped.append(b)
            if b == iac {
                escaped.append(iac)
            }
        }
        return escaped
    }

    private func handleOptionCommand(cmd: UInt8, option: UInt8, replies: inout Data) {
        switch cmd {
        case Self.will:
            if option == Self.optEcho || option == Self.optSGA {
                replies.append(contentsOf: [Self.iac, Self.do, option])
            } else {
                replies.append(contentsOf: [Self.iac, Self.dont, option])
            }
        case Self.do:
            if option == Self.optSGA || option == Self.optTTYPE {
                replies.append(contentsOf: [Self.iac, Self.will, option])
            } else if option == Self.optNAWS {
                nawsAgreed = true
                replies.append(contentsOf: [Self.iac, Self.will, Self.optNAWS])
                replies.append(Self.buildNAWSPacket(cols: cols, rows: rows))
            } else {
                replies.append(contentsOf: [Self.iac, Self.wont, option])
            }
        case Self.wont:
            replies.append(contentsOf: [Self.iac, Self.dont, option])
        case Self.dont:
            replies.append(contentsOf: [Self.iac, Self.wont, option])
        default:
            break
        }
    }

    private func handleSubnegotiation(_ payload: [UInt8], replies: inout Data) {
        // IAC SB TTYPE SEND(1) IAC SE -> IAC SB TTYPE IS(0) <term> IAC SE
        if payload.count >= 2, payload[0] == Self.optTTYPE, payload[1] == 1 {
            replies.append(contentsOf: [Self.iac, Self.sb, Self.optTTYPE, 0])
            replies.append(contentsOf: terminalType.utf8)
            replies.append(contentsOf: [Self.iac, Self.se])
        }
    }

    private static func buildNAWSPacket(cols: UInt16, rows: UInt16) -> Data {
        var bytes: [UInt8] = [iac, sb, optNAWS]
        let dims: [UInt8] = [
            UInt8((cols >> 8) & 0xFF),
            UInt8(cols & 0xFF),
            UInt8((rows >> 8) & 0xFF),
            UInt8(rows & 0xFF)
        ]
        for b in dims {
            bytes.append(b)
            if b == iac { bytes.append(iac) }
        }
        bytes.append(contentsOf: [iac, se])
        return Data(bytes)
    }
}

/// Pure Swift Telnet transport backed by Apple's `Network.framework` (`NWConnection`).
public final class TelnetTransport: @unchecked Sendable {
    public typealias StateHandler = @Sendable (Bool, String?) -> Void
    public typealias DataHandler = @Sendable (Data) -> Void

    private let options: TelnetOptions
    private let processor = TelnetProtocolProcessor()
    private let queue = DispatchQueue(label: "com.mobamac.telnet.nw", qos: .userInteractive)
    private let onData: DataHandler
    private let onStateChange: StateHandler

    private var connection: NWConnection?
    private let lock = NSLock()
    private var isStopped = false

    public init(
        options: TelnetOptions,
        onData: @escaping DataHandler,
        onStateChange: @escaping StateHandler
    ) {
        self.options = options
        self.onData = onData
        self.onStateChange = onStateChange
    }

    deinit {
        disconnect()
    }

    public func connect() {
        let host = NWEndpoint.Host(options.host.trimmingCharacters(in: .whitespacesAndNewlines))
        let port = NWEndpoint.Port(rawValue: UInt16(clamping: options.port)) ?? NWEndpoint.Port(integerLiteral: 23)

        let conn = NWConnection(host: host, port: port, using: .tcp)
        lock.withLock {
            self.connection = conn
            self.isStopped = false
        }

        conn.stateUpdateHandler = { [weak self] state in
            guard let self else { return }
            switch state {
            case .ready:
                self.onStateChange(true, nil)
                self.receiveNext()
            case .failed(let error):
                self.onStateChange(false, error.localizedDescription)
                self.disconnect()
            case .cancelled:
                self.onStateChange(false, nil)
            default:
                break
            }
        }
        conn.start(queue: queue)
    }

    public func sendUserInput(_ data: Data) {
        let escaped = TelnetProtocolProcessor.escapeOutgoing(data)
        sendRaw(escaped)
    }

    public func resize(cols: Int, rows: Int) {
        if let packet = processor.updateWindowSize(cols: cols, rows: rows) {
            sendRaw(packet)
        }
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

    private func sendRaw(_ data: Data) {
        guard !data.isEmpty else { return }
        let conn = lock.withLock { connection }
        conn?.send(content: data, completion: .contentProcessed { _ in })
    }

    private func receiveNext() {
        let conn = lock.withLock { connection }
        conn?.receive(minimumIncompleteLength: 1, maximumLength: 16384) { [weak self] data, _, isComplete, error in
            guard let self else { return }
            if let data, !data.isEmpty {
                let (clean, replies) = self.processor.processIncoming(data)
                if !replies.isEmpty {
                    self.sendRaw(replies)
                }
                if !clean.isEmpty {
                    self.onData(clean)
                }
            }
            if isComplete || error != nil {
                self.onStateChange(false, error?.localizedDescription)
                self.disconnect()
                return
            }
            let stopped = self.lock.withLock { self.isStopped }
            if !stopped {
                self.receiveNext()
            }
        }
    }
}
