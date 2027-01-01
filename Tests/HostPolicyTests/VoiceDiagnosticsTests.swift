import CallCore
import HostPolicy
import Foundation
import Testing

@Suite struct VoiceDiagnosticsTests {
    @Test func observedVoiceControlsArePositiveEvidenceOnly() {
        #expect(VoiceDiagnostics.mode(menuTitle: "Stop Voice") == .voice)
        #expect(VoiceDiagnostics.mode(menuTitle: " Start Voice\n") == .typing)
        #expect(VoiceDiagnostics.voiceButton("Expand voice input"))
        #expect(VoiceDiagnostics.voiceButton("Свернуть голосовой ввод"))
        for unrelated in ["Stop Skydive", "Start Dictation", "Dismiss usage notice", "Stop Voice Recording", ""] {
            #expect(VoiceDiagnostics.mode(menuTitle: unrelated) == nil)
            #expect(!VoiceDiagnostics.voiceButton(unrelated))
        }
    }

    @Test func sharedCaptureCannotOverrideDirectEvidenceOrSelectVoice() {
        for direct: VoiceInput in [.other, .uncertain, .virtual, .waiting] {
            for mode: VoiceMode? in [.voice, .typing, nil] {
                for service: VoiceInput in [.other, .uncertain, .virtual, .waiting] {
                    let result = VoiceDiagnostics.systemMic(direct: direct, mode: mode, service: service)
                    #expect(result == (direct == .waiting && mode == .voice && service == .virtual))
                }
            }
        }
    }

    @Test func neverDisplayAnOldBurstAfterMuteOrReset() {
        var meter = MicSignal()
        #expect(meter.sample(renders: 0, enabled: true, now: 1) == false)
        #expect(meter.sample(renders: 4, enabled: true, now: 2) == true)
        #expect(meter.sample(renders: 4, enabled: true, now: 3) == true)
        #expect(meter.sample(renders: 4, enabled: true, now: 3.3) == false)
        #expect(meter.sample(renders: 5, enabled: false, now: 4) == false)
        #expect(meter.sample(renders: 5, enabled: true, now: 4.1) == false)
        #expect(meter.sample(renders: 6, enabled: true, now: 4.2) == true)
        meter.reset(renders: 7)
        #expect(meter.sample(renders: 7, enabled: true, now: 4.3) == false)
        #expect(meter.sample(renders: 8, enabled: true, now: 4.4) == true)
        #expect(meter.sample(renders: 0, enabled: true, now: 4.5) == false)
    }

    @Test func oldAndNewPhonesCanReadSameActivityFrame() throws {
        struct Legacy: Codable { let seconds: Int; let quiet: Int; let input: VoiceInput }
        let old = try Frame(.activity, Legacy(seconds: 600, quiet: 120, input: .waiting))
        var state = try old.read(SessionUpdate.self)
        #expect(state.voiceMode == nil && state.micSignal == nil && state.systemMic == nil)
        state.voiceMode = .voice
        state.systemMic = true
        state.micSignal = false
        let sent = try Frame(.activity, state)
        let decoded = try sent.read(SessionUpdate.self)
        #expect(decoded == state)
        let legacy = try sent.read(Legacy.self)
        #expect(legacy.input == .waiting && legacy.seconds == 600 && legacy.quiet == 120)
    }

    @Test func returnsSoundRequiresActualSamples() {
        #expect(!AudioFlowStats.hasSound([]))
        #expect(!AudioFlowStats.hasSound([0, 100, -100]))
        #expect(AudioFlowStats.hasSound([0, Int16.min]))
        #expect(AudioFlowStats.hasSound([101, 0]))
    }
}
