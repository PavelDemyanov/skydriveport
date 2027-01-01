import CallCore
import HostPolicy
import Testing

@Suite struct DisplayLeaseTests {
    @Test func briefSpikesAndLongPausesAreNotSpeech() {
        var meter = SpeechActivity()
        var click = [Int16](repeating:0,count:480)
        click[1] = -32768
        let quiet = [Int16](repeating:190,count:480)
        let signal = [Int16](repeating:1100,count:480)
        #expect(meter.hear(click,at:1.0) == false)
        #expect(meter.hear(quiet,at:1.02) == false)
        for t in [1.04,1.06,1.08] { #expect(meter.hear(signal,at:t) == false) }
        #expect(meter.hear(signal,at:1.10) == true)
        #expect(meter.hear(signal,at:1.90) == false)
        #expect(meter.hear([],at:1.92) == false)
    }
    @Test func overlayIsSeparateFromHomeLAN() {
        #expect(AddressPolicy.overlay([100,64,1,1]))
        #expect(AddressPolicy.overlay([100,127,255,255]))
        #expect(!AddressPolicy.overlay([10,1,2,3]))
        #expect(!AddressPolicy.overlay([192,168,0,1]))
        #expect(!AddressPolicy.overlay([100,128,0,1]))
        #expect(AddressPolicy.overlay(Array(repeating:0,count:10) + [255,255,100,66,2,3]))
        #expect(AddressPolicy.overlay([0xfd]+Array(repeating:0,count:15)))
        #expect(!AddressPolicy.overlay(Array(repeating:0,count:15)+[1]))
    }
    @Test func launchBlockedBeforeDisplay() {
        var lease = DisplayLease(now:10)
        #expect(!lease.fresh(10))
        #expect(lease.confirm(1,at:11) == false)
        lease.record(1,at:11)
        #expect(!lease.fresh(11))
        #expect(lease.confirm(1,at:14) == false)
        #expect(lease.expired(18))
    }
    @Test func lateAcksCannotExtendTheLeaseOrResurrectIt() {
        var lease = DisplayLease(now:0)
        lease.record(10,at:1)
        #expect(lease.confirm(10,at:3.88) == true)
        #expect(lease.fresh(3.9))
        #expect(lease.expired(4))
        lease.record(11,at:3.95)
        #expect(lease.confirm(11,at:4.01) == false)
        #expect(!lease.fresh(4.01))
    }
    @Test func duplicateReorderedAndFutureAcknowledgementsAreRejected() {
        var lease = DisplayLease(now:0)
        lease.record(1,at:1)
        lease.record(2,at:2)
        #expect(lease.confirm(2,at:1.75) == false)
        #expect(lease.confirm(3,at:2.1) == false)
        #expect(lease.confirm(2,at:2.2) == true)
        #expect(lease.confirm(1,at:2.3) == false)
        #expect(lease.confirm(2,at:2.4) == false)
        #expect(lease.expired(5))
    }
    @Test func highRateAndSilentDesktop() {
        var lease = DisplayLease(now:0)
        for id:UInt64 in 1...600 {
            let mark = Double(id)/30
            lease.record(id,at:mark)
            if id % 6 == 0 { #expect(lease.confirm(id,at:mark+0.07) == true) }
        }
        for id:UInt64 in 601...625 {
            let mark = 20+Double(id-600)*0.82
            lease.record(id,at:mark)
            #expect(lease.confirm(id,at:mark+0.36) == true)
        }
        #expect(!lease.expired(42.4))
        #expect(lease.expired(43.6))
    }
}
