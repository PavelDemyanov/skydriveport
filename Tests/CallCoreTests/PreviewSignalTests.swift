import CallCore
import Foundation
import Network
import Testing

@Suite struct PreviewSignalTests {
    @Test func negotiationIsPerDisplayAndNeverAReceipt() throws {
        for kind in [PreviewSignal.Kind.metered,.regular,.reset,.restored,.refresh] {
            let frame: UInt64 = (kind == .metered || kind == .regular) ? 0 : .max
            let signal = PreviewSignal(kind,display:101,frame:frame)
            let packet = try #require(signal.packet)
            #expect(PreviewSignal(packet:packet,display:101) == signal)
            #expect(PreviewSignal(packet:packet,display:102) == nil)
            #expect(packet.viewedID == nil)
            let malformed = try #require(PreviewSignal(kind,display:101,frame:frame == 0 ? 1:0).packet)
            #expect(PreviewSignal(packet:malformed,display:101) == nil)
        }
        #expect(PreviewSignal(packet:Frame(viewed:2),display:101) == nil)
        #expect(PreviewSignal(packet:Frame(kind:.previewSignal,payload:Data(repeating:32,count:512)),display:101) == nil)
        let legacy = Desktop(screens:[Monitor(101,"Mac")],selected:101,open:false,limit:300,unavailable:nil)
        let data = try Frame(.desktop,legacy)
        #expect(try data.read(Desktop.self).previewRecovery == nil)
    }

    @Test func queuedVideoCannotOpenInput() {
        var gate = PreviewGate()
        #expect(gate.accepts(1))
        gate.suspend(at:1)
        #expect(!gate.accepts(99))
        gate.confirmed(99)
        #expect(gate.resumeIfReady(at:1.2,lastView:1) == false)
        gate.reset(after:120,at:1.5)
        #expect(!gate.accepts(119) && !gate.accepts(120) && gate.accepts(121))
        gate.sentReceipt(120)
        gate.confirmed(120)
        gate.confirmed(121)
        #expect(gate.resumeIfReady(at:1.6,lastView:1.55) == false)
        gate.sentReceipt(121)
        gate.sentReceipt(123)
        gate.confirmed(122)
        #expect(gate.resumeIfReady(at:1.7,lastView:1.55) == false)
        gate.confirmed(121)
        #expect(gate.resumeIfReady(at:3.6,lastView:1.55) == false)
        gate.sentReceipt(132)
        #expect(gate.resumeIfReady(at:3.7,lastView:3.65) == true)
        #expect(!gate.waiting)
    }

    @Test func repeatedSignalsDoNotExtendTheDeadline() {
        var gate = PreviewGate()
        gate.suspend(at:10)
        gate.reset(after:5,at:12)
        gate.suspend(at:15)
        gate.reset(after:6,at:16)
        gate.sentReceipt(7)
        gate.confirmed(7)
        #expect(!gate.expired(at:16.999))
        #expect(gate.expired(at:17))
        #expect(gate.resumeIfReady(at:17,lastView:16.95) == false)
    }

    @Test func relayWaitsUntilTheFirstReadyOnly() {
        var start = RelayOpening()
        #expect(start.waiting(.noPath) == true)
        #expect(start.waiting(.dns) == true)
        #expect(start.openOnce() == true)
        #expect(start.openOnce() == false)
        #expect(start.waiting(.noPath) == false)
        #expect(start.failure == .joining)
        #expect(RelayOpening.deadline == 12)
        var denied = RelayOpening()
        #expect(denied.waiting(.cellularDenied) == false)
        #expect(denied.waiting(.tls) == false)
        #expect(RelayOpening.Failure(.posix(.ENETDOWN)) == .noPath)
        #expect(RelayOpening.Failure(.posix(.ENETDOWN),cellularDenied:true) == .cellularDenied)
        #expect(RelayOpening.Failure(.posix(.ECONNREFUSED)) == .server)
    }
}
