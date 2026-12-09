import Foundation
import CoreGraphics
import IOKit.graphics
import ClarityAutomationProtocol

/// Reuses the Resolution feature's shared reservation, safety filter, durable
/// recovery journal, verification, quarantine and Keep/Revert UI. Automation
/// further restricts physical external screens to safe public native timings.
extension ResolutionFeature {
    func automationSetResolution(_ display: DisplayInfo, width: Int, height: Int, hiDPI: Bool, refresh: Double?, noConfirm: Bool,
                                 completion: @escaping (Result<[String: Any], Error>) -> Void) {
        precondition(Thread.isMainThread)
        guard !configurationChangePending, display.identityIsStable, CGDisplayMirrorsDisplay(display.id) == 0,
              let previous = CGDisplayCopyDisplayMode(display.id) else {
            completion(.failure(CommandError("Resolution change/recovery pending, or display is mirrored, offline or ambiguous"))); return
        }
        let all = CGDisplayCopyAllDisplayModes(display.id, [kCGDisplayShowDuplicateLowResolutionModes as String: true] as CFDictionary) as? [CGDisplayMode] ?? []
        let native = all.filter { $0.ioFlags & UInt32(kDisplayModeNativeFlag) != 0 }
        let matches = all.filter { mode in
            let safeTiming = native.isEmpty ? (mode.pixelWidth == previous.pixelWidth && mode.pixelHeight == previous.pixelHeight) : native.contains { $0.pixelWidth == mode.pixelWidth && $0.pixelHeight == mode.pixelHeight }
            let externalSafe = mode.ioFlags & UInt32(kDisplayModeSafeFlag) != 0 && mode.ioFlags & UInt32(kDisplayModeInterlacedFlag) == 0 && safeTiming
            return mode.width == width && mode.height == height && (mode.pixelWidth > mode.width || mode.pixelHeight > mode.height) == hiDPI &&
                (refresh.map { ($0 == 0) == (mode.refreshRate == 0) && abs(mode.refreshRate - $0) < 0.1 } ?? true) &&
                mode.isUsableForDesktopGUI() && (display.isBuiltin || display.isVirtual || externalSafe)
        }.sorted { abs($0.refreshRate - (refresh ?? previous.refreshRate)) < abs($1.refreshRate - (refresh ?? previous.refreshRate)) }
        guard let mode = matches.first else { completion(.failure(CommandError("No matching safe public mode. Unsafe and private-only modes are unavailable to automation."))); return }
        func request(_ mode: CGDisplayMode) -> ModeRequest {
            ModeRequest(display: display, width: mode.width, height: mode.height, pixelWidth: mode.pixelWidth, pixelHeight: mode.pixelHeight, refresh: mode.refreshRate)
        }
        let old = request(previous)
        guard let token = beginPresetChange(undo: { [weak self] restored in
            guard let self else { restored(false); return }
            self.applyModes([old], token: nil, restoringPreset: true) { result in restored(result == .success) }
        }, completion: { _ in }) else { completion(.failure(CommandError("A display configuration change is already pending"))); return }
        applyModes([request(mode)], token: token, publicOnly: true) { [weak self] result in
            guard let self else { completion(.failure(CommandError("App stopping"))); return }
            guard self.presetChangeIsActive(token) else { completion(.failure(CommandError("Resolution change expired or was cancelled"))); return }
            guard result == .success else {
                self.cancelPresetChange(token)
                completion(.failure(CommandError("Resolution unavailable, unsafe, quarantined or failed verification (\(result.rawValue)); restoring original"))); return
            }
            // No-confirm means explicit Keep; it never relaxes the mode filter.
            self.finishPresetChange(token, changed: !noConfirm)
            completion(.success(["status": noConfirm ? "kept" : "awaiting-confirmation", "width": mode.width, "height": mode.height,
                                 "HiDPI": mode.pixelWidth > mode.width || mode.pixelHeight > mode.height, "refresh": mode.refreshRate,
                                 "revertAfterSeconds": noConfirm ? 0 : 15]))
        }
    }
}
