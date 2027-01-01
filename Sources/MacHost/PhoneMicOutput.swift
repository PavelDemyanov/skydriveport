import AVFoundation
import AudioToolbox
import CallCore
import CoreAudio
import Foundation
import HostPolicy
import os

/// A dedicated hardware output unit. AVAudioEngine may rebind its output to the
/// system speakers when macOS changes the default input. A HAL output unit has
/// its own explicit device and does not follow the system's default output.
final class PhoneMicOutput {
    static let deviceName = "SkyPort Mic"
    private var unit: AUAudioUnit?
    private var target: AudioDeviceID?
    private let playback = OSAllocatedUnfairLock(initialState: Playback())
    private var wanted = false
    private var restarts = 0

    enum Recovery: Equatable {
        case notNeeded
        case restarted
        case stopped(String)
    }

    struct Snapshot {
        var engineRunning: Bool
        var stats: AudioFlowStats
    }

    private struct Playback {
        var buffer = JitterBuffer()
        var samples = [Int16]()
        var offset = 0
        var stats = AudioFlowStats()
        var active = false

        mutating func flush() {
            buffer = JitterBuffer()
            samples = []
            offset = 0
            active = false
        }

        mutating func render(into out: UnsafeMutablePointer<Float>, count: Int) -> Bool {
            guard active else { stats.recordRender(); return false }
            var written = 0
            var hasSound = false
            while written < count {
                if offset >= samples.count {
                    samples = buffer.pop()
                    offset = 0
                }
                guard !samples.isEmpty else { flush(); stats.recordRender(); return false }
                let length = min(count - written, samples.count - offset)
                for i in 0..<length {
                    let sample = samples[offset+i]
                    if sample > AudioFlowStats.soundThreshold || sample < -AudioFlowStats.soundThreshold {
                        hasSound = true
                    }
                    out[written+i] = Float(sample) * (1.0 / 32768.0)
                }
                written += length
                offset += length
            }
            stats.recordPhoneRender(hasSound:hasSound)
            return true
        }
    }

    func start() throws {
        guard !wanted else { return }
        guard let device = AudioDevices.find(named: Self.deviceName) else {
            throw PhoneMicError.deviceMissing
        }
        try open(device)
        wanted = true
    }

    /// Run off the main queue. Feed only zero-valued packets and check the actual
    /// output unit after startup. Deliberately never changes either system default.
    static func verifySilentOutput() -> Bool {
        guard let id = AudioDevices.find(named: deviceName),
              AudioDevices.inputs().contains(id) else { return false }
        let source = PhoneMicOutput()
        let input = AudioDevices.defaultInput()
        let output = AudioDevices.defaultOutput()
        defer { source.stop() }
        do { try source.start() } catch { return false }
        let zero = [Int16](repeating:0, count:CallAudio.samplesPerPacket)
        var atMidpoint = 0
        for seq:UInt32 in 0..<32 {
            guard source.isRouted(to:id) else { return false }
            if seq == 16 { atMidpoint = source.snapshot().stats.renderCalls }
            source.receive(AudioPacket(sequence:seq,samples:zero))
            usleep(20_000)
        }
        let stats = source.snapshot().stats
        return source.isRouted(to:id) && stats.packets == 32 && atMidpoint > 0 &&
            stats.renderCalls > atMidpoint && stats.phoneRendersWithSound == 0 &&
            AudioDevices.defaultInput() == input && AudioDevices.defaultOutput() == output
    }

    func silence() { playback.withLock { $0.flush() } }

    func receive(_ packet: AudioPacket) {
        guard wanted, let target, isRouted(to:target),
              packet.samples.count == CallAudio.samplesPerPacket else {
            silence()
            return
        }
        playback.withLock { state in
            state.stats.recordPacket(packet.samples)
            state.buffer.insert(packet)
            state.active = true
        }
    }

    /// Check the running hardware route, including the state after input selection.
    func isRouted(to expected: AudioDeviceID) -> Bool {
        guard let unit, target == expected, unit.isRunning, !unit.isInputEnabled,
              unit.isOutputEnabled else { return false }
        return PhoneMicRecovery.isSafeToPlay(currentDevice:unit.deviceID,phoneMicDevice:expected)
    }

    func snapshot() -> Snapshot {
        Snapshot(engineRunning: unit?.isRunning == true, stats:playback.withLock { $0.stats })
    }

