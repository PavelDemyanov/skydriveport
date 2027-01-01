import CallCore
import Foundation
import HostPolicy
import Testing

@Suite struct DetailTests {
    private let g = DetailGrid(width:288,height:144)!
    private let full = DetailWindow(display:1,visible:CGRect(x:0,y:0,width:1,height:1))!
    private let middle = DetailWindow(display:1,visible:CGRect(x:0.36,y:0.36,width:0.28,height:0.28))!

    private func image(_ grid:DetailGrid, textured:Bool = false) -> Data {
        // Non-random text-like strokes on flat backgrounds, no real content.
        var raw = Data(repeating:32,count:grid.width*grid.height)
        for y in 0..<grid.height where y%18 < 11 {
            for x in 0..<grid.width where x%12 < 3 {
                let v = (y*113 ^ x*47 ^ (y+x)*13)%4
                raw[y*grid.width+x] = textured ? UInt8(32+v*60) : 222
            }
        }
        return raw
    }
    private func fill(_ tile:Int, _ value:UInt8, in data: inout Data) {
        let t = g.tile(tile)
        for y in t.y..<t.y+t.h {
            for x in t.x..<t.x+t.w { data[y*g.width+x] = value }
        }
    }

    @Test func onlyStableVisibleTextIsAddedAndPanReusesVerifiedPixels() throws {
        let source = DetailSource(), input = image(g)
        var send = DetailDelivery(), rx = DetailReceiver()
        let first = source.prepare(luma:input,grid:g,window:middle)
        #expect(send.packet(first,serial:1,budget:8192) == nil)
        #expect(send.incomplete)
        let second = source.prepare(luma:input,grid:g,window:middle)
        let firstTextResult = send.packet(second,serial:2,budget:8192)
        let firstText = try #require(firstTextResult)
        #expect(firstText.previous == 0 && firstText.added.map(\.index) == [4])
        #expect(!send.incomplete)
        #expect(rx.receive(firstText,serial:2)?.tileCount == 1)
        let next = source.prepare(luma:input,grid:g,window:full)
        let allResult = send.packet(next,serial:3,budget:8192)
        let all = try #require(allResult)
        #expect(all.previous == 2 && all.retains(4) && all.added.count == 8)
        #expect(rx.receive(all,serial:3)?.tileCount == 9)
        let still = source.prepare(luma:input,grid:g,window:full)
        let maskResult = send.packet(still,serial:4,budget:ScreenDetail.overhead(g))
        let mask = try #require(maskResult)
        #expect(mask.cost == ScreenDetail.overhead(g) && mask.added.isEmpty)
        #expect(rx.receive(mask,serial:4)?.tileCount == 9)
    }

    @Test func onePixelChangeEvenOutsideWindowErasesCachedTextImmediately() throws {
        let source = DetailSource()
        var raw = image(g), send = DetailDelivery(), rx = DetailReceiver()
        _ = source.prepare(luma:raw,grid:g,window:full)
        let first = source.prepare(luma:raw,grid:g,window:full)
        let sent = send.packet(first,serial:1,budget:8192)
        #expect(rx.receive(sent,serial:1)?.tileCount == 9)
        raw[0] &+= 1
        let actual = source.prepare(luma:raw,grid:g,window:middle)
        let nextResult = send.packet(actual,serial:2,budget:8192)
        let next = try #require(nextResult)
        #expect(!next.retains(0) && next.added.isEmpty)
        let layerResult = rx.receive(next,serial:2)
        let layer = try #require(layerResult)
        #expect(layer.tileCount == 8 && layer.tiles[0] == nil)
        // The rejected intermediate encode must not authorize stale reuse.
        raw[0] &-= 1
        _ = source.prepare(luma:raw,grid:g,window:full)
        var replaced = raw
        fill(4,111,in:&replaced)
        _ = source.prepare(luma:replaced,grid:g,window:full)
        let current = source.prepare(luma:raw,grid:g,window:full)
        let acceptedResult = send.packet(current,serial:3,budget:8192)
        let accepted = try #require(acceptedResult)
        #expect(!accepted.retains(4) && !accepted.added.contains { $0.index == 4 })
        #expect(rx.receive(accepted,serial:3)?.tiles[4] == nil)
    }

