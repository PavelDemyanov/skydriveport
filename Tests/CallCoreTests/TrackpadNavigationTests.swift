import CallCore
import Foundation
import Testing

@Suite struct TrackpadNavigationTests {
    private let pair = [2: CGPoint(x: 80, y: 120), 9: CGPoint(x: 180, y: 120)]
    private let triple = [2: CGPoint(x: 80, y: 120), 9: CGPoint(x: 180, y: 120), 4: CGPoint(x: 245, y: 121)]
    private func shifted(_ contacts: [Int: CGPoint], _ dx: CGFloat, _ dy: CGFloat) -> [Int: CGPoint] {
        contacts.mapValues { CGPoint(x: $0.x + dx, y: $0.y + dy) }
    }
    @Test func simultaneousContactsDistinguishScrollFromZoom() {
        for sign: CGFloat in [-1, 1] {
            var g = FingerGroup()
            g.begin(pair, at: 0)
            #expect(g.sample(shifted(pair, 2, 2), at: 0.01) == nil)
            #expect(g.sample(shifted(pair, 0, sign * 10), at: 0.02) == .scroll(CGPoint(x:0,y:sign*6),0.02))
            let p = shifted(pair, 3, sign * 22)
            #expect(g.sample(p, at: 0.04) == .scroll(CGPoint(x:0,y:sign*12),0.02))
            // A slight change in the hand span after ownership cannot steal zoom.
            var changed = p
            changed[9]!.x += 10
            #expect(g.sample(changed, at: 0.05) == nil)
            g.cancel()
            #expect(g.sample(pair, at: 0.07) == nil)
        }
    }

    @Test func oneFixedFingerAndCenteredPinchAreBothZoom() {
        for fixed: CGFloat in [0, -20] {
            var g = FingerGroup()
            g.begin(pair, at: 0)
            let sample = [2:CGPoint(x:80 + fixed,y:120),9:CGPoint(x:200,y:120)]
            guard case let .pinch(scale, anchor, _) = g.sample(sample, at: 0.04) else {
                Issue.record("Missed pinch"); continue
            }
            #expect(abs(scale - (120-fixed)/100) < 0.001)
            #expect(anchor == CGPoint(x:130,y:120))
            guard case .pinch = g.sample(shifted(pair, 0, -64), at:0.06) else {
                Issue.record("Zoom released early"); continue
            }
        }
    }

    @Test func tinyInitialSpanDoesNotMultiplyJitterOrZoomBackwards() {
        var g = FingerGroup()
        g.begin([1:.zero, 2:CGPoint(x:3, y:0)],at:0)
        for width: CGFloat in [9, 12, 24] {
            guard case let .pinch(scale,_,_) = g.sample([1:.zero, 2:CGPoint(x:width,y:0)],at:0.03) else {
                Issue.record("Pinch did not start"); return
            }
            #expect(scale == max(1, width / 12))
        }
    }

    @Test func thirdFingerCanJoinAHorizontalFlick() {
        var g = FingerGroup()
        g.begin(pair,at:0)
        #expect(g.sample(shifted(pair,-14,0),at:0.021) == nil)
        g.begin(triple,at:0.03)
        #expect(g.sample(shifted(triple,-90,0),at:0.17) == .swipe(.next))
    }

    @Test func twoHorizontalFingersNeverSendASwipe() {
        var g = FingerGroup()
        g.begin(pair, at:1)
        #expect(g.sample(shifted(pair,-80,0),at:1.5) == .scroll(CGPoint(x:-76,y:0),0.5))
        g.begin(triple, at:1.6)
        #expect(g.sample(shifted(triple,90,0),at:1.7) == nil)
    }

    @Test func eachSwipeFiresOnceRegardlessOfLiftOrder() {
        for sign: CGFloat in [-1, 1] {
            var g = FingerGroup()
            g.begin(pair, at:0)
            g.begin(triple, at:0.01)
            #expect(g.sample(shifted(triple,sign*36,7),at:0.05) == nil)
            #expect(g.sample(shifted(triple,sign*60,7),at:0.12) == .swipe(sign < 0 ? .next : .previous))
            #expect(g.sample(shifted(triple,sign*150,3),at:0.20) == nil)
            #expect(g.sample(shifted(pair,sign*100,5),at:0.22) == nil)
        }
    }

    @Test func diagonalVerticalUnrelatedOrExtraContactsAreIgnored() {
        for changed in [shifted(triple,45,65), shifted(triple,50,45),
                        shifted(triple,90,0).merging([4:triple[4]!]) { _,b in b },
                        triple.merging([17: .zero]) { _,b in b }, pair] {
            var g = FingerGroup()
            g.begin(triple,at:0)
            #expect(g.sample(changed,at:0.07) == nil)
        }
    }

