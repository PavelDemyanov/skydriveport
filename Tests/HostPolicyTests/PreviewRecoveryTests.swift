import CallCore
import HostPolicy
import Testing

@Suite struct PreviewRecoveryTests {
    @Test func noRecoveryBeforePresentationOrWithoutOptIn() {
        var lease = DisplayLease(now:0)
        var legacy = PreviewRecovery(), optedIn = PreviewRecovery()
        optedIn.negotiate(metered:true)
        #expect(optedIn.begin(after:1,at:1,lease:&lease) == false)
        lease.record(1,at:1)
        #expect(lease.confirm(1,at:1.2) == true)
        #expect(legacy.begin(after:1,at:1.3,lease:&lease) == false)
        #expect(lease.fresh(1.3))
        #expect(lease.expired(4))
        #expect(!lease.fresh(4))
        #expect(legacy.begin(after:1,at:4,lease:&lease) == false)
    }

    @Test func lateReceiptsNeverRenewOldInput() {
        var lease = DisplayLease(now:0)
        var recovery = PreviewRecovery()
        recovery.negotiate(metered:true)
        lease.record(2,at:1)
        #expect(lease.confirm(2,at:1.2) == true)
        lease.record(3,at:2)
        #expect(recovery.begin(after:3,at:2.1,lease:&lease) == true)
        #expect(!lease.fresh(2.11))
        #expect(lease.confirm(3,at:2.2) == false)
        #expect(recovery.finish(3,at:2.2) == nil)
        #expect(recovery.begin(after:4,at:2.4,lease:&lease) == false)
        lease.record(4,at:2.5)
        #expect(lease.confirm(4,at:5.5) == false)
        #expect(!lease.fresh(5.5))
        lease.record(5,at:5.6)
        #expect(lease.confirm(5,at:5.7) == true)
        #expect(recovery.finish(5,at:5.7) != nil)
        #expect(!recovery.recovering)
        #expect(lease.fresh(5.7))
        #expect(!lease.fresh(8.61))
    }

    @Test func hardStopAfterOneWindow() {
        var lease = DisplayLease(now:0)
        var recovery = PreviewRecovery()
        recovery.negotiate(metered:false)
        lease.record(1,at:0.1)
        #expect(lease.confirm(1,at:0.35) == true)
        #expect(recovery.begin(after:1,at:3.2,lease:&lease) == true)
        #expect(recovery.begin(after:2,at:6.4,lease:&lease) == false)
        #expect(!recovery.expired(at:8.19))
        #expect(recovery.expired(at:8.21))
        #expect(recovery.finish(4,at:8.21) == nil)
        #expect(SkyPort.pictureTimeout == 3 && Liveness.timeout == 6)
    }

    @Test func cellularCapsBurstsAndResetsOnlyTheEncoder() {
        var v = RemoteVideo(compactStart:true)
        v.setMeteredPreview(true)
        for i in 1...120 {
            let t = Double(i)*0.20
            let id = UInt64(i)
            v.published(id,bytes:i == 1 ? 1500:8400,at:t)
            v.feedback(id,at:t+0.02)
            #expect(v.tier != .full)
        }
        #expect(v.tier == .clear)
        let before = v.plan(at:24.06)
        #expect(v.admit(before,bytes:19_000,keyframe:true,at:24.07) == false)
        v.published(122,bytes:11_500,at:24.08)
        #expect(v.plan(at:24.09).paused)
        v.restartPreview(at:25)
        let new = v.plan(at:25)
        #expect(!new.paused && new.tier == .minimum && new.opening)
        #expect(v.admit(before,bytes:999,keyframe:true,at:25.01) == false)
        #expect(v.admit(new,bytes:500,keyframe:false,at:25.01) == false)
        #expect(v.admit(new,bytes:1350,keyframe:true,at:25.02) == true)
        v.published(130,bytes:1350,at:25.02)
        v.feedback(122,at:25.04)
        #expect(v.plan(at:25.05).opening)
        v.feedback(130,at:25.06)
        #expect(v.tier == .minimum && !v.plan(at:25.07).opening)
        v.leavePreview()
        let live = v.plan(at:26)
        v.restartPreview(at:26.2)
        #expect(live == v.plan(at:26.3))
    }
}
