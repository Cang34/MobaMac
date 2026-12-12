import AppKit
import CoreGraphics
import SwiftUI
import MobaMacCore

struct VNCWorkspacePaneView: View {
    @ObservedObject var controller: TerminalTabController

    var body: some View {
        VStack(spacing: 0) {
            // VNC toolbar
            HStack(spacing: 10) {
                Circle()
                    .fill(statusColor)
                    .frame(width: 8, height: 8)
                Text(controller.vncDesktopName.isEmpty ? controller.session.name : controller.vncDesktopName)
                    .font(.system(size: 12, weight: .semibold))
                if controller.vncDesktopSize != .zero {
                    Text("\(Int(controller.vncDesktopSize.width))×\(Int(controller.vncDesktopSize.height))")
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                }
                Spacer()

                Button("发送 Ctrl+Alt+Del") {
                    controller.sendVNCCtrlAltDel()
                }
                .buttonStyle(.bordered)
                .controlSize(.mini)
                .disabled(controller.status != .connected)

                Button("同步剪贴板") {
                    controller.syncClipboardToVNC()
                }
                .buttonStyle(.bordered)
                .controlSize(.mini)
                .disabled(controller.status != .connected)

                Button("重连") {
                    controller.reconnect()
                }
                .buttonStyle(.bordered)
                .controlSize(.mini)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(.bar)

            Divider()

            ZStack {
                Color.black
                if let image = controller.vncImage {
                    VNCInteractiveNSViewRepresentable(
                        image: image,
                        onPointer: { x, y, mask in controller.sendVNCPointer(x: x, y: y, buttonMask: mask) },
                        onKey: { sym, down in controller.sendVNCKey(keysym: sym, isDown: down) }
                    )
                } else {
                    VStack(spacing: 10) {
                        if case .connecting = controller.status {
                            ProgressView()
                            Text("正在通过原生 RFB 协议连接 \(controller.session.vnc.host):\(controller.session.vnc.port)...")
                                .font(.callout)
                                .foregroundStyle(.white.opacity(0.8))
                        } else {
                            Image(systemName: "display.trianglebadge.exclamationmark")
                                .font(.largeTitle)
                                .foregroundStyle(.orange)
                            Text(controller.status.label)
                                .font(.callout)
                                .foregroundStyle(.white.opacity(0.85))
                            Button("重新连接") {
                                controller.reconnect()
                            }
                            .buttonStyle(.borderedProminent)
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private var statusColor: Color {
        switch controller.status {
        case .connected: return .green
        case .connecting: return .orange
        case .error: return .red
        case .disconnected: return .gray
        }
    }
}

private struct VNCInteractiveNSViewRepresentable: NSViewRepresentable {
    let image: CGImage
    let onPointer: (Int, Int, UInt8) -> Void
    let onKey: (UInt32, Bool) -> Void

    func makeNSView(context: Context) -> VNCInteractiveNSView {
        let view = VNCInteractiveNSView()
        view.onPointer = onPointer
        view.onKey = onKey
        view.image = image
        return view
    }

    func updateNSView(_ nsView: VNCInteractiveNSView, context: Context) {
        nsView.onPointer = onPointer
        nsView.onKey = onKey
        nsView.image = image
        nsView.needsDisplay = true
    }
}

private final class VNCInteractiveNSView: NSView {
    var image: CGImage?
    var onPointer: ((Int, Int, UInt8) -> Void)?
    var onKey: ((UInt32, Bool) -> Void)?
    private var buttonMask: UInt8 = 0
    private var trackingArea: NSTrackingArea?

    override var acceptsFirstResponder: Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = trackingArea { removeTrackingArea(existing) }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseMoved, .activeInKeyWindow, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
    }

    private func renderedRect(for img: CGImage) -> CGRect {
        let imgW = CGFloat(img.width)
        let imgH = CGFloat(img.height)
        guard imgW > 0, imgH > 0, bounds.width > 0, bounds.height > 0 else { return bounds }
        let scale = min(bounds.width / imgW, bounds.height / imgH)
        let drawW = imgW * scale
        let drawH = imgH * scale
        return CGRect(
            x: (bounds.width - drawW) / 2.0,
            y: (bounds.height - drawH) / 2.0,
            width: drawW,
            height: drawH
        )
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.black.setFill()
        dirtyRect.fill()
        guard let image, let ctx = NSGraphicsContext.current?.cgContext else { return }
        ctx.interpolationQuality = .high
        ctx.draw(image, in: renderedRect(for: image))
    }

    private func mapPoint(_ event: NSEvent) -> (Int, Int)? {
        guard let image else { return nil }
        let pt = convert(event.locationInWindow, from: nil)
        let rect = renderedRect(for: image)
        guard rect.width > 0, rect.height > 0 else { return nil }
        let normX = (pt.x - rect.minX) / rect.width
        // Flip Y from AppKit bottom-left origin to RFB top-left origin
        let normY = 1.0 - ((pt.y - rect.minY) / rect.height)
        let x = Int(max(0, min(Double(image.width - 1), Double(normX) * Double(image.width))))
        let y = Int(max(0, min(Double(image.height - 1), Double(normY) * Double(image.height))))
        return (x, y)
    }

    override func mouseMoved(with event: NSEvent) {
        if let (x, y) = mapPoint(event) { onPointer?(x, y, buttonMask) }
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        buttonMask |= 0x01
        if let (x, y) = mapPoint(event) { onPointer?(x, y, buttonMask) }
    }

    override func mouseDragged(with event: NSEvent) {
        if let (x, y) = mapPoint(event) { onPointer?(x, y, buttonMask) }
    }

    override func mouseUp(with event: NSEvent) {
        buttonMask &= ~0x01
        if let (x, y) = mapPoint(event) { onPointer?(x, y, buttonMask) }
    }

    override func rightMouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        buttonMask |= 0x04
        if let (x, y) = mapPoint(event) { onPointer?(x, y, buttonMask) }
    }

    override func rightMouseUp(with event: NSEvent) {
        buttonMask &= ~0x04
        if let (x, y) = mapPoint(event) { onPointer?(x, y, buttonMask) }
    }

    override func scrollWheel(with event: NSEvent) {
        guard let (x, y) = mapPoint(event) else { return }
        let scrollBit: UInt8 = event.scrollingDeltaY > 0 ? 0x08 : 0x10
        onPointer?(x, y, buttonMask | scrollBit)
        onPointer?(x, y, buttonMask)
    }

    override func keyDown(with event: NSEvent) {
        if let sym = Self.x11Keysym(for: event) {
            onKey?(sym, true)
        }
    }

    override func keyUp(with event: NSEvent) {
        if let sym = Self.x11Keysym(for: event) {
            onKey?(sym, false)
        }
    }

    private static func x11Keysym(for event: NSEvent) -> UInt32? {
        switch event.keyCode {
        case 36: return 0xFF0D // Return
        case 48: return 0xFF09 // Tab
        case 51: return 0xFF08 // BackSpace
        case 53: return 0xFF1B // Escape
        case 117: return 0xFFFF // Forward Delete
        case 123: return 0xFF51 // Left
        case 124: return 0xFF53 // Right
        case 125: return 0xFF54 // Down
        case 126: return 0xFF52 // Up
        case 115: return 0xFF50 // Home
        case 119: return 0xFF57 // End
        case 116: return 0xFF55 // PageUp
        case 121: return 0xFF56 // PageDown
        default:
            if let chars = event.characters, let scalar = chars.unicodeScalars.first {
                let v = scalar.value
                if v >= 0x20 && v <= 0x7E {
                    return v
                }
                return 0x0100_0000 | v
            }
            return nil
        }
    }
}