    func recoverIfStopped() -> Recovery {
        let action = PhoneMicRecovery.decide(
            wanted: wanted, engineRunning: unit?.isRunning == true,
            phoneMicDevice: AudioDevices.find(named: Self.deviceName),
            restartsSoFar: restarts)
        switch action {
        case .nothing:
            return .notNeeded
        case .stop(let reason):
            close()
            return .stopped(reason)
        case .restart(let device):
            restarts += 1
            close()
            do {
                try open(device)
                return .restarted
            } catch {
                return .stopped("Не удалось восстановить SkyPort Mic.")
            }
        }
    }

    func stop() {
        wanted = false
        close()
        playback.withLock { $0 = Playback() }
        restarts = 0
    }

    private func close() {
        silence()
        guard let unit else { return }
        if unit.isRunning { unit.stopHardware() }
        unit.deallocateRenderResources()
        unit.outputProvider = nil
        self.unit = nil
        target = nil
    }

    deinit { close() }

    private func open(_ device: AudioDeviceID) throws {
        guard device != kAudioObjectUnknown, AudioDevices.uid(of:device) == "SkyPortMic_UID",
              let systemOutput = AudioDevices.defaultOutput(), systemOutput != device else {
            throw PhoneMicError.deviceMissing
        }
        let description = AudioComponentDescription(componentType:kAudioUnitType_Output,
            componentSubType:kAudioUnitSubType_HALOutput, componentManufacturer:kAudioUnitManufacturer_Apple,
            componentFlags:0, componentFlagsMask:0)
        let sink = try AUAudioUnit(componentDescription:description)
        sink.isInputEnabled = false
        sink.isOutputEnabled = true
        try sink.setDeviceID(device)
        guard sink.deviceID == device, sink.isOutputEnabled, !sink.isInputEnabled,
              sink.outputBusses.count > 0, sink.inputBusses.count > 0,
              sink.outputBusses[0].format.channelCount == 1,
              sink.outputBusses[0].format.sampleRate == 48_000,
              let format = AVAudioFormat(standardFormatWithSampleRate:CallAudio.sampleRate, channels:1)
        else { throw PhoneMicError.badRoute }
        // Input bus 0 is what we SEND to the output unit. HAL resamples 24 to 48 kHz.
        // No input bus is opened for recording, including when SkyPort Mic becomes default.
        try sink.inputBusses[0].setFormat(format)
        let playback = self.playback
        sink.outputProvider = { flags, _, frames, _, raw in
            let buffers = UnsafeMutableAudioBufferListPointer(raw)
            let needed = Int(frames)
            if buffers.count == 1, buffers[0].mNumberChannels == 1,
               Int(buffers[0].mDataByteSize) >= needed * MemoryLayout<Float>.size,
               let out = buffers[0].mData?.assumingMemoryBound(to:Float.self),
               playback.withLockIfAvailableUnchecked({ state in
                   state.render(into:out,count:needed)
               }) == true {
                return noErr
            }
            // Never wait on the network queue or reuse a buffer on underrun.
            for buffer in buffers {
                if let p = buffer.mData { memset(p,0,Int(buffer.mDataByteSize)) }
            }
            flags.pointee.insert(.unitRenderAction_OutputIsSilence)
            return noErr
        }
        do {
            try sink.allocateRenderResources()
            guard sink.deviceID == device, !sink.isInputEnabled, sink.isOutputEnabled else {
                throw PhoneMicError.badRoute
            }
            try sink.startHardware()
            guard sink.isRunning, sink.deviceID == device, !sink.isInputEnabled, sink.isOutputEnabled,
                  AudioDevices.find(named: Self.deviceName) == device else { throw PhoneMicError.badRoute }
            unit = sink
            target = device
        } catch {
            if sink.isRunning { sink.stopHardware() }
            sink.deallocateRenderResources()
            sink.outputProvider = nil
            throw error
        }
    }
}

enum PhoneMicError: Error { case deviceMissing, badRoute }

/// Finds Core Audio devices, and reads and sets the Mac's default input.
enum AudioDevices {
    /// The system's default output device ID, or nil. Used only to describe a failure.
    static func defaultOutput() -> AudioDeviceID? { defaultDevice(kAudioHardwarePropertyDefaultOutputDevice) }

    static func defaultInput() -> AudioDeviceID? { defaultDevice(kAudioHardwarePropertyDefaultInputDevice) }

