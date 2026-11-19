import AppKit
import Carbon
import SwiftUI

struct PresetShortcut: Codable, Equatable {
    var keyCode: UInt32
    var modifiers: UInt32
    var label: String
}

/// Carbon owns these global shortcuts; no event tap or Accessibility grant is used.
final class PresetHotKeys {
    private var handler: EventHandlerRef?
    private var references: [EventHotKeyRef] = []
    private var identifiers: [UInt32: UUID] = [:]
    private let activate: (UUID) -> Void
    private static let signature: OSType = 0x436C7250 // ClrP

    init(presets: [DisplayPreset], activate: @escaping (UUID) -> Void, report: (String) -> Void) {
        self.activate = activate
        var event = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let result = InstallEventHandler(GetApplicationEventTarget(), { _, event, pointer in
            guard let event, let pointer else { return OSStatus(eventNotHandledErr) }
            let owner = Unmanaged<PresetHotKeys>.fromOpaque(pointer).takeUnretainedValue()
            var id = EventHotKeyID()
            guard GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                                    nil, MemoryLayout<EventHotKeyID>.size, nil, &id) == noErr,
                  id.signature == PresetHotKeys.signature, let preset = owner.identifiers[id.id] else { return OSStatus(eventNotHandledErr) }
            DispatchQueue.main.async { [weak owner] in owner?.activate(preset) }
            return noErr
        }, 1, &event, Unmanaged.passUnretained(self).toOpaque(), &handler)
        guard result == noErr else { report("Unable to install preset keyboard shortcuts (\(result))."); return }
        var used = Set<String>()
        for (index, preset) in presets.enumerated() {
            guard let shortcut = preset.shortcut else { continue }
            let identity = "\(shortcut.keyCode)-\(shortcut.modifiers)"
            guard used.insert(identity).inserted else { report("Shortcut for “\(preset.name)” is already assigned to another preset."); continue }
            let id = UInt32(index + 1)
            var reference: EventHotKeyRef?
            let result = RegisterEventHotKey(shortcut.keyCode, shortcut.modifiers,
                EventHotKeyID(signature: Self.signature, id: id), GetApplicationEventTarget(), 0, &reference)
            if result == noErr, let reference { references.append(reference); identifiers[id] = preset.id }
            else { report("Shortcut for “\(preset.name)” is unavailable (\(result)). Choose another shortcut.") }
        }
    }

    deinit {
        references.forEach { UnregisterEventHotKey($0) }
        if let handler { RemoveEventHandler(handler) }
    }
}

struct PresetShortcutRecorder: NSViewRepresentable {
    @Binding var shortcut: PresetShortcut?
    func makeNSView(context: Context) -> RecorderButton { RecorderButton() }
    func updateNSView(_ view: RecorderButton, context: Context) {
        view.shortcut = shortcut
        view.changed = { shortcut = $0 }
        if !view.recording { view.title = shortcut?.label ?? "Record Shortcut…" }
    }

    final class RecorderButton: NSButton {
        var shortcut: PresetShortcut?
        var changed: ((PresetShortcut?) -> Void)?
        var recording = false
        override var acceptsFirstResponder: Bool { true }
        init() {
            super.init(frame: .zero)
            bezelStyle = .rounded
            target = self; action = #selector(record)
            toolTip = "Click, then press a shortcut with Command, Control or Option. Escape cancels; Delete clears."
        }
        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
        @objc private func record() {
            recording = true; title = "Press Shortcut…"
            window?.makeFirstResponder(self)
        }
        override func resignFirstResponder() -> Bool {
            recording = false; title = shortcut?.label ?? "Record Shortcut…"
            return super.resignFirstResponder()
        }
        override func keyDown(with event: NSEvent) {
            guard recording else { super.keyDown(with: event); return }
            if event.keyCode == 53 { endRecording(); return }
            if [51, 117].contains(event.keyCode) { changed?(nil); shortcut = nil; endRecording(); return }
            let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            guard !flags.intersection([.command, .control, .option]).isEmpty else { NSSound.beep(); return }
            var modifiers: UInt32 = 0
            var label = ""
            if flags.contains(.control) { modifiers |= UInt32(controlKey); label += "⌃" }
            if flags.contains(.option) { modifiers |= UInt32(optionKey); label += "⌥" }
            if flags.contains(.shift) { modifiers |= UInt32(shiftKey); label += "⇧" }
            if flags.contains(.command) { modifiers |= UInt32(cmdKey); label += "⌘" }
            let names: [UInt16: String] = [36: "↩", 48: "⇥", 49: "Space", 123: "←", 124: "→", 125: "↓", 126: "↑"]
            label += names[event.keyCode] ?? event.charactersIgnoringModifiers?.uppercased() ?? "Key \(event.keyCode)"
            let shortcut = PresetShortcut(keyCode: UInt32(event.keyCode), modifiers: modifiers, label: label)
            self.shortcut = shortcut; changed?(shortcut); endRecording()
        }
        override func performKeyEquivalent(with event: NSEvent) -> Bool {
            guard recording else { return super.performKeyEquivalent(with: event) }
            keyDown(with: event); return true
        }
        private func endRecording() {
            recording = false; title = shortcut?.label ?? "Record Shortcut…"
            window?.makeFirstResponder(nil)
        }
    }
}
