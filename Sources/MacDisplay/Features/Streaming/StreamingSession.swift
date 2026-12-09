import AppKit
import Combine
import ScreenCaptureKit

final class StreamingWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
    var escapeAction: (() -> Void)?
    override func cancelOperation(_ sender: Any?) { escapeAction?() }
}

/// One capture, one output, one window. Async start/stop is serialized and revision checked.
final class StreamingSession: NSObject, ObservableObject, Identifiable, NSWindowDelegate, SCStreamDelegate {
    let id = UUID()
    let sourceKey: String
    let destinationKey: String?
    @Published private(set) var sourceName: String
    @Published private(set) var destinationName: String?
    @Published private(set) var status = "Starting…"
    @Published var fps: Int { didSet { refreshCapture() } }
    @Published var showsCursor: Bool { didSet { refreshCapture() } }
    @Published var alwaysOnTop: Bool { didSet { applyWindowOptions() } }
    @Published var opacity = 1.0 { didSet { applyWindowOptions() } }
    @Published var clickThrough = false { didSet { applyWindowOptions() } }
    @Published var hideTitleBar = false { didSet { applyWindowOptions() } }
    @Published var keepAspect = true { didSet { applyWindowOptions() } }
    @Published var scaling = StreamingScale.fit { didSet { videoView.scaling = scaling; refreshCapture() } }
    @Published var cropX = 0.0 { didSet { refreshCapture() } }
    @Published var cropY = 0.0 { didSet { refreshCapture() } }
    var sleeping = false { didSet { refreshCapture() } }
    var onClose: ((UUID) -> Void)?
    var onFailure: ((UUID, String) -> Void)?
    var onPermissionResult: ((Bool) -> Void)?
    private(set) var window: StreamingWindow!
    private(set) var videoView: StreamingVideoView!
    private var source: DisplayInfo
    private let defaults: UserDefaults
    private var stream: SCStream?
    private var output: StreamingFrameOutput?
    private var captureTask: Task<Void, Never>?
    private var revision = 0
    private var closed = false
    private var presented = false
    private var desiredCapture = true
    private var watchdog: Timer?
    private let captureQueue = DispatchQueue(label: "app.clarity.display.streaming.frames", qos: .userInteractive)
    private let logger = Log.make("streaming")

