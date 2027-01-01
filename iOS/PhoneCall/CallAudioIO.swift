import AVFoundation
import CallCore
import os

/// Two-way call audio on the iPhone. Uses the system's voice processing (echo cancellation),
/// as a phone call does, so the Mac's audio playing from the speaker isn't sent back to the Mac.
final class CallAudioIO: @unchecked Sendable {
    var onMicPacket: ((AudioPacket) -> Void)?
    /// Called if the system interrupts call audio (e.g. a phone call); the call then ends.
    var onInterrupted: (() -> Void)?
    /// Reports a microphone problem once per call instead of silently dropping audio.
    var onProblem: ((String) -> Void)?
    private let reportedProblem = OSAllocatedUnfairLock(initialState:false)
    /// Called once, only after both iOS audio callbacks have advanced for > 0.5 s.
    var onReady: (() -> Void)?
    var onRepair: (() -> Void)?
    private var installed = false
    private struct InputState {
        var open = false
        var generation: UInt64 = 0
        var packetizer = AudioPacketizer()
    }
    private let inputState = OSAllocatedUnfairLock(initialState:InputState())
    func transmit(_ allowed: Bool) {
        inputState.withLock {
            $0.open = allowed
            $0.generation &+= 1
            $0.packetizer.discardPartial()
        }
    }
    private var observers: [NSObjectProtocol] = []

