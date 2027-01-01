import CallCore
import HostPolicy
import Testing
import Foundation

@Suite struct VoiceSequenceTests {
    typealias Reading = VoiceReading
    private let weekly = Reading.paused(UsageLimit(.weekly, percentLeft: 48))
    private let short = Reading.paused(UsageLimit(.fiveHours, percentLeft: 50))

    /// An offline clock and controls with deterministic transitions.
    private final class Panel {
        var time = 0.0
        var reading: Reading?
        var buttons = true
        var delay = 0.0
        var supervised = true
        var permit = true
        var validations = 0
        var presses: [Reading] = []
        var act: (Panel) -> Bool = { _ in true }
        var advance: (Panel) -> Void = { _ in }
        init(_ reading: Reading?) { self.reading = reading }
        func run() -> VoiceOutcome {
            VoiceSequence.run(clock: { self.time }, inspect: {
                self.time += self.delay
                guard let reading = self.reading else { return nil }
                guard self.buttons else { return VoiceSurface(reading) }
                return VoiceSurface(reading) { valid in
                    guard valid(), self.reading == reading else { return false }
                    self.presses.append(reading)
                    return self.act(self)
                }
            }, authorize: { _ in
                self.validations += 1
                return self.permit
            }, supervised: { self.supervised }, wait: {
                self.time += 0.13
                self.advance(self)
            })
        }
    }

    @Test func continueThenStartVoice() {
        let panel = Panel(weekly)
        panel.act = { p in
            p.reading = p.presses.count == 1 ? .mode(.typing) : .mode(.voice)
            return true
        }
        #expect(panel.run() == VoiceOutcome(.mode(.voice)))
        #expect(panel.presses == [weekly, .mode(.typing)])
        #expect(panel.validations == 1)
    }

    @Test func continueRestoresVoiceOnItsOwn() {
        let panel = Panel(weekly)
        panel.act = { p in p.reading = .mode(.voice); return true }
        #expect(panel.run() == VoiceOutcome(.mode(.voice)))
        #expect(panel.presses == [weekly])
    }

    @Test func transientTextDoesNotDisableVoice() {
        let panel = Panel(weekly)
        panel.act = { p in p.reading = .mode(.typing); return true }
        panel.advance = { p in if p.time > 0.24 { p.reading = .mode(.voice) } }
        #expect(panel.run().issue == nil)
        #expect(panel.presses == [weekly])
    }

    @Test func differentPauseAlwaysRequiresNewConsent() {
        let panel = Panel(weekly)
        panel.act = { p in p.reading = short; return true }
        #expect(panel.run() == VoiceOutcome(short, .changed))
        #expect(panel.presses == [weekly])
    }

    @Test func identicalPauseAfterDismissalMustNotBePressedAgain() {
        let panel = Panel(weekly)
        panel.act = { p in p.reading = .mode(.typing); return true }
        panel.advance = { p in if p.time > 0.25 { p.reading = weekly } }
        #expect(panel.run() == VoiceOutcome(weekly, .changed))
        #expect(panel.presses == [weekly])
    }

    @Test func interruptedBetweenControls() {
        let panel = Panel(weekly)
        panel.act = { p in p.reading = .mode(.typing); return true }
        panel.advance = { p in if p.time >= 0.24 { p.supervised = false } }
        #expect(panel.run().issue == .expired)
        #expect(panel.presses == [weekly])
    }

    @Test func controlDisabledOrRequestDenied() {
        let disabled = Panel(weekly)
        disabled.buttons = false
        #expect(disabled.run().issue == .unavailable)
        #expect(disabled.presses.isEmpty)
        let rejected = Panel(weekly)
        rejected.permit = false
        #expect(rejected.run().issue == .changed)
        #expect(rejected.presses.isEmpty)
    }

    @Test func staleWindowCannotAuthorize() {
        let panel = Panel(weekly)
        panel.delay = 1.5
        #expect(panel.run().issue == .expired)
        #expect(panel.presses.isEmpty)
        #expect(panel.validations == 0)
    }

    @Test func acceptedButIgnoredIsNotSuccess() {
        let panel = Panel(weekly)
        #expect(panel.run().issue == .stillPaused)
        #expect(panel.presses == [weekly])
        #expect(panel.time < 3.6)
    }

    @Test func ambiguousAXTimeoutDoesNotTriggerAdditionalApproval() {
        let panel = Panel(weekly)
        panel.act = { p in p.reading = .mode(.voice); return false }
        #expect(panel.run() == VoiceOutcome(.mode(.voice)))
        #expect(panel.presses == [weekly])
    }

    @Test func failedVoiceStartKeepsMicClosed() {
        let panel = Panel(weekly)
        panel.act = { p in p.reading = .mode(.typing); return true }
        let result = panel.run()
        #expect(result == VoiceOutcome(.mode(.typing), .stillText))
        #expect(panel.presses == [weekly, .mode(.typing)])
        var phone = VoiceControl()
        phone.completed(result, at: 4)
        #expect(phone.blocksMic && phone.issue == .stillText && !phone.changing)
        phone.observe(.mode(.voice), at: 5)
        #expect(phone.issue == nil && !phone.blocksMic)
    }

    @Test func rejectedButtonBurnsTheOldTicket() throws {
        var state = VoiceControl()
        state.observe(weekly, at: 0)
        let prompt = try #require(state.prompt)
        let permitted = state.authorize(.resume(prompt.id), refreshed: weekly, at: 0.2)
        #expect(permitted)
        state.completed(VoiceOutcome(weekly, .unavailable), at: 0.4)
        #expect(state.blocksMic && !state.changing && !state.matches(.resume(prompt.id)))
        #expect(state.prompt != nil && state.issue == .unavailable)
        state.observe(weekly, at: 1.2)
        #expect(state.issue == .unavailable)
        state.observe(short, at: 2)
        #expect(state.issue == nil && state.blocksMic)
    }

    @Test func explicitSwitchNeverApprovesAnotherPrompt() {
        let manual = Panel(.mode(.typing))
        manual.act = { p in p.reading = weekly; return true }
        #expect(manual.run().issue == .changed)
        #expect(manual.presses == [.mode(.typing)])
        let stop = Panel(.mode(.voice))
        stop.act = { p in p.reading = .mode(.typing); return true }
        #expect(stop.run() == VoiceOutcome(.mode(.typing)))
        #expect(stop.presses == [.mode(.voice)])
    }

    @Test func activityCanBeReadByBuildSix() throws {
        struct Prior: Decodable {
            let voiceMode: VoiceMode?
            let changingVoice: Bool?
            let usagePrompt: UsagePrompt?
        }
        var info=SessionUpdate(seconds: 350,quiet: 60,input: .virtual)
        info.usagePrompt = UsagePrompt(UsageLimit(.weekly, percentLeft: 47))
        info.voiceIssue = .stillPaused
        info.changingVoice = false
        let frame = try Frame(.activity, info)
        #expect(try frame.read(Prior.self).usagePrompt == info.usagePrompt)
        #expect(try frame.read(SessionUpdate.self) == info)
    }
}
