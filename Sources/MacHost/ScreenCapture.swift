import AVFoundation
import AppKit
import CallCore
import CoreMedia
import Foundation
@preconcurrency import ScreenCaptureKit

/// Captures the main display and the Mac's system audio (Skydive's voice) with ScreenCaptureKit.
/// This process's own audio is excluded, so the phone's voice that we play into Phone Mic is
/// never sent back to the phone. Needs Screen & System Audio Recording permission, which the user
/// grants; we don't request or change it.
// Stream access is locked. All mutable capture callbacks run on queue.
final class ScreenCapture: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    static let maxWidth = 1920

    private let lock = NSLock()
    private var lockedStream: SCStream?
    /// Set by the server's tasks and read on ScreenCaptureKit's own thread.
    private var stream: SCStream? {
        get { lock.withLock { lockedStream } }
        set { lock.withLock { lockedStream = newValue } }
    }
    private let queue = DispatchQueue(label: "capture")
    private let audioOut = CallAudioConverter()
    var onVideo: ((CVImageBuffer, CMTime) -> Void)?
    var onAudio: (([Int16]) -> Void)?
    var onStopped: ((Error?) -> Void)?

    private var lastPicture: TimeInterval = 0
    private var refresh: DispatchSourceTimer?
    private var requesting = false
    var onScreens: (([Monitor], UInt32) -> Void)?
    var refining: (() -> Bool)?

    func start(display requested: UInt32?, remote: Bool, ownWindow: CGWindowID? = nil) async throws {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        let selected = requested ?? CGMainDisplayID()
        guard let display = content.displays.first(where: { $0.displayID == selected }) ??
                (requested == nil ? content.displays.first : nil) else { throw CaptureError.noDisplay }
        let names = await MainActor.run {
            Dictionary(uniqueKeysWithValues: NSScreen.screens.compactMap { s -> (UInt32,String)? in
                guard let id = (s.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value else { return nil }
                return (id, s.localizedName)
            })
        }
        let monitors = content.displays.enumerated().map { index, monitor in
            Monitor(monitor.displayID, names[monitor.displayID] ?? "Экран \(index + 1)")
        }
        onScreens?(monitors, display.displayID)
        let filter: SCContentFilter
        let config = SCStreamConfiguration()
        if let ownWindow {
            guard let window = content.windows.first(where: { $0.windowID == ownWindow && $0.owningApplication?.processID == getpid() })
            else { throw CaptureError.noDisplay }
            filter = SCContentFilter(desktopIndependentWindow:window)
            config.width = Int(window.frame.width) & ~1
            config.height = Int(window.frame.height) & ~1
        } else {
            filter = SCContentFilter(display: display, excludingWindows: [])
            let scale = min(1.0, Double(remote ? 1536 : Self.maxWidth) / Double(display.width), 2160.0 / Double(display.height))
            config.width = Int(Double(display.width) * scale) & ~1
            config.height = Int(Double(display.height) * scale) & ~1
        }
        config.minimumFrameInterval = CMTime(value: 1, timescale: remote ? 20 : 30)
        config.pixelFormat = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        config.queueDepth = 5
        config.showsCursor = ownWindow == nil
        config.capturesAudio = ownWindow == nil
        config.excludesCurrentProcessAudio = true
        config.sampleRate = Int(CallAudio.sampleRate)
        config.channelCount = 1

        let stream = SCStream(filter: filter, configuration: config, delegate: self)
        try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)
        if ownWindow == nil { try stream.addStreamOutput(self, type: .audio, sampleHandlerQueue: queue) }
        self.stream = stream // before starting, so a stream that dies at once is noticed
        do {
            try await stream.startCapture()
            // Static desktops can produce no new SCStream frames. Take a NEW still instead
            // of replaying the old image, so the remote display must actually stay live.
            queue.async { [weak self, weak stream] in
                guard let self, let stream, self.stream === stream else { return }
                let timer = DispatchSource.makeTimerSource(queue: self.queue)
                timer.schedule(deadline: .now()+(remote ? 0.25:0.5), repeating: remote ? 0.10:0.4)
                timer.setEventHandler { [weak self, weak stream] in
                    guard let self, let stream, self.stream === stream, !self.requesting else { return }
                    let interval = remote ? (self.refining?() == true ? 0.085:0.66) : 0.45
                    guard ProcessInfo.processInfo.systemUptime-self.lastPicture > interval else { return }
                    let oldPicture = self.lastPicture
                    self.requesting = true
                    SCScreenshotManager.captureSampleBuffer(contentFilter: filter, configuration: config) { [weak self, weak stream] buffer, _ in
                        self?.queue.async {
                            guard let self, let stream, self.stream === stream else { return }
                            self.requesting = false
                            guard self.lastPicture == oldPicture, let image = buffer?.imageBuffer else { return }
                            self.lastPicture = ProcessInfo.processInfo.systemUptime
                            self.onVideo?(image, CMClockGetTime(CMClockGetHostTimeClock()))
                        }
                    }
                }
                self.refresh = timer
                timer.resume()
            }
        } catch {
            self.stream = nil
            throw error
        }
    }

    func stop() async {
        let old = stream
        stream = nil
        queue.async { self.refresh?.cancel(); self.refresh = nil }
        try? await old?.stopCapture()
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard self.stream === stream, sampleBuffer.isValid else { return }
        switch type {
        case .screen:
            guard Self.isCompleteFrame(sampleBuffer), let image = sampleBuffer.imageBuffer else { return }
            lastPicture = ProcessInfo.processInfo.systemUptime
            onVideo?(image, sampleBuffer.presentationTimeStamp)
        case .audio:
            let samples = audioOut.convert(sampleBuffer)
            if !samples.isEmpty { onAudio?(samples) }
        default:
            break
        }
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        // Ignore a late error from a previous call's stream, so it can't end the current call.
        guard stream === self.stream else { return }
        onStopped?(error)
    }

    private static func isCompleteFrame(_ sampleBuffer: CMSampleBuffer) -> Bool {
        guard let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false)
                as? [[SCStreamFrameInfo: Any]],
              let raw = attachments.first?[.status] as? Int,
              let status = SCFrameStatus(rawValue: raw) else { return false }
        return status == .complete
    }
}

