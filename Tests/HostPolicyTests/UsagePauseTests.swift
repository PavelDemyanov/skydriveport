import CallCore
import Foundation
import HostPolicy
import Testing

@Suite struct UsagePauseTests {
    private let weekly = UsageLimit(.weekly, percentLeft: 49)
    private let short = UsageLimit(.fiveHours, percentLeft: 50)

    @Test func realMacAndScreenshotLabels() {
        #expect(VoiceDiagnostics.usagePause(label: "Usage", value: "Paused · 49% of weekly limit left", button: "Continue") == weekly)
        #expect(VoiceDiagnostics.usagePause(label: "Usage", value: "Paused · 50% of weekly limit left", button: "Continue") == UsageLimit(.weekly, percentLeft: 50))
        #expect(VoiceDiagnostics.usagePause(label: "Usage", value: "Paused · 50% of 5-hour limit left", button: "Continue") == short)
        #expect(VoiceDiagnostics.usagePause(label: "Usage", value: "Paused ·\n50\u{202f}% of 5‑hour limit left", button: "Continue") == short)
        #expect(VoiceDiagnostics.usagePause(label: "Использование", value: "Пауза · Осталось 49 % недельного лимита", button: "Продолжить") == weekly)
    }

    @Test func ordinaryUsageNoticesDoNotPauseOrAuthorize() {
        for value in ["60% of weekly limit left", "Using credits", "Limit reached", "Out of usage", "Unpaused · 49% of weekly limit left"] {
            #expect(VoiceDiagnostics.usagePause(label:"Usage", value:value, button:"Continue") == nil)
        }
        for button in ["Dismiss usage notice", "Start Voice", "Continue anyway", ""] {
            #expect(VoiceDiagnostics.usagePause(label:"Usage", value:"Paused · 49% of weekly limit left", button:button) == nil)
        }
        #expect(VoiceDiagnostics.usagePause(label:"",value:"Paused · 49% of weekly limit left",button:"Continue") == nil)
    }

    @Test func uncertainPercentageIsNotShown() {
        for value in ["Paused · 49% used", "Paused · 102% left", "Paused · -1% left", "Paused · 0.5% left",
                      "Paused · 50% of 80% left", "Paused · 1100% left", "Paused"] {
            let parsed = VoiceDiagnostics.usagePause(label:"Usage", value:value, button:"Continue")
            #expect(parsed != nil && parsed?.percentLeft == nil)
        }
    }

    @Test func noToggleNoSpeechWhilePaused() throws {
        var state = VoiceControl()
        state.observe(.mode(.voice), at: 1)
        #expect(!state.blocksMic)
        state.observe(.paused(weekly), at: 2)
        let ticket = try #require(state.prompt)
        #expect(state.mode == nil && state.blocksMic && !state.matches(.toggle))
        #expect(state.authorize(.toggle, refreshed: .paused(weekly), at: 2.5) == false)
        state.observe(nil, at: 7)
        #expect(state.prompt == ticket && state.blocksMic)
        #expect(state.authorize(.resume(ticket.id), refreshed: nil, at: 8) == false)
        #expect(state.authorize(.resume(UUID()), refreshed: .paused(weekly), at: 9) == false)
        #expect(state.prompt == ticket)
    }

    @Test func oldChoicesCannotAcceptANewPause() throws {
        var state = VoiceControl()
        state.observe(.paused(weekly), at: 1)
        let previous = try #require(state.prompt)
        #expect(state.authorize(.resume(previous.id), refreshed: .paused(short), at: 2) == false)
        #expect(state.prompt?.limit == short && state.prompt?.id != previous.id)
        state.observe(.mode(.voice), at: 3)
        state.observe(.paused(weekly), at: 4)
        #expect(state.authorize(.resume(previous.id), refreshed: .paused(weekly), at: 5) == false)
        let latest = try #require(state.prompt)
        #expect(state.authorize(.resume(latest.id), refreshed: .mode(.voice), at: 6) == false)
        #expect(state.mode == .voice && state.prompt == nil)
    }

    @Test func rechecksEvenForManualToggle() {
        var state = VoiceControl()
        state.observe(.mode(.typing), at: 1)
        #expect(state.blocksMic && state.matches(.toggle))
        #expect(state.authorize(.toggle, refreshed: .paused(weekly), at: 2) == false)
        #expect(state.prompt?.limit == weekly && !state.matches(.toggle))
        state.observe(.mode(.typing), at: 3)
        #expect(state.authorize(.toggle, refreshed: .mode(.voice), at: 4) == false)
        #expect(state.mode == .voice)
    }

    @Test func resumeIsSingleUseAndWaitsForConfirmation() throws {
        var state = VoiceControl()
        state.observe(.paused(weekly), at: 1)
        let id = try #require(state.prompt).id
        #expect(state.authorize(.resume(id), refreshed: .paused(weekly), at: 2) == true)
        #expect(state.blocksMic && state.changing)
        #expect(state.authorize(.resume(id), refreshed: .paused(weekly), at: 2.1) == false)
        state.observe(.mode(.voice), at: 3)
        #expect(!state.changing && !state.blocksMic && state.prompt == nil)
        #expect(state.authorize(.resume(id), refreshed: .mode(.voice), at: 5) == false)
    }

    @Test func ignoredShortcutNeverRetriesOnItsOwn() throws {
        var state = VoiceControl()
        state.observe(.paused(short), at: 1)
        let id = try #require(state.prompt).id
        #expect(state.authorize(.resume(id), refreshed: .paused(short), at: 2) == true)
        state.expire(at: 7)
        #expect(state.blocksMic && !state.changing && state.prompt?.id != id)
        #expect(state.authorize(.resume(id), refreshed: .paused(short), at: 8) == false)
        let newID = try #require(state.prompt).id
        #expect(state.authorize(.resume(newID), refreshed: .paused(short), at: 9) == true)
    }

    @Test func oldPhoneCanDecodeActivityAndNewPhoneCanDecodeReceipt() throws {
        struct Legacy: Codable { let seconds: Int; let quiet: Int; let input: VoiceInput; let voiceMode: VoiceMode? }
        let prior = try Frame(.activity, Legacy(seconds: 300,quiet: 80,input: .waiting,voiceMode: .typing))
        var state = try prior.read(SessionUpdate.self)
        #expect(state.usagePrompt == nil && state.changingVoice == nil)
        let prompt = UsagePrompt(weekly)
        state.voiceMode = nil
        state.usagePrompt = prompt
        state.changingVoice = false
        let packet = try Frame(.activity, state)
        #expect(try packet.read(SessionUpdate.self) == state)
        #expect(try packet.read(Legacy.self).seconds == 300)
        let request = try Frame(.resumeVoice, prompt.id)
        let received = try Frame.parse(request.serialized())
        #expect(received.kind == .resumeVoice && received.kind != .voice)
        #expect(try received.read(UUID.self) == prompt.id)
    }
}
