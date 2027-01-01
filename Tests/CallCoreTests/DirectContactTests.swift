import CallCore
import Foundation
import Testing

@Suite struct DirectContactTests {
    private let p = CGPoint(x:83,y:41)

    @Test func tapAndHoldHaveOnlyOneButtonEdge() {
        var short = DirectContact()
        short.begin(p,at:0)
        #expect(short.move(CGPoint(x:89,y:45),at:0.11) == nil)
        #expect(short.end(p,at:0.14) == .primary)
        #expect(short.hold(at:1) == nil)
        var long = DirectContact()
        long.begin(p,at:0)
        #expect(long.hold(at:DirectContact.holdTime-0.01) == nil)
        #expect(long.hold(at:DirectContact.holdTime) == .armed)
        #expect(long.move(CGPoint(x:86,y:41),at:0.73) == nil)
        #expect(long.end(p,at:1.04) == .secondary)
        #expect(long.end(p,at:1.15) == nil)
        // If main-thread work delays the timer, a release still uses the
        // physical duration. It cannot turn a hold into a left click.
        var late = DirectContact()
        late.begin(p,at:5)
        #expect(late.end(p,at:5.72) == .secondary)
        #expect(late.hold(at:5.9) == nil)
    }

    @Test func directDragOwnsReleaseAndSurvivesDelayedTimer() {
        for late in [false,true] {
            var drag = DirectContact()
            drag.begin(p,at:0)
            if !late { #expect(drag.hold(at:0.5) == .armed) }
            #expect(drag.move(CGPoint(x:153,y:41),at:0.73) == .drag(CGPoint(x:70,y:0)))
            #expect(drag.move(CGPoint(x:90,y:80),at:0.81) == .drag(CGPoint(x:7,y:39)))
            #expect(drag.end(p,at:1.0) == .drag(.zero))
            #expect(drag.end(p,at:1.2) == nil)
        }
        var pinch = DirectContact()
        pinch.begin(p,at:0)
        _ = pinch.hold(at:0.58)
        pinch.cancel()
        #expect(pinch.end(p,at:0.9) == nil)
    }

    @Test func cancelledOrMovedTouchCannotClickEvenOnReturn() {
        var drag = DirectContact()
        drag.begin(.zero,at:0)
        #expect(drag.move(CGPoint(x:0,y:8),at:0.04) == nil)
        #expect(drag.move(CGPoint(x:0,y:16),at:0.11) == .pan(CGPoint(x:0,y:8)))
        #expect(drag.hold(at:0.8) == nil)
        #expect(drag.end(.zero,at:1) == .pan(CGPoint(x:0,y:-16)))
        var joined = DirectContact()
        joined.begin(p,at:0)
        joined.cancel()
        #expect(joined.hold(at:0.60) == nil)
        #expect(joined.end(p,at:0.9) == nil)
        var invalid = DirectContact()
        invalid.begin(p,at:1)
        #expect(invalid.move(p,at:0.99) == nil)
        #expect(invalid.end(p,at:1.7) == nil)
        var corrupt = DirectContact()
        corrupt.begin(CGPoint(x:CGFloat.nan,y:0),at:3)
        #expect(corrupt.end(.zero,at:3.1) == nil)
    }

    @Test func doubleTapHasBothTimeAndPositionLimits() {
        #expect(DirectContact.isDouble(from:p,to:p,interval:0.21))
        #expect(!DirectContact.isDouble(from:p,to:p,interval:0.41))
        #expect(!DirectContact.isDouble(from:p,to:p,interval:-0.01))
        #expect(!DirectContact.isDouble(from:p,to:.zero,interval:0.1))
    }

    @Test func secondaryHasSeparateWireKindAndRequiresNewMac() throws {
        var desktop = Desktop(screens:[Monitor(123,"Test")],selected:123,open:false,limit:10,unavailable:nil)
        desktop.tapToClick = true
        let legacy = try JSONDecoder().decode(Desktop.self,from:JSONEncoder().encode(desktop))
        #expect(DirectButton.primary.message(for:legacy) == .screenClick)
        #expect(DirectButton.secondary.message(for:legacy) == nil)
        desktop.directActions = true
        let kind = try #require(DirectButton.secondary.message(for:desktop))
        #expect(kind == .screenRightClick && kind != .screenClick)
        let point = try #require(ScreenPoint(location:p,in:CGRect(x:0,y:0,width:400,height:300)))
        let cmd = ScreenClick(number:11,display:123,frame:91,live:false,point:point)
        let frame = try Frame(kind,cmd)
        let decoded = try frame.read(ScreenClick.self)
        #expect(decoded == cmd)
        desktop.tapToClick = false
        #expect(DirectButton.secondary.message(for:desktop) == nil)
        #expect(DirectButton.primary.message(for:desktop) == nil)
    }

    @Test func positionedWheelNeverConvertsToKeystrokeOrClick() throws {
        let pt = try #require(ScreenPoint(location:p,in:CGRect(x:0,y:0,width:400,height:300)))
        let invalid = try JSONDecoder().decode(ScreenPoint.self,from:Data(#"{"x":1,"y":0.2}"#.utf8))
        func request(_ action:DesktopAction,_ target:ScreenPoint?) -> DesktopInput {
            DesktopInput(number:1,display:123,frame:90,live:false,action:action,scrollTarget:target)
        }
        let plain = try #require(request(.scroll(0,12),nil).packet)
        #expect(!String(decoding:plain.payload,as:UTF8.self).contains("scrollTarget"))
        #expect(DesktopInput.parse(plain)?.action == .scroll(0,12))
        let positioned = try #require(request(.scroll(0,-11),pt).packet)
        #expect(DesktopInput.parse(positioned)?.scrollTarget == pt)
        #expect(pt.location(in:CGRect(x:-400,y:-300,width:400,height:300)) == CGPoint(x:-317,y:-259))
        for bad in [request(.key(.enter,[]),pt),request(.text("test"),pt),
                    request(.renewPreview,pt),request(.scroll(0,12),invalid)] {
            #expect(bad.packet == nil)
            let encoded = try Frame(.desktopInput,bad)
            #expect(DesktopInput.parse(encoded) == nil)
        }
    }
}
