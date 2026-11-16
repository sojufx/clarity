import AppKit
import SwiftUI

/// Owns only black overlays; gamma tables remain entirely with the XDR feature.
final class DDCDimmingWindows {
    private var windows: [CGDirectDisplayID: NSWindow] = [:]

    func set(alpha: Double, display: DisplayInfo) {
        guard alpha > 0.001, let screen = display.nsScreen else {
            remove(display.id)
            return
        }
        let window: NSWindow
        if let existing = windows[display.id] { window = existing }
        else {
            window = NSWindow(contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.backgroundColor = .black
            window.isOpaque = false
            window.hasShadow = false
            window.ignoresMouseEvents = true
            window.acceptsMouseMovedEvents = false
            window.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.screenSaverWindow)))
            window.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
            window.isExcludedFromWindowsMenu = true
            window.setAccessibilityLabel("Software display dimming")
            windows[display.id] = window
        }
        window.setFrame(screen.frame, display: false)
        window.alphaValue = min(0.9, max(0, alpha))
        window.orderFrontRegardless()
    }

    func remove(_ id: CGDirectDisplayID) { windows.removeValue(forKey: id)?.close() }
    func removeAll() { windows.values.forEach { $0.close() }; windows.removeAll() }
}

private struct DDCHUDView: View {
    let symbol: String
    let label: String
    let fraction: Double
    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: symbol).font(.system(size: 28, weight: .medium))
            ProgressView(value: min(1, max(0, fraction))).tint(.primary).frame(width: 130)
            Text(label).font(.caption).foregroundStyle(.secondary)
        }
        .padding(20)
        .frame(width: 180)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 18))
    }
}

final class DDCOnScreenDisplay {
    private var window: NSPanel?
    private var dismiss: DispatchWorkItem?
    func show(symbol: String, label: String, fraction: Double, screen: NSScreen) {
        dismiss?.cancel()
        if window == nil {
            let panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            panel.isReleasedWhenClosed = false
            panel.backgroundColor = .clear
            panel.isOpaque = false
            panel.hasShadow = true
            panel.ignoresMouseEvents = true
            panel.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.screenSaverWindow)) + 1)
            panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
            window = panel
        }
        guard let window else { return }
        let content = NSHostingView(rootView: DDCHUDView(symbol: symbol, label: label, fraction: fraction))
        window.contentView = content
        let size = content.fittingSize
        window.setFrame(NSRect(x: screen.frame.midX - size.width / 2, y: screen.frame.minY + screen.frame.height * 0.18,
                               width: size.width, height: size.height), display: true)
        window.orderFrontRegardless()
        let work = DispatchWorkItem { [weak self] in self?.window?.orderOut(nil) }
        dismiss = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.3, execute: work)
    }
    func stop() { dismiss?.cancel(); dismiss = nil; window?.close(); window = nil }
}
