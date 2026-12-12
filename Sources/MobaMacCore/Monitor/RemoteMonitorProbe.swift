import Foundation

public struct DiskMountUsage: Equatable, Hashable, Sendable, Identifiable {
    public var id: String { mountPoint }
    public let filesystem: String
    public let mountPoint: String
    public let totalBytes: UInt64
    public let usedBytes: UInt64
    public let usedPercent: Double

    public init(
        filesystem: String,
        mountPoint: String,
        totalBytes: UInt64,
        usedBytes: UInt64,
        usedPercent: Double
    ) {
        self.filesystem = filesystem
        self.mountPoint = mountPoint
        self.totalBytes = totalBytes
        self.usedBytes = usedBytes
        self.usedPercent = usedPercent
    }
}

public struct RawMonitorCounters: Sendable, Equatable {
    public let cpuTotal: UInt64
    public let cpuIdle: UInt64
    public let netRxBytes: UInt64
    public let netTxBytes: UInt64
    public let timestamp: Date

    public init(cpuTotal: UInt64, cpuIdle: UInt64, netRxBytes: UInt64, netTxBytes: UInt64, timestamp: Date = Date()) {
        self.cpuTotal = cpuTotal
        self.cpuIdle = cpuIdle
        self.netRxBytes = netRxBytes
        self.netTxBytes = netTxBytes
        self.timestamp = timestamp
    }
}

public struct RemoteSystemSnapshot: Equatable, Sendable {
    public let timestamp: Date
    public let hostname: String
    public let osPrettyName: String
    public let kernelVersion: String
    public let uptimeSeconds: TimeInterval
    public let cpuPercent: Double
    public let memoryUsedMB: Double
    public let memoryTotalMB: Double
    public let load1: Double
    public let load5: Double
    public let load15: Double
    public let rootDiskPercent: Double
    public let disks: [DiskMountUsage]
    public let netRxBytesPerSec: Double
    public let netTxBytesPerSec: Double

    public var memoryPercent: Double {
        guard memoryTotalMB > 0 else { return 0 }
        return min(100, max(0, (memoryUsedMB / memoryTotalMB) * 100.0))
    }

    public var formattedUptime: String {
        let total = Int(uptimeSeconds)
        let days = total / 86400
        let hours = (total % 86400) / 3600
        let minutes = (total % 3600) / 60
        if days > 0 {
            return "\(days)天 \(hours)小时 \(minutes)分"
        } else if hours > 0 {
            return "\(hours)小时 \(minutes)分"
        }
        return "\(minutes)分钟"
    }

    public init(
        timestamp: Date = Date(),
        hostname: String,
        osPrettyName: String,
        kernelVersion: String,
        uptimeSeconds: TimeInterval,
        cpuPercent: Double,
        memoryUsedMB: Double,
        memoryTotalMB: Double,
        load1: Double,
        load5: Double,
        load15: Double,
        rootDiskPercent: Double,
        disks: [DiskMountUsage],
        netRxBytesPerSec: Double,
        netTxBytesPerSec: Double
    ) {
        self.timestamp = timestamp
        self.hostname = hostname
        self.osPrettyName = osPrettyName
        self.kernelVersion = kernelVersion
        self.uptimeSeconds = uptimeSeconds
        self.cpuPercent = cpuPercent
        self.memoryUsedMB = memoryUsedMB
        self.memoryTotalMB = memoryTotalMB
        self.load1 = load1
        self.load5 = load5
        self.load15 = load15
        self.rootDiskPercent = rootDiskPercent
        self.disks = disks
        self.netRxBytesPerSec = netRxBytesPerSec
        self.netTxBytesPerSec = netTxBytesPerSec
    }
}

public enum RemoteMonitorParser {
    /// Lightweight zero-agent shell probe executed over the existing SSH ControlMaster socket.
    public static let linuxProbeCommand: String = """
    sh -c 'echo "---HOST---"; hostname 2>/dev/null; echo "---KERNEL---"; uname -sr 2>/dev/null; echo "---OS---"; (grep -m1 "^PRETTY_NAME=" /etc/os-release 2>/dev/null || uname -s); echo "---UPTIME---"; cat /proc/uptime 2>/dev/null; echo "---LOAD---"; cat /proc/loadavg 2>/dev/null; echo "---CPU---"; head -n1 /proc/stat 2>/dev/null; echo "---MEM---"; grep -E "^(MemTotal|MemAvailable|MemFree|Buffers|Cached):" /proc/meminfo 2>/dev/null; echo "---NET---"; cat /proc/net/dev 2>/dev/null; echo "---DF---"; df -kP 2>/dev/null | tail -n +2'
    """

