import AppKit
import Combine
import CoreGraphics
import IOKit.ps
import Metal
import QuartzCore
import SwiftUI

private var xdrNeedsRestore = false

private struct GammaTable {
    let red: [CGGammaValue]
    let green: [CGGammaValue]
    let blue: [CGGammaValue]

    init?(display: CGDirectDisplayID) {
        let capacity = CGDisplayGammaTableCapacity(display)
        guard capacity > 0 else { return nil }
        var red = [CGGammaValue](repeating: 0, count: Int(capacity))
        var green = red
        var blue = red
        var count: UInt32 = 0
        guard CGGetDisplayTransferByTable(display, capacity, &red, &green, &blue, &count) == .success,
              count > 0 else { return nil }
        self.red = Array(red.prefix(Int(count)))
        self.green = Array(green.prefix(Int(count)))
        self.blue = Array(blue.prefix(Int(count)))
    }

    func apply(to display: CGDirectDisplayID, factor: Float) -> Bool {
        let red = red.map { $0 * factor }
        let green = green.map { $0 * factor }
        let blue = blue.map { $0 * factor }
        return CGSetDisplayTransferByTable(display, UInt32(red.count), red, green, blue) == .success
    }
}

private final class EDRWindow {
    let window: NSWindow
    private let layer: CAMetalLayer
    private let queue: MTLCommandQueue

    init?(screen: NSScreen) {
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue(),
              let colorSpace = CGColorSpace(name: CGColorSpace.extendedLinearDisplayP3) else { return nil }
        self.queue = queue
        layer = CAMetalLayer()
        layer.device = device
        layer.pixelFormat = .rgba16Float
        layer.colorspace = colorSpace
        layer.wantsExtendedDynamicRangeContent = true
        layer.drawableSize = CGSize(width: 4, height: 4)
        layer.isOpaque = false
        window = NSWindow(contentRect: NSRect(x: screen.frame.minX, y: screen.frame.minY, width: 4, height: 4),
                          styleMask: .borderless, backing: .buffered, defer: false, screen: screen)
        window.isReleasedWhenClosed = false
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = false
        window.ignoresMouseEvents = true
        window.level = .floating
        window.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
        let view = NSView(frame: NSRect(x: 0, y: 0, width: 4, height: 4))
        view.wantsLayer = true
        view.layer = layer
        window.contentView = view
        window.orderFrontRegardless()
        render()
    }

    func render() {
        guard let drawable = layer.nextDrawable(), let buffer = queue.makeCommandBuffer() else { return }
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = drawable.texture
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].storeAction = .store
        pass.colorAttachments[0].clearColor = MTLClearColor(red: 2, green: 2, blue: 2, alpha: 1)
        guard let encoder = buffer.makeRenderCommandEncoder(descriptor: pass) else { return }
        encoder.endEncoding()
        buffer.present(drawable)
        buffer.commit()
    }

    deinit { window.close() }
}

final class XDRFeature: ObservableObject, DisplayFeature {
    let id = "xdr"
    let title = "XDR"
    let symbolName = "sun.max"
    @Published private(set) var displays: [DisplayInfo] = []
    @Published private(set) var revision = 0
    @Published private(set) var errors: [CGDirectDisplayID: String] = [:]
    private var originals: [CGDirectDisplayID: (key: String, table: GammaTable)] = [:]
    private var windows: [CGDirectDisplayID: EDRWindow] = [:]
    private weak var context: AppContext?
    private var subscriptions = Set<AnyCancellable>()
    private var timer: Timer?
    private var sleeping = false
    private let defaults = UserDefaults.standard
    private let log = Log.make("xdr")