    @Test func noGhostAfterScrollDisplayChangeOrInsufficientBudget() throws {
        let source = DetailSource()
        var raw = image(g), send = DetailDelivery()
        _ = source.prepare(luma:raw,grid:g,window:full)
        let sample = source.prepare(luma:raw,grid:g,window:full)
        let beforeResult = send.packet(sample,serial:1,budget:8192)
        let before = try #require(beforeResult)
        #expect(before.added.first?.index == 4)
        let lost = send.packet(sample,serial:2,budget:ScreenDetail.overhead(g)-1)
        #expect(lost == nil)
        let afterResult = send.packet(sample,serial:3,budget:8192)
        let after = try #require(afterResult)
        #expect(after.previous == 0 && after.added.count == 9)
        raw = Data(raw.dropFirst(g.width)) + raw.prefix(g.width)
        #expect(send.packet(source.prepare(luma:raw,grid:g,window:full),serial:4,budget:8192) == nil)
        let other = try #require(DetailWindow(display:2,visible:full.rect))
        let switched = source.prepare(luma:raw,grid:g,window:other)
        #expect(send.packet(switched,serial:5,budget:8192) == nil)
        let refreshed = source.prepare(luma:raw,grid:g,window:other)
        #expect(send.packet(refreshed,serial:6,budget:8192)?.previous == 0)
        source.reset()
        #expect(source.prepare(luma:raw.dropLast(),grid:g,window:full) == nil)
        #expect(send.packet(nil,serial:7,budget:8192) == nil)
    }

    @Test func noBlankPayloadNoEndlessFastRefreshAndNoExcessBudget() throws {
        let source = DetailSource(), blank = Data(repeating:88,count:g.width*g.height)
        var send = DetailDelivery()
        for i in 1...8 {
            let frame = source.prepare(luma:blank,grid:g,window:full)
            #expect(send.packet(frame,serial:UInt64(i),budget:8192) == nil)
        }
        #expect(!send.incomplete)
        let raw = image(g,textured:true)
        for i in 9...16 {
            let frame = source.prepare(luma:raw,grid:g,window:full)
            #expect(send.packet(frame,serial:UInt64(i),budget:ScreenDetail.overhead(g)) == nil)
        }
        #expect(!send.incomplete)
        var rx = DetailReceiver()
        var count = 0
        for i in 17...40 {
            let budget = 390+(i-17)*120
            let frame = source.prepare(luma:raw,grid:g,window:full)
            let detail = send.packet(frame,serial:UInt64(i),budget:budget)
            #expect((detail?.cost ?? 0) <= budget)
            let decoded = rx.receive(detail,serial:UInt64(i))
            #expect((decoded?.tileCount ?? 0) >= count)
            count = decoded?.tileCount ?? 0
        }
        #expect(count == 9 && !send.incomplete)
    }

    @Test func limitedPacketAndTileCountEvenForLargeDesktop() throws {
        let grid = try #require(DetailGrid(width:960,height:480))
        let source = DetailSource(), raw = image(grid)
        var send = DetailDelivery(), rx = DetailReceiver()
        var received = 0
        for n in 1...9 {
            let frame = source.prepare(luma:raw,grid:grid,window:full)
            let packet = send.packet(frame,serial:UInt64(n),budget:Int.max)
            #expect((packet?.cost ?? 0) <= 8192)
            #expect((packet?.added.count ?? 0) <= 20)
            received = rx.receive(packet,serial:UInt64(n))?.tileCount ?? 0
        }
        #expect(received == grid.count && !send.incomplete)
    }

