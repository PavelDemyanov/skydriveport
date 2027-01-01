import Foundation
import CoreVideo
import Testing
import CallCore
@testable import HostPolicy

@Suite struct FocusTests {
    private let r = FocusRegion(grid:DetailGrid(width:308,height:222)!,x:6,y:22,width:82,height:66)!
    private func sample(_ salt: Int = 0) -> Data {
        var bytes = Data()
        for i in 0..<r.bytes {
            let code = (i / 9 + i / 31 + salt * 7) % 211
            bytes.append(UInt8(16 + code))
        }
        return bytes
    }
    private func roundTrip(_ f: FocusFragment, _ id: UInt64) throws -> FocusFragment {
        var video = VideoPacket(isKeyframe:false,presentationMicros:id,parameterSets:[],avccData:Data([99,1,2]))
        video.focus = f
        let outer = video.frame
        #expect(outer.kind == .focusVideo)
        #expect(outer.payload.count == 13 + f.cost)
        let slice = (Data([1])+outer.payload).dropFirst()
        let parsed = try VideoPacket(frame:Frame(kind:.focusVideo,payload:slice))
        #expect(parsed == video)
        return try #require(parsed.focus)
    }

    @Test func noPartialImageEvenAfterSkippedBaseOrAbandonedAssembly() throws {
        let source = FocusSource()
        var tx = FocusDelivery(), rx = FocusReceiver()
        let first = sample(), next = sample(3)
        #expect(source.prepare(first,at:r,display:1) == nil)
        let a = try #require(source.prepare(first,at:r,display:1))
        let optional_head = tx.packet(a,serial:1,budget:128)
        let head = try #require(optional_head)
        #expect(!head.present && head.offset == 0)
        #expect(rx.receive(try roundTrip(head,1),serial:1) == nil)
        #expect(source.prepare(next,at:r,display:1) == nil)
        #expect(tx.packet(nil,serial:2,budget:256) == nil)
        #expect(rx.receive(nil,serial:2) == nil)
        let b = try #require(source.prepare(next,at:r,display:1))
        var complete = false
        for id:UInt64 in 3...1000 {
            let optional_f = tx.packet(b,serial:id,budget:400)
            let f = try #require(optional_f)
            #expect(f.reference == 3 && f.cost <= 400)
            let layer = rx.receive(try roundTrip(f,id),serial:id)
            if !f.present { #expect(layer == nil); continue }
            #expect(layer?.pixels == next)
            #expect(!tx.incomplete)
            #expect(rx.receive(f,serial:id) == nil)
            #expect(rx.receive(nil,serial:id+1) == nil)
            let optional_same = tx.packet(b,serial:id+2,budget:40)
            let same = try #require(optional_same)
            #expect(same.bytes.isEmpty && same.present && same.cost == FocusFragment.header)
            #expect(rx.receive(same,serial:id+2)?.pixels == next)
            complete = true
            break
        }
        #expect(complete)
    }

    @Test func missingPrefixNeverRendersAndNewReferenceDoesNotReuseIt() throws {
        let source = FocusSource()
        var tx = FocusDelivery(), rx = FocusReceiver()
        let pixels = sample()
        _ = source.prepare(pixels,at:r,display:1)
        let a = try #require(source.prepare(pixels,at:r,display:1))
        _ = tx.packet(a,serial:1,budget:100)
        for id:UInt64 in 2...20 {
            let f = tx.packet(a,serial:id,budget:8192)
            #expect(rx.receive(f,serial:id) == nil)
        }
        #expect(source.prepare(pixels,at:r,display:2) == nil)
        let b = try #require(source.prepare(pixels,at:r,display:2))
        let optional_f = tx.packet(b,serial:21,budget:8192)
        let f = try #require(optional_f)
        #expect(f.reference == 21 && f.offset == 0)
        #expect(rx.receive(f,serial:21)?.pixels == pixels)
    }

    @Test func cursorAppearingDuringTransferAndReversingLeavesNoGhosts() throws {
        let source = FocusSource()
        var tx = FocusDelivery(), rx = FocusReceiver()
        let a = sample()
        _ = source.prepare(a,at:r,display:1)
        let start = try #require(source.prepare(a,at:r,display:1))
        #expect(rx.receive(tx.packet(start,serial:1,budget:80),serial:1) == nil)
        var b = a
        for i in [0,1,92,177,1778,r.width*r.height+4,r.bytes-1] { b[i] ^= 57 }
        let moved = try #require(source.prepare(b,at:r,display:1))
        let optional_end = tx.packet(moved,serial:2,budget:8192)
        let end = try #require(optional_end)
        #expect(end.isReference && !end.present)
        #expect(rx.receive(end,serial:2) == nil)
        let optional_visible = tx.packet(moved,serial:3,budget:8192)
        let visible = try #require(optional_visible)
        #expect(!visible.isReference && visible.present && visible.cost < 512)
        #expect(rx.receive(try roundTrip(visible,3),serial:3)?.pixels == b)
        let optional_prior = tx.packet(moved,serial:4,budget:40)
        let prior = try #require(optional_prior)
        #expect(rx.receive(prior,serial:4)?.pixels == b)
        let back = try #require(source.prepare(a,at:r,display:1))
        #expect(rx.receive(tx.packet(back,serial:5,budget:40),serial:5)?.pixels == a)
        var c = a
        c[650] ^= 156
        let third = try #require(source.prepare(c,at:r,display:1))
        #expect(rx.receive(tx.packet(third,serial:6,budget:40),serial:6) == nil)
        let new = try #require(source.prepare(b,at:r,display:1))
        #expect(rx.receive(tx.packet(new,serial:7,budget:512),serial:7)?.pixels == b)
    }

    @Test func alignedCoverageAtZoomCornersAndDifferentOrientations() throws {
        for (w,h) in [(1536,994),(1000,2160),(1920,1080),(302,218)] {
            let g = try #require(DetailGrid(width:w,height:h))
            for scale in [1.0,1.6,2.2,6.0] {
                for edge in [0.0,0.5,1.0] {
                    let pos = edge*(1-1/scale)
                    let v = CGRect(x:pos,y:pos,width:1/scale,height:1/scale)
                    let window = try #require(DetailWindow(display:1,visible:v))
                    let crop = try #require(FocusRegion(grid:g,window:window))
                    #expect(crop.covers(v) && crop.covers(window.rect))
                    #expect(crop.width%2 == 0 && crop.height%2 == 0 && crop.bytes <= g.width*g.height*3/2)
                    if scale > 1 { #expect(!crop.covers(CGRect(x:0,y:0,width:1,height:1))) }
                }
            }
        }
        #expect(FocusRegion(grid:r.grid,x:Int.max,y:0,width:2,height:2) == nil)
        #expect(FocusRegion(grid:r.grid,x:1,y:0,width:4,height:4) == nil)
        #expect(!r.covers(.null))
    }

    @Test func malformedAndOversizedFragmentsFailClosed() throws {
        let pixels = sample()
        let body = try #require(FocusPixels.reference(pixels,region:r))
        let good = try #require(FocusFragment(region:r,reference:1,revision:1,offset:0,total:body.count,bytes:body,present:true))
        #expect(FocusFragment(region:r,reference:1,revision:1,offset:1,total:body.count,bytes:body,present:true) == nil)
        #expect(FocusFragment(region:r,reference:1,revision:1,offset:0,total:Int.max,bytes:body,present:false) == nil)
        #expect(FocusFragment(region:r,reference:4,revision:3,offset:0,total:body.count,bytes:body,present:true) == nil)
        #expect(FocusFragment(region:r,reference:1,revision:1,offset:0,total:body.count+1,bytes:body,present:true) == nil)
        var video = VideoPacket(isKeyframe:false,presentationMicros:1,parameterSets:[],avccData:Data([93]))
        video.focus = good
        let payload = video.frame.payload
        for count in [0,11,38,39,40,payload.count-1] {
            #expect(throws:MessageError.self) { try VideoPacket(frame:Frame(kind:.focusVideo,payload:payload.prefix(count))) }
        }
        for index in [0,2,6,30,34,38] {
            var bad = payload
            bad[index] = 255
            #expect(throws:MessageError.self) { try VideoPacket(frame:Frame(kind:.focusVideo,payload:bad)) }
        }
        let extra = try #require(FocusPixels.pack(pixels+Data([0])))
        let overflow = try #require(FocusFragment(region:r,reference:1,revision:1,offset:0,total:extra.count,bytes:extra,present:true))
        var receiver = FocusReceiver()
        #expect(receiver.receive(overflow,serial:1) == nil)
    }

    @Test func realImageBothPlanesNoMutationOrReusedDecoderSurface() throws {
        func surface(_ w:Int, _ h:Int, value: UInt8) throws -> CVPixelBuffer {
            var image: CVPixelBuffer?
            let format = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
            let attrs = [kCVPixelBufferIOSurfacePropertiesKey:[:] as [String:Any]] as CFDictionary
            #expect(CVPixelBufferCreate(nil,w,h,format,attrs,&image) == kCVReturnSuccess)
            let b = try #require(image)
            CVPixelBufferLockBaseAddress(b,[])
            defer { CVPixelBufferUnlockBaseAddress(b,[]) }
            for plane in 0...1 {
                memset(CVPixelBufferGetBaseAddressOfPlane(b,plane)!,Int32(value)+Int32(plane)*40,
                       CVPixelBufferGetBytesPerRowOfPlane(b,plane)*(h>>plane))
            }
            return b
        }
        func pixel(_ b: CVPixelBuffer, _ plane:Int) -> UInt8 {
            CVPixelBufferLockBaseAddress(b,.readOnly)
            defer { CVPixelBufferUnlockBaseAddress(b,.readOnly) }
            let q = CVPixelBufferGetBaseAddressOfPlane(b,plane)!.assumingMemoryBound(to:UInt8.self)
            return q[(50>>plane)*CVPixelBufferGetBytesPerRowOfPlane(b,plane)+50]
        }
        let source = FocusSource()
        let host = try surface(196,158,value:100), phone = try surface(98,80,value:36)
        let hint = try #require(DetailWindow(display:53,visible:CGRect(x:0.2,y:0.2,width:0.4,height:0.4)))
        _ = source.prepare(host,window:hint,sending:true)
        let f = try #require(source.prepare(host,window:hint,sending:true))
        var tx = FocusDelivery(), rx = FocusReceiver()
        let optional_layer = rx.receive(tx.packet(f,serial:1,budget:8192),serial:1)
        let layer = try #require(optional_layer)
        let output = try #require(DetailPainter().render(phone,focus:layer))
        #expect(pixel(output,0) == 100 && pixel(output,1) == 140)
        #expect(pixel(phone,0) == 36 && pixel(phone,1) == 76)
        #expect(pixel(host,0) == 100 && pixel(host,1) == 140)
    }

    @Test func shortPausesWhileScrollingDoNotStartObsoleteTransfers() throws {
        let source = FocusSource()
        let first = sample()
        _ = source.prepare(first,at:r,display:1,time:1)
        let a = try #require(source.prepare(first,at:r,display:1,time:1.1))
        var bytes = first
        for step in 1...8 {
            let time = 1.0 + 0.25 * Double(step)
            bytes = sample(step)
            #expect(source.prepare(bytes,at:r,display:1,time:time) == nil)
            #expect(source.prepare(bytes,at:r,display:1,time:time+0.22) == nil)
        }
        // A cursor blink while the page settles must not extend the wait.
        bytes[120] ^= 16
        #expect(source.prepare(bytes,at:r,display:1,time:3.26) == nil)
        let b = try #require(source.prepare(bytes,at:r,display:1,time:3.33))
        #expect(a.stamp != b.stamp && b.change != nil)
        var tx = FocusDelivery(), rx = FocusReceiver()
        #expect(rx.receive(tx.packet(b,serial:1,budget:8192),serial:1) == nil)
        #expect(rx.receive(tx.packet(b,serial:2,budget:8192),serial:2)?.pixels == bytes)
    }

    @Test func slowConfirmedLinkAllowsOnlyOneCheapFollowUpThenRequestsRecovery() {
        var video = RemoteVideo(compactStart:true)
        video.setMeteredPreview(true)
        video.setFocusPreview(true)
        let opening = video.plan(at:0)
        #expect(video.admit(opening,bytes:1300,keyframe:true,at:0) == true)
        video.published(1,bytes:1300,at:0)
        video.feedback(1,at:1.55)
        #expect(video.plan(at:1.6).conserveFrames)
        #expect(video.detailBudget(base:1221,at:1.61) == FocusFragment.header)
        video.published(2,bytes:1260,at:1.65)
        #expect(video.plan(at:1.85).paused)
        let follow = video.plan(at:2.1)
        #expect(!follow.paused && follow.promptDelta && !follow.recoveryKey)
        #expect(video.detailBudget(base:300,at:2.1) == FocusFragment.header)
        video.published(3,bytes:339,at:2.1)
        #expect(video.plan(at:2.8).paused)
        let recovery = video.plan(at:3.55)
        #expect(!recovery.paused && recovery.recoveryKey)
        video.leavePreview()
        #expect(!video.plan(at:3.6).conserveFrames)
    }

    @Test func longRoundTripNeedsARealPayloadBeforeGrowingItsBudget() {
        var video = RemoteVideo(compactStart:true)
        video.setFocusPreview(true)
        video.setMeteredPreview(true)
        video.published(1,bytes:1310,at:0)
        video.feedback(1,at:0.91)
        video.published(2,bytes:203,at:1.0)
        video.feedback(2,at:1.47)
        #expect(video.plan(at:1.48).conserveFrames)
        let before = video.detailBudget(base:195,at:1.48)
        video.published(3,bytes:720,at:1.5)
        video.feedback(3,at:2.13)
        let after = video.detailBudget(base:195,at:2.14)
        #expect(after > before && after <= 900)
        #expect(!video.plan(at:2.14).conserveFrames && video.tier == .minimum)
        video.published(4,bytes:860,at:2.2)
        video.feedback(4,at:3.4)
        #expect(video.plan(at:3.41).conserveFrames)
        #expect(video.detailBudget(base:195,at:3.41) <= before)
    }

    @Test func ordinaryJitterDoesNotCollapseNegotiatedDesktop() {
        var v = RemoteVideo(compactStart:true)
        v.setMeteredPreview(true)
        v.setFocusPreview(true)
        v.published(1,bytes:1350,at:0)
        v.feedback(1,at:0.12)
        for id:UInt64 in 2...10 {
            let time = Double(id)*0.3
            v.published(id,bytes:250,at:time)
            v.feedback(id,at:time + (id == 2 ? 0.1 : 0.19))
        }
        #expect(v.tier == .light && v.plan(at:3.3).focusPreview)
        v.restartPreview(at:3.3)
        #expect(v.plan(at:3.31).opening && v.plan(at:3.31).focusPreview)
        v.leavePreview()
        #expect(!v.plan(at:3.32).focusPreview)
    }
}
