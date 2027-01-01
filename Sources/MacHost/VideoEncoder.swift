import CallCore
import CoreMedia
import CoreVideo
import HostPolicy
import Foundation
import VideoToolbox

/// Low-delay H.264. Space out periodic keyframes only while refining a
/// remote desktop. Missing acknowledgments request an independent frame.
final class VideoEncoder {
    private var session: VTCompressionSession?
    private var width: Int32 = 0
    private var height: Int32 = 0
    private var forceKeyframe = true
    // Never hold up the server timer on an in-progress scale or compression.
    private let planLock = NSLock()
    private var plan: RemoteVideo.Plan?
    private var detailWindow: DetailWindow?
    private let details = FocusSource()
    private var pendingDetail = false
    private var lastForced = CMTime.invalid
    func prioritize(_ window: DetailWindow?) {
        planLock.withLock {
            if detailWindow != window { pendingDetail = window != nil }
            detailWindow = window
        }
    }
    func refining(_ value: Bool) { planLock.withLock { pendingDetail = value } }
    var wantsFreshScreen: Bool {
        planLock.withLock {
            guard let plan, !plan.paused else { return false }
            return plan.promptDelta || plan.recoveryKey ||
                (detailWindow != nil && pendingDetail && !plan.conserveFrames)
        }
    }
    private var activePlan: RemoteVideo.Plan?
    private var activeTier: RemoteVideo.Tier? { activePlan?.tier }
    private var transfer: VTPixelTransferSession?
    private var scalePool: CVPixelBufferPool?
    private var poolSize = (0,0)
    func apply(_ value: RemoteVideo.Plan) { planLock.withLock { plan = value } }

    private func scaled(_ original:CVPixelBuffer, to plan:RemoteVideo.Plan) -> CVPixelBuffer? {
        let w = CVPixelBufferGetWidth(original), h = CVPixelBufferGetHeight(original)
        let size = plan.tier.dimensions(width:w,height:h,tiny:plan.tiny)
        if size == (w,h) { return original }
        if transfer == nil {
            guard VTPixelTransferSessionCreate(allocator:nil,pixelTransferSessionOut:&transfer) == noErr else { return nil }
        }
        if poolSize != size || scalePool == nil {
            let attrs:[CFString:Any] = [
                kCVPixelBufferWidthKey:size.0,kCVPixelBufferHeightKey:size.1,
                kCVPixelBufferPixelFormatTypeKey:kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
                kCVPixelBufferIOSurfacePropertiesKey:[:] as [String:Any]
            ]
            guard CVPixelBufferPoolCreate(nil,nil,attrs as CFDictionary,&scalePool) == kCVReturnSuccess else { return nil }
            poolSize = size
        }
        var result:CVPixelBuffer?
        guard let transfer,let scalePool,
              CVPixelBufferPoolCreatePixelBuffer(nil,scalePool,&result) == kCVReturnSuccess,
              let result,VTPixelTransferSessionTransferImage(transfer,from:original,to:result) == noErr else { return nil }
        return result
    }
    private var lastTime = CMTime.invalid
    /// Capture calls encode() on its own queue while the server calls stop(); this keeps them apart.
    private let lock = NSLock()
    var onPacket: ((VideoPacket, RemoteVideo.Plan?, PreparedFocus?) -> Void)?

    func requestKeyframe() { lock.withLock { forceKeyframe = true } }

    func encode(_ imageBuffer: CVImageBuffer, time: CMTime) {
        lock.withLock { encodeLocked(imageBuffer, time: time) }
    }

    private func encodeLocked(_ imageBuffer: CVImageBuffer, time requestedTime: CMTime) {
        let (plan,window,sending) = planLock.withLock { (self.plan,self.detailWindow,self.pendingDetail) }
        let input:CVPixelBuffer
        if let plan {
            guard !plan.paused else { return }
            let fps = sending && window != nil ? plan.refinementFPS : plan.tier.fps
            let interval = plan.conserveFrames && window != nil && sending && !plan.promptDelta
                ? 0.66 : 0.94/Double(plan.promptDelta ? 4 : fps)
            if lastTime.isValid && activePlan?.generation == plan.generation && !forceKeyframe &&
               (requestedTime-lastTime).seconds < interval { return }
            guard let scaled = scaled(imageBuffer,to:plan) else { return }
            input = scaled
        } else { input = imageBuffer }
        // Times must rise, and a resent picture can be newer than a frame already on its way.
        let time = lastTime.isValid ? max(requestedTime, lastTime + CMTime(value: 1, timescale: 1000)) : requestedTime
        lastTime = time
        let w = Int32(CVPixelBufferGetWidth(input))
        let h = Int32(CVPixelBufferGetHeight(input))
        if session == nil || w != width || h != height || activePlan?.generation != plan?.generation {
            activePlan = plan
            makeSession(width: w, height: h)
        }
        guard let session else { return }
        var properties: CFDictionary?
        let lowRate = (plan?.tier.rawValue ?? Int.max) <= RemoteVideo.Tier.normal.rawValue
        let refining = window != nil
        // A 1.3 KB elective IDR on a 1 KB/s path can stall the next
        // receipt long enough to discard an almost complete colour image.
        // On this tier let actual receipt loss, not an arbitrary wall clock,
        // request an independent frame. A session always starts with an IDR.
        let periodic = refining && plan?.focusPreview == true &&
            plan?.tier == .minimum && plan?.conserveFrames != true &&
            (!lastForced.isValid || (time-lastForced).seconds >= 36)
        if forceKeyframe || periodic || ((refining || plan?.opening == true) && plan?.recoveryKey == true) ||
            ((lowRate || activePlan?.focusPreview == true) && !refining && plan?.promptDelta != true &&
                (!lastForced.isValid || (time-lastForced).seconds >= 2.0)) {
            lastForced = time
            properties = [kVTEncodeFrameOptionKey_ForceKeyFrame: kCFBooleanTrue] as CFDictionary
            forceKeyframe = false
        }
        let detail: PreparedFocus?
        if plan != nil, let window {
            detail = details.prepare(imageBuffer,window:window,sending:sending,time:time.seconds)
        } else { details.reset(); detail = nil }
        VTCompressionSessionEncodeFrame(session, imageBuffer: input, presentationTimeStamp: time,
                                        duration: .invalid, frameProperties: properties,
                                        infoFlagsOut: nil) { [weak self] status, _, sampleBuffer in
            guard status == noErr, let sampleBuffer, let packet = Self.packet(from: sampleBuffer) else { return }
            self?.onPacket?(packet,plan,detail)
        }
    }