    @Test func compactStartupWaitsForProofAndRecoversWithoutExtendingLease() {
        var video = RemoteVideo(compactStart:true), lease = DisplayLease(now:0)
        let start = video.plan(at:0)
        #expect(start.tier == .minimum)
        let oversized = video.admit(start,bytes:1800,keyframe:true,at:0.01)
        #expect(!oversized)
        let retry = video.plan(at:0.05)
        let accepted = video.admit(retry,bytes:1550,keyframe:true,at:0.06)
        #expect(accepted)
        video.published(1,bytes:1550,at:0.06)
        lease.record(1,at:0.06)
        #expect(video.plan(at:0.90).paused && video.detailBudget(base:90,at:0.90) == 0)
        #expect(video.plan(at:1.75).recoveryKey)
        let realACK = lease.confirm(1,at:1.8)
        #expect(realACK)
        video.feedback(1,at:1.8)
        #expect(video.detailBudget(base:90,at:1.81) > 0)
        video.published(2,bytes:200,at:2.0)
        lease.record(2,at:2.0)
        #expect(video.plan(at:2.95).recoveryKey)
        let duplicate = lease.confirm(1,at:2.99)
        #expect(!duplicate)
        #expect(lease.expired(3.07) && !lease.confirm(2,at:3.08))
        #expect(video.detailBudget(base:120,at:3.50) == 0)
    }

    @Test func constrainedGlyphsAreRefinedAgainOnceRoomReturns() throws {
        let source = DetailSource()
        var raw = Data(repeating:32,count:g.width*g.height)
        let rect = g.tile(4)
        for y in rect.y..<rect.y+rect.h {
            for x in rect.x..<rect.x+rect.w where (x*y+3*x)%29 < 5 {
                raw[y*g.width+x] = UInt8(32+60*(1+((x^y)%3)))
            }
        }
        var delivery = DetailDelivery(), rx = DetailReceiver()
        _ = source.prepare(luma:raw,grid:g,window:middle)
        let frame = source.prepare(luma:raw,grid:g,window:middle)
        let lean = delivery.packet(frame,serial:50,budget:1100)
        let first = try #require(lean?.added.first)
        #expect(first.bytes[0]&3 == 1)
        _ = rx.receive(lean,serial:50)
        let upgraded = delivery.packet(frame,serial:51,budget:5000)
        let polished = try #require(upgraded?.added.first)
        #expect(polished.bytes[0]&3 == 2 && polished.index == first.index)
        #expect(upgraded?.retains(4) == false)
        #expect(rx.receive(upgraded,serial:51)?.tileCount == 1)
        let last = delivery.packet(frame,serial:52,budget:5000)
        #expect(last?.added.isEmpty == true && last?.retains(4) == true)
    }

    @Test func rateFallUsesSeveralRealSamplesAndDoesNotAffectVoicePolicy() {
        var video = RemoteVideo(compactStart:true)
        video.published(1,bytes:1300,at:0)
        video.feedback(1,at:0.1)
        #expect(video.tier == .light)
        video.published(2,bytes:250,at:0.3)
        video.feedback(2,at:0.4)
        video.published(3,bytes:250,at:0.6)
        video.feedback(3,at:0.78)
        #expect(video.tier == .light)
        var voice = video
        voice.leavePreview()
        video.published(4,bytes:250,at:0.9)
        video.feedback(4,at:1.10)
        voice.published(4,bytes:250,at:0.9)
        voice.feedback(4,at:1.10)
        #expect(video.tier == .minimum && voice.tier == .light)
    }

    @Test func compactProfileKeepsSmallWritesSmallButRecoversOnProvenCapacity() {
        var v = RemoteVideo(compactStart:true)
        v.published(1,bytes:1300,at:0)
        v.feedback(1,at:0.1)
        #expect(v.detailBudget(base:250,at:0.11) <= 112)
        v.published(2,bytes:270,at:0.25)
        v.feedback(2,at:0.34)
        for i in 3...17 {
            let at = Double(i)*0.25
            v.published(UInt64(i),bytes:2100,at:at)
            v.feedback(UInt64(i),at:at+0.101)
        }
        #expect(v.tier.rawValue >= RemoteVideo.Tier.normal.rawValue)
        #expect(v.detailBudget(base:500,at:4.40) > 0)
    }