    // All transitions use the main run loop. No teardown, start or retry
    // occurs inside an AVAudioEngineConfigurationChange notification.
    private var engine: AVAudioEngine?
    private var watchdog: Timer?
    private var health: PhoneAudioHealth?
    private var startedAt = 0.0
    private var announced = false
    private var wanted = false
    private struct Progress {
        var serial: UInt64 = 0
        var input: UInt64 = 0
        var output: UInt64 = 0
    }
    private let progress = OSAllocatedUnfairLock(initialState:Progress())
    private let playback = OSAllocatedUnfairLock(initialState: PlaybackState())
    private let callFormat = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: CallAudio.sampleRate,
                                           channels: 1, interleaved: true)!

    struct PlaybackState {
        var buffer = JitterBuffer()
        var leftover: [Int16] = []
    }

    /// Start muted. The user must explicitly transmit, even after a repair.
    func start() throws {
        guard !wanted else { return }
        wanted = true
        startedAt = ProcessInfo.processInfo.systemUptime
        announced = false
        observe(AVAudioSession.interruptionNotification) { audio, note in
            let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
            if raw == AVAudioSession.InterruptionType.began.rawValue { audio.onInterrupted?() }
        }
        // A system reset requires a fresh user action. Do not silently resume.
        for name in [AVAudioSession.mediaServicesWereLostNotification, AVAudioSession.mediaServicesWereResetNotification] {
            observe(name) { audio, _ in audio.report("iOS перезапустила звук. Подключитесь ещё раз.") }
        }
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playAndRecord, mode:.voiceChat, options:[.defaultToSpeaker,.allowBluetoothHFP])
            try session.setActive(true)
            try startEngine()
            health = PhoneAudioHealth(now:ProcessInfo.processInfo.systemUptime)
            let clock = Timer(timeInterval:0.18,repeats:true) { [weak self] _ in self?.inspect() }
            watchdog = clock
            RunLoop.main.add(clock,forMode:.common)
        } catch {
            stop()
            throw error
        }
    }

    private func observe(_ name: Notification.Name, _ action: @escaping @Sendable (CallAudioIO, Notification) -> Void) {
        observers.append(NotificationCenter.default.addObserver(forName:name,object:nil,queue:.main) { [weak self] note in
            guard let self, self.wanted else { return }
            action(self,note)
        })
    }

    private func inspect() {
        guard wanted, !reportedProblem.withLock({ $0 }) else { return }
        let now = ProcessInfo.processInfo.systemUptime
        if !announced && now - startedAt > 5 {
            return report("Не удалось проверить звук на iPhone. Попробуйте без гарнитуры.")
        }
        let counts = progress.withLock { $0 }
        guard let action = health?.inspect(now:now, running:engine?.isRunning == true,
                                            input:counts.input,output:counts.output) else { return }
        switch action {
        case .wait: break
        case .ready:
            if !announced { announced = true; onReady?() }
        case .resume, .rebuild:
            transmit(false)
            onRepair?()
            guard wanted else { return }
            if action == .resume, let engine, !engine.isRunning {
                // Keep the existing voice processing unit. Reconfiguring the
                // session while iOS is negotiating the route can trigger a loop.
                do { try engine.start(); return } catch { }
            }
            stopEngine()
            clearPlayback()
            do { try startEngine() }
            catch { stopEngine() } // The next timer tick handles a failed restart.
        case .stop:
            report("На iPhone прервался звук. Проверьте гарнитуру или выберите динамик iPhone.")
        }
    }

    private func startEngine() throws {
        let engine = AVAudioEngine()
        self.engine = engine
        let input = engine.inputNode
        try input.setVoiceProcessingEnabled(true)

        // Mic → 24 kHz mono Int16 → 20 ms packets → Mac.
        let micFormat = input.outputFormat(forBus: 0)
        guard AVAudioApplication.shared.recordPermission == .granted,
              micFormat.sampleRate > 0, micFormat.channelCount > 0,
              let converter = AVAudioConverter(from: micFormat, to: callFormat) else {
            throw NSError(domain: "SkyPort.Audio", code:1)
        }
        let epoch = inputState.withLock { state in
            state.generation &+= 1
            state.packetizer.discardPartial()
            return state.generation
        }
        let tap = MicTap(epoch:epoch, converter:converter)
        let progress = self.progress
        let serial = progress.withLock { $0.serial &+= 1; return $0.serial }
        // Let iOS negotiate the hardware format. A stale tap cannot contribute
        // samples or a health signal after a graph replacement.
        input.installTap(onBus:0, bufferSize:1024, format:nil) { [weak self] buffer, _ in
            guard buffer.frameLength > 0, buffer.format.sampleRate == micFormat.sampleRate,
                  buffer.format.channelCount == micFormat.channelCount,
                  buffer.format.commonFormat == micFormat.commonFormat,
                  buffer.format.isInterleaved == micFormat.isInterleaved,
                  progress.withLockIfAvailableUnchecked({ state -> Bool in
                      guard state.serial == serial else { return false }
                      state.input &+= UInt64(buffer.frameLength)
                      return true
                  }) == true else { return }
            self?.sendMic(buffer, tap)
        }
        installed = true

        // Mac audio (Skydive's voice) → jitter buffer → speaker.
        let playFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: CallAudio.sampleRate,
                                       channels: 1, interleaved: false)!
        let playback = self.playback
        let source = AVAudioSourceNode(format: playFormat) { _, _, frameCount, audioBufferList in
            let buffers = UnsafeMutableAudioBufferListPointer(audioBufferList)
            guard let out = buffers.first?.mData?.assumingMemoryBound(to: Float.self) else { return noErr }
            let needed = Int(frameCount)
            _ = progress.withLockIfAvailableUnchecked { state in
                if state.serial == serial { state.output &+= UInt64(frameCount) }
            }
            let samples: [Int16]? = playback.withLockIfAvailableUnchecked { state in
                while state.leftover.count < needed { state.leftover += state.buffer.pop() }
                let chunk = Array(state.leftover.prefix(needed))
                state.leftover.removeFirst(needed)
                return chunk
            }
            if let samples {
                for i in 0..<needed { out[i] = Float(samples[i]) / 32768 }
            } else {
                memset(out,0,needed * MemoryLayout<Float>.size)
            }
            return noErr
        }
        engine.attach(source)
        engine.connect(source, to: engine.mainMixerNode, format: playFormat)
        engine.prepare()
        try engine.start()
    }

    func clearPlayback() { playback.withLock { $0 = PlaybackState() } }

    func play(_ packet: AudioPacket) {
        playback.withLock { $0.buffer.insert(packet) }
    }

    private func stopEngine() {
        progress.withLock { $0.serial &+= 1 }
        if installed { engine?.inputNode.removeTap(onBus:0); installed = false }
        inputState.withLock { $0.generation &+= 1; $0.packetizer.discardPartial() }
        engine?.stop()
        engine = nil
    }

    /// Safe to call repeatedly; leaves nothing behind for the next call.
    func stop() {
        guard wanted else { return }
        wanted = false
        watchdog?.invalidate()
        watchdog = nil
        health = nil
        transmit(false)
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
        stopEngine()
        playback.withLock { $0 = PlaybackState() }
        announced = false
        reportedProblem.withLock { $0 = false }
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    private final class MicTap: @unchecked Sendable {
        let converter: AVAudioConverter
        var epoch: UInt64
        init(epoch: UInt64, converter: AVAudioConverter) { self.epoch = epoch; self.converter = converter }
    }
    private func sendMic(_ buffer: AVAudioPCMBuffer, _ tap: MicTap) {
        guard let (open, epoch) = inputState.withLockIfAvailableUnchecked({ ($0.open, $0.generation) }),
              open else { return }
        let converter = tap.converter
        // Discard the first callback and the sample-rate converter's history after mute.
        if tap.epoch != epoch {
            converter.reset()
            tap.epoch = epoch
            return
        }
        let ratio = callFormat.sampleRate / buffer.format.sampleRate
        let capacity = AVAudioFrameCount(Double(buffer.frameLength) * ratio) + 32
        guard let output = AVAudioPCMBuffer(pcmFormat: callFormat, frameCapacity: capacity) else { return }
        var supplied = false
        var error: NSError?
        converter.convert(to: output, error: &error) { _, status in
            if supplied { status.pointee = .noDataNow; return nil }
            supplied = true
            status.pointee = .haveData
            return buffer
        }
        guard error == nil, let channel = output.int16ChannelData else {
            report("Не удалось преобразовать звук микрофона.")
            return
        }
        let samples = Array(UnsafeBufferPointer(start: channel[0], count: Int(output.frameLength)))
        inputState.withLock { state in
            guard state.open, state.generation == epoch else { return }
            for packet in state.packetizer.push(samples) { onMicPacket?(packet) }
        }
    }

    private func report(_ message: String) {
        let first = reportedProblem.withLock { value in
            let previous = value
            value = true
            return !previous
        }
        if first { onProblem?(message) }
    }
}
