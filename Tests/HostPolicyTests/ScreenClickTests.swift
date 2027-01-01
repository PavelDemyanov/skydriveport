import CallCore
import HostPolicy
import Foundation
import Testing

@Suite struct ScreenClickTests {
    private func anchor(_ n: UInt64 = 1, frame: UInt64 = 30, live: Bool = true) -> ScreenClick {
        let p = ScreenPoint(location:CGPoint(x:200,y:100), in:CGRect(x:0,y:0,width:400,height:200))!
        return ScreenClick(number:n,display:51,frame:frame,live:live,point:p)
    }

    @Test func topLeftAndRetinaCoordinates() {
        let point = ScreenPoint(location:CGPoint(x:660, y:160), in:CGRect(x:10,y:60,width:1300,height:1000))
        #expect(point?.location(in:CGRect(x:0,y:0,width:1728,height:1117)) == CGPoint(x:864,y:111))
        #expect(point?.location(in:CGRect(x:-1920,y:-200,width:1920,height:1080)) == CGPoint(x:-960,y:-92))
        let edge = ScreenPoint(location:CGPoint(x:1299.99,y:999.99), in:CGRect(x:0,y:0,width:1300,height:1000))
        #expect(edge?.location(in:CGRect(x:-1024,y:0,width:1024,height:768)) == CGPoint(x:-1,y:767))
    }

    @Test func letterboxAndNonFiniteRejected() {
        let image=CGRect(x:10,y:40,width:300,height:210)
        for pt in [CGPoint(x:9,y:100),CGPoint(x:11,y:39),CGPoint(x:310,y:43),
                   CGPoint(x:11,y:250),CGPoint(x:CGFloat.nan,y:114),CGPoint(x:112,y:CGFloat.infinity)] {
            #expect(ScreenPoint(location:pt, in:image) == nil)
        }
        #expect(ScreenPoint(location:.zero,in:.zero) == nil)
        #expect(ScreenPoint(location:.zero,in:.infinite) == nil)
        #expect(anchor().point.location(in:.null) == nil)
    }

    @Test func decodedDataIsRecheckedByReceiver() throws {
        let malformed = try JSONDecoder().decode(ScreenPoint.self, from:Data(#"{"x":1.04,"y":0.9}"#.utf8))
        #expect(!malformed.isValid)
        #expect(malformed.location(in:CGRect(x:10,y:10,width:1000,height:1000)) == nil)
        var lease = DisplayLease(now: 0)
        lease.record(30, at:0.2)
        _ = lease.confirm(30, at:0.3)
        let unsafe = ScreenClick(number:1,display:51,frame:30,live:true,point:malformed)
        #expect(lease.acceptClick(unsafe,display:51,live:true,at:0.4) == false)
    }

    @Test func requiresRealFrameRightScreenAndCallStage() {
        var lease = DisplayLease(now:0)
        lease.record(30, at:0.2)
        #expect(lease.acceptClick(anchor(),display:51,live:true,at:0.25) == false)
        _ = lease.confirm(30,at:0.3)
        #expect(lease.acceptClick(anchor(),display:52,live:true,at:0.4) == false)
        #expect(lease.acceptClick(anchor(),display:51,live:false,at:0.4) == false)
        #expect(lease.acceptClick(anchor(frame:99),display:51,live:true,at:0.4) == false)
        #expect(lease.acceptClick(anchor(),display:51,live:true,at:0.5) == true)
        #expect(lease.acceptClick(anchor(),display:51,live:true,at:0.9) == false)
        #expect(lease.acceptClick(anchor(2),display:51,live:true,at:1.0) == true)
    }

    @Test func zoomDelayToleratedButOldPictureOrReorderedClickIgnored() {
        var lease = DisplayLease(now:0)
        lease.record(30,at:0.1)
        _ = lease.confirm(30,at:0.15)
        lease.record(33,at:0.4)
        _ = lease.confirm(33,at:0.41)
        #expect(lease.acceptClick(anchor(7),display:51,live:true,at:0.43) == true)
        #expect(lease.acceptClick(anchor(8),display:51,live:true,at:0.46) == false)
        #expect(lease.acceptClick(anchor(6),display:51,live:true,at:0.77) == false)
        #expect(lease.acceptClick(anchor(9),display:51,live:true,at:2.15) == false)
        #expect(lease.fresh(2.15))
        #expect(lease.expired(3.41))
    }

    @Test func inputDoesNotKeepAnInterruptedCallAlive() {
        var lease = DisplayLease(now:0)
        lease.record(30,at:0.34)
        _ = lease.confirm(30,at:0.35)
        for i in 1...10 {
            let now=0.35+Double(i)*0.30
            lease.record(UInt64(30+i),at:now-0.01)
            _ = lease.acceptClick(anchor(UInt64(i),frame:UInt64(30+i)),display:51,live:true,at:now)
        }
        #expect(lease.expired(3.35))
        #expect(lease.acceptClick(anchor(11,frame:40),display:51,live:true,at:3.6) == false)
    }

    @Test func clicksAndReceiptsRoundTrip() throws {
        let request = try Frame(.screenClick,anchor())
        let reply = try Frame(.clickResult,ClickResult(1,.sent))
        #expect(try Frame.parse(request.serialized()).read(ScreenClick.self) == anchor())
        #expect(try Frame.parse(reply.serialized()).read(ClickResult.self) == ClickResult(1,.sent))
        #expect(request.viewedID == nil && reply.viewedID == nil)
    }
}
