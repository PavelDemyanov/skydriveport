import Foundation
import CallCore
import HostPolicy
import Testing

@Suite struct VoiceReadinessTests {
    private struct Call {
        var gate = VoiceReadiness()
        var control = VoiceControl()
        @discardableResult
        mutating func sample(_ now: Double, _ panel: PanelObservation = .visible(.mode(.voice)),
                             _ route: VoiceInput = .virtual, _ service: VoiceInput = .waiting,
                             acting: Bool = false, live: Bool = true) -> VoiceStatus {
            control.observe(panel.reading, at: now)
            gate.observe(panel, at: now)
            gate.audio(route, service: service, at: now)
            return gate.update(control: control, acting: acting, live: live, at: now)
        }
    }

    @Test func routeMatrix() {
        let routes: [VoiceInput] = [.virtual, .waiting, .uncertain, .other]
        for direct in routes {
            for service in routes {
                var call = Call()
                let panel = PanelObservation.visible(.mode(.voice))
                let expected = direct == .virtual || (direct == .waiting && service == .virtual)
                #expect(call.sample(0, panel, direct, service).permit == nil)
                let settled = call.sample(0.5, panel, direct, service)
                #expect((settled.state == .ready) == expected)
                #expect((settled.permit != nil) == expected)
                #expect(call.gate.allowsAudio(at: 0.6) == expected)
                if direct == .other { #expect(settled.state == .wrongInput) }
            }
        }
    }

    @Test func freshReportsFromBothSourcesRequired() throws {
        var call = Call()
        call.sample(0)
        #expect(call.sample(0.2).state == .checking)
        #expect(call.gate.update(control: call.control, acting: false, live: true, at: 0.8).permit == nil)
        let token = try #require(call.sample(1).permit)
        #expect(call.sample(1.1).permit == token)
        #expect(!call.gate.allowsAudio(at: 0.95))
        #expect(!call.gate.allowsAudio(at: 2.81))
        call.gate.audio(.virtual, service: .waiting, at: 3.7)
        #expect(!call.gate.allowsAudio(at: 3.7))
        let status = call.gate.update(control: call.control, acting: false, live: true, at: 3.7)
        #expect(status.state == .unreadable && status.permit == nil)
    }

    @Test func transientVoiceBeforeUsagePauseIsNotReady() {
        var call = Call()
        let panel = PanelObservation.visible(.mode(.voice))
        #expect(call.sample(0.3, .hidden, .waiting).permit == nil)
        #expect(call.sample(0.82, .unreadable, .waiting).permit == nil)
        #expect(call.sample(1.08, panel, .waiting).state == .waitingInput)
        let paused = call.sample(1.91, .visible(.paused(UsageLimit(.weekly, percentLeft:38))), .waiting, .virtual)
        #expect(paused.state == .paused && paused.stopIn == nil)
        #expect(!call.gate.allowsAudio(at: 2))
        #expect(call.control.prompt?.limit.percentLeft == 38)
        #expect(!call.gate.expired(at: 23))
    }

    @Test func revealOnlyForHiddenAndOnlyOnce() throws {
        var call = Call()
        #expect(call.sample(0, .hidden).reveal == nil)
        #expect(call.sample(0.25, .hidden).reveal == nil)
        let ticket = try #require(call.sample(0.5, .hidden).reveal)
        #expect(call.gate.takeReveal(UUID(), at: 0.51) == false)
        #expect(call.gate.takeReveal(ticket, at: 0.52) == true)
        #expect(call.gate.takeReveal(ticket, at: 0.53) == false)
        call.gate.invalidateObservation()
        call.sample(1, .hidden)
        #expect(call.sample(1.5, .hidden).reveal == nil)
        call.sample(2)
        call.sample(2.4)
        call.sample(2.5, .hidden)
        #expect(call.sample(3, .hidden).reveal == nil)
        call.sample(4)
        call.sample(5.1)
        call.sample(6, .hidden)
        let next = try #require(call.sample(6.5, .hidden).reveal)
        #expect(next != ticket)
        #expect(call.gate.takeReveal(next, at: 9) == false)
    }

    @Test func staleRevealCannotCrossVisibilityOrSession() throws {
        var call = Call()
        call.sample(0, .hidden)
        let ticket = try #require(call.sample(1, .hidden).reveal)
        #expect(call.sample(1.1, .unreadable).reveal == nil)
        #expect(call.gate.takeReveal(ticket, at: 1.15) == false)
        #expect(call.sample(1.9, .unreadable).reveal == nil)
        #expect(call.sample(2.0, .access).state == .access)
        #expect(call.sample(2.5, .access).reveal == nil)
        call = Call()
        call.sample(3, .hidden)
        #expect(call.sample(4, .hidden).reveal != nil)
        #expect(call.gate.takeReveal(ticket, at: 4.1) == false)
    }

    @Test func interruptedSpeechRequiresNewConsent() throws {
        for panel in [PanelObservation.hidden, .access, .unreadable, .visible(.mode(.typing)),
                      .visible(.paused(UsageLimit(.fiveHours, percentLeft: 21)))] {
            var call = Call()
            call.sample(0)
            let token = try #require(call.sample(0.5).permit)
            let request = SpeechRequest(permit: token)
            #expect(call.gate.grant(request, at: 0.5) == true)
            #expect(call.gate.grant(request, at: 0.51) == false)
            #expect(call.sample(0.6).speaking == request.id)
            let stopped = call.sample(0.7, panel, .waiting, .virtual)
            #expect(stopped.permit == nil && stopped.speaking == nil)
            #expect(!call.gate.allowsAudio(at: 0.7))
            call.sample(1)
            let recovered = call.sample(1.5)
            #expect(recovered.permit != nil && recovered.permit != token && recovered.speaking == nil)
            #expect(call.gate.grant(request, at: 1.6) == false)
        }
    }

    @Test func muteRevokesReleasedPress() throws {
        var call = Call()
        call.sample(0)
        let token = try #require(call.sample(0.5).permit)
        let request = SpeechRequest(permit: token)
        #expect(call.gate.grant(request, at: 0.6) == true)
        call.gate.mute()
        #expect(call.gate.grant(request, at: 0.7) == false)
        let next = try #require(call.sample(0.8).permit)
        #expect(next == token)
        #expect(call.gate.grant(request, at: 0.9) == false)
        #expect(call.gate.grant(SpeechRequest(permit: next, number: 2), at: 1) == true)
        call.gate.mute()
        #expect(call.gate.grant(SpeechRequest(permit: next, number: 1), at: 1.1) == false)
    }

    @Test func voiceCannotOverrideAnExpiredDeadline() {
        var call = Call()
        #expect(call.sample(2, .hidden).stopIn == 20)
        #expect(call.sample(10, .unreadable).stopIn == 12)
        #expect(call.sample(18, .hidden, acting: true).stopIn == 4)
        #expect(call.sample(21.5).stopIn == 1)
        #expect(!call.gate.expired(at: 21.999))
        let late = call.sample(22)
        #expect(late.stopIn == 0 && late.permit == nil && late.reveal == nil)
        #expect(call.gate.expired(at: 22))
        #expect(!call.gate.allowsAudio(at: 22))
        #expect(call.sample(23, .visible(.mode(.typing))).stopIn == 0)
    }

    @Test func validRecoveryBeforeDeadlineStartsNewPeriod() {
        var call = Call()
        call.sample(0, .unreadable)
        call.sample(19.2)
        #expect(call.sample(19.9).stopIn == nil)
        #expect(call.sample(20.1, .access).stopIn == 20)
        #expect(call.sample(25, .visible(.mode(.typing))).stopIn == nil)
        #expect(!call.gate.expired(at: 100))
    }

    @Test func preparationNeverIssuesTicketsOrSpendsRecoveryTime() {
        var call = Call()
        call.sample(0, .hidden, live: false)
        #expect(call.sample(1, .hidden, live: false).reveal == nil)
        call.sample(2, live: false)
        #expect(call.sample(3, live: false).permit == nil)
        #expect(!call.gate.expired(at: 40))
        #expect(call.sample(40, .unreadable).stopIn == 20)
    }

    @Test func oldPeerNeedsBothPositiveSignals() throws {
        let legacy = Data(#"{"seconds":50,"quiet":20,"input":"waiting","systemMic":true}"#.utf8)
        var update = try JSONDecoder().decode(SessionUpdate.self, from: legacy)
        #expect(update.readiness == nil && !update.speechAvailable)
        update.voiceMode = .voice
        #expect(update.speechAvailable)
        update.changingVoice = true
        #expect(!update.speechAvailable)
        update.changingVoice = false
        update.readiness = VoiceStatus(.hidden, stopIn: 15, reveal: UUID())
        #expect(!update.speechAvailable)
        update.readiness = VoiceStatus(.ready, permit: UUID())
        #expect(update.speechAvailable)
        let packet = try Frame(.activity, update)
        let decoded = try packet.read(SessionUpdate.self)
        #expect(decoded == update)
        update.usagePrompt = UsagePrompt(UsageLimit(.weekly, percentLeft: 38))
        #expect(!update.speechAvailable)
    }
}
