import CallCore
import HostPolicy
import Testing

@Suite struct RemoteVideoTests {
    @Test func boundedStartupAndBackpressure() {
        var video = RemoteVideo()
        #expect(video.plan(at:0).tier == .light)
        video.published(1,bytes:15_000,at:0.1)
        #expect(video.plan(at:0.2).paused)
        #expect(video.plan(at:0.99).tier == .minimum)
        #expect(!video.plan(at:1.04).paused)
        video.published(2,bytes:2300,at:1.05)
        #expect(video.plan(at:1.2).paused)
        video.feedback(2,at:1.21)
        #expect(!video.plan(at:1.22).paused)
    }
    @Test func fastPathRampsSlowlyAndBacksOffOnDelayedFrames() {
        var video = RemoteVideo()
        for i in 1...44 {
            let time = Double(i)*0.20
            video.published(UInt64(i),bytes:min(i*800,8000),at:time)
            video.feedback(UInt64(i),at:time+0.07)
            if i < 10 { #expect(video.tier == .light) }
        }
        #expect(video.tier == .full)
        video.published(45,bytes:9200,at:9)
        video.feedback(45,at:9.75)
        #expect(video.tier == .clear)
        video.published(46,bytes:6200,at:10)
        video.feedback(46,at:11.2)
        #expect(video.tier == .minimum)
        for i in 47...95 {
            let now = Double(i-47)*0.52+12
            video.published(UInt64(i),bytes:200,at:now)
            video.feedback(UInt64(i),at:now+0.05)
            if now < 31 { #expect(video.tier == .minimum) }
        }
        #expect(video.tier.rawValue > RemoteVideo.Tier.minimum.rawValue)
    }
    @Test func denseFirstKeyframeMustFitAndDeltasRequireAcceptedKeyframe() {
        var video = RemoteVideo()
        let first = video.plan(at:0)
        let giant = video.admit(first,bytes:28_574,keyframe:true,at:0.01)
        #expect(!giant)
        let retry = video.plan(at:0.05)
        #expect(retry.minimumQP > first.minimumQP && retry.generation != first.generation)
        let old = video.admit(first,bytes:300,keyframe:true,at:0.06)
        let missingReference = video.admit(retry,bytes:300,keyframe:false,at:0.08)
        #expect(!old && !missingReference)
        let key = video.admit(retry,bytes:6500,keyframe:true,at:0.1)
        let delta = video.admit(retry,bytes:400,keyframe:false,at:0.3)
        #expect(key && delta)
    }

    @Test func unsupportedRateLimitsCannotFillSendQueue() {
        var video = RemoteVideo()
        for i in 0..<8 {
            let at = Double(i)*0.1
            let source = video.plan(at:at)
            let accepted = video.admit(source,bytes:55_000,keyframe:true,at:at)
            #expect(!accepted)
        }
        let plan = video.plan(at:0.85)
        #expect(plan.tier == .minimum && plan.tiny)
        let accept = video.admit(plan,bytes:2400,keyframe:true,at:0.9)
        #expect(accept)
    }

    @Test func fastAcksOfShortDeltasDoNotJustifyLargeKeyframes() {
        var video = RemoteVideo()
        for i in 1...50 {
            let now=Double(i)*0.3
            video.published(UInt64(i),bytes:250,at:now)
            video.feedback(UInt64(i),at:now+0.03)
        }
        #expect(video.tier == .light)
        let current = video.plan(at:16)
        let reject = video.admit(current,bytes:9600,keyframe:true,at:16)
        #expect(!reject)
    }

    @Test func reducedResolutionHasEvenDimensionsWithinBounds() {
        for tier in RemoteVideo.Tier.allCases {
            for (w,h) in [(1728,1117),(1152,2048),(640,480)] {
                let (x,y) = tier.dimensions(width:w,height:h)
                #expect(max(x,y) <= tier.longestSide && x <= w && y <= h)
                #expect(x % 2 == 0 && y % 2 == 0)
                #expect(abs(Double(x)/Double(y)-Double(w)/Double(h)) < 0.02)
            }
        }
    }
    @Test func newTransmissionsCannotRenewTheThreeSecondLease() {
        var video = RemoteVideo()
        var lease = DisplayLease(now:0)
        lease.record(1,at:1)
        let initial = lease.confirm(1,at:1.12)
        #expect(initial)
        for i in 2...30 {
            let now = 1+Double(i)/10
            if !video.plan(at:now).paused {
                video.published(UInt64(i),bytes:2_000,at:now)
                lease.record(UInt64(i),at:now)
            }
        }
        #expect(lease.fresh(3.99))
        #expect(lease.expired(4))
        let late = lease.confirm(30,at:4.01)
        #expect(!late)
        #expect(!lease.fresh(4.01))
    }
}
