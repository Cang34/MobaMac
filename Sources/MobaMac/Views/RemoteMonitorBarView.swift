import SwiftUI
import MobaMacCore

struct RemoteMonitorBarView: View {
    @ObservedObject var controller: TerminalTabController
    @State private var showDetailPopover = false

    var body: some View {
        if let snap = controller.latestMonitorSnapshot {
            Button {
                showDetailPopover.toggle()
            } label: {
                HStack(spacing: 12) {
                    // CPU + Mini Sparkline
                    HStack(spacing: 5) {
                        Text("CPU")
                            .font(.system(size: 10, weight: .semibold, design: .monospaced))
                            .foregroundStyle(.secondary)
                        Text(String(format: "%.0f%%", snap.cpuPercent))
                            .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                            .foregroundStyle(metricColor(snap.cpuPercent))
                        MiniSparklineView(
                            values: controller.monitorHistory.suffix(18).map(\.cpuPercent),
                            maxValue: 100,
                            color: metricColor(snap.cpuPercent)
                        )
                        .frame(width: 44, height: 12)
                    }

                    Divider().frame(height: 11)

                    // Memory
                    HStack(spacing: 4) {
                        Text("MEM")
                            .font(.system(size: 10, weight: .semibold, design: .monospaced))
                            .foregroundStyle(.secondary)
                        Text(formatMemCompact(usedMB: snap.memoryUsedMB, totalMB: snap.memoryTotalMB))
                            .font(.system(size: 10.5, design: .monospaced))
                            .foregroundStyle(metricColor(snap.memoryPercent))
                    }

                    Divider().frame(height: 11)

                    // Load
                    HStack(spacing: 4) {
                        Text("LOAD")
                            .font(.system(size: 10, weight: .semibold, design: .monospaced))
                            .foregroundStyle(.secondary)
                        Text(String(format: "%.2f", snap.load1))
                            .font(.system(size: 10.5, design: .monospaced))
                    }

                    Divider().frame(height: 11)

                    // Disk /
                    HStack(spacing: 4) {
                        Text("DISK")
                            .font(.system(size: 10, weight: .semibold, design: .monospaced))
                            .foregroundStyle(.secondary)
                        Text(String(format: "%.0f%%", snap.rootDiskPercent))
                            .font(.system(size: 10.5, design: .monospaced))
                            .foregroundStyle(metricColor(snap.rootDiskPercent))
                    }

                    Divider().frame(height: 11)

                    // Network RX/TX
                    HStack(spacing: 6) {
                        Text("↓\(Formatters.transferSpeed(snap.netRxBytesPerSec))")
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundStyle(.green)
                        Text("↑\(Formatters.transferSpeed(snap.netTxBytesPerSec))")
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundStyle(.blue)
                    }

                    Spacer(minLength: 0)

                    Image(systemName: "chart.xyaxis.line")
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
                .background(Color(nsColor: .windowBackgroundColor))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .popover(isPresented: $showDetailPopover, arrowEdge: .top) {
                RemoteMonitorDetailPopover(snapshot: snap, history: controller.monitorHistory)
            }
        }
    }

    private func metricColor(_ pct: Double) -> Color {
        if pct >= 85 { return .red }
        if pct >= 65 { return .orange }
        return .primary
    }

    private func formatMemCompact(usedMB: Double, totalMB: Double) -> String {
        if totalMB >= 1024 {
            return String(format: "%.1f/%.1fG", usedMB / 1024.0, totalMB / 1024.0)
        }
        return String(format: "%.0f/%.0fM", usedMB, totalMB)
    }
}

private struct MiniSparklineView: View {
    let values: [Double]
    let maxValue: Double
    let color: Color

    var body: some View {
        GeometryReader { geo in
            HStack(alignment: .bottom, spacing: 1.5) {
                let count = max(1, values.count)
                let barW = max(1.5, (geo.size.width - CGFloat(count - 1) * 1.5) / CGFloat(count))
                ForEach(Array(values.enumerated()), id: \.offset) { _, val in
                    let norm = max(0.08, min(1.0, val / max(1, maxValue)))
                    RoundedRectangle(cornerRadius: 1)
                        .fill(color.opacity(0.8))
                        .frame(width: barW, height: geo.size.height * CGFloat(norm))
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
        }
    }
}

private struct RemoteMonitorDetailPopover: View {
    let snapshot: RemoteSystemSnapshot
    let history: [RemoteSystemSnapshot]

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            // Host Info Header
            HStack {
                Image(systemName: "server.rack")
                    .font(.title3)
                    .foregroundStyle(Color.accentColor)
                VStack(alignment: .leading, spacing: 2) {
                    Text(snapshot.hostname)
                        .font(.headline)
                    Text("\(snapshot.osPrettyName) · \(snapshot.kernelVersion)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                VStack(alignment: .trailing, spacing: 2) {
                    Text("运行时间")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    Text(snapshot.formattedUptime)
                        .font(.caption.monospaced())
                }
            }

            Divider()

            // 60s Trend Charts
            HStack(spacing: 12) {
                TrendChartBox(
                    title: "CPU 使用率",
                    valueText: String(format: "%.1f%%", snapshot.cpuPercent),
                    subtitle: String(format: "负载 %.2f / %.2f / %.2f", snapshot.load1, snapshot.load5, snapshot.load15),
                    values: history.map(\.cpuPercent),
                    maxVal: 100,
                    color: .blue
                )
                TrendChartBox(
                    title: "内存使用",
                    valueText: String(format: "%.1f%%", snapshot.memoryPercent),
                    subtitle: String(format: "%.1f / %.1f GB", snapshot.memoryUsedMB / 1024.0, snapshot.memoryTotalMB / 1024.0),
                    values: history.map(\.memoryPercent),
                    maxVal: 100,
                    color: .purple
                )
            }

            // Network Rate
            let maxNet = max(1024, history.map { max($0.netRxBytesPerSec, $0.netTxBytesPerSec) }.max() ?? 1024)
            TrendChartBox(
                title: "实时网络流量",
                valueText: "↓ \(Formatters.transferSpeed(snapshot.netRxBytesPerSec))   ↑ \(Formatters.transferSpeed(snapshot.netTxBytesPerSec))",
                subtitle: "近 \(history.count) 次采样波形（入向）",
                values: history.map(\.netRxBytesPerSec),
                maxVal: maxNet,
                color: .green
            )

            // Disk Mounts
            if !snapshot.disks.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text("磁盘挂载点")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)

                    ForEach(snapshot.disks.prefix(6)) { disk in
                        VStack(alignment: .leading, spacing: 2) {
                            HStack {
                                Text(disk.mountPoint)
                                    .font(.caption.monospaced().weight(.medium))
                                Spacer()
                                Text("\(Formatters.fileSize(disk.usedBytes)) / \(Formatters.fileSize(disk.totalBytes)) (\(Int(disk.usedPercent))%)")
                                    .font(.caption2.monospaced())
                                    .foregroundStyle(.secondary)
                            }
                            ProgressView(value: disk.usedPercent / 100.0)
                                .tint(disk.usedPercent >= 85 ? .red : (disk.usedPercent >= 70 ? .orange : .accentColor))
                                .controlSize(.mini)
                        }
                    }
                }
            }
        }
        .padding(14)
        .frame(width: 410)
    }
}

private struct TrendChartBox: View {
    let title: String
    let valueText: String
    let subtitle: String
    let values: [Double]
    let maxVal: Double
    let color: Color

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(title)
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                Text(valueText)
                    .font(.caption.monospaced().weight(.bold))
                    .foregroundStyle(color)
            }

            GeometryReader { geo in
                Path { path in
                    guard values.count >= 2 else { return }
                    let stepX = geo.size.width / CGFloat(values.count - 1)
                    for (idx, v) in values.enumerated() {
                        let x = CGFloat(idx) * stepX
                        let norm = min(1, max(0, v / max(1, maxVal)))
                        let y = geo.size.height * (1.0 - CGFloat(norm))
                        if idx == 0 {
                            path.move(to: CGPoint(x: x, y: y))
                        } else {
                            path.addLine(to: CGPoint(x: x, y: y))
                        }
                    }
                }
                .stroke(color, style: StrokeStyle(lineWidth: 1.6, lineCap: .round, lineJoin: .round))
            }
            .frame(height: 36)

            Text(subtitle)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .padding(8)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.04)))
    }
}