    @Test func delayedKeyframeDoesNotCauseAKeyframeLoopOrDiscardTheRetainedMask() {
        var video = RemoteVideo(compactStart:true)
        video.published(1,bytes:1350,at:0.0)
        video.feedback(1,at:1.28)
        video.published(2,bytes:560,at:1.30)
        let mask = video.detailBudget(base:1220,at:1.80)
        #expect(mask == 112)
        video.published(3,bytes:1220+mask,at:1.80)
        video.feedback(2,at:1.92)
        #expect(video.plan(at:2.70).paused)
        #expect(video.plan(at:3.23).paused)
        var lost = video
        #expect(lost.plan(at:3.70).recoveryKey)
        video.feedback(3,at:3.25)
        #expect(!video.plan(at:3.26).recoveryKey)
    }

    @Test func twoMissingDeltasLeaveTimeForAnIndependentFrame() {
        var video = RemoteVideo(compactStart:true)
        video.published(1,bytes:1310,at:0.00)
        video.feedback(1,at:1.41)
        video.published(2,bytes:480,at:1.50)
        video.feedback(2,at:2.06)
        video.published(3,bytes:530,at:2.10)
        video.published(4,bytes:530,at:2.60)
        #expect(video.plan(at:2.75).paused)
        let probe = video.plan(at:3.10)
        #expect(!probe.paused && probe.recoveryKey)
        video.published(5,bytes:1330,at:3.10)
        #expect(video.plan(at:3.50).paused)
        #expect(video.plan(at:4.15).paused)
    }

    @Test func pendingRefinementsShareOneShortWindowOnDrop() {
        var video = RemoteVideo(compactStart:true)
        video.published(1,bytes:1300,at:0)
        video.feedback(1,at:0.10)
        video.published(2,bytes:250,at:0.25)
        video.feedback(2,at:0.34)
        for id in 3...6 {
            let at = Double(id)*0.25
            video.published(UInt64(id),bytes:2020,at:at)
            video.feedback(UInt64(id),at:at+0.15)
        }
        #expect(video.tier == .light)
        video.published(7,bytes:1300,at:1.75)
        #expect(video.detailBudget(base:220,at:2.00) <= 2350-1300-220)
        video.feedback(7,at:2.02)
        video.published(8,bytes:2319,at:2.25)
        #expect(video.plan(at:2.50).paused)
        #expect(video.detailBudget(base:210,at:2.50) == 0)
        video.feedback(8,at:2.66)
        #expect(!video.plan(at:2.67).paused)
        #expect(video.detailBudget(base:210,at:2.67) > 0)
    }

    @Test func boundedDetailAllowanceRecoversFromLowThroughputWithoutBursts() {
        var v = RemoteVideo(compactStart:true)
        #expect(v.detailBudget(base:120,at:0) == 0)
        v.published(1,bytes:1300,at:0)
        v.feedback(1,at:1.2)
        let first = v.detailBudget(base:160,at:1.21)
        #expect(first > 0 && first <= 520)
        v.published(2,bytes:510,at:1.6)
        v.feedback(2,at:1.825)
        #expect(v.detailBudget(base:160,at:1.84) > first)
        #expect(v.detailBudget(base:0,at:1.84) == 0)
        v.published(3,bytes:4010,at:1.85)
        #expect(v.detailBudget(base:160,at:1.86) <= 30)
        #expect(v.detailBudget(base:200,at:1.87) == 0)
        #expect(v.detailBudget(base:120,at:3.60) == 0)
        var fast = RemoteVideo(compactStart:true)
        fast.published(1,bytes:1300,at:0)
        fast.feedback(1,at:0.09)
        #expect(fast.tier == .light && fast.detailBudget(base:200,at:0.10) <= 8192)
    }
}
