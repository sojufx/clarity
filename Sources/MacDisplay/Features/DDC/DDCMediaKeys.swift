import AppKit
import ApplicationServices

/// The tap is installed on the main run loop, so UI and display state stay on main.
final class DDCMediaKeys {
    enum Action { case brightness, volume, mute }
    var canHandle: ((Action) -> Bool)?
    var adjust: ((Action, Double) -> Void)?
    private var tap: CFMachPort?
    private var source: CFRunLoopSource?
    private var swallowed: Set<Int> = []
    var isRunning: Bool { tap != nil }

    func start() -> Bool {
        guard tap == nil else { return true }
        guard AXIsProcessTrusted(), let systemDefined = CGEventType(rawValue: 14) else { return false }
        let mask = CGEventMask(1) << systemDefined.rawValue
        guard let tap = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap,
                                         options: .defaultTap, eventsOfInterest: mask, callback: { _, type, event, info in
            guard let info else { return Unmanaged.passUnretained(event) }
            let handler = Unmanaged<DDCMediaKeys>.fromOpaque(info).takeUnretainedValue()
            if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
                handler.swallowed.removeAll()
                if let tap = handler.tap { CGEvent.tapEnable(tap: tap, enable: true) }
                return Unmanaged.passUnretained(event)
            }
            return handler.handle(event) ? nil : Unmanaged.passUnretained(event)
        }, userInfo: Unmanaged.passUnretained(self).toOpaque()) else { return false }
        guard let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0) else {
            CFMachPortInvalidate(tap)
            return false
        }
        self.tap = tap
        self.source = source
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        return true
    }

    private func handle(_ event: CGEvent) -> Bool {
        guard let nsEvent = NSEvent(cgEvent: event), nsEvent.type == .systemDefined,
              nsEvent.subtype.rawValue == 8 else { return false }
        let key = (nsEvent.data1 >> 16) & 0xffff
        let state = (nsEvent.data1 >> 8) & 0xff
        let action: Action
        let direction: Double
        switch key {
        case 2: action = .brightness; direction = 1
        case 3: action = .brightness; direction = -1
        case 0: action = .volume; direction = 1
        case 1: action = .volume; direction = -1
        case 7: action = .mute; direction = 0
        default: return false
        }
        if state == 0x0b { return swallowed.remove(key) != nil }
        guard state == 0x0a else { return false }
        guard canHandle?(action) == true else { return false }
        swallowed.insert(key)
        let fine = nsEvent.modifierFlags.contains([.shift, .option])
        adjust?(action, direction * (fine ? 1.0 / 64 : 1.0 / 16))
        return true
    }

    func stop() {
        if let tap { CGEvent.tapEnable(tap: tap, enable: false); CFMachPortInvalidate(tap) }
        if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
        tap = nil; source = nil; swallowed.removeAll()
    }
    deinit { stop() }
}
