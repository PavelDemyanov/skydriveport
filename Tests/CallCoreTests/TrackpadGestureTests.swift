import CallCore
import Foundation
import Testing

@Suite struct TrackpadGestureTests {
    private let a = CGPoint(x: 100, y: 120)
    private let b = CGPoint(x: 180, y: 140)
    private func started() -> TrackpadGesture {
        var g = TrackpadGesture()
        g.begin(1, at: a, time: 0)
        return g
    }

    @Test func oneFingerTapAcceptsSmallTremor() {
        var g = started()
        #expect(g.move(1, to: CGPoint(x: 98, y: 122), time: 0.05) == nil)
        #expect(g.end(1, at: a, time: 0.16) == .primary)
        #expect(g.end(1, at: a, time: 0.18) == nil)
    }

    @Test func twoFingerOverlapWorksInBothLiftOrders() {
        for first in [1,2] {
            var g = started()
            g.begin(2, at: b, time: 0.08)
            #expect(g.end(first, at: first == 1 ? a : b, time: 0.14) == nil)
            #expect(g.end(3-first, at: first == 1 ? b : a, time: 0.22) == .secondary)
        }
    }

    @Test func cancellingAtAnyStageNeverClicks() {
        for count in 1...3 {
            var g = started()
            if count > 1 { g.begin(2, at: b, time: 0.04) }
            if count > 2 { g.begin(3, at: .zero, time: 0.05) }
            if count < 3 { g.cancel() }
            for i in 1...count { #expect(g.end(i, at: i == 1 ? a : b, time: 0.2) == nil) }
        }
    }

    @Test func pinchNeverTurnsIntoRightClickOrLeftDrag() {
        var g = started()
        g.begin(2, at: b, time: 0.02)
        #expect(g.move(1, to: CGPoint(x: 96, y: 120), time: 0.05) == nil)
        #expect(g.move(2, to: CGPoint(x: 184, y: 140), time: 0.06) == nil)
        #expect(g.end(2, at: b, time: 0.1) == nil)
        #expect(g.end(1, at: a, time: 0.15) == nil)
        var another = started()
        another.begin(2, at: b, time: 0.01)
        #expect(another.move(1, to: .zero, time: 0.05) == nil)
        #expect(another.end(1, at: .zero, time: 0.08) == nil)
        #expect(another.move(2, to: .zero, time: 0.16) == nil)
        #expect(another.end(2, at: .zero, time: 0.19) == nil)
    }

    @Test func pinchFoldedIntoTheTwoFinalLiftsNeverClicks() {
        var g = started()
        g.begin(2, at: b, time: 0.02)
        #expect(g.end(1, at: CGPoint(x: 96, y: 120), time: 0.13) == nil)
        #expect(g.end(2, at: CGPoint(x: 184, y: 140), time: 0.14) == nil)
    }

    @Test func lateFingerAndTwoFingerDragCannotClick() {
        var g = started()
        g.begin(2, at: b, time: 0.20)
        #expect(g.end(2, at: b, time: 0.23) == nil)
        #expect(g.end(1, at: a, time: 0.25) == nil)
        var drag = started()
        drag.begin(2, at: b, time: 0.07)
        #expect(drag.end(1, at: CGPoint(x: a.x+9, y: a.y), time: 0.14) == nil)
        #expect(drag.end(2, at: b, time: 0.17) == nil)
    }

    @Test func dragStaysCursorEvenAfterDelayOrReversal() {
        var g = started()
        let p = CGPoint(x: a.x+15.5, y: a.y)
        #expect(g.move(1, to: p, time: 0.1) == .motion(CGPoint(x: 10, y: 0), 0.1))
        #expect(g.hold(time: 0.4) == nil)
        #expect(g.move(1, to: a, time: 0.6) == .motion(CGPoint(x: -15.5, y: 0), 0.5))
        #expect(g.end(1, at: a, time: 0.8) == nil)
    }

    @Test func longPressArmsDragAndNeverClicksEvenWhenTimerLate() {
        var g = started()
        #expect(g.hold(time: 0.1) == nil)
        #expect(g.hold(time: 0.34) == .hold)
        #expect(g.move(1, to: b, time: 0.6) == .drag(CGPoint(x: 80, y: 20),0.6))
        #expect(g.end(1, at: b, time: 0.7) == nil)
        var slow = started()
        #expect(slow.move(1, to: b, time: 0.4) == .drag(CGPoint(x: 80, y: 20),0.4))
        #expect(slow.end(1, at: b, time: 0.45) == nil)
        var held = started()
        #expect(held.end(1, at: a, time: 0.34) == .hold)
    }

    @Test func stationaryHoldAndSecondFingerDoNotGrab() {
        var g = started()
        #expect(g.hold(time:0.35) == .hold)
        #expect(g.move(1,to:CGPoint(x:a.x+3,y:a.y+1),time:0.51) == nil)
        #expect(g.end(1,at:a,time:2.5) == nil)
        var interrupted = started()
        _ = interrupted.hold(time:0.4)
        interrupted.begin(2,at:b,time:0.5)
        #expect(interrupted.move(1,to:b,time:0.7) == nil)
        #expect(interrupted.end(2,at:b,time:0.9) == nil)
        #expect(interrupted.end(1,at:b,time:1.0) == nil)
    }

    @Test func precisionPreservesAnglesAndAccountsForZoom() {
        let drag = CGPoint(x: 4, y: -2)
        let slow = TrackpadGesture.delta(drag, seconds: 0.05, width: 400)
        let fast = TrackpadGesture.delta(drag, seconds: 0.008, width: 400)
        let zoom = TrackpadGesture.delta(drag, seconds: 0.05, width: 1200)
        #expect(slow.x > 0 && slow.x < fast.x)
        #expect(abs(slow.x-3*zoom.x) < 0.000001)
        #expect(2*fast.y == -fast.x)
        #expect(TrackpadGesture.delta(drag, seconds: 0, width: 0) == .zero)
    }
}
