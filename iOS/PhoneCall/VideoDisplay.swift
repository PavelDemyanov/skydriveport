import AVFoundation
import CallCore
import Combine
import CoreImage
import Metal
import UIKit
import UIKit.UIGestureRecognizerSubclass
import SwiftUI
import VideoToolbox

/// A compressed packet, a decoded buffer and a displayed frame are distinct events.
/// Only a Metal drawable presented on an active scene can renew the remote lease.
final class VideoDecoder: @unchecked Sendable {
    private let queue = DispatchQueue(label: "skyport.decode", qos: .userInitiated)
    private let capacity = DispatchSemaphore(value: 5)
    private var focusReceiver = FocusReceiver()
    private let detailPainter = DetailPainter()
    private var format: CMVideoFormatDescription?
    private var session: VTDecompressionSession?
    private var needsKey = true
    private var lastSets: [Data] = []
    private let output: @MainActor (CVPixelBuffer, UInt64, CVPixelBuffer?, FocusRegion?) -> Void

    init(output: @escaping @MainActor (CVPixelBuffer, UInt64, CVPixelBuffer?, FocusRegion?) -> Void) {
        self.output = output
    }
    deinit { if let session { VTDecompressionSessionInvalidate(session) } }

    func decode(_ packet: VideoPacket) {
        guard capacity.wait(timeout: .now()) == .success else {
            // Preserve fragment order even while waiting for a decodable base.
            let fragment = packet.focus, serial = packet.presentationMicros
            queue.async {
                self.needsKey = true
                _ = self.focusReceiver.receive(fragment,serial:serial)
            }
            return
        }
        queue.async { [self] in
            defer { capacity.signal() }
            let layer = focusReceiver.receive(packet.focus,serial:packet.presentationMicros)
            if packet.isKeyframe {
                guard (2...4).contains(packet.parameterSets.count) else { needsKey = true; return }
                if session == nil || packet.parameterSets != lastSets { configure(packet.parameterSets) }
                needsKey = false
            }
            guard !needsKey, let format, let session,
                  let sample = Self.makeSample(packet, format: format) else { return }
            let serial = packet.presentationMicros
            let status = VTDecompressionSessionDecodeFrame(session, sampleBuffer: sample, flags: [],
                                                            infoFlagsOut: nil) { [weak self] status, flags, image, _, _ in
                guard status == noErr, !flags.contains(.frameDropped), let image else { return }
                let enhanced = layer.flatMap { self?.detailPainter.render(image,focus:$0) }
                let region = layer?.region
                DispatchQueue.main.async { self?.output(image, serial, enhanced, region) }
            }
            if status != noErr { needsKey = true; invalidate() }
        }
    }

    private func invalidate() {
        if let session { VTDecompressionSessionInvalidate(session) }
        session = nil
        format = nil
        lastSets = []
    }
    private func configure(_ sets: [Data]) {
        invalidate()
        guard let description = Self.makeFormat(sets) else { return }
        let size = CMVideoFormatDescriptionGetDimensions(description)
        guard (16...4096).contains(size.width), (16...4096).contains(size.height),
              size.width * size.height <= 9_000_000 else { return }
        let destination: [CFString:Any] = [
            kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
            kCVPixelBufferMetalCompatibilityKey: true,
            kCVPixelBufferIOSurfacePropertiesKey: [:] as [String:Any]
        ]
        var created: VTDecompressionSession?
        let status = VTDecompressionSessionCreate(allocator: nil, formatDescription: description,
            decoderSpecification: nil, imageBufferAttributes: destination as CFDictionary,
            outputCallback: nil, decompressionSessionOut: &created)
        guard status == noErr, let created else { return }
        VTSessionSetProperty(created, key: kVTDecompressionPropertyKey_RealTime, value: kCFBooleanTrue)
        session = created
        format = description
        lastSets = sets
    }

    private static func makeFormat(_ sets: [Data]) -> CMVideoFormatDescription? {
        let pointers = sets.map { set -> UnsafeMutablePointer<UInt8> in
            let p = UnsafeMutablePointer<UInt8>.allocate(capacity: set.count)
            set.copyBytes(to: p, count: set.count)
            return p
        }
        defer { pointers.forEach { $0.deallocate() } }
        let constPointers = pointers.map { UnsafePointer($0) }
        let sizes = sets.map(\.count)
        var format: CMVideoFormatDescription?
        let status = CMVideoFormatDescriptionCreateFromH264ParameterSets(
            allocator: nil, parameterSetCount: sets.count, parameterSetPointers: constPointers,
            parameterSetSizes: sizes, nalUnitHeaderLength: 4, formatDescriptionOut: &format)
        return status == noErr ? format : nil
    }

    private static func makeSample(_ packet: VideoPacket, format: CMVideoFormatDescription) -> CMSampleBuffer? {
        var block: CMBlockBuffer?
        let length = packet.avccData.count
        guard CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: nil, blockLength: length,
                                                 blockAllocator: nil, customBlockSource: nil, offsetToData: 0,
                                                 dataLength: length, flags: 0, blockBufferOut: &block) == noErr,
              let block else { return nil }
        let copied = packet.avccData.withUnsafeBytes { raw in
            CMBlockBufferReplaceDataBytes(with: raw.baseAddress!, blockBuffer: block, offsetIntoDestination: 0,
                                          dataLength: length)
        }
        guard copied == noErr else { return nil }
        var sample: CMSampleBuffer?
        var sizes = [length]
        guard CMSampleBufferCreateReady(allocator: nil, dataBuffer: block, formatDescription: format,
                                        sampleCount: 1, sampleTimingEntryCount: 0, sampleTimingArray: nil,
                                        sampleSizeEntryCount: 1, sampleSizeArray: &sizes,
                                        sampleBufferOut: &sample) == noErr, let sample else { return nil }
        // Show each frame as soon as it arrives: live view, not smooth playback.
        if let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: true),
           CFArrayGetCount(attachments) > 0 {
            let dict = unsafeBitCast(CFArrayGetValueAtIndex(attachments, 0), to: CFMutableDictionary.self)
            CFDictionarySetValue(dict, Unmanaged.passUnretained(kCMSampleAttachmentKey_DisplayImmediately).toOpaque(),
                                 Unmanaged.passUnretained(kCFBooleanTrue).toOpaque())
        }
        return sample
    }
}