    public static func parse(
        rawOutput: String,
        previous: RawMonitorCounters?,
        now: Date = Date()
    ) -> (snapshot: RemoteSystemSnapshot, counters: RawMonitorCounters)? {
        let sections = splitSections(rawOutput)
        guard sections["CPU"] != nil || sections["MEM"] != nil else {
            return nil
        }

        let hostname = (sections["HOST"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let kernel = (sections["KERNEL"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)

        var osName = (sections["OS"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if let eq = osName.firstIndex(of: "=") {
            osName = String(osName[osName.index(after: eq)...])
        }
        osName = osName.trimmingCharacters(in: CharacterSet(charactersIn: "\"' "))

        // Uptime
        let uptimeStr = (sections["UPTIME"] ?? "").split(separator: " ").first.map(String.init) ?? "0"
        let uptime = Double(uptimeStr) ?? 0

        // Loadavg
        let loadParts = (sections["LOAD"] ?? "").split(whereSeparator: { $0 == " " || $0 == "\t" })
        let load1 = loadParts.count > 0 ? (Double(loadParts[0]) ?? 0) : 0
        let load5 = loadParts.count > 1 ? (Double(loadParts[1]) ?? 0) : 0
        let load15 = loadParts.count > 2 ? (Double(loadParts[2]) ?? 0) : 0

        // CPU ticks from `/proc/stat`: cpu user nice system idle iowait irq softirq steal
        let cpuFields = (sections["CPU"] ?? "")
            .split(whereSeparator: { $0 == " " || $0 == "\t" })
            .dropFirst()
            .compactMap { UInt64($0) }
        let cpuTotal = cpuFields.reduce(0, +)
        let cpuIdle = (cpuFields.count > 3 ? cpuFields[3] : 0) + (cpuFields.count > 4 ? cpuFields[4] : 0)

        var cpuPercent: Double = 0
        if let prev = previous, cpuTotal > prev.cpuTotal {
            let deltaTotal = Double(cpuTotal - prev.cpuTotal)
            let deltaIdle = Double(cpuIdle >= prev.cpuIdle ? (cpuIdle - prev.cpuIdle) : 0)
            cpuPercent = min(100, max(0, (1.0 - (deltaIdle / deltaTotal)) * 100.0))
        }

        // Memory from `/proc/meminfo` (kB)
        var memValues: [String: Double] = [:]
        for line in (sections["MEM"] ?? "").components(separatedBy: .newlines) {
            let parts = line.split(whereSeparator: { $0 == ":" || $0 == " " || $0 == "\t" })
            if parts.count >= 2, let kb = Double(parts[1]) {
                memValues[String(parts[0])] = kb
            }
        }
        let memTotalKB = memValues["MemTotal"] ?? 0
        let memAvailKB: Double
        if let avail = memValues["MemAvailable"] {
            memAvailKB = avail
        } else {
            memAvailKB = (memValues["MemFree"] ?? 0) + (memValues["Buffers"] ?? 0) + (memValues["Cached"] ?? 0)
        }
        let memUsedKB = max(0, memTotalKB - memAvailKB)

        // Network RX/TX from `/proc/net/dev` (skip loopback `lo`)
        var rxTotal: UInt64 = 0
        var txTotal: UInt64 = 0
        for line in (sections["NET"] ?? "").components(separatedBy: .newlines) {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let iface = line[..<colon].trimmingCharacters(in: .whitespaces)
            if iface.isEmpty || iface == "lo" { continue }
            let nums = line[line.index(after: colon)...]
                .split(whereSeparator: { $0 == " " || $0 == "\t" })
                .compactMap { UInt64($0) }
            if nums.count >= 9 {
                rxTotal &+= nums[0]
                txTotal &+= nums[8]
            }
        }

        var rxPerSec: Double = 0
        var txPerSec: Double = 0
        if let prev = previous {
            let dt = now.timeIntervalSince(prev.timestamp)
            if dt > 0.1 {
                if rxTotal >= prev.netRxBytes {
                    rxPerSec = Double(rxTotal - prev.netRxBytes) / dt
                }
                if txTotal >= prev.netTxBytes {
                    txPerSec = Double(txTotal - prev.netTxBytes) / dt
                }
            }
        }

        // Disks from `df -kP`
        var disks: [DiskMountUsage] = []
        var seenMounts = Set<String>()
        for line in (sections["DF"] ?? "").components(separatedBy: .newlines) {
            let cols = line.split(whereSeparator: { $0 == " " || $0 == "\t" })
            guard cols.count >= 6 else { continue }
            let fs = String(cols[0])
            // Skip pseudo-filesystems
            if fs == "tmpfs" || fs == "devtmpfs" || fs == "overlay" || fs == "shm" || fs.hasPrefix("udev") {
                continue
            }
            guard let totalKB = UInt64(cols[1]), let usedKB = UInt64(cols[2]), totalKB > 0 else { continue }
            let pctStr = String(cols[4]).replacingOccurrences(of: "%", with: "")
            let pct = Double(pctStr) ?? (Double(usedKB) / Double(totalKB) * 100.0)
            let mount = cols[5...].joined(separator: " ")
            guard !seenMounts.contains(mount) else { continue }
            seenMounts.insert(mount)
            disks.append(DiskMountUsage(
                filesystem: fs,
                mountPoint: mount,
                totalBytes: totalKB * 1024,
                usedBytes: usedKB * 1024,
                usedPercent: min(100, max(0, pct))
            ))
        }

        let rootDiskPct = disks.first(where: { $0.mountPoint == "/" })?.usedPercent ?? disks.first?.usedPercent ?? 0

        let counters = RawMonitorCounters(
            cpuTotal: cpuTotal,
            cpuIdle: cpuIdle,
            netRxBytes: rxTotal,
            netTxBytes: txTotal,
            timestamp: now
        )

        let snapshot = RemoteSystemSnapshot(
            timestamp: now,
            hostname: hostname.isEmpty ? "remote" : hostname,
            osPrettyName: osName.isEmpty ? "Linux" : osName,
            kernelVersion: kernel,
            uptimeSeconds: uptime,
            cpuPercent: cpuPercent,
            memoryUsedMB: memUsedKB / 1024.0,
            memoryTotalMB: memTotalKB / 1024.0,
            load1: load1,
            load5: load5,
            load15: load15,
            rootDiskPercent: rootDiskPct,
            disks: disks,
            netRxBytesPerSec: rxPerSec,
            netTxBytesPerSec: txPerSec
        )
        return (snapshot, counters)
    }

    private static func splitSections(_ raw: String) -> [String: String] {
        var result: [String: String] = [:]
        var currentKey: String?
        var buffer: [String] = []

        for line in raw.components(separatedBy: .newlines) {
            if line.hasPrefix("---") && line.hasSuffix("---") && line.count > 6 {
                if let key = currentKey {
                    result[key] = buffer.joined(separator: "\n")
                }
                let start = line.index(line.startIndex, offsetBy: 3)
                let end = line.index(line.endIndex, offsetBy: -3)
                currentKey = String(line[start..<end])
                buffer = []
            } else if currentKey != nil {
                buffer.append(line)
            }
        }
        if let key = currentKey {
            result[key] = buffer.joined(separator: "\n")
        }
        return result
    }
}

/// Runs periodic zero-agent remote monitoring probes over an existing SSH ControlMaster socket.
public actor RemoteMonitorProbe {
    private let controlPath: String
    private let target: String
    private let sshExecutable: String
    private var previousCounters: RawMonitorCounters?

    public init(controlPath: String, target: String, sshExecutable: String = "/usr/bin/ssh") {
        self.controlPath = controlPath
        self.target = target
        self.sshExecutable = sshExecutable
    }

    public func sampleOnce() async -> RemoteSystemSnapshot? {
        let output = await runSSHProbe()
        guard let output, !output.isEmpty else { return nil }
        guard let parsed = RemoteMonitorParser.parse(rawOutput: output, previous: previousCounters) else {
            return nil
        }
        previousCounters = parsed.counters
        return parsed.snapshot
    }

    private func runSSHProbe() async -> String? {
        let executable = sshExecutable
        let args = [
            "-o", "ControlMaster=no",
            "-o", "ControlPath=\(controlPath)",
            "-o", "BatchMode=yes",
            "-o", "ConnectTimeout=3",
            "-o", "RequestTTY=no",
            "-T",
            target,
            RemoteMonitorParser.linuxProbeCommand
        ]

        return await Task.detached(priority: .utility) { () -> String? in
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: executable)
            proc.arguments = args
            let outPipe = Pipe()
            proc.standardOutput = outPipe
            proc.standardError = FileHandle.nullDevice
            proc.standardInput = FileHandle.nullDevice

            do {
                try proc.run()
            } catch {
                return nil
            }

            // Hard 3-second timeout so restricted firewalls/switches that ignore exec commands never hang ControlMaster
            let killer = DispatchWorkItem {
                if proc.isRunning {
                    proc.terminate()
                }
            }
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 3.0, execute: killer)

            let data = outPipe.fileHandleForReading.readDataToEndOfFile()
            proc.waitUntilExit()
            killer.cancel()

            guard proc.terminationStatus == 0 else { return nil }
            guard let text = String(data: data, encoding: .utf8), text.contains("---CPU---") else {
                return nil
            }
            return text
        }.value
    }
}
