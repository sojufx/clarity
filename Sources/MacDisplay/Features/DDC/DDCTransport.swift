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
    var route = "No DDC route · software dimming (adapter/HDMI/driver may block DDC)"
}

/// All IOAV object lifetime, discovery, reads, and writes belong to this queue.
final class DDCTransport {
    private let queue = DispatchQueue(label: "local.macdisplay.ddc.i2c", qos: .utility)
    private let log = Log.make("ddc")
    private let serviceProvider: () -> [MDDDCService]
    private var services: [CGDirectDisplayID: MDDDCService] = [:]
    private var previousRoutes: [String: UInt64] = [:]
    private struct WriteKey: Hashable { let display: CGDirectDisplayID; let control: DDCControl }
    private struct PendingWrite { let value: UInt16; let version: Int }
    private var pending: [WriteKey: PendingWrite] = [:]
    private var writeOrder: [WriteKey] = []
    private var drainScheduled = false
    private var running = true
    private let epochLock = NSLock()
    private var epoch = 0
    private var writeVersions: [WriteKey: Int] = [:]
    private func latestVersion(_ key: WriteKey) -> Int {
        epochLock.lock(); defer { epochLock.unlock() }; return writeVersions[key] ?? 0
    }
    static func verificationReason(sent: Bool, reading: DDCReading?, requested: UInt16) -> String? {
        if !sent { return "Transport write failed" }
        guard let reading else { return "Write could not be verified by read-back" }
        return reading.current == requested ? nil : "Write ignored: requested \(requested), read \(reading.current)"
    }
    private func currentEpoch() -> Int { epochLock.lock(); defer { epochLock.unlock() }; return epoch }
    // Called on main so queued IO cannot outlive a topology change, sleep, or quit.
    func invalidate() {
        epochLock.lock(); epoch += 1; epochLock.unlock()
        queue.async { [self] in pending.removeAll(); writeOrder.removeAll(); services.removeAll() }
    }
    var writeVerified: ((CGDirectDisplayID, DDCControl, DDCReading?, String?) -> Void)?

    init(serviceProvider: @escaping () -> [MDDDCService] = { MDDDCService.externalServices() }) {
        self.serviceProvider = serviceProvider
    }

    func probe(_ displays: [DisplayInfo], excludingNative: Set<CGDirectDisplayID> = [], completion: @escaping ([CGDirectDisplayID: DDCProbe]) -> Void) {
        invalidate()
        let requestEpoch = currentEpoch()
        queue.async { [self] in
            guard running, currentEpoch() == requestEpoch else { return }
            pending.removeAll(); writeOrder.removeAll()
            let candidates = serviceProvider()
            let external = displays.filter { $0.supportsDDC && !excludingNative.contains($0.id) }.sorted { $0.id < $1.id }
            var remaining = candidates
            var assignments: [CGDirectDisplayID: MDDDCService] = [:]
            var routes: [CGDirectDisplayID: String] = [:]
            func token(_ path: String) -> String? {
                path.components(separatedBy: "/").compactMap { part in
                    part.range(of: "^(dispext|disp)[0-9]+(?=[:@]|$)", options: .regularExpression).map { String(part[$0]) }
                }.last
            }
            for display in external {
                guard let port = token(display.registryPath) else { continue }
                let matches = remaining.filter {
                    token($0.registryPath) == port && $0.vendorID == display.vendorID && $0.productID == display.modelID &&
                    (display.serialNumber == 0 || $0.serialNumber == 0 || display.serialNumber == $0.serialNumber)
                }
                if matches.count == 1, let service = matches.first,
                   external.filter({
                       token($0.registryPath) == port && $0.vendorID == display.vendorID && $0.modelID == display.modelID &&
                       (service.serialNumber == 0 || $0.serialNumber == 0 || $0.serialNumber == service.serialNumber)
                   }).count == 1 {
                    assignments[display.id] = service
                    routes[display.id] = "DDC · registry endpoint matched"
                    remaining.removeAll { $0.registryID == service.registryID }
                }
            }
            // Match exact serial first, then vendor/product. Consume each connection once:
            // two identical monitors must never share one IOAV handle.
            for exactSerial in [true, false] {
                for display in external where assignments[display.id] == nil {
                    let matches = remaining.filter {
                        $0.vendorID == display.vendorID && $0.productID == display.modelID &&
                        (!exactSerial || (display.serialNumber != 0 && $0.serialNumber == display.serialNumber)) &&
                        (exactSerial || display.serialNumber == 0 || $0.serialNumber == 0 || $0.serialNumber == display.serialNumber)
                    }
                    let peers = external.filter {
                        assignments[$0.id] == nil && $0.vendorID == display.vendorID && $0.modelID == display.modelID &&
                        (!exactSerial || $0.serialNumber == display.serialNumber)
                    }
                    guard peers.count == 1 else { continue }
                    let preferred = display.identityIsStable ? matches.first { $0.registryID == previousRoutes[display.persistentKey] } : nil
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
            if displays.filter({ !$0.isBuiltin && !$0.isVirtual }).count == 1,
               unmatched.count == 1, remaining.count == 1, let display = unmatched.first,
               let service = remaining.first, service.vendorID == 0, service.productID == 0 {
                assignments[display.id] = service
                routes[display.id] = "DDC · single unidentified connection"
            }
            services = assignments
            previousRoutes = Dictionary(external.compactMap { display -> (String, UInt64)? in
                guard display.identityIsStable, let service = assignments[display.id] else { return nil }
                return (display.persistentKey, service.registryID)
            }, uniquingKeysWith: { first, _ in first })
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
        let key = WriteKey(display: display, control: control)
        epochLock.lock()
        writeVersions[key, default: 0] += 1
        let version = writeVersions[key]!
        epochLock.unlock()
        let requestEpoch = currentEpoch()
        queue.async { [self] in
            guard running, currentEpoch() == requestEpoch, services[display] != nil else { return }
            let key = WriteKey(display: display, control: control)
            if pending[key] == nil { writeOrder.append(key) }
            pending[key] = PendingWrite(value: value, version: version)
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
            if let write = pending.removeValue(forKey: key), DisplayConfiguration.isOnline(key.display), let service = services[key.display] {
                let value = write.value, version = write.version
                let sent = service.setVCP(key.control.rawValue, value: value)
                var reading: DDCReading?
                if sent {
                    // A successful I2C send only acknowledges transport. Verify the panel.
                    for _ in 0..<2 {
                        Thread.sleep(forTimeInterval: 0.18)
                        guard currentEpoch() == requestEpoch else { break }
                        var actual: UInt16 = 0, maximum: UInt16 = 0
                        if service.getVCP(key.control.rawValue, current: &actual, maximum: &maximum) {
                            reading = DDCReading(current: actual, maximum: maximum)
                            if actual == value { break }
                        }
                    }
                }
                let reason = Self.verificationReason(sent: sent, reading: reading, requested: value)
                log.info("DDC display \(key.display), VCP \(key.control.rawValue), requested \(value), read \(Int(reading?.current ?? 0)): \(reason ?? "verified", privacy: .public)")
                // Do not report an obsolete slider position while a newer value waits.
                if currentEpoch() == requestEpoch, pending[key] == nil, latestVersion(key) == version {
                    DispatchQueue.main.async { [weak self] in
                        guard self?.currentEpoch() == requestEpoch, self?.latestVersion(key) == version else { return }
                        self?.writeVerified?(key.display, key.control, reading, reason)
                    }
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