enum CaptureError: Error {
    case noDisplay
}

/// Converts captured audio (whatever format ScreenCaptureKit delivers) to call audio:
/// 24 kHz mono Int16.
final class CallAudioConverter {
    private let target = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: CallAudio.sampleRate,
                                       channels: 1, interleaved: true)!
    private var converter: AVAudioConverter?
    private var sourceFormat: AVAudioFormat?

    func convert(_ sampleBuffer: CMSampleBuffer) -> [Int16] {
        guard let description = sampleBuffer.formatDescription else { return [] }
        let format = AVAudioFormat(cmAudioFormatDescription: description)
        if format != sourceFormat {
            sourceFormat = format
            converter = AVAudioConverter(from: format, to: target)
        }
        let frames = AVAudioFrameCount(sampleBuffer.numSamples)
        guard let converter, frames > 0,
              let input = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames) else { return [] }
        input.frameLength = frames
        guard CMSampleBufferCopyPCMDataIntoAudioBufferList(sampleBuffer, at: 0, frameCount: Int32(frames),
                                                           into: input.mutableAudioBufferList) == noErr else { return [] }
        let ratio = target.sampleRate / format.sampleRate
        let capacity = AVAudioFrameCount(Double(frames) * ratio) + 32
        guard let output = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: capacity) else { return [] }
        var supplied = false
        var error: NSError?
        converter.convert(to: output, error: &error) { _, status in
            if supplied {
                status.pointee = .noDataNow
                return nil
            }
            supplied = true
            status.pointee = .haveData
            return input
        }
        guard error == nil, let channel = output.int16ChannelData else { return [] }
        return Array(UnsafeBufferPointer(start: channel[0], count: Int(output.frameLength)))
    }
}
