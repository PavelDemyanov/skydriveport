import HostPolicy
import Testing

@Suite struct PreviewOpeningTests {
    @Test func initialGroupIsSmallAndCannotRenewTheLease() {
        var video = RemoteVideo(compactStart:true)
        var lease = DisplayLease(now:0)
        for (index, size) in [1600, 340, 340].enumerated() {
            let at = Double(index) * 0.25
            let plan = video.plan(at:at)
            #expect(plan.opening && !plan.paused)
            #expect(plan.promptDelta == (index > 0))
            let accepted = video.admit(plan,bytes:size,keyframe:index == 0,at:at)
            #expect(accepted)
            let id = UInt64(index+1)
            video.published(id,bytes:size,at:at)
            lease.record(id,at:at)
            #expect(!lease.fresh(at))
            #expect(video.detailBudget(base:90,at:at) == 0)
        }
        let wait = video.plan(at:0.75)
        #expect(wait.paused)
        let full = video.plan(at:1.75)
        #expect(full.paused && !full.promptDelta)
        let retry = video.plan(at:3.05)
        #expect(retry.recoveryKey && !retry.paused)
        let late = lease.confirm(1,at:3)
        #expect(!late)
        lease.record(4,at:7.8)
        #expect(lease.expired(8))
        let expired = lease.confirm(4,at:8)
        #expect(!expired)
    }

    @Test func aThirdSmallDeltaCanBridgeAReplyBehindThePreviousDisplay() {
        var video = RemoteVideo(compactStart:true)
        var lease = DisplayLease(now:0)
        // The extra 0.4 s before the second follow-up can arise from
        // the independent capture and connection timers.
        for (i,pair) in [(0.0,1350),(0.45,300),(0.95,220),(1.72,220)].enumerated() {
            let (time,size) = pair
            let id = UInt64(i+1)
            let plan = video.plan(at:time)
            #expect(!plan.paused && !plan.recoveryKey)
            let ok = video.admit(plan,bytes:size,keyframe:i == 0,at:time)
            #expect(ok)
            video.published(id,bytes:size,at:time)
            lease.record(id,at:time)
        }
        let wait = video.plan(at:2.55)
        #expect(wait.paused)
        let first = lease.confirm(1,at:2.68)
        #expect(first)
        video.feedback(1,at:2.68)
        let next = video.plan(at:2.70)
        #expect(!next.recoveryKey && !next.paused)
        let fourth = lease.confirm(4,at:2.99)
        #expect(fourth)
        video.feedback(4,at:2.99)
        #expect(lease.fresh(4.70))
        #expect(lease.expired(4.73))
    }

    @Test func delayedFirstReceiptWithOnePendingFrameDoesNotForceAnotherIDR() {
        var video = RemoteVideo(compactStart:true)
        for (i,pair) in [(0.0,1356),(0.42,297)].enumerated() {
            let (sent,size) = pair
            let plan = video.plan(at:sent)
            let ok = video.admit(plan,bytes:size,keyframe:i == 0,at:sent)
            #expect(ok)
            video.published(UInt64(i+1),bytes:size,at:sent)
        }
        video.feedback(1,at:2.08)
        let next = video.plan(at:2.10)
        #expect(!next.recoveryKey && !next.paused && next.promptDelta)
    }

    @Test func oversizedFollowUpRequiresNewIndependentFrame() {
        for (size, key) in [(445,false),(210,true),(370,false)] {
            var video = RemoteVideo(compactStart:true)
            let first = video.plan(at:0)
            let admitted = video.admit(first,bytes:1610,keyframe:true,at:0)
            #expect(admitted)
            video.published(1,bytes:1610,at:0)
            let next = video.plan(at:0.25)
            let small = video.admit(next,bytes:340,keyframe:false,at:0.25)
            #expect(small)
            video.published(2,bytes:340,at:0.25)
            let third = video.plan(at:0.5)
            let overflow = video.admit(third,bytes:size,keyframe:key,at:0.5)
            #expect(!overflow)
            let pause = video.plan(at:0.75)
            #expect(pause.paused)
            let fresh = video.plan(at:2.5)
            #expect(fresh.generation != first.generation && fresh.recoveryKey)
            let stale = video.admit(third,bytes:200,keyframe:false,at:2.51)
            let delta = video.admit(fresh,bytes:200,keyframe:false,at:2.52)
            let recovered = video.admit(fresh,bytes:1400,keyframe:true,at:2.53)
            #expect(!stale && !delta && recovered)
        }
    }

    @Test func delayedDisplayCanReceiveFreshSamplesButOnlyRealReceiptsKeepItAlive() {
        var video = RemoteVideo(compactStart:true)
        var lease = DisplayLease(now:0)
        for i in 0...2 {
            let sent = Double(i)*0.25, id = UInt64(i+1)
            let packet = video.plan(at:sent)
            let size = i == 0 ? 1400 : 240
            let accept = video.admit(packet,bytes:size,keyframe:i == 0,at:sent)
            #expect(accept)
            video.published(id,bytes:size,at:sent)
            lease.record(id,at:sent)
        }
        let valid = lease.confirm(1,at:1.98)
        #expect(valid)
        video.feedback(1,at:1.98)
        let follow = video.plan(at:2)
        #expect(!follow.opening && follow.promptDelta && !follow.recoveryKey && !follow.paused)
        video.published(4,bytes:220,at:2)
        lease.record(4,at:2)
        let duplicate = lease.confirm(1,at:2.2)
        #expect(!duplicate)
        #expect(lease.expired(3))
        let afterExpiry = lease.confirm(4,at:3.01)
        #expect(!afterExpiry)
        video.leavePreview()
        let live = video.plan(at:2.25)
        #expect(!live.opening && !live.promptDelta)
    }

    @Test func healthyPathCanUpgradeDirectlyAndNormalSessionsDoNotRequestDeltas() {
        var video = RemoteVideo(compactStart:true)
        let start = video.plan(at:0)
        let accepted = video.admit(start,bytes:1400,keyframe:true,at:0)
        #expect(accepted)
        video.published(1,bytes:1400,at:0)
        video.feedback(1,at:0.10)
        let upgraded = video.plan(at:0.2)
        #expect(upgraded.tier == .light && !upgraded.opening && !upgraded.promptDelta)
        var normal = RemoteVideo()
        let regular = normal.plan(at:0)
        #expect(!regular.opening && !regular.promptDelta)
    }
}