    func stop() {
        lock.withLock {
            invalidate()
            lastTime = .invalid
            transfer = nil; scalePool = nil; details.reset()
        }
    }

    private func invalidate() {
        if let session { VTCompressionSessionInvalidate(session) }
        session = nil
    }

    private func makeSession(width: Int32, height: Int32) {
        invalidate()
        self.width = width
        self.height = height
        var created: VTCompressionSession?
        let status = VTCompressionSessionCreate(allocator: nil, width: width, height: height,
                                                codecType: kCMVideoCodecType_H264, encoderSpecification: nil,
                                                imageBufferAttributes: nil, compressedDataAllocator: nil,
                                                outputCallback: nil, refcon: nil, compressionSessionOut: &created)
        guard status == noErr, let created else { return }
        let settings: [CFString: Any] = [
            kVTCompressionPropertyKey_RealTime: kCFBooleanTrue as Any,
            kVTCompressionPropertyKey_ProfileLevel: kVTProfileLevel_H264_Main_AutoLevel,
            kVTCompressionPropertyKey_AllowFrameReordering: kCFBooleanFalse as Any,
            kVTCompressionPropertyKey_AverageBitRate: activeTier?.bitsPerSecond ?? 3_600_000,
            // The interval can be latched at session creation. Use a hard
            // upper bound here and explicitly request shorter intervals above.
            kVTCompressionPropertyKey_MaxKeyFrameIntervalDuration:
                (activePlan?.focusPreview == true || activePlan?.opening == true) ?
                (activeTier == .minimum ? 900 : 36) :
                ((activeTier?.rawValue ?? Int.max) <= RemoteVideo.Tier.normal.rawValue ? 12 : 2),
            kVTCompressionPropertyKey_ExpectedFrameRate: activeTier?.fps ?? 30,
        ]
        // Opening can precede capability negotiation. At minimum resolution
        // a complete viewport can take many minutes. Avoid the encoder's
        // automatic GOP cutoff while receipts are healthy. Recovery, display
        // changes, renegotiation and explicit key requests take precedence.
        if let plan = activePlan, plan.tier == .minimum, plan.opening || plan.focusPreview {
            VTSessionSetProperty(created,key:kVTCompressionPropertyKey_MaxKeyFrameInterval,
                                 value:4096 as CFNumber)
        }
        for (key, value) in settings {
            VTSessionSetProperty(created, key: key, value: value as CFTypeRef)
        }
        if let plan = activePlan {
            let tier = plan.tier
            VTSessionSetProperty(created,key:kVTCompressionPropertyKey_MinAllowedFrameQP,
                                 value:plan.minimumQP as CFNumber)
            VTSessionSetProperty(created,key:kVTCompressionPropertyKey_DataRateLimits,
                                 value:[tier.byteLimit,1] as CFArray)
        }
        VTCompressionSessionPrepareToEncodeFrames(created)
        session = created
        forceKeyframe = true
    }

    private static func packet(from sampleBuffer: CMSampleBuffer) -> VideoPacket? {
        guard let dataBuffer = CMSampleBufferGetDataBuffer(sampleBuffer) else { return nil }
        var isKeyframe = true
        if let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false)
            as? [[CFString: Any]], let first = attachments.first,
           let notSync = first[kCMSampleAttachmentKey_NotSync] as? Bool {
            isKeyframe = !notSync
        }
        var sets: [Data] = []
        if isKeyframe, let format = CMSampleBufferGetFormatDescription(sampleBuffer) {
            var count = 0
            CMVideoFormatDescriptionGetH264ParameterSetAtIndex(format, parameterSetIndex: 0,
                                                               parameterSetPointerOut: nil, parameterSetSizeOut: nil,
                                                               parameterSetCountOut: &count, nalUnitHeaderLengthOut: nil)
            for index in 0..<count {
                var pointer: UnsafePointer<UInt8>?
                var size = 0
                if CMVideoFormatDescriptionGetH264ParameterSetAtIndex(format, parameterSetIndex: index,
                                                                      parameterSetPointerOut: &pointer,
                                                                      parameterSetSizeOut: &size,
                                                                      parameterSetCountOut: nil,
                                                                      nalUnitHeaderLengthOut: nil) == noErr,
                   let pointer {
                    sets.append(Data(bytes: pointer, count: size))
                }
            }
        }
        let length = CMBlockBufferGetDataLength(dataBuffer)
        var avcc = Data(count: length)
        let status = avcc.withUnsafeMutableBytes { raw in
            CMBlockBufferCopyDataBytes(dataBuffer, atOffset: 0, dataLength: length, destination: raw.baseAddress!)
        }
        guard status == kCMBlockBufferNoErr else { return nil }
        let time = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        let micros = time.isValid ? UInt64(max(0, time.seconds * 1_000_000)) : 0
        return VideoPacket(isKeyframe: isKeyframe, presentationMicros: micros, parameterSets: sets, avccData: avcc)
    }
}