private final class MetalCanvas: UIView {
    override class var layerClass: AnyClass { CAMetalLayer.self }
    var surface: CAMetalLayer { layer as! CAMetalLayer }
}

final class PictureView: UIScrollView, UIScrollViewDelegate {
    private let canvas = MetalCanvas()
    private var gpu: MTLCommandQueue?
    private var painter: CIContext?
    private let space = CGColorSpaceCreateDeviceRGB()
    private var pixels = CGSize.zero
    var imageAspect: CGFloat? { pixels.height > 0 ? pixels.width / pixels.height : nil }
    private var available = CGSize.zero
    private var calculating = false
    // Coordinates in the Mac image, independent of resolution, window and zoom.
    // Keep an axis even when a temporary layout fits that entire axis.
    private var focus = CGPoint(x: 0.5, y: 0.5)
    private var generation: UInt64 = 0
    private var newest: UInt64 = 0
    private var ready = false
    private var mostRecent: (CVPixelBuffer, UInt64)?
    private var fallback: (image: CVPixelBuffer, region: FocusRegion)?
    private(set) var hasFocusedImage = false
    private var decoder: VideoDecoder?
    var onVisible: ((UInt64) -> Void)?
    var prepareClick: ((ScreenPoint, UInt64) -> ((DirectButton) -> Bool)?)?
    var zoomChanged: ((CGFloat) -> Void)?
    private var attempt: UInt64 = 0
    var screenMode: ScreenMode = .viewOnly {
        didSet {
            guard screenMode != oldValue else { return }
            cancelInput()
            configureInput()
        }
    }
    typealias PadSender = (TrackpadAction, UInt64, CGRect) -> Bool
    var prepareTrackpad: (() -> PadSender?)?
    var prepareDrag: ((ScreenPoint?, CGRect) -> DragDelivery.Sender?)?
    private let drag = DragDelivery()
    private var dragArmed = false
    private var dragRefused = false
    private var directDrag: (origin:ScreenPoint, offset:CGPoint, distance:CGPoint)?
    private var edge = DragEdge()
    private var edgeTimer: Timer?
    private(set) var viewportVersion: UInt64 = 0
    private let motion = TrackpadMotion()
    var viaRelay: Bool {
        get { motion.relay }
        set { motion.relay = newValue }
    }
    private var panning = false
    private var lastCursor: (CGPoint, CFTimeInterval)?
    private let cursorRing = UIView(frame: CGRect(x: 0, y: 0, width: 27, height: 27))
    private let panLabel = UILabel()
    private let padRecognizer = TrackpadRecognizer(target: nil, action: nil)
    private weak var secondaryPad: FoldPadView?
    private weak var strokeOwner: TrackpadRecognizer?
    enum Navigation { case wheel(Int, Int, at: ScreenPoint? = nil), page(PageDirection) }
    typealias NavigationSender = (Navigation) -> Bool
    var prepareNavigation: (() -> NavigationSender?)?
    private var navigate: NavigationSender?
    private let wheel = TrackpadWheel()
    private var arrestedMomentum = false
    private var overDock = false
    private var pinchOrigin: (CGFloat, CGPoint)?
    let cursorPositions = PassthroughSubject<CGPoint, Never>()
    private var physicalCursor: ScreenPoint?
    private lazy var zoomTap = UITapGestureRecognizer(target: self, action: #selector(toggleZoom(_:)))

    init() {
        super.init(frame: .zero)
        delegate = self
        backgroundColor = .black
        clipsToBounds = true
        bouncesZoom = true
        showsHorizontalScrollIndicator = false
        showsVerticalScrollIndicator = false
        contentInsetAdjustmentBehavior = .never
        minimumZoomScale = 1
        maximumZoomScale = 6
        canvas.isHidden = true
        // All input belongs to the viewport, including over the Metal layer
        // when magnification removes the letterbox margins.
        canvas.isUserInteractionEnabled = false
        addSubview(canvas)
        isMultipleTouchEnabled = true
        let tap = zoomTap
        tap.numberOfTapsRequired = 2
        addGestureRecognizer(tap)
        drag.onFailure = { [weak self] in self?.cancelInput() }
        bind(padRecognizer)
        addGestureRecognizer(padRecognizer)
        cursorRing.layer.cornerRadius = 13.5
        cursorRing.layer.borderWidth = 2
        cursorRing.layer.shadowColor = UIColor.black.cgColor
        cursorRing.layer.shadowOpacity = 0.8
        cursorRing.layer.shadowRadius = 2
        cursorRing.layer.shadowOffset = .zero
        panLabel.backgroundColor = UIColor.black.withAlphaComponent(0.82)
        panLabel.textColor = .white
        panLabel.textAlignment = .center
        panLabel.font = .systemFont(ofSize: 14, weight: .semibold)
        panLabel.adjustsFontSizeToFitWidth = true
        panLabel.layer.cornerRadius = 17
        panLabel.clipsToBounds = true
        for overlay in [cursorRing, panLabel] {
            overlay.isHidden = true
            overlay.isUserInteractionEnabled = false
            overlay.isAccessibilityElement = false
            addSubview(overlay)
        }
        if let device = MTLCreateSystemDefaultDevice() {
            gpu = device.makeCommandQueue()
            painter = CIContext(mtlDevice:device, options:[.cacheIntermediates:false])
            canvas.surface.device = device
            canvas.surface.framebufferOnly = false
            canvas.surface.pixelFormat = .bgra8Unorm
            canvas.surface.colorspace = space
            canvas.surface.allowsNextDrawableTimeout = true
        }
        isAccessibilityElement = true
        accessibilityLabel = "Экран Mac"
        accessibilityIdentifier = "session.video"
        configureInput()
    }
    required init?(coder: NSCoder) { fatalError() }

    func begin() {
        clear()
        installDecoder()
    }
    /// A delayed burst can occupy all pending decode slots exactly when
    /// the first independent recovery picture arrives. Give it a new queue
    /// and discard callbacks from the old one without changing the viewport.
    func resumeStream(after barrier: UInt64) {
        generation &+= 1
        fallback = nil
        hasFocusedImage = false
        mostRecent = nil
        attempt = max(attempt,barrier)
        installDecoder()
    }
    private func installDecoder() {
        let current = generation
        decoder = VideoDecoder { [weak self] image, serial, sharp, region in
            guard let self, self.generation == current else { return }
            self.draw(image, serial, sharp:sharp, region:region)
        }
    }
    func enqueue(_ packet: VideoPacket) { decoder?.decode(packet) }
    func clear() {
        cancelInput()
        physicalCursor = nil
        generation &+= 1
        decoder = nil
        fallback = nil
        hasFocusedImage = false
        mostRecent = nil
        pixels = .zero
        newest = 0
        attempt = 0
        ready = false
        canvas.isHidden = true
        setZoomScale(1, animated: false)
        focus = CGPoint(x: 0.5, y: 0.5)
    }
    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil { setNeedsLayout() } else { cancelInput() }
    }
    override func layoutSubviews() {
        super.layoutSubviews()
        guard !calculating, bounds.width > 0, bounds.height > 0 else { return }
        if bounds.size != available {
            available = bounds.size
            resizeContent(preserving: ready)
        }
        centerContent()
        checkViewport()
        if !ready, let (image,serial) = mostRecent, window != nil {
            mostRecent = nil
            draw(image, serial)
        }
    }
    // A zoom, fold or pan can reveal pixels outside the completed crop before
    // the next network frame. Redraw the same base as one surface immediately.
    // This local redraw has NO presentation callback and cannot renew a lease.
    private func checkViewport() {
        guard !calculating, let old = fallback, let viewport = visibleViewport(),
              !old.region.covers(viewport), let painter, let command = gpu?.makeCommandBuffer(),
              let drawable = canvas.surface.nextDrawable() else { return }
        fallback = nil
        hasFocusedImage = false
        let image = CIImage(cvPixelBuffer:old.image)
        let size = CGSize(width:drawable.texture.width,height:drawable.texture.height)
        let scale = CGAffineTransform(scaleX:size.width/image.extent.width,y:size.height/image.extent.height)
        painter.render(image.transformed(by:scale),to:drawable.texture,commandBuffer:command,
                       bounds:CGRect(origin:.zero,size:size),colorSpace:space)
        command.present(drawable)
        command.commit()
    }