    func start(context: AppContext) {
        self.context = context
        displays = context.displays.displays
        atexit { if xdrNeedsRestore { CGDisplayRestoreColorSyncSettings() } }
        context.displays.didReconfigure.sink { [weak self] in self?.reconfigure() }.store(in: &subscriptions)
        NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.willSleepNotification)
            .merge(with: NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.screensDidSleepNotification))
            .receive(on: DispatchQueue.main).sink { [weak self] _ in
                self?.sleeping = true
                self?.restore()
            }.store(in: &subscriptions)
        NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didWakeNotification)
            .merge(with: NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.screensDidWakeNotification))
            .receive(on: DispatchQueue.main).sink { [weak self] _ in self?.sleeping = false; self?.reconfigure() }.store(in: &subscriptions)
        timer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in self?.reconcile() }
        reconcile()
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        subscriptions.removeAll()
        restore()
        context = nil
    }

    private func restore() {
        var failed = false
        for (display, original) in originals where DisplayConfiguration.isOnline(display) {
            // A numeric display ID can be reused by a different monitor after hotplug.
            guard context?.displays.display(display)?.persistentKey == original.key else { continue }
            if !original.table.apply(to: display, factor: 1) { failed = true }
        }
        // Preserve the captured calibration; a global reset is only a fallback.
        if failed { CGDisplayRestoreColorSyncSettings() }
        originals.removeAll()
        windows.removeAll()
        xdrNeedsRestore = false
    }

    private func key(_ display: DisplayInfo, _ setting: String) -> String { "xdr.\(display.persistentKey).\(setting)" }
    func enabled(_ display: DisplayInfo) -> Bool { defaults.bool(forKey: key(display, "enabled")) }
    func boost(_ display: DisplayInfo) -> Double { max(1, defaults.object(forKey: key(display, "boost")) as? Double ?? 1) }
    func cap(_ display: DisplayInfo) -> Double { max(1, defaults.object(forKey: key(display, "cap")) as? Double ?? 2) }
    func option(_ name: String) -> Bool { defaults.bool(forKey: "xdr.\(name)") }
    func set(_ display: DisplayInfo, _ setting: String, _ value: Any) {
        defaults.set(value, forKey: key(display, setting))
        reconcile()
    }
    func setOption(_ name: String, _ value: Bool) {
        defaults.set(value, forKey: "xdr.\(name)")
        reconcile()
    }
    func potential(_ display: DisplayInfo) -> Double { max(1, Double(display.nsScreen?.maximumPotentialExtendedDynamicRangeColorComponentValue ?? 1)) }
    func current(_ display: DisplayInfo) -> Double { max(1, Double(display.nsScreen?.maximumExtendedDynamicRangeColorComponentValue ?? 1)) }
    func capable(_ display: DisplayInfo) -> Bool {
        guard !display.isVirtual, !display.isMirrored, display.nsScreen != nil else { return false }
        #if DEBUG
        if option("force") { return true }
        #endif
        return potential(display) > 1
    }
    func limit(_ display: DisplayInfo) -> Double {
        #if DEBUG
        if option("force") && potential(display) <= 1 { return min(2, cap(display)) }
        #endif
        return min(potential(display), cap(display))
    }
    func maximumCap(_ display: DisplayInfo) -> Double {
        #if DEBUG
        if option("force") && potential(display) <= 1 { return 2 }
        #endif
        return max(1.01, potential(display))
    }

    private var onBattery: Bool {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let source = IOPSGetProvidingPowerSourceType(info)?.takeUnretainedValue() else { return false }
        return (source as String) == kIOPSBatteryPowerValue
    }

    private func reconfigure() {
        restore()
        displays = context?.displays.displays ?? []
        reconcile()
    }

    private func reconcile() {
        context?.displays.refresh() // also publishes HDR/headroom changes without a modeset
        displays = context?.displays.displays ?? []
        let suspended = sleeping || (option("battery") && onBattery) || (option("lowPower") && ProcessInfo.processInfo.isLowPowerModeEnabled)
        let active = displays.filter { capable($0) && enabled($0) && !suspended && limit($0) > 1 }
        let activeIDs = Set(active.map(\.id))
        if originals.keys.contains(where: { !activeIDs.contains($0) }) {
            restore()
        }
        for display in active {
            guard let screen = display.nsScreen else { continue }
            if windows[display.id] == nil { windows[display.id] = EDRWindow(screen: screen) }
            guard windows[display.id] != nil else {
                errors[display.id] = "Unable to create the EDR window."
                continue
            }
            windows[display.id]?.render()
            if originals[display.id] == nil, let table = GammaTable(display: display.id) {
                originals[display.id] = (display.persistentKey, table)
            }
            guard let original = originals[display.id]?.table else {
                errors[display.id] = "Unable to read the display transfer table."
                windows.removeValue(forKey: display.id)
                continue
            }
            var headroom = current(display)
            #if DEBUG
            if option("force") && potential(display) <= 1 { headroom = 2 }
            #endif
            let factor = Float(max(1, min(boost(display), limit(display), headroom)))
            xdrNeedsRestore = true
            if original.apply(to: display.id, factor: factor) {
                errors.removeValue(forKey: display.id)
            } else {
                errors[display.id] = "Unable to set the display transfer table."
                log.error("Failed to set transfer table for display \(display.id)")
            }
        }
        revision += 1
    }

    func diagnostics(for display: DisplayInfo) -> String {
        let headroom = String(format: "EDR potential %.2f×, current %.2f×", potential(display), current(display))
        if display.isVirtual { return headroom + "; hidden: virtual/remote driver" }
        if display.isMirrored { return headroom + "; hidden: mirrored display" }
        if display.nsScreen == nil { return headroom + "; hidden: no screen surface" }
        if !capable(display) { return headroom + "; hidden: HDR/EDR unavailable in current display mode" }
        return headroom + "; available; " + (errors[display.id] ?? "dynamic headroom is polled every 5s")
    }
    func menuSection(for display: DisplayInfo) -> AnyView? {
        guard capable(display) else { return nil }
        return AnyView(XDRMenu(feature: self, display: display))
    }
    func settingsView() -> AnyView? { AnyView(XDRSettings(feature: self)) }
}

