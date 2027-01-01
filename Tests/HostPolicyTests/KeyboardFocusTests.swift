import CallCore
import HostPolicy
import Foundation
import Testing

@Suite struct KeyboardFocusTests {
    private func view(_ frame: UInt64 = 10, live: Bool = false) -> KeyboardQuery {
        KeyboardQuery(deck:UUID(),display:1,frame:frame,live:live)
    }
    private func action(_ key: ManualKey, id: UUID = UUID()) -> DesktopInput {
        DesktopInput(number:1,display:1,frame:10,live:false,action:.manual(id,key))
    }

    @Test func onlyManualSingleKeys() throws {
        for s in ["a","Я","2","@", " ", "é", "е\u{301}", "🌏", "漢"] {
            let press = action(.character(s))
            let frame = try #require(press.packet)
            #expect(DesktopInput.parse(try Frame.parse(frame.serialized())) == press)
            #expect(ManualKey.character(s).action == .text(s))
        }
        let erase = action(.backspace)
        #expect(DesktopInput.parse(try #require(erase.packet)) == erase)
        #expect(ManualKey.backspace.action == .key(.backspace,[]))
        for value in ["","two","\n","\t","\r","\u{0}","\u{1B}","\u{F701}","\u{007F}",
                      "ко","🌏🌏","е"+String(repeating:"\u{301}",count:25)] {
            let bad = action(.character(value))
            #expect(bad.packet == nil)
            #expect(DesktopInput.parse(try Frame(.desktopInput,bad)) == nil)
        }
    }

    @Test func focusReplyDoesNotEchoInput() throws {
        let q = view()
        let input = try Frame(.keyboardFocus, q)
        #expect(try input.read(KeyboardQuery.self).id == q.id)
        for value in [KeyboardFocus.ordinary,.manual(UUID()),.onMac,.retry] {
            let reply = KeyboardAnswer(q.id,value)
            let response = try Frame(.keyboardFocus, reply)
            #expect(response.payload.count <= 512)
            #expect(try response.read(KeyboardAnswer.self) == reply)
            #expect(response.text.contains(q.deck.uuidString) == false)
            #expect(DesktopInput.parse(response) == nil)
        }
        let receipt = try Frame(.inputReceipt, InputReceipt(1,.protected))
        #expect(try receipt.read(InputReceipt.self).status == .protected)
    }

    @Test func observationsAreNotRemoteActivity() {
        var gate = DisplayLease(now:0)
        gate.record(10,at:1)
        #expect(gate.acceptFocus(view(),display:1,live:false,at:1.04) == false)
        #expect(gate.confirm(10,at:1.05) == true)
        #expect(gate.acceptFocus(view(11),display:1,live:false,at:1.06) == false)
        #expect(gate.acceptFocus(view(),display:2,live:false,at:1.06) == false)
        #expect(gate.acceptFocus(view(),display:1,live:true,at:1.06) == false)
        #expect(gate.acceptFocus(view(),display:1,live:false,at:1.06) == true)
        #expect(gate.acceptFocus(view(),display:1,live:false,at:1.10) == false)
        #expect(gate.acceptFocus(view(),display:1,live:false,at:1.25) == true)
        let key = action(.character("a"))
        #expect(gate.acceptDesktop(key,display:1,live:false,at:1.25) == true)
        #expect(gate.acceptDesktop(key,display:1,live:false,at:1.26) == false)
        #expect(gate.acceptFocus(view(),display:1,live:false,at:3) == false)
        #expect(gate.expired(4.01))
    }

    @Test func protectedKeysShareInputRateLimit() {
        var gate = DisplayLease(now:0)
        gate.record(10,at:1)
        #expect(gate.confirm(10,at:1.05) == true)
        for n in 1...19 {
            let key = DesktopInput(number:UInt64(n),display:1,frame:10,live:false,action:.manual(UUID(),.backspace))
            let accepted = gate.acceptDesktop(key,display:1,live:false,at:1.07)
            #expect(accepted == (n <= 18))
        }
    }

    @Test func noFallbackToAnotherField() {
        var grant = KeyboardGrant<Int>()
        let q = view()
        #expect(grant.inspect(q,secure:false,field:1,at:0.1) == .ordinary)
        #expect(grant.inspect(q,secure:true,field:nil,at:0.2) == .onMac)
        guard case .manual(let id) = grant.inspect(q,secure:true,field:1,at:1) else {
            Issue.record("Missing focus"); return
        }
        #expect(grant.inspect(q,secure:true,field:1,at:2.5) == .manual(id))
        #expect(grant.accepts(UUID(),live:false,secure:true,field:1,at:2.55) == false)
        #expect(grant.accepts(id,live:false,secure:true,field:1,at:2.6) == true)
        #expect(grant.accepts(id,live:false,secure:true,field:2,at:2.7) == false)
        #expect(grant.accepts(id,live:false,secure:true,field:1,at:2.8) == false)
        #expect(grant.inspect(q,secure:true,field:1,at:3) != .manual(id))
    }

    @Test func expiryAndRevocation() {
        let query = view()
        for test in 0...6 {
            var grant = KeyboardGrant<Int>()
            guard case .manual(let id) = grant.inspect(query,secure:true,field:1,at:1) else {
                Issue.record("Missing focus"); return
            }
            switch test {
            case 0:
                #expect(grant.accepts(id,live:false,secure:true,field:1,at:3.99) == true)
                #expect(grant.accepts(id,live:false,secure:true,field:1,at:4) == false)
            case 1: #expect(grant.accepts(id,live:true,secure:true,field:1,at:1.5) == false)
            case 2: #expect(grant.accepts(id,live:false,secure:false,field:1,at:1.5) == false)
            case 3: #expect(grant.accepts(id,live:false,secure:true,field:nil,at:1.5) == false)
            case 4: #expect(grant.inspect(view(),secure:true,field:1,at:1.5) != .manual(id))
            case 5: #expect(grant.inspect(query,secure:false,field:nil,at:1.5) == .ordinary)
            default: grant.expire(at:0.99)
            }
            #expect(grant.accepts(id,live:false,secure:true,field:1,at:1.6) == false)
        }
    }

    @Test func protectedRestrictionsAndModeChanges() {
        let id = UUID(), state = KeyboardEntry.manual(id)
        #expect(KeyboardEntry.checking.updating(.manual(id)) == state)
        #expect(state.updating(.manual(id)) == state)
        #expect(state.updating(.manual(UUID())) == .changed)
        #expect(state.updating(.ordinary) == .changed)
        #expect(state.updating(.retry) == state)
        #expect(state.updating(.onMac) == .changed)
        #expect(KeyboardEntry.onMac.updating(.ordinary) == .changed)
        #expect(KeyboardEntry.changed.updating(.ordinary) == .changed)
        for a in [DesktopAction.text("a"),.text("text"),.key(.enter,[]),.key(.backspace,[]),
                  .key(.tab,[]),.chord("v",.command),.scroll(0,20)] {
            #expect(!state.allows(a))
            #expect(!KeyboardEntry.checking.allows(a))
            #expect(!KeyboardEntry.changed.allows(a))
            #expect(!KeyboardEntry.onMac.allows(a))
            #expect(KeyboardEntry.ordinary.allows(a))
        }
        #expect(!state.allows(.manual(UUID(),.backspace)))
        #expect(state.allows(.manual(id,.backspace)))
        #expect(state.allows(.manual(id,.character("ф"))))
        #expect(!state.allows(.manual(id,.character("фя"))))
        #expect(!KeyboardEntry.ordinary.allows(.manual(id,.backspace)))
    }
}