    @Test func navigationWrapsAtScreenBoundariesAndUsesControlArrowForSpaces() {
        #expect(PageDirection.next.neighbour(of: 8, in: [3,5,8]) == 3)
        #expect(PageDirection.previous.neighbour(of: 3, in: [3,5,8]) == 8)
        #expect(PageDirection.next.neighbour(of: 3, in: [3]) == nil)
        #expect(PageDirection.previous.neighbour(of: 3, in: [5,8]) == nil)
        #expect(PageDirection.next.spaceShortcut == .key(.right, .control))
        #expect(PageDirection.previous.spaceShortcut == .key(.left, .control))
    }

    @Test func naturalScrollKeepsFractionsAndIsFrameRateIndependent() {
        var wheel = WheelTravel()
        var y = 0
        for i in 0..<120 {
            let time = Double(i)/120
            wheel.add(CGPoint(x:0,y:-0.1),elapsed:1/120.0, now:time)
            if case let .scroll(_,d) = wheel.packet(at:time) { y += d }
        }
        #expect(y == -21)
        func coast(_ hz: Double) -> Int {
            var wheel = WheelTravel()
            wheel.add(CGPoint(x:0,y:20),elapsed:0.02, now:0)
            _ = wheel.packet(at:0)
            wheel.release(at:0.001,reduceMotion:false)
            var sum = 0
            for i in 1...80 {
                if case let .scroll(_,d) = wheel.packet(at:0.001+Double(i)/hz) { sum += d }
            }
            #expect(!wheel.running)
            return sum
        }
        let slow = coast(22), fast = coast(40)
        #expect(slow > 200 && abs(slow-fast) < 5)
    }

    @Test func noCoastingAfterPauseOrReduceMotionAndAlwaysBounded() {
        for delay in [0.0, 0.14] {
            var wheel = WheelTravel()
            wheel.add(CGPoint(x:0,y:900),elapsed:0.01,now:0)
            #expect(wheel.packet(at:0) == .scroll(0,480))
            wheel.release(at:delay,reduceMotion:delay == 0)
            #expect(!wheel.running)
            #expect(wheel.packet(at:0.3) == nil)
        }
    }

    @Test func lookAheadBeforeTheEdgeAndNoTugOnReversal() {
        let r = CGRect(x: 130, y: 250, width: 1000, height: 500)
        let at = CGPoint(x: 932,y: 660)
        let nudge = CursorViewport.translation(to:at,from:CGPoint(x:931,y:659),bounds:r)
        #expect(nudge.x < 0 && nudge.y < 0)
        #expect(CursorViewport.translation(to:at,from:CGPoint(x:954,y:680),bounds:r) == .zero)
        #expect(CursorViewport.translation(to:CGPoint(x:r.midX,y:r.midY),from:nil,bounds:r) == .zero)
        let jump = CursorViewport.translation(to:.zero,from:at,bounds:r)
        #expect(jump.x >= 149 && jump.y >= 269)
    }

    @Test func toolbarAvoidanceHysteresisAndManualPriority() {
        var dock = FloatingDock()
        let box = CGRect(x:15,y:16,width:515,height:396)
        let panel = CGSize(width:248,height:56)
        let low = CGPoint(x:270,y:345)
        #expect(dock.avoid(low,area:box,panel:panel) && dock.atTop)
        for _ in 0..<100 { #expect(dock.avoid(low,area:box,panel:panel) == false) }
        let high = CGPoint(x:452,y:83)
        #expect(dock.avoid(high,area:box,panel:panel) && !dock.atTop)
        dock.moveManually()
        #expect(!dock.avoid(high,area:box,panel:panel) && dock.atTop)
        #expect(dock.avoid(CGPoint(x:320,y:230),area:box,panel:panel) == false)
        #expect(dock.avoid(high,area:box,panel:panel) && !dock.atTop)
        #expect(dock.avoid(CGPoint(x:480,y:49),area:CGRect(x:0,y:0,width:500,height:90),panel:panel) == false)
    }

    @Test func dockAccountsForFullBleedSafeAreaAndFastCornerJumps() {
        var dock = FloatingDock()
        let box = CGRect(x:6,y:6,width:582,height:420)
        let size = CGSize(width:250,height:54)
        #expect(dock.avoid(CGPoint(x:575,y:464), area:box, panel:size) && dock.atTop)
        #expect(dock.avoid(CGPoint(x:575,y:464), area:box, panel:size) == false)
        #expect(dock.avoid(CGPoint(x:83,y:3), area:box, panel:size) == false)
        #expect(dock.avoid(CGPoint(x:669,y:1), area:box, panel:size) && !dock.atTop)
    }

    @Test func passivePointerCannotGrantInput() throws {
        let p = try #require(ScreenPoint(location:CGPoint(x:2,y:3),in:CGRect(x:0,y:0,width:4,height:5)))
        let sample = CursorObservation(display:44,frame:15,point:p)
        let frame = try Frame(.cursorPosition,sample)
        #expect(try frame.read(CursorObservation.self) == sample)
        #expect(!sample.matches(display:45,lastViewed:15))
        #expect(!sample.matches(display:44,lastViewed:12))
        #expect(sample.matches(display:44,lastViewed:15))
        #expect(frame.viewedID == nil)
        #expect(DesktopInput.parse(frame) == nil)
        #expect(TrackpadCommand(packet: frame) == nil)
    }
}