private struct XDRMenu: View {
    @ObservedObject var feature: XDRFeature
    let display: DisplayInfo
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Toggle("Extra brightness", isOn: Binding(get: { feature.enabled(display) }, set: { feature.set(display, "enabled", $0) }))
            if feature.enabled(display) {
                HStack {
                    Slider(value: Binding(get: { min(feature.boost(display), feature.limit(display)) }, set: { feature.set(display, "boost", $0) }), in: 1...max(1.01, feature.limit(display)))
                    Text("\(Int(min(feature.boost(display), feature.limit(display)) * 100))%")
                        .monospacedDigit().font(.caption)
                }
                Text("Extra brightness may increase heat and battery use.").font(.caption2).foregroundStyle(.secondary)
                if let error = feature.errors[display.id] { Text(error).font(.caption2).foregroundStyle(.red) }
            }
        }
    }
}

private struct XDRSettings: View {
    @ObservedObject var feature: XDRFeature
    var body: some View {
        Form {
            Toggle("Disable on battery", isOn: option("battery"))
            Toggle("Disable in Low Power Mode", isOn: option("lowPower"))
            #if DEBUG
            Toggle("Force enable (testing; may clip)", isOn: option("force"))
            #endif
            Section("Displays") {
                ForEach(feature.displays) { display in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(display.name).font(.headline)
                        Text(String(format: "EDR headroom: potential %.2f× · current %.2f×", feature.potential(display), feature.current(display)))
                            .font(.caption).foregroundStyle(.secondary)
                        if feature.capable(display) {
                            Toggle("Extra brightness", isOn: Binding(get: { feature.enabled(display) }, set: { feature.set(display, "enabled", $0) }))
                            HStack {
                                Text("Maximum boost")
                                Slider(value: Binding(get: { min(feature.cap(display), feature.maximumCap(display)) }, set: { feature.set(display, "cap", $0) }), in: 1...feature.maximumCap(display))
                                Text("\(Int(min(feature.cap(display), feature.maximumCap(display)) * 100))%").monospacedDigit()
                            }
                        } else {
                            Text(feature.diagnostics(for: display)).font(.caption).foregroundStyle(.secondary)
                        }
                        if let error = feature.errors[display.id] { Text(error).font(.caption).foregroundStyle(.red) }
                    }
                }
            }
        }
    }
    private func option(_ name: String) -> Binding<Bool> {
        Binding(get: { feature.option(name) }, set: { feature.setOption(name, $0) })
    }
}