    init(source: DisplayInfo, destination: DisplayInfo?, fps: Int, cursor: Bool, onTop: Bool, defaults: UserDefaults) {
        self.source = source
        sourceKey = source.persistentKey
        sourceName = source.name
        destinationKey = destination?.persistentKey
        destinationName = destination?.name
        self.fps = fps; showsCursor = cursor; alwaysOnTop = onTop
        self.defaults = defaults
        super.init()
        let sourceSize = source.bounds.size
        let aspect = sourceSize.width.isFinite && sourceSize.height.isFinite && sourceSize.width > 0 && sourceSize.height > 0
            ? sourceSize.width / sourceSize.height : 16.0 / 9.0
        let rect = destination?.nsScreen?.frame ?? NSRect(x: 100, y: 100, width: 560, height: 560 / aspect)
        let style: NSWindow.StyleMask = destination == nil ? [.titled, .closable, .miniaturizable, .resizable] : [.borderless]
        window = StreamingWindow(contentRect: rect, styleMask: style, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.title = destination.map { "\(source.name) → \($0.name)" } ?? "\(source.name) — Picture in Picture"
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        window.isMovableByWindowBackground = destination == nil
        window.backgroundColor = .black
        window.delegate = self
        window.escapeAction = { [weak self] in guard let self else { return }; self.onClose?(self.id) }
        videoView = StreamingVideoView(frame: NSRect(origin: .zero, size: rect.size))
        videoView.autoresizingMask = [.width, .height]
        videoView.stopAction = { [weak self] in guard let self else { return }; self.onClose?(self.id) }
        videoView.showStopControl(destination != nil)
        window.contentView = videoView
        if destination == nil {
            window.contentMinSize = NSSize(width: 200, height: max(80, 200 / aspect))
            if let frame = defaults.string(forKey: frameKey), NSRectFromString(frame).width >= 200 {
                window.setFrame(NSRectFromString(frame), display: false)
            } else { window.center() }
            ensureOnScreen()
        }
        applyWindowOptions()
    }

    private var frameKey: String { "streaming.frame.\(sourceKey)" }
    var isPiP: Bool { destinationKey == nil }

    func show() {
        if isPiP { presented = true; window.makeKeyAndOrderFront(nil) }
        // Full-screen destination is revealed only after the first valid capture frame.
        refreshCapture()
    }

    func bringForward() {
        guard !closed else { return }
        NSApp.unhide(nil)
        NSApp.activate(ignoringOtherApps: true)
        // A destination must never become a black cover while capture is starting.
        if isPiP || presented {
            window.deminiaturize(nil)
            window.makeKeyAndOrderFront(nil)
        }
        refreshCapture()
    }

    func close() {
        guard !closed else { return }
        saveFrame()
        closed = true; revision += 1
        watchdog?.invalidate(); watchdog = nil
        captureTask?.cancel()
        onClose = nil; onFailure = nil; onPermissionResult = nil
        // Window cleanup is synchronous, including when startCapture has not returned yet.
        window.delegate = nil
        window.orderOut(nil)
        window.close()
        output?.invalidate(); output = nil
        if let old = stream {
            stream = nil
            Task { try? await old.stopCapture() }
        }
        videoView.videoLayer.flushAndRemoveImage()
        status = "Stopped"
        logger.info("Closed capture session \(self.id.uuidString, privacy: .public)")
    }

    func reconfigure(source: DisplayInfo, destination: DisplayInfo?) {
        self.source = source
        sourceName = source.name
        destinationName = destination?.name
        if let frame = destination?.nsScreen?.frame { window.setFrame(frame, display: true) }
        else { ensureOnScreen() }
        applyWindowOptions()
        refreshCapture()
    }

    private var wantsCapture: Bool {
        !closed && !sleeping && !NSApp.isHidden && !window.isMiniaturized &&
            (!presented || (window.isVisible && window.occlusionState.contains(.visible)))
    }

    func refreshCapture() {
        guard !closed, window != nil else { return }
        desiredCapture = wantsCapture
        revision += 1
        guard captureTask == nil else { return }
        captureTask = Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.captureTask = nil }
            while !self.closed {
                let target = self.revision
                // Debounce resizing/sliders and coalesce display-mode notifications.
                try? await Task.sleep(nanoseconds: 180_000_000)
                guard !self.closed else { break }
                if target != self.revision { continue }
                self.watchdog?.invalidate(); self.watchdog = nil
                // Retain the last GPU frame while changing capture configuration.
                self.output?.invalidate(removeImage: false); self.output = nil
                if self.wantsCapture { self.armWatchdog() }
                if let old = self.stream {
                    self.stream = nil
                    try? await old.stopCapture()
                }
                guard !self.closed else { break }
                if target != self.revision { continue }
                if !self.wantsCapture { self.status = "Paused · hidden or asleep"; break }
                do { try await self.beginCapture(revision: target) }
                catch {
                    if !self.closed && target == self.revision {
                        let denied = StreamingFeature.isPermissionDenial(error)
                        if denied { self.onPermissionResult?(false) }
                        self.onFailure?(self.id, denied ? StreamingFeature.permissionGuidance : "Could not capture \(self.sourceName): \(error.localizedDescription)")
                    }
                }
                if target == self.revision { break }
            }
        }
    }

    @MainActor private func beginCapture(revision target: Int) async throws {
        status = "Starting…"
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
        guard !closed, target == revision else { return }
        onPermissionResult?(true)
        logger.debug("Session content access: CGPreflight=\(CGPreflightScreenCaptureAccess()); ScreenCaptureKit=success")
        guard let display = content.displays.first(where: { $0.displayID == source.id }),
              display.width > 0, display.height > 0, source.pixelWidth > 0, source.pixelHeight > 0 else {
            throw NSError(domain: "ClarityStreaming", code: 1, userInfo: [NSLocalizedDescriptionKey: "The source display is unavailable. Reopen capture after reconnecting it."])
        }
        let ownApps = content.applications.filter { $0.processID == ProcessInfo.processInfo.processIdentifier }
        // Application exclusion covers existing AND subsequently created PiP/stream windows.
        // If WindowServer hasn't listed us yet, don't risk recursive screen capture.
        guard !ownApps.isEmpty else {
            throw NSError(domain: "ClarityStreaming", code: 2, userInfo: [NSLocalizedDescriptionKey: "Clarity could not be excluded from capture. Please try again."])
        }
        let filter = SCContentFilter(display: display, excludingApplications: ownApps, exceptingWindows: [])
        let configuration = SCStreamConfiguration()
        let x = min(0.45, max(0, cropX)), y = min(0.45, max(0, cropY))
        let crop = CGRect(x: Double(display.width) * x, y: Double(display.height) * y,
            width: Double(display.width) * (1 - 2 * x), height: Double(display.height) * (1 - 2 * y))
        configuration.sourceRect = crop
        let modeRatio = CGFloat(source.pixelWidth) / max(1, CGFloat(source.pixelHeight))
        let visibleRatio = CGFloat(display.width) / max(1, CGFloat(display.height))
        let rotated = abs(log((1 / modeRatio) / visibleRatio)) < abs(log(modeRatio / visibleRatio))
        let sourceScale = CGFloat(rotated ? source.pixelHeight : source.pixelWidth) / max(1, CGFloat(display.width))
        let pixels = CGSize(width: crop.width * sourceScale, height: crop.height * sourceScale)
        let backing = window.backingScaleFactor
        let targetSize = window.contentView?.bounds.size ?? pixels
        // Small PiPs don't allocate a full 5K/6K surface; integer mode retains original pixels.
        let reduction = isPiP && scaling != .integer ? min(1, max(targetSize.width * backing / pixels.width,
            targetSize.height * backing / pixels.height)) : 1
        configuration.width = max(2, Int(pixels.width * reduction) / 2 * 2)
        configuration.height = max(2, Int(pixels.height * reduction) / 2 * 2)
        configuration.pixelFormat = kCVPixelFormatType_32BGRA
        configuration.queueDepth = 3
        configuration.capturesAudio = false
        configuration.showsCursor = showsCursor
        configuration.preservesAspectRatio = false
        let lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
        configuration.minimumFrameInterval = lowPower ? CMTime(value: 1, timescale: Int32(fps == 0 ? 30 : min(30, fps))) :
            (fps == 0 ? .zero : CMTime(value: 1, timescale: Int32(fps)))
        configuration.streamName = "Clarity \(isPiP ? "PiP" : "display stream")"
        videoView.pixelSize = CGSize(width: configuration.width, height: configuration.height)
        updateAspect(size: crop.size)
        let frameOutput = StreamingFrameOutput(view: videoView)
        frameOutput.onFirstFrame = { [weak self] in
            guard let self, !self.closed, target == self.revision else { return }
            self.watchdog?.invalidate(); self.watchdog = nil
            self.status = lowPower ? "Live · Low Power (≤30 fps)" : "Live"
            self.logger.info("First complete video frame: \(self.isPiP ? "PiP" : "stream", privacy: .public); source=\(self.source.id); session=\(self.id.uuidString, privacy: .public)")
            if !self.presented {
                self.presented = true
                self.window.makeKeyAndOrderFront(nil)
                NSApp.activate(ignoringOtherApps: true)
            }
        }
        let newStream = SCStream(filter: filter, configuration: configuration, delegate: self)
        try newStream.addStreamOutput(frameOutput, type: .screen, sampleHandlerQueue: captureQueue)
        output = frameOutput
        do { try await newStream.startCapture() }
        catch {
            frameOutput.invalidate()
            output = nil
            throw error
        }
        guard !closed, target == revision else {
            frameOutput.invalidate()
            try? await newStream.stopCapture()
            output = nil
            return
        }
        stream = newStream
    }

    private func armWatchdog() {
        // Include shareable-content lookup, stopping an old stream, and startCapture.
        // A stalled async call must time out even if options changed in the meantime.
        let timer = Timer(timeInterval: 12, repeats: false) { [weak self] timer in
            DispatchQueue.main.async {
                guard let self, !self.closed, self.watchdog === timer else { return }
                self.onFailure?(self.id, "No video frames arrived from \(self.sourceName). Capture was stopped. Check Screen Recording permission and try again.")
            }
        }
        watchdog = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        DispatchQueue.main.async { [weak self] in
            guard let self, !self.closed, self.stream === stream else { return }
            let denied = StreamingFeature.isPermissionDenial(error)
            if denied { self.onPermissionResult?(false) }
            self.onFailure?(self.id, denied ? StreamingFeature.permissionGuidance : "Capture stopped: \(error.localizedDescription)")
        }
    }

    private func applyWindowOptions() {
        guard window != nil, !closed else { return }
        // Leave the system menu bar (and Clarity's Stop menu) reachable.
        window.level = isPiP ? (alwaysOnTop ? .floating : .normal) : .floating
        window.alphaValue = isPiP ? min(1, max(0.15, opacity)) : 1
        window.ignoresMouseEvents = isPiP && clickThrough
        if isPiP {
            let style: NSWindow.StyleMask = hideTitleBar ? [.borderless, .resizable] : [.titled, .closable, .miniaturizable, .resizable]
            if window.styleMask != style { window.styleMask = style }
            window.isMovableByWindowBackground = true
        }
        updateAspect(size: CGSize(width: source.bounds.width * (1 - 2 * cropX), height: source.bounds.height * (1 - 2 * cropY)))
    }

    private func updateAspect(size: CGSize) {
        guard isPiP else { return }
        window.resizeIncrements = NSSize(width: 1, height: 1)
        if keepAspect {
            window.contentAspectRatio = size
            let current = window.contentView?.bounds.size ?? size
            if abs(current.width / max(1, current.height) - size.width / max(1, size.height)) > 0.01 {
                window.setContentSize(NSSize(width: current.width, height: current.width * size.height / max(1, size.width)))
            }
        } else { window.contentResizeIncrements = NSSize(width: 1, height: 1) }
    }

    private func ensureOnScreen() {
        guard isPiP else { return }
        let screens = NSScreen.screens
        let screen = screens.max { $0.visibleFrame.intersection(window.frame).width * $0.visibleFrame.intersection(window.frame).height <
            $1.visibleFrame.intersection(window.frame).width * $1.visibleFrame.intersection(window.frame).height } ?? NSScreen.main
        guard let visible = screen?.visibleFrame else { return }
        var rect = window.frame
        let shrink = min(1, min(visible.width / rect.width, visible.height / rect.height))
        rect.size = NSSize(width: rect.width * shrink, height: rect.height * shrink)
        rect.origin.x = max(visible.minX, min(rect.minX, visible.maxX - rect.width))
        rect.origin.y = max(visible.minY, min(rect.minY, visible.maxY - rect.height))
        window.setFrame(rect, display: false)
    }

    func snap(_ corner: Int) {
        guard isPiP, let visible = (window.screen ?? NSScreen.main)?.visibleFrame else { return }
        var rect = window.frame
        rect.origin.x = corner % 2 == 0 ? visible.minX + 12 : visible.maxX - rect.width - 12
        rect.origin.y = corner < 2 ? visible.maxY - rect.height - 12 : visible.minY + 12
        window.setFrame(rect, display: true, animate: true)
        saveFrame()
    }
    private func saveFrame() { if isPiP { defaults.set(NSStringFromRect(window.frame), forKey: frameKey) } }
    private func visibilityChanged() {
        if wantsCapture != desiredCapture { refreshCapture() }
    }
    func windowWillClose(_ notification: Notification) { if !closed { onClose?(id) } }
    func windowDidResize(_ notification: Notification) { saveFrame(); videoView.needsLayout = true; refreshCapture() }
    func windowDidMove(_ notification: Notification) { saveFrame() }
    func windowDidChangeBackingProperties(_ notification: Notification) { refreshCapture() }
    func windowDidChangeOcclusionState(_ notification: Notification) { visibilityChanged() }
    func windowDidMiniaturize(_ notification: Notification) { visibilityChanged() }
    func windowDidDeminiaturize(_ notification: Notification) { visibilityChanged() }
}
