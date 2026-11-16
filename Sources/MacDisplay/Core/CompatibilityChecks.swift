#if DEBUG
import AppKit
import CPrivate

/// Opt-in, hardware-free policy checks: Clarity --compat-self-test.
enum CompatibilityChecks {
    static func run() {
        var count = 0
        func check(_ value: @autoclosure () -> Bool, _ label: String) {
            precondition(value(), label)
            count += 1
            print("PASS \(label)")
        }
        for (name, metadata, vendor, expected) in [
            ("Studio Display", [:], UInt32(0x610), DisplayClass.apple),
            ("LG UltraFine", [:], 0x1e6d, .apple),
            ("Television", [:], 123, .external),
            ("Panel", ["kCGDisplayIsVirtualDevice": true], 123, .driver),
            ("Panel", ["kCGDisplayIsAirPlay": true], 123, .airplay),
            ("iPad", [:], 0, .sidecar),
            ("DisplayLink", [:], 123, .driver)
        ] as [(String, [String: Any], UInt32, DisplayClass)] {
            check(DisplayClass.classify(builtin: false, own: false, vendor: vendor, name: name, metadata: metadata) == expected, "classify \(name)")
        }
        check(DisplayClass.classify(builtin: true, own: false, vendor: 0x610, name: "XDR ProMotion", metadata: [:]) == .builtin, "ProMotion remains built-in")
        check(DisplayClass.classify(builtin: false, own: true, vendor: 123, name: "HiDPI", metadata: [:]) == .clarity, "own virtual takes precedence")
        for (w, h) in [(1920,1200), (1920,1080), (3440,1440), (5120,1440), (3000,2000), (3840,2160), (5120,2880), (6016,3384), (1200,1920), (1080,1920)] {
            for rate in [23.976, 59.94, 120.0, 144, 165, 240, 360] {
                var config = VirtualScreenConfiguration()
                config.width = w * 2; config.height = h * 2; config.refreshRate = rate
                check(config.validationError == nil, "valid \(w)×\(h) @\(rate)")
                let sizes = config.modes.map { ($0["width"]!.intValue, $0["height"]!.intValue) }
                check(sizes.first?.0 == w && sizes.first?.1 == h, "native HiDPI backing \(w)×\(h)")
                check(sizes.count > 1 && sizes.allSatisfy { $0.0 * h == $0.1 * w && $0.0 <= w && $0.1 <= h }, "aspect and surface bounds \(w)×\(h)")
            }
        }
        for angle in [90.0, 270] {
            let portrait = VirtualScreenConfiguration.orientedSize(width: 1920, height: 1200, rotation: angle, bounds: CGSize(width: 1200, height: 1920))
            check(portrait.0 == 1200 && portrait.1 == 1920, "portrait orientation \(angle)")
            let already = VirtualScreenConfiguration.orientedSize(width: 1200, height: 1920, rotation: angle, bounds: CGSize(width: 1200, height: 1920))
            check(already.0 == 1200 && already.1 == 1920, "driver-oriented mode not swapped twice \(angle)")
        }
        var hp = VirtualScreenConfiguration(); hp.width = 3840; hp.height = 2400
        for (w,h) in [(1920,1200),(1680,1050),(1440,900)] {
            check(hp.modes.contains { $0["width"]!.intValue == w && $0["height"]!.intValue == h }, "HP ladder \(w)×\(h)")
        }
        check(DDCReading(current: 127, maximum: 254).fraction == 0.5, "DDC non-100 maximum")
        check(DDCReading(current: 500, maximum: 254).fraction == 1, "DDC clamps bad reading")
        check(DDCTransport.verificationReason(sent: true, reading: DDCReading(current: 100, maximum: 100), requested: 97)?.hasPrefix("Write ignored") == true, "HP ignored contrast is detected")
        check(DDCTransport.verificationReason(sent: true, reading: DDCReading(current: 127, maximum: 254), requested: 127) == nil, "non-100 write read-back passes")
        check(DDCTransport.verificationReason(sent: true, reading: nil, requested: 50) != nil, "missing write read-back is not success")
        check(DDCTransport.verificationReason(sent: false, reading: DDCReading(current: 50, maximum: 100), requested: 50) != nil, "transport failure is not success")
        var first = DisplayInfo(id: 100, name: "Identical", vendorID: 123, modelID: 456, serialNumber: 0,
            isBuiltin: false, isVirtual: false, isMain: false, isMirrored: false, bounds: .zero,
            pixelWidth: 1920, pixelHeight: 1080, refreshRate: 60)
        first.displayUUID = "same-edid"; first.registryPath = "port-A"
        var second = DisplayInfo(id: 101, name: first.name, vendorID: 123, modelID: 456, serialNumber: 0,
            isBuiltin: false, isVirtual: false, isMain: false, isMirrored: false, bounds: .zero,
            pixelWidth: 1920, pixelHeight: 1080, refreshRate: 60)
        second.displayUUID = "same-edid"; second.registryPath = "port-B"
        var collisions = Set<String>(), ports = Set<String>()
        var peers = [first, second]
        DisplayIdentity.resolve(&peers, collisions: &collisions, portBound: &ports, session: "launch-1")
        check(peers[0].persistentKey != peers[1].persistentKey, "identical serial/UUID uses separate ports")
        let survivingKey = peers[1].persistentKey
        var survivor = [second]
        DisplayIdentity.resolve(&survivor, collisions: &collisions, portBound: &ports, session: "launch-1")
        check(survivor[0].persistentKey == survivingKey, "duplicate disconnect does not shift survivor settings")
        var changedID = DisplayInfo(id: 200, name: second.name, vendorID: 123, modelID: 456, serialNumber: 0,
            isBuiltin: false, isVirtual: false, isMain: false, isMirrored: false, bounds: .zero,
            pixelWidth: 1920, pixelHeight: 1080, refreshRate: 60)
        changedID.registryPath = "port-B"; changedID.displayUUID = "same-edid"
        var reconnected = [changedID]
        DisplayIdentity.resolve(&reconnected, collisions: &collisions, portBound: &ports, session: "launch-2")
        check(reconnected[0].persistentKey == survivingKey, "changed display ID retains connector identity across launch")
        first.registryPath = ""; first.displayUUID = ""
        var unknown = [first]
        DisplayIdentity.resolve(&unknown, collisions: &collisions, portBound: &ports, session: "launch-1")
        check(!unknown[0].identityIsStable && !unknown[0].supportsVirtualHiDPI, "ambiguous identity cannot auto-link HiDPI")
        let oldKey = unknown[0].persistentKey
        unknown = [first]
        DisplayIdentity.resolve(&unknown, collisions: &collisions, portBound: &ports, session: "launch-2")
        check(unknown[0].persistentKey != oldKey, "session-only settings cannot reach a reused ID next launch")
        ResolutionFeature.compatibilityChecks { value, label in check(value, label) }
        print("\(count) compatibility checks passed; no hardware writes")
    }
}
#endif
