import AppKit
import AVFoundation
import ScreenCaptureKit

enum StreamingScale: String, CaseIterable, Identifiable {
    case fit = "Fit", fill = "Fill", stretch = "Stretch", integer = "Integer scale"
    var id: String { rawValue }
}

/// The display layer consumes ScreenCaptureKit's IOSurface-backed buffers without CPU pixel copies.
final class StreamingVideoView: NSView {
    let videoLayer = AVSampleBufferDisplayLayer()
    var pixelSize = CGSize(width: 1920, height: 1080) { didSet { needsLayout = true } }
    var scaling = StreamingScale.fit { didSet { needsLayout = true } }
    var stopAction: (() -> Void)?
    private let stopButton = NSButton(title: "Stop · Esc", target: nil, action: nil)

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.cgColor
        layer?.masksToBounds = true
        videoLayer.videoGravity = .resize
        layer?.addSublayer(videoLayer)
        stopButton.target = self
        stopButton.action = #selector(stopPressed)
        stopButton.bezelStyle = .rounded
        stopButton.toolTip = "Stop this capture. Escape stops all captures."
        addSubview(stopButton)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    @objc private func stopPressed() { stopAction?() }
    func showStopControl(_ show: Bool) { stopButton.isHidden = !show }

    override func layout() {
        super.layout()
        let scale = window?.backingScaleFactor ?? 1
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        videoLayer.frame = Self.videoRect(bounds: bounds, pixels: pixelSize, backingScale: scale, scaling: scaling)
        videoLayer.contentsScale = scale
        videoLayer.magnificationFilter = scaling == .integer ? .nearest : .linear
        videoLayer.minificationFilter = scaling == .integer ? .nearest : .linear
        CATransaction.commit()
        stopButton.frame = NSRect(x: max(8, bounds.width - 112), y: 12, width: 100, height: 28)
    }

    static func videoRect(bounds: CGRect, pixels: CGSize, backingScale: CGFloat, scaling: StreamingScale) -> CGRect {
        guard pixels.width > 0, pixels.height > 0, bounds.width > 0, bounds.height > 0 else { return bounds }
        if scaling == .stretch { return bounds }
        let fit = min(bounds.width / pixels.width, bounds.height / pixels.height)
        let factor: CGFloat
        switch scaling {
        case .fit: factor = fit
        case .fill: factor = max(bounds.width / pixels.width, bounds.height / pixels.height)
        case .integer:
            let physical = fit * backingScale
            factor = (physical >= 1 ? floor(physical) : 1 / ceil(1 / physical)) / backingScale
        case .stretch: return bounds
        }
        let size = CGSize(width: pixels.width * factor, height: pixels.height * factor)
        return CGRect(x: bounds.midX - size.width / 2, y: bounds.midY - size.height / 2, width: size.width, height: size.height)
    }
}

/// Bound pending delivery to one main-queue block and one frame at any capture rate.
final class StreamingFrameOutput: NSObject, SCStreamOutput {
    private let lock = NSLock()
    private var pending: CMSampleBuffer?
    private var scheduled = false
    private var valid = true
    private weak var view: StreamingVideoView?
    var onFirstFrame: (@MainActor () -> Void)?
    private var receivedFrame = false
    init(view: StreamingVideoView) { self.view = view }

    func invalidate(removeImage: Bool = true) {
        lock.lock(); valid = false; pending = nil; lock.unlock()
        if removeImage { view?.videoLayer.flushAndRemoveImage() }
        onFirstFrame = nil
    }
    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen, sampleBuffer.isValid, CMSampleBufferGetImageBuffer(sampleBuffer) != nil,
              let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
              let status = attachments.first?[.status] as? Int, status == SCFrameStatus.complete.rawValue else { return }
        lock.lock()
        guard valid else { lock.unlock(); return }
        pending = sampleBuffer
        let deliver = !scheduled
        scheduled = true
        lock.unlock()
        if deliver { DispatchQueue.main.async { [weak self] in self?.deliverFrame() } }
    }
    @MainActor private func deliverFrame() {
        lock.lock()
        let sample = valid ? pending : nil
        pending = nil; scheduled = false
        lock.unlock()
        guard let sample, let view else { return }
        let displayLayer = view.videoLayer
        if displayLayer.status == .failed { displayLayer.flush() }
        guard displayLayer.isReadyForMoreMediaData else { return }
        // Bypass the playback clock: ScreenCaptureKit supplies live host-time timestamps.
        if let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: true) {
            let dictionary = unsafeBitCast(CFArrayGetValueAtIndex(attachments, 0), to: CFMutableDictionary.self)
            CFDictionarySetValue(dictionary, Unmanaged.passUnretained(kCMSampleAttachmentKey_DisplayImmediately).toOpaque(),
                Unmanaged.passUnretained(kCFBooleanTrue).toOpaque())
        }
        displayLayer.enqueue(sample)
        if !receivedFrame { receivedFrame = true; onFirstFrame?() }
    }
}
