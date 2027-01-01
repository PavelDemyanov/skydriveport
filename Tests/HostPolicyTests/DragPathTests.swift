import Foundation
import CallCore
import HostPolicy
import Testing

@Suite struct DragPathTests {
    private let screen = CGRect(x:-1600,y:-90,width:1600,height:1000)
    private let begin = CGPoint(x:-900,y:450)
    private func sample(_ phase:MouseDrag.Phase, n:UInt64=7, id:UInt64=7, x:Double=0.1, y:Double=0.1,
                        target:ScreenPoint?=nil, after:UInt64=0,display:UInt32=41,live:Bool=false,
                        frame:UInt64=6,box:CGRect=TrackpadCommand.unit) -> MouseDrag {
        MouseDrag(number:n,gesture:id,display:display,frame:frame,live:live,
                  phase:phase,travel:CGPoint(x:x,y:y),origin:target,viewport:box,afterMotion:after)
    }
    @Test func oneDownMultipleDragsAndOneUp() throws {
        var path = try #require(DragPath(sample(.begin),at:begin,on:screen,now:1))
        #expect(path.opening.first == .down(begin))
        #expect(path.opening.last == .drag(CGPoint(x:-740,y:610)))
        #expect(path.advance(sample(.update,n:8),at:1.55) == [])
        #expect(path.advance(sample(.update,n:9,x:0.2,y:0.2),at:2.1) == [.drag(CGPoint(x:-580,y:770))])
        #expect(path.advance(sample(.finish,n:10,x:0.25,y:0.125),at:2.4) ==
                [.drag(CGPoint(x:-500,y:650)),.up(CGPoint(x:-500,y:650))])
        #expect(path.advance(sample(.finish,n:11),at:2.5) == nil)
        #expect(path.cancel().isEmpty)
        #expect(!path.pressed)
    }

    @Test func returnBeforeReleaseWhenInterrupted() throws {
        var path = try #require(DragPath(sample(.begin),at:begin,on:screen,now:1))
        #expect(!path.expired(at:2))
        #expect(path.expired(at:2.16))
        #expect(path.advance(sample(.finish,n:8),at:2.16) == nil)
        #expect(path.cancel() == [.drag(begin),.up(begin)])
        #expect(path.cancel() == [])
        #expect(path.advance(sample(.update,n:9),at:2.18) == nil)
    }

    @Test func anotherGestureOrDisplayCannotCompleteOrRenew() throws {
        var path = try #require(DragPath(sample(.begin),at:begin,on:screen,now:1))
        for bad in [sample(.update,n:9,id:8),sample(.finish,n:10,id:1),sample(.update,n:10,display:42),
                    sample(.finish,n:10,live:true),sample(.update,n:11,target:ScreenPoint(location:begin,in:screen)),
                    sample(.begin),sample(.cancel,n:12,x:0,y:0)] {
            #expect(path.advance(bad,at:1.85) == nil)
        }
        #expect(path.expired(at:2.2))
        #expect(path.cancel().last == .up(begin))
    }

    @Test func directSourceAtZoomOnSecondaryDisplay() throws {
        let start = try #require(ScreenPoint(location:begin,in:screen))
        let viewport = CGRect(x:0.30,y:0.50,width:0.30,height:0.35)
        let request = sample(.begin,target:start,box:viewport)
        let cursor = CursorPath()
        #expect(cursor.dragStart(request,current:.zero,on:screen,now:0) == begin)
        var path = try #require(DragPath(request,at:begin,on:screen,now:0))
        #expect(path.opening.first == .position(begin))
        #expect(path.opening.dropFirst().first == .down(begin))
        #expect(path.advance(sample(.update,n:8,x:2,y:-1),at:0.1) == [.drag(CGPoint(x:-1,y:-90))])
        #expect(path.advance(sample(.finish,n:9,x:0,y:0),at:0.2) == [.drag(begin),.up(begin)])
    }

    @Test func trackpadChecksCurrentCursorAndMotionSequence() throws {
        var cursor = CursorPath()
        let box = CGRect(x:0.3,y:0.3,width:0.5,height:0.5)
        let request = sample(.begin,after:5,box:box)
        #expect(cursor.dragStart(sample(.begin,box:box),current:.zero,on:screen,now:1) == nil)
        #expect(cursor.dragStart(request,current:begin,on:screen,now:1) == nil)
        let move = TrackpadCommand(number:5,display:41,frame:6,live:false,action:.move(dx:0.1,dy:0))
        _ = cursor.apply(move,current:begin,on:screen,now:1,doubleTime:0.45) { _,_ in true }
        #expect(cursor.dragStart(request,current:begin,on:screen,now:1.02) == CGPoint(x:-740,y:450))
        #expect(cursor.dragStart(request,current:.zero,on:screen,now:1.4) == nil)
    }

    @Test func dragRequiresPresentedCurrentFramesAndDoesNotProlongSession() {
        var lease = DisplayLease(now:0)
        lease.record(6,at:0.1)
        #expect(lease.acceptDrag(sample(.begin),display:41,live:false,at:0.2) == false)
        #expect(lease.confirm(6,at:0.21) == true)
        #expect(lease.acceptDrag(sample(.begin),display:40,live:false,at:0.3) == false)
        #expect(lease.acceptDrag(sample(.begin),display:41,live:true,at:0.3) == false)
        #expect(lease.acceptDrag(sample(.begin),display:41,live:false,at:0.3) == true)
        #expect(lease.acceptDrag(sample(.begin),display:41,live:false,at:0.35) == false)
        #expect(lease.acceptDrag(sample(.update,n:8),display:41,live:false,at:0.35) == true)
        #expect(lease.acceptDrag(sample(.update,n:9),display:41,live:false,at:2.2) == false)
        #expect(lease.expired(3.2) == true)
    }
}
