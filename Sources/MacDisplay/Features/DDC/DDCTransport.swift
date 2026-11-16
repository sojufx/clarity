import Foundation
import CoreGraphics
import CPrivate

enum DDCControl: UInt8, CaseIterable, Hashable {
    case brightness = 0x10, contrast = 0x12, volume = 0x62, mute = 0x8D
    var label: String {
        switch self {
        case .brightness: return "Brightness"
        case .contrast: return "Contrast"
        case .volume: return "Volume"
        case .mute: return "Mute"
        }
    }
}

struct DDCReading {
    let current: UInt16
    let maximum: UInt16
    var fraction: Double { min(1, max(0, Double(current) / Double(max(1, maximum)))) }
}

struct DDCProbe {
    var controls: [DDCControl: DDCReading] = [:]
    var route = "No external DDC service"
}

/// All IOAV object lifetime, discovery, reads, and writes belong to this queue.
final class DDCTransport {
    private let queue = DispatchQueue(label: "local.macdisplay.ddc.i2c", qos: .utility)
    private let log = Log.make("ddc")
    private let serviceProvider: () -> [MDDDCService]
    private var services: [CGDirectDisplayID: MDDDCService] = [:]
    private var previousRoutes: [CGDirectDisplayID: UInt64] = [:]
    private struct WriteKey: Hashable { let display: CGDirectDisplayID; let control: DDCControl }
    private var pending: [WriteKey: UInt16] = [:]
    private var writeOrder: [WriteKey] = []
    private var drainScheduled = false
    private var running = true
    private let epochLock = NSLock()
    private var epoch = 0
    private func currentEpoch() -> Int { epochLock.lock(); defer { epochLock.unlock() }; return epoch }
    // Called on main so queued IO cannot outlive a topology change, sleep, or quit.
    func invalidate() {
        epochLock.lock(); epoch += 1; epochLock.unlock()
        queue.async { [self] in pending.removeAll(); writeOrder.removeAll(); services.removeAll() }
    }
    var writeFailed: ((CGDirectDisplayID, DDCControl) -> Void)?

    init(serviceProvider: @escaping () -> [MDDDCService] = { MDDDCService.externalServices() }) {
        self.serviceProvider = serviceProvider
    }

    func probe(_ displays: [DisplayInfo], completion: @escaping ([CGDirectDisplayID: DDCProbe]) -> Void) {
        invalidate()
        let requestEpoch = currentEpoch()
        queue.async { [self] in
            guard running, currentEpoch() == requestEpoch else { return }
            pending.removeAll(); writeOrder.removeAll()
            let candidates = serviceProvider()
            let external = displays.filter { !$0.isBuiltin && !$0.isVirtual }.sorted { $0.id < $1.id }
            var remaining = candidates
            var assignments: [CGDirectDisplayID: MDDDCService] = [:]
            var routes: [CGDirectDisplayID: String] = [:]
            // Match exact serial first, then vendor/product. Consume each connection once:
            // two identical monitors must never share one IOAV handle.
            for exactSerial in [true, false] {
                for display in external where assignments[display.id] == nil {
                    let matches = remaining.filter {
                        $0.vendorID == display.vendorID && $0.productID == display.modelID &&
                        (!exactSerial || (display.serialNumber != 0 && $0.serialNumber == display.serialNumber)) &&
                        (exactSerial || display.serialNumber == 0 || $0.serialNumber == 0 || $0.serialNumber == display.serialNumber)
                    }
                    let preferred = matches.first { $0.registryID == previousRoutes[display.id] }
                    // Without a serial or a known route, identical panels are ambiguous.
                    if let service = preferred ?? (matches.count == 1 ? matches.first : nil) {
                        assignments[display.id] = service
                        routes[display.id] = exactSerial ? "DDC · serial matched" : "DDC · vendor/product matched"
                        remaining.removeAll { $0.registryID == service.registryID }
                    }
                }
            }
            // Never route a known identity mismatch, or guess between several adapters.
            let unmatched = external.filter { assignments[$0.id] == nil }
            if unmatched.count == 1, remaining.count == 1, let display = unmatched.first,
               let service = remaining.first, service.vendorID == 0, service.productID == 0 {
                assignments[display.id] = service
                routes[display.id] = "DDC · single unidentified connection"
            }
            services = assignments
            previousRoutes = assignments.mapValues(\.registryID)
            var result: [CGDirectDisplayID: DDCProbe] = [:]
            for display in external {
                guard currentEpoch() == requestEpoch else { return }
                var probe = DDCProbe()
                if let service = assignments[display.id] {
                    probe.route = routes[display.id] ?? "DDC"
                    for control in DDCControl.allCases {
                        guard currentEpoch() == requestEpoch else { return }
                        var value: UInt16 = 0, maximum: UInt16 = 0
                        if service.getVCP(control.rawValue, current: &value, maximum: &maximum),
                           control == .mute || maximum > 0 {
                            probe.controls[control] = DDCReading(current: value, maximum: maximum)
                        }
                    }
                    log.info("Display \(display.id) DDC probe: \(probe.controls.count) supported controls; \(probe.route, privacy: .public)")
                }
                result[display.id] = probe
            }
            guard running, currentEpoch() == requestEpoch else { return }
            DispatchQueue.main.async { [weak self] in
                guard self?.currentEpoch() == requestEpoch else { return }
                completion(result)
            }
        }
    }

    func set(_ control: DDCControl, value: UInt16, display: CGDirectDisplayID) {
        let requestEpoch = currentEpoch()
        queue.async { [self] in
            guard running, currentEpoch() == requestEpoch, services[display] != nil else { return }
            let key = WriteKey(display: display, control: control)
            if pending[key] == nil { writeOrder.append(key) }
            pending[key] = value
            scheduleDrain()
        }
    }

    private func scheduleDrain() {
        guard !drainScheduled, !writeOrder.isEmpty, running else { return }
        drainScheduled = true
        let requestEpoch = currentEpoch()
        queue.asyncAfter(deadline: .now() + 0.06) { [self] in
            drainScheduled = false
            guard running, currentEpoch() == requestEpoch, !writeOrder.isEmpty else { scheduleDrain(); return }
            let key = writeOrder.removeFirst()
            if let value = pending.removeValue(forKey: key), DisplayConfiguration.isOnline(key.display), let service = services[key.display],
               !service.setVCP(key.control.rawValue, value: value) {
                log.error("DDC write failed: display \(key.display), VCP \(key.control.rawValue)")
                DispatchQueue.main.async { [weak self] in
                    guard self?.currentEpoch() == requestEpoch else { return }
                    self?.writeFailed?(key.display, key.control)
                }
            }
            // Yield between writes so freshly dragged slider values replace pending ones.
            scheduleDrain()
        }
    }

    func stop() {
        invalidate()
        queue.async { [self] in
            running = false
            pending.removeAll(); writeOrder.removeAll(); services.removeAll()
        }
    }
}