    /// Changes the Mac's input (System Settings > Sound > Input) and waits briefly for macOS to
    /// apply it, so a success code means it really changed. Never touches the output.
    static func setDefaultInput(_ device: AudioDeviceID) -> OSStatus {
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultInputDevice,
                                                 mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        var id = device
        let status = AudioObjectSetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil,
                                                UInt32(MemoryLayout<AudioDeviceID>.size), &id)
        guard status == noErr else { return status }
        for _ in 0..<15 {
            if defaultInput() == device { return noErr }
            usleep(20_000)
        }
        return kAudioHardwareUnspecifiedError
    }

    private static func defaultDevice(_ selector: AudioObjectPropertySelector) -> AudioDeviceID? {
        var address = AudioObjectPropertyAddress(mSelector: selector,
                                                 mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        var id = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &id) == noErr,
              id != kAudioObjectUnknown
        else { return nil }
        return id
    }

    /// The output device with this name.
    static func find(named name: String) -> AudioDeviceID? {
        all().first { uid(of: $0) == "SkyPortMic_UID" && deviceName($0) == name && hasStreams($0, scope: kAudioObjectPropertyScopeOutput) }
    }

    static func inputs() -> [AudioDeviceID] { all().filter { hasStreams($0, scope: kAudioObjectPropertyScopeInput) } }

    private static func all() -> [AudioDeviceID] { objects(kAudioHardwarePropertyDevices) }

    /// A list-valued property of the audio system: devices, or apps using audio.
    private static func objects(_ selector: AudioObjectPropertySelector) -> [AudioObjectID] {
        var address = AudioObjectPropertyAddress(mSelector: selector,
                                                 mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size) == noErr
        else { return [] }
        var ids = [AudioDeviceID](repeating: 0, count: Int(size) / MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &ids) == noErr
        else { return [] }
        return ids
    }

    /// The device's identifier, which stays the same across restarts. Can contain a Bluetooth
    /// address, so never log it.
    static func uid(of id: AudioDeviceID) -> String? { string(id, kAudioDevicePropertyDeviceUID) }

    static func isBuiltIn(_ id: AudioDeviceID) -> Bool {
        var address = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyTransportType,
                                                 mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        var transport: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        return AudioObjectGetPropertyData(id, &address, 0, nil, &size, &transport) == noErr
            && transport == kAudioDeviceTransportTypeBuiltIn
    }

    /// Query only route metadata. Never open or sample the physical microphone.
    static func inputRoute(bundlePrefix: String, expected: AudioDeviceID) -> VoiceInput {
        var route = VoiceInput.waiting
        for id in objects(kAudioHardwarePropertyProcessObjectList) {
            guard let identifier = string(id,kAudioProcessPropertyBundleID),
                  identifier == bundlePrefix || (bundlePrefix != VoiceDiagnostics.captureService
                      && identifier.hasPrefix(bundlePrefix + ".")) else { continue }
            var address = AudioObjectPropertyAddress(mSelector:kAudioProcessPropertyIsRunningInput,
                                                     mScope:kAudioObjectPropertyScopeGlobal,
                                                     mElement:kAudioObjectPropertyElementMain)
            var running: UInt32 = 0
            var size = UInt32(MemoryLayout<UInt32>.size)
            guard AudioObjectGetPropertyData(id,&address,0,nil,&size,&running) == noErr, running != 0 else { continue }
            address.mSelector = kAudioProcessPropertyDevices
            address.mScope = kAudioObjectPropertyScopeInput
            guard AudioObjectGetPropertyDataSize(id,&address,0,nil,&size) == noErr, size > 0, size < 4096,
                  Int(size) % MemoryLayout<AudioDeviceID>.size == 0 else { route = .uncertain; continue }
            var devices = [AudioDeviceID](repeating:0,count:Int(size)/MemoryLayout<AudioDeviceID>.size)
            guard AudioObjectGetPropertyData(id,&address,0,nil,&size,&devices) == noErr else { route = .uncertain; continue }
            let active = devices.prefix(Int(size)/MemoryLayout<AudioDeviceID>.size)
            if active.contains(where: { $0 != expected && $0 != kAudioObjectUnknown }) { return .other }
            if active.contains(expected) {
                if route == .waiting { route = .virtual }
            } else { route = .uncertain }
        }
        return route
    }

    private static func deviceName(_ id: AudioDeviceID) -> String? { string(id, kAudioObjectPropertyName) }

    private static func string(_ id: AudioDeviceID, _ selector: AudioObjectPropertySelector) -> String? {
        var address = AudioObjectPropertyAddress(mSelector: selector,
                                                 mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        var name: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(id, &address, 0, nil, &size, &name) == noErr, let name else { return nil }
        return name.takeRetainedValue() as String
    }

    private static func hasStreams(_ id: AudioDeviceID, scope: AudioObjectPropertyScope) -> Bool {
        var address = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyStreams, mScope: scope,
                                                 mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        return AudioObjectGetPropertyDataSize(id, &address, 0, nil, &size) == noErr && size > 0
    }
}
