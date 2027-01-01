import CallCore
import Foundation
import Testing

@Suite struct MouseDragTests {
    private let start = ScreenPoint(location:CGPoint(x:0.25,y:0.625),in:TrackpadCommand.unit)!
    private let travel = CGPoint(x:-0.125,y:0.5)
    private let viewport = CGRect(x:0.125,y:0.125,width:0.625,height:0.75)

    @Test func fixedSizeRoundTripOnSlices() {
        for cmd in [
            MouseDrag(number:6,gesture:6,display:33,frame:7,live:false,phase:.begin,travel:travel,viewport:viewport,afterMotion:4),
            MouseDrag(number:6,gesture:6,display:33,frame:7,live:false,phase:.begin,travel:travel,origin:start,viewport:viewport),
            MouseDrag(number:7,gesture:6,display:33,frame:8,live:false,phase:.update,travel:travel),
            MouseDrag(number:8,gesture:6,display:33,frame:8,live:false,phase:.finish,travel:travel),
            MouseDrag(number:9,gesture:6,display:33,frame:9,live:true,phase:.cancel,travel:.zero)
        ] {
            let frame = cmd.packet
            #expect(cmd.valid)
            #expect(frame.payload.count == (cmd.phase == .begin ? (cmd.origin == nil ? 62 : 70) : 38))
            if cmd.origin != nil { #expect(MouseDrag(packet:Frame(kind:.mouseDrag,payload:frame.payload.dropLast(8))) == nil) }
            let slice = (Data([9,8,7])+frame.payload).dropFirst(3)
            #expect(MouseDrag(packet:Frame(kind:.mouseDrag,payload:slice)) == cmd)
            #expect(MouseDrag(packet:Frame(kind:.trackpad,payload:slice)) == nil)
            #expect(MouseDrag(packet:Frame(kind:.mouseDrag,payload:slice.dropLast())) == nil)
            #expect(MouseDrag(packet:Frame(kind:.mouseDrag,payload:slice+Data([0]))) == nil)
        }
    }

    @Test func noRetargetingOrNonfiniteTravel() {
        func cmd(_ phase:MouseDrag.Phase, n:UInt64=6, travel:CGPoint=CGPoint(x:0.1,y:0),
                 origin:ScreenPoint?=nil, box:CGRect=TrackpadCommand.unit,after:UInt64=0) -> MouseDrag {
            MouseDrag(number:n,gesture:6,display:1,frame:3,live:true,phase:phase,travel:travel,origin:origin,viewport:box,afterMotion:after)
        }
        for item in [cmd(.begin,n:7),cmd(.begin,travel:.zero),cmd(.finish),
                     cmd(.update,n:7,origin:start),cmd(.update,n:7,after:4),cmd(.cancel,n:9),
                     cmd(.begin,origin:start,after:2),cmd(.begin,after:6),
                     cmd(.begin,origin:start,box:CGRect(x:0,y:0,width:0.1,height:0.5)),
                     cmd(.begin,box:CGRect(x:0,y:0,width:1.2,height:0.9)),
                     cmd(.begin,travel:CGPoint(x:CGFloat.nan,y:0)),cmd(.update,n:8,travel:CGPoint(x:0,y:17))] {
            #expect(!item.valid)
            #expect(MouseDrag(packet:item.packet) == nil)
        }
        for (index,tag) in [(28,2),(29,10)] {
            var bytes=cmd(.begin).packet.payload
            bytes[index] = UInt8(tag)
            #expect(MouseDrag(packet:Frame(kind:.mouseDrag,payload:bytes)) == nil)
        }
    }

    @Test func oldMacDoesNotOfferDrag() throws {
        let data = Data(#"{"screens":[],"selected":4,"open":true,"limit":60,"trackpad":true}"#.utf8)
        let old = try JSONDecoder().decode(Desktop.self,from:data)
        #expect(old.mouseDrag == nil)
    }
    @Test func dragEdgeWaitsForIntentAndReleasesImmediately() {
        let area = CGSize(width:320,height:400), image = CGSize(width:960,height:600)
        let start = CGPoint(x:160,y:200)
        var edge = DragEdge()
        // Moving past the edge without a dwell must not accelerate the drag.
        #expect(edge.update(from:CGPoint(x:310,y:200),to:CGPoint(x:315,y:200),in:area,at:0.1) == false)
        #expect(edge.update(from:start,to:CGPoint(x:316,y:200),in:area,at:0.2) == true)
        #expect(edge.step(at:0.43,viewport:area,canvas:image) == .zero)
        let early = edge.step(at:0.51,viewport:area,canvas:image)
        #expect(early.x > 0 && early.y == 0)
        let late = edge.step(at:1.6,viewport:area,canvas:image)
        #expect(late.x > early.x && late.x < 11 && late.y == 0)
        #expect(edge.update(from:start,to:CGPoint(x:274,y:200),in:area,at:1.61) == false)
        #expect(edge.step(at:1.8,viewport:area,canvas:image) == .zero)
        #expect(edge.update(from:start,to:CGPoint(x:5,y:2),in:area,at:2) == true)
        #expect(edge.step(at:2.23,viewport:area,canvas:image) == .zero)
        let diagonal = edge.step(at:2.9,viewport:area,canvas:image)
        #expect(diagonal.x < 0 && diagonal.y < 0)
        #expect(edge.update(from:start,to:CGPoint(x:-80,y:3),in:area,at:3) == false)
        #expect(edge.step(at:3.1,viewport:area,canvas:image) == .zero)
    }

    @Test func dragEdgeStopsEvenWithNoFurtherTouchSamples() {
        let area = CGSize(width:320,height:400), image = CGSize(width:960,height:600)
        var edge = DragEdge()
        edge.update(from:CGPoint(x:160,y:30),to:CGPoint(x:320,y:400),in:area,at:0)
        var total = CGPoint.zero
        for i in 1...600 {
            let step = edge.step(at:Double(i)/30,viewport:area,canvas:image)
            total.x += step.x
            total.y += step.y
        }
        #expect(abs(total.x-image.width) < 0.1)
        #expect(abs(total.y-image.height) < 0.1)
        #expect(edge.step(at:21,viewport:area,canvas:image) == .zero)
    }
}