    private func draw(_ base: CVPixelBuffer, _ id: UInt64,
                      sharp: CVPixelBuffer? = nil, region: FocusRegion? = nil) {
        guard id > newest, id > attempt else { return }
        guard window?.windowScene?.activationState == .foregroundActive, !isHidden,
              bounds.width > 0, bounds.height > 0 else {
            mostRecent = (base,id)
            return
        }
        let buffer: CVPixelBuffer
        let useFocus: Bool
        if let sharp, let region, let rect = visibleViewport(), region.covers(rect) {
            buffer = sharp
            useFocus = true
        } else {
            buffer = base
            useFocus = false
        }
        let size = CGSize(width:CVPixelBufferGetWidth(buffer),height:CVPixelBufferGetHeight(buffer))
        if size != pixels {
            // A bitrate change can alter the pixel count every few seconds.
            // Keep the zoom and the area under the user's fingers on the same display.
            let sameImage = ready && pixels.height > 0 &&
                abs((size.width/size.height)/(pixels.width/pixels.height)-1) < 0.02
            pixels = size
            if !sameImage || available != bounds.size {
                available = bounds.size
                resizeContent(preserving: sameImage)
            }
        }
        canvas.isHidden = false
        canvas.surface.drawableSize = size
        guard let painter, let command = gpu?.makeCommandBuffer(), let drawable = canvas.surface.nextDrawable() else { return }
        let current = generation
        attempt = id
        hasFocusedImage = useFocus
        fallback = useFocus ? region.map { (base,$0) } : nil
        painter.render(CIImage(cvPixelBuffer:buffer),to:drawable.texture,commandBuffer:command,
                       bounds:CGRect(origin:.zero,size:size),colorSpace:space)
        let acknowledge: @Sendable () -> Void = { [weak self] in
            DispatchQueue.main.async {
                guard let self, self.generation == current, self.newest < id, !self.canvas.isHidden,
                      let window = self.window, window.windowScene?.activationState == .foregroundActive,
                      !window.isHidden, self.convert(self.bounds,to:window).intersects(window.bounds)
                else { return }
                self.newest = id
                self.ready = true
                self.mostRecent = nil
                self.onVisible?(id)
            }
        }
        #if targetEnvironment(simulator)
        // The simulator SDK has no Metal presentation callback. Test rendering there
        // using GPU completion. A physical phone always requires actual presentation.
        command.addCompletedHandler { finished in
            if finished.status == .completed { acknowledge() }
        }
        #else
        drawable.addPresentedHandler { display in
            if display.presentedTime > 0 { acknowledge() }
        }
        #endif
        command.present(drawable)
        command.commit()
    }
    private func resizeContent(preserving: Bool) {
        guard pixels.width > 0, pixels.height > 0, available.width > 0, available.height > 0 else { return }
        cancelInput()
        calculating = true
        defer { calculating = false }
        let zoom = preserving ? min(maximumZoomScale, max(minimumZoomScale, zoomScale)) : 1
        if !preserving || zoom <= 1 { focus = CGPoint(x: 0.5, y: 0.5) }
        // Break gestures with coordinates in the old window, including a double tap
        // still waiting for its second contact and an interrupted pinch.
        for recognizer in [zoomTap, panGestureRecognizer, pinchGestureRecognizer].compactMap({ $0 }) where recognizer.isEnabled {
            recognizer.isEnabled = false
            recognizer.isEnabled = true
        }
        setZoomScale(1, animated:false)
        let scale = min(available.width / pixels.width, available.height / pixels.height)
        let size = CGSize(width:pixels.width * scale,height:pixels.height * scale)
        canvas.frame = CGRect(origin:.zero,size:size)
        contentSize = size
        if zoom > 1 { setZoomScale(zoom, animated: false) }
        centerContent()
        let proposed = CGPoint(x: canvas.frame.minX + focus.x * canvas.frame.width - available.width / 2,
                               y: canvas.frame.minY + focus.y * canvas.frame.height - available.height / 2)
        setContentOffset(bounded(proposed), animated: false)
        if !preserving { zoomChanged?(zoomScale) }
    }
    private func bounded(_ offset: CGPoint) -> CGPoint {
        CGPoint(x: max(-contentInset.left, min(contentSize.width - bounds.width + contentInset.right, offset.x)),
                y: max(-contentInset.top, min(contentSize.height - bounds.height + contentInset.bottom, offset.y)))
    }
    private func rememberFocus() {
        guard !calculating, ready, bounds.size == available else { return }
        let image = canvas.frame
        if zoomScale <= 1 { focus = CGPoint(x: 0.5, y: 0.5); return }
        if image.width > bounds.width + 0.5 {
            focus.x = min(1, max(0, (bounds.midX - image.minX) / image.width))
        }
        if image.height > bounds.height + 0.5 {
            focus.y = min(1, max(0, (bounds.midY - image.minY) / image.height))
        }
    }
    private func centerContent() {
        let x = max(0,(bounds.width - canvas.frame.width)/2)
        let y = max(0,(bounds.height - canvas.frame.height)/2)
        let inset = UIEdgeInsets(top:y,left:x,bottom:y,right:x)
        if contentInset != inset { contentInset = inset }
    }
    func viewForZooming(in scrollView: UIScrollView) -> UIView? { canvas }
    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        if isDragging || isDecelerating || isZooming { rememberFocus() }
        checkViewport()
    }
    func scrollViewDidZoom(_ scrollView: UIScrollView) {
        guard !calculating else { return }
        centerContent()
        rememberFocus()
        checkViewport()
        zoomChanged?(zoomScale)
    }
    func scrollViewDidEndZooming(_ scrollView: UIScrollView, with view: UIView?, atScale scale: CGFloat) {
        rememberFocus()
        if let point = cursorInViewport { cursorPositions.send(point) }
    }
    private var stableForTap: Bool {
        ready && newest != 0 && !canvas.isHidden && !isHidden && !calculating &&
        !isZooming && !isZoomBouncing && !isDragging && !isDecelerating &&
        window?.windowScene?.activationState == .foregroundActive
    }

    /// The frame, geometry and target are fixed at touch-down. The button is
    /// resolved later by the owner of the contact, never by a second recognizer.
    private func captureDirect(at location: CGPoint) -> ((DirectButton) -> Void)? {
        guard screenMode == .direct, stableForTap, !wheel.coasting, bounds.contains(location),
              let point = ScreenPoint(location: canvas.convert(location, from: self), in: canvas.bounds),
              let send = prepareClick?(point, newest) else { return nil }
        let layout = bounds, image = canvas.frame, epoch = generation, start = CACurrentMediaTime()
        let version = viewportVersion
        return { [weak self] button in
            guard let self, self.generation == epoch, self.stableForTap,
                  self.bounds == layout, self.canvas.frame == image,
                  self.screenMode == .direct, self.viewportVersion == version,
                  CACurrentMediaTime()-start < 0.95, send(button) else { return }
            self.showTap(at: location, secondary: button == .secondary)
        }
    }

    func captureTap(at location: CGPoint, button: DirectButton = .primary) -> (() -> Void)? {
        guard let send = captureDirect(at: location) else { return nil }
        return { send(button) }
    }

    private struct TouchDown {
        let origin: CGPoint
        let isSecond: Bool
        let send: ((DirectButton) -> Void)?
    }
    private var touchDown: TouchDown?
    private var delayedTap: (origin: CGPoint, ended: TimeInterval, fire: () -> Void)?
    private var tapTimer: Timer?

    private func clearDirect() {
        tapTimer?.invalidate()
        tapTimer = nil
        delayedTap = nil
        touchDown = nil
    }
    private func beginDirect(at point: CGPoint) {
        let old = delayedTap
        clearDirect()
        let second = old.map {
            DirectContact.isDouble(from:$0.origin, to:point, interval:CACurrentMediaTime() - $0.ended)
        } ?? false
        if !second { old?.fire() }
        let local = convert(point, from:nil)
        touchDown = TouchDown(origin: point, isSecond: second, send: captureDirect(at:local))
    }
    @objc private func sendSingleTap() {
        let pending = delayedTap
        clearDirect()
        pending?.fire()
    }
    private func directStroke(_ effect: DirectContact.Output) {
        guard screenMode == .direct, stableForTap else { return endStroke(cancelled:true) }
        switch effect {
        case .armed:
            if touchDown?.send != nil { armDrag() }
        case .drag(let distance):
            guard let down = touchDown, down.send != nil else { return }
            if !dragArmed { armDrag() }
            if directDrag == nil {
                let point = canvas.convert(down.origin,from:nil)
                guard let start = ScreenPoint(location:point, in:canvas.bounds) else { return }
                directDrag = (start, contentOffset, distance)
            }
            directDrag?.distance = distance
            moveDirectDrag()
        case .pan(let step):
            touchDown = nil
            if zoomScale > 1.01 {
                panning = true
                pan(by:step)
            }
        case .primary, .secondary:
            guard !arrestedMomentum, let down = touchDown else { return }
            touchDown = nil
            if effect == .secondary {
                // The old action was resolved on a timer. Now a hold can turn
                // into a drag until lift. Bind long releases to a fresh frame.
                if down.send != nil {
                    captureDirect(at:convert(down.origin,from:nil))?(.secondary)
                }
            } else if down.isSecond {
                zoomAround(canvas.convert(down.origin, from:nil))
            } else if let send = down.send {
                delayedTap = (down.origin, CACurrentMediaTime(), { send(.primary) })
                let timer = Timer(timeInterval:DirectContact.doubleInterval, target:self,
                                  selector:#selector(sendSingleTap), userInfo:nil, repeats:false)
                tapTimer = timer
                RunLoop.main.add(timer, forMode:.common)
            }
        }
    }

    private func showTap(at point: CGPoint, secondary: Bool) {
        let dot = UIView(frame: CGRect(origin: .zero, size: CGSize(width: 30, height: 30)))
        dot.isUserInteractionEnabled = false
        dot.isAccessibilityElement = false
        dot.center = point
        dot.layer.cornerRadius = 15
        dot.layer.borderWidth = 2
        dot.layer.borderColor = UIColor.white.cgColor
        dot.backgroundColor = secondary ? UIColor.systemOrange.withAlphaComponent(0.7) :
            UIColor(red:0.18, green:0.94, blue:0.82, alpha:0.48)
        dot.layer.shadowColor = UIColor.black.cgColor
        dot.layer.shadowRadius = 3
        dot.layer.shadowOpacity = 0.65
        dot.layer.shadowOffset = .zero
        addSubview(dot)
        UIView.animate(withDuration:0.38,delay:0,options:[.curveEaseOut,.allowUserInteraction]) {
            if !UIAccessibility.isReduceMotionEnabled { dot.transform = CGAffineTransform(scaleX: 1.55, y: 1.55) }
            dot.alpha = 0
        } completion: { _ in dot.removeFromSuperview() }
    }
    // MARK: - Relative pointer and viewport ownership
    // The video and folded control pad share a single stroke, sender and
    // motion budget. Contacts on opposite panes must not become two clicks.
    private func bind(_ recognizer: TrackpadRecognizer) {
        recognizer.cancelsTouchesInView = false
        recognizer.delaysTouchesBegan = false
        recognizer.delaysTouchesEnded = false
        recognizer.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
        recognizer.start = { [weak self, weak recognizer] in
            guard let self, let recognizer else { return }
            let other = recognizer === self.padRecognizer ? self.secondaryPad?.pad : self.padRecognizer
            self.arrestedMomentum = self.wheel.coasting
            self.dragRefused = false
            self.wheel.cancel()
            guard other?.hasContacts != true, self.pinchOrigin == nil else {
                self.cancelInput()
                return
            }
            guard !self.overDock, self.screenMode != .viewOnly, self.stableForTap else { return }
            self.strokeOwner = recognizer
            self.navigate = self.prepareNavigation?()
            if self.screenMode == .trackpad { self.motion.begin(self.captureTrackpad()) }
        }
        recognizer.directStart = { [weak self, weak recognizer] point in
            guard let self, let recognizer, self.strokeOwner === recognizer else { return }
            self.beginDirect(at:point)
        }
        recognizer.directOutput = { [weak self, weak recognizer] effect in
            guard let self, let recognizer, self.strokeOwner === recognizer else { return }
            self.directStroke(effect)
        }
        recognizer.pairOrigin = { [weak self, weak recognizer] center in
            guard let self, let recognizer, self.strokeOwner === recognizer,
                  let sender = self.navigate else { return }
            var target: ScreenPoint?
            if self.screenMode == .direct {
                // In direct mode the fingers, not the last cursor position,
                // choose the window. Keep this location through inertia.
                guard let point = ScreenPoint(location:self.canvas.convert(center,from:nil),
                                              in:self.canvas.bounds) else { return }
                target = point
            }
            let anchor = target
            self.wheel.begin(relay:self.viaRelay, send: { action in
                guard case let .scroll(x,y) = action else { return false }
                return sender(.wheel(x,y,at:anchor))
            })
        }
        recognizer.additionalFinger = { [weak self, weak recognizer] in
            guard let self, let recognizer, self.strokeOwner === recognizer else { return }
            if self.drag.active || self.dragRefused {
                // A second finger cancels a held object. Never reinterpret
                // this same sequence as zoom, wheel, right-click or swipe.
                recognizer.abandon()
                return
            }
            self.disarmDrag()
            self.motion.discardTravel()
            self.clearDirect()
            if self.screenMode == .direct { self.panning = false }
            else if self.panning { self.endStroke(cancelled:true) }
        }
        recognizer.groupOutput = { [weak self, weak recognizer] effect in
            guard let self, let recognizer, self.strokeOwner === recognizer else { return }
            self.groupStroke(effect, onPad: recognizer !== self.padRecognizer)
        }
        recognizer.groupLift = { [weak self, weak recognizer] in
            guard let self, let recognizer, self.strokeOwner === recognizer else { return }
            self.wheel.end()
        }
        recognizer.output = { [weak self, weak recognizer] effect in
            guard let self, let recognizer, self.strokeOwner === recognizer else { return }
            if self.screenMode == .trackpad { self.stroke(effect) }
        }
        recognizer.finish = { [weak self, weak recognizer] cancelled in
            guard let self, let recognizer, self.strokeOwner === recognizer else { return }
            self.endStroke(cancelled: cancelled)
        }
    }

    fileprivate func attach(_ pad: FoldPadView) {
        guard secondaryPad !== pad else { return }
        secondaryPad?.pad.abandon()
        secondaryPad = pad
        bind(pad.pad)
    }
    fileprivate func detach(_ pad: FoldPadView) {
        guard secondaryPad === pad else { return }
        pad.pad.abandon()
        stopWheel()
        secondaryPad = nil
    }

    fileprivate func beginDockPinch() -> Bool {
        guard screenMode == .direct, stableForTap, !overDock, !panning, !drag.active, pinchOrigin == nil else { return false }
        cancelInput()
        overDock = true
        return true
    }
    fileprivate func moveDockPinch(_ effect: FingerGroup.Output) {
        guard overDock, case .pinch = effect else { return }
        groupStroke(effect,onPad:false)
    }
    fileprivate func endDockPinch() {
        guard overDock else { return }
        overDock = false
        endStroke(cancelled:false)
    }

    private func groupStroke(_ effect: FingerGroup.Output, onPad: Bool) {
        guard screenMode != .viewOnly, stableForTap else { return endStroke(cancelled: true) }
        switch effect {
        case .scroll(let step, let elapsed):
            wheel.add(step, elapsed: elapsed)
        case .swipe(let direction):
            wheel.cancel()
            if navigate?(.page(direction)) == true { UISelectionFeedbackGenerator().selectionChanged() }
        case .pinch(let scale, let anchor, let center):
            // Zoom the underlying image at the actual finger midpoint. On the
            // separate folded pad use the center of the video, not the hinge.
            if pinchOrigin == nil {
                wheel.cancel()
                motion.cancel()
                viewportVersion &+= 1
                cursorRing.isHidden = true
                lastCursor = nil
                let location = onPad ? CGPoint(x: bounds.midX, y: bounds.midY) : convert(anchor, from: nil)
                let start = canvas.convert(location, from: self)
                let unit = CGPoint(x: min(1, max(0, start.x / canvas.bounds.width)),
                                   y: min(1, max(0, start.y / canvas.bounds.height)))
                pinchOrigin = (zoomScale, unit)
            }
            guard let (initial, anchor) = pinchOrigin, scale.isFinite else { return }
            let target = onPad ? CGPoint(x: bounds.midX, y: bounds.midY) : convert(center, from: nil)
            let offset = CGPoint(x: target.x - bounds.minX, y: target.y - bounds.minY)
            setZoomScale(min(maximumZoomScale, max(minimumZoomScale, initial * scale)), animated: false)
            centerContent()
            let image = canvas.frame
            let x = image.minX + image.width * anchor.x - offset.x
            let y = image.minY + image.height * anchor.y - offset.y
            setContentOffset(bounded(CGPoint(x:x, y:y)), animated:false)
            rememberFocus()
        }
    }

    private func configureInput() {
        let localOnly = screenMode == .viewOnly
        padRecognizer.isEnabled = !localOnly
        padRecognizer.directMode = screenMode == .direct
        zoomTap.isEnabled = localOnly
        // The same owner handles one finger and a late second/third contact
        // in BOTH interactive modes. A UIKit drag cannot cancel a direct pinch.
        // UIScrollView toggles isEnabled internally when a zoom changes
        // contentSize. Filter direct touches persistently, even after resize.
        panGestureRecognizer.maximumNumberOfTouches = 10
        panGestureRecognizer.minimumNumberOfTouches = localOnly ? 1 : 4
        let direct = NSNumber(value: UITouch.TouchType.direct.rawValue)
        let mouse = NSNumber(value: UITouch.TouchType.indirectPointer.rawValue)
        panGestureRecognizer.allowedTouchTypes = localOnly ? [direct, mouse] : [mouse]
        pinchGestureRecognizer?.allowedTouchTypes = localOnly ? [direct, mouse] : [mouse]
        accessibilityHint = screenMode.hint
    }

    override func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool {
        if recognizer === panGestureRecognizer && screenMode != .viewOnly { return false }
        if recognizer === pinchGestureRecognizer && screenMode != .viewOnly { return false }
        return super.gestureRecognizerShouldBegin(recognizer)
    }

    func stopWheel() { wheel.cancel() }

    func cancelInput() {
        overDock = false
        drag.end(cancelled:true)
        disarmDrag()
        viewportVersion &+= 1
        padRecognizer.abandon()
        secondaryPad?.pad.abandon()
        wheel.cancel()
        pinchOrigin = nil
        navigate = nil
        clearDirect()
        cursorRing.isHidden = true
        lastCursor = nil
    }
    private func endStroke(cancelled: Bool) {
        drag.end(cancelled:cancelled || !stableForTap)
        disarmDrag()
        strokeOwner = nil
        pinchOrigin = nil
        navigate = nil
        if cancelled { wheel.cancel(); clearDirect() }
        if !cancelled {
            motion.flush()
            if let point = cursorInViewport { cursorPositions.send(point) }
        }
        motion.cancel()
        panning = false
        panLabel.isHidden = true
    }

    func visibleViewport() -> CGRect? {
        let image = canvas.bounds
        let seen = canvas.convert(bounds, from:self).intersection(image)
        guard image.width > 0, image.height > 0, !seen.isNull, !seen.isEmpty else { return nil }
        return CGRect(x:(seen.minX-image.minX)/image.width, y:(seen.minY-image.minY)/image.height,
                      width:seen.width/image.width, height:seen.height/image.height).intersection(TrackpadCommand.unit)
    }

    private func armDrag() {
        guard !dragArmed, !dragRefused, !arrestedMomentum else { return }
        motion.cancel()
        dragArmed = true
        UIImpactFeedbackGenerator(style:.medium).impactOccurred(intensity:0.72)
        panLabel.text = screenMode == .direct ? "Ведите для переноса · отпустите для меню" : "Ведите для выделения или переноса"
        panLabel.sizeToFit()
        panLabel.bounds.size = CGSize(width:max(1,min(bounds.width-12,panLabel.bounds.width+28)),height:32)
        let fingerY = touchDown.map { convert($0.origin,from:nil).y-bounds.minY }
        let below = (fingerY ?? cursorInViewport?.y ?? bounds.height) < 70
        panLabel.center = CGPoint(x:bounds.midX,y:below ? bounds.maxY-32 : bounds.minY+30)
        panLabel.isHidden = false
        bringSubviewToFront(panLabel)
    }

    private func disarmDrag() {
        edgeTimer?.invalidate()
        edgeTimer = nil
        edge = DragEdge()
        directDrag = nil
        dragArmed = false
        panLabel.isHidden = true
    }

    private func moveDrag(_ travel: CGPoint, origin:ScreenPoint?) {
        guard dragArmed, !dragRefused, stableForTap else { return }
        if drag.active {
            drag.move(travel,absolute:origin != nil)
        } else {
            panLabel.isHidden = true
            guard let box = visibleViewport(), let send = prepareDrag?(origin,box),
                  drag.begin(travel,relay:viaRelay,send:send) else {
                dragRefused = true
                return
            }
        }
        guard drag.active, zoomScale > 1.01, let owner = strokeOwner,
              let touch = owner.finger, let view = owner.view else { return }
        func local(_ point: CGPoint) -> CGPoint {
            let at = view.convert(point,from:nil)
            return CGPoint(x:at.x-view.bounds.minX, y:at.y-view.bounds.minY)
        }
        if edge.update(from:local(touch.start), to:local(touch.position), in:view.bounds.size, at:CACurrentMediaTime()) {
            if edgeTimer == nil {
                let timer = Timer(timeInterval:1.0/30,target:self,selector:#selector(extendDrag),userInfo:nil,repeats:true)
                edgeTimer = timer
                RunLoop.main.add(timer,forMode:.common)
            }
        } else {
            edgeTimer?.invalidate()
            edgeTimer = nil
        }
    }

    private func moveDirectDrag() {
        guard let start = directDrag else { return }
        // Keep the grabbed point under the finger even when the viewport
        // has moved more than once or the finger reverses after an edge.
        let w = canvas.frame.width
        let travel = CGPoint(x:(start.distance.x+contentOffset.x-start.offset.x)/w,
                             y:(start.distance.y+contentOffset.y-start.offset.y)/w)
        moveDrag(travel,origin:start.origin)
    }

    @objc private func extendDrag() {
        guard drag.active, stableForTap, strokeOwner?.hasContacts == true, zoomScale > 1.01
        else { return endStroke(cancelled:true) }
        let shift = edge.step(at:CACurrentMediaTime(),viewport:bounds.size,canvas:canvas.frame.size)
        guard shift != .zero else { return }
        if directDrag != nil {
            let offset = contentOffset
            pan(by:CGPoint(x:-shift.x,y:-shift.y))
            if offset != contentOffset { moveDirectDrag() }
        } else {
            let w = canvas.frame.width
            drag.move(CGPoint(x:shift.x/w,y:shift.y/w),absolute:false)
        }
    }

    /// The frame under the initial touch anchors a button. For a sustained
    /// movement use the most recently presented frame of this same viewport.
    func captureTrackpad() -> ((TrackpadAction) -> Bool)? {
        guard screenMode == .trackpad, stableForTap, canvas.bounds.width > 0, canvas.bounds.height > 0,
              let send = prepareTrackpad?() else { return nil }
        let version = viewportVersion, first = newest, started = CACurrentMediaTime()
        return { [weak self] action in
            guard let self, self.screenMode == .trackpad, self.viewportVersion == version,
                  self.stableForTap, action.valid, action.isMotion || CACurrentMediaTime()-started < 0.6
            else { return false }
            guard let box = self.visibleViewport() else { return false }
            return send(action, action.isMotion ? self.newest : first, box)
        }
    }

    private func stroke(_ effect: TrackpadGesture.Output) {
        guard screenMode == .trackpad, stableForTap else { return endStroke(cancelled: true) }
        switch effect {
        case .motion(let step, let elapsed):
            motion.add(TrackpadGesture.delta(step, seconds: elapsed, width: canvas.frame.width))
        case .primary, .secondary:
            guard !arrestedMomentum else { return }
            motion.flush()
            _ = motion.send?(effect == .primary ? .primary : .secondary)
        case .hold:
            armDrag()
        case .drag(let step, let elapsed):
            if !dragArmed { armDrag() }
            // Avoid losing most of the first movement to the acceleration
            // curve while a finger was still waiting for the haptic.
            let width = canvas.frame.width
            let normal = TrackpadGesture.delta(step,seconds:elapsed,width:width)
            let direct = CGPoint(x:step.x/width,y:step.y/width)
            let scaled = hypot(normal.x,normal.y) > hypot(direct.x,direct.y) ? normal : direct
            moveDrag(scaled,origin:nil)
        }
    }

    private func pan(by step: CGPoint) {
        setContentOffset(bounded(CGPoint(x: contentOffset.x-step.x, y: contentOffset.y-step.y)), animated: false)
        rememberFocus()
    }

    func scrollViewWillBeginZooming(_ scrollView: UIScrollView, with view: UIView?) { if pinchOrigin == nil { cancelInput() } }
    func scrollViewWillBeginDragging(_ scrollView: UIScrollView) { cancelInput() }

    private func imagePosition(_ point: ScreenPoint) -> CGPoint {
        CGPoint(x: point.x * canvas.bounds.width, y: point.y * canvas.bounds.height)
    }

    var cursorInViewport: CGPoint? {
        guard ready, let physicalCursor else { return nil }
        let p = canvas.convert(imagePosition(physicalCursor), to: self)
        guard bounds.contains(p) else { return nil }
        return CGPoint(x: p.x - bounds.minX, y: p.y - bounds.minY)
    }

    private func trackCursor(_ point: ScreenPoint, follow: Bool) {
        let prior = physicalCursor.map { canvas.convert(imagePosition($0), to: self) }
        let at = canvas.convert(imagePosition(point), to: self)
        physicalCursor = point
        if follow && zoomScale > 1.01 {
            let travel = CursorViewport.translation(to: at, from: prior, bounds: bounds)
            if travel != .zero { pan(by: travel) }
        }
        // Publish the post-pan position in visible UIKit points, not H.264
        // pixels or the scrolled content's coordinate system.
        if let location = cursorInViewport { cursorPositions.send(location) }
    }

    func observeCursor(_ point: ScreenPoint) {
        guard stableForTap, !panning, pinchOrigin == nil, !padRecognizer.hasContacts,
              secondaryPad?.pad.hasContacts != true, point.isValid else { return }
        let moved = physicalCursor.map { old in
            hypot((old.x-point.x)*canvas.frame.width, (old.y-point.y)*canvas.frame.height) >= 1.5
        } ?? false
        if moved { cursorRing.isHidden = true }
        trackCursor(point, follow: moved && screenMode == .trackpad)
    }

    /// Draw an unobtrusive ring at the acknowledged target in screen points
    /// even when the real Mac pointer is just a few pixels in the video.
    func showCursor(_ point: ScreenPoint, action: TrackpadAction, version: UInt64) {
        showPointer(point,version:version,held:false,moving:action.isMotion,secondary:action == .secondary)
    }
    func showDragCursor(_ point: ScreenPoint, version: UInt64) {
        showPointer(point,version:version,held:true,moving:true,secondary:false)
    }
    private func showPointer(_ point: ScreenPoint, version: UInt64, held:Bool, moving:Bool, secondary:Bool) {
        guard screenMode == .trackpad || (held && screenMode == .direct), viewportVersion == version,
              stableForTap, point.isValid, !panning else { return }
        let local = imagePosition(point)
        trackCursor(point, follow: moving && screenMode == .trackpad)
        let at = canvas.convert(local, to: self)
        lastCursor = (local, CACurrentMediaTime())
        let color = held ? UIColor.systemYellow : secondary ? UIColor.systemOrange :
            UIColor(red: 0.23, green: 1, blue: 0.85, alpha: 1)
        cursorRing.layer.removeAllAnimations()
        cursorRing.layer.borderColor = color.cgColor
        cursorRing.backgroundColor = color.withAlphaComponent(moving ? 0.06 : 0.40)
        cursorRing.center = at
        cursorRing.isHidden = false
        cursorRing.alpha = 1
        bringSubviewToFront(cursorRing)
        UIView.animate(withDuration: 0.24, delay: 0.9, options: [.allowUserInteraction]) {
            self.cursorRing.alpha = 0
        }
    }

    func quickZoom() {
        let center = canvas.convert(CGPoint(x: bounds.midX, y: bounds.midY), from: self)
        let recent = lastCursor.flatMap { CACurrentMediaTime()-$0.1 < 4 ? $0.0 : nil }
        zoomAround(recent ?? center)
    }
    func fit() { cancelInput(); setZoomScale(1,animated:true) }
    @objc private func toggleZoom(_ tap: UITapGestureRecognizer) {
        zoomAround(tap.location(in:canvas))
    }
    private func zoomAround(_ at: CGPoint) {
        guard ready, !isZooming else { return }
        if zoomScale > 1.05 { return fit() }
        cancelInput()
        let size = CGSize(width:bounds.width/2.5,height:bounds.height/2.5)
        zoom(to:CGRect(x:at.x-size.width/2,y:at.y-size.height/2,width:size.width,height:size.height),animated:true)
    }
}
/// A full-screen preview has one local control over the video. A pinch can
/// start partly on it. Observe just this view hierarchy, never the window.
/// Two contacts on the picture still belong exclusively to TrackpadRecognizer.
/// A mixed pair can ONLY zoom locally. It cannot click or scroll the Mac.
struct DockPinchGesture: UIGestureRecognizerRepresentable {
    let picture: PictureView
    let frame: CGRect
    let enabled: Bool

    func makeUIGestureRecognizer(context: Context) -> DockPinchRecognizer {
        let recognizer = DockPinchRecognizer(target:nil, action:nil)
        recognizer.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
        recognizer.delaysTouchesBegan = false
        recognizer.delaysTouchesEnded = false
        recognizer.cancelsTouchesInView = true
        recognizer.picture = picture
        recognizer.dock = frame
        recognizer.isEnabled = enabled
        return recognizer
    }

    func updateUIGestureRecognizer(_ recognizer: DockPinchRecognizer, context: Context) {
        recognizer.picture = picture
        recognizer.dock = frame
        if recognizer.isEnabled != enabled {
            if !enabled { recognizer.detach() }
            recognizer.isEnabled = enabled
        }
    }
}

final class DockPinchRecognizer: UIGestureRecognizer {
    weak var picture: PictureView?
    var dock = CGRect.zero
    override func canBePrevented(by other:UIGestureRecognizer) -> Bool { false }
    private var ids = [ObjectIdentifier:Int]()
    private var mixed = false
    private var group = FingerGroup()

    private func points(_ event:UIEvent) -> [Int:CGPoint] {
        var result=[Int:CGPoint]()
        for t in event.allTouches ?? [] {
            if let id=ids[ObjectIdentifier(t)] { result[id] = t.location(in:nil) }
        }
        return result
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        guard let picture, picture.screenMode == .direct, !mixed else { return conclude(cancelled:true) }
        for touch in touches {
            let video = touch.view === picture
            guard video || dock.contains(touch.location(in:nil)) else { return conclude(cancelled:true) }
            ids[ObjectIdentifier(touch)] = video ? 1 : 2
        }
        guard ids.count > 1 else { return }
        let pair = points(event)
        guard ids.count == 2, pair.count == 2, picture.beginDockPinch() else {
            return conclude(cancelled:true)
        }
        mixed = true
        group.begin(pair,at:event.timestamp)
        state = .began
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event:UIEvent) {
        guard mixed else { return }
        if let effect = group.sample(points(event),at:event.timestamp), case .pinch = effect {
            picture?.moveDockPinch(effect)
            state = .changed
        }
    }

    func detach() {
        if mixed { picture?.endDockPinch() }
        group.cancel()
        mixed = false
    }

    private func conclude(cancelled:Bool) {
        let claimed = mixed
        detach()
        state = claimed ? (cancelled ? .cancelled : .ended) : .failed
    }

    override func touchesEnded(_ touches:Set<UITouch>, with event:UIEvent) { conclude(cancelled:false) }
    override func touchesCancelled(_ touches:Set<UITouch>, with event:UIEvent) { conclude(cancelled:true) }
    override func reset() {
        detach()
        ids.removeAll(keepingCapacity:true)
        group = FingerGroup()
        super.reset()
    }
}

/// Temporary input surface on the controls half of a partially folded device.
/// It never owns a connection, credentials, or an independent mouse queue.
final class FoldPadView: UIView {
    fileprivate let pad = TrackpadRecognizer(target: nil, action: nil)
    weak var picture: PictureView?
    init(picture: PictureView) {
        self.picture = picture
        super.init(frame: .zero)
        isMultipleTouchEnabled = true
        isAccessibilityElement = true
        accessibilityIdentifier = "session.foldpad"
        accessibilityLabel = "Дополнительный тачпад"
        accessibilityHint = ScreenMode.trackpad.hint
        addGestureRecognizer(pad)
    }
    required init?(coder: NSCoder) { fatalError() }
    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil { picture?.attach(self) } else { picture?.detach(self) }
    }
}
struct FoldPad: UIViewRepresentable {
    let picture: PictureView
    func makeUIView(context: Context) -> FoldPadView { FoldPadView(picture: picture) }
    func updateUIView(_ pad: FoldPadView, context: Context) {}
    static func dismantleUIView(_ pad: FoldPadView, coordinator: ()) { pad.picture?.detach(pad) }
}
struct PhoneScreen: UIViewRepresentable {
    let picture: PictureView
    func makeUIView(context: Context) -> PictureView { picture }
    func updateUIView(_ uiView: PictureView, context: Context) {}
}
