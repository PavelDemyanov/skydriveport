import CallCore
import HostPolicy
import Foundation
import Testing

@Suite struct TrackpadTests {
    private let box = CGRect(x: -1920, y: -300, width: 1920, height: 1200)
    private let move = TrackpadAction.move(dx: 0.125, dy: -0.0625)
    private func input(_ n: UInt64, _ action: TrackpadAction, after: UInt64 = 0,
                       viewport: CGRect = TrackpadCommand.unit) -> TrackpadCommand {
        TrackpadCommand(number: n, display: 102, frame: 33, live: true,
                        action: action, viewport: viewport, afterMotion: after)
    }
    private func start() -> DisplayLease {
        var lease = DisplayLease(now: 0)
        lease.record(33, at: 0.10)
        _ = lease.confirm(33, at: 0.12)
        return lease
    }

    @Test func wireRoundTripAndTruncation() throws {
        for command in [input(1, move), input(2, .primary, after: 1), input(3, .secondary,
                          viewport: CGRect(x: 0.125, y: 0, width: 0.5, height: 1))] {
            let frame = command.packet
            #expect(try TrackpadCommand(packet: Frame.parse(frame.serialized())) == command)
            #expect(frame.viewedID == nil)
            for i in 0..<frame.payload.count {
                #expect(TrackpadCommand(packet: Frame(kind: frame.kind, payload: frame.payload.prefix(i))) == nil)
            }
        }
        let p = ScreenPoint(location: CGPoint(x: -960, y: 300), in: box)!
        for reply in [CursorReply(1, .sent, p), CursorReply(2, .outside), CursorReply(3, .busy),
                      CursorReply(4, .unavailable), CursorReply(5, .stale)] {
            #expect(try CursorReply(packet: Frame.parse(reply.packet.serialized())) == reply)
            #expect(reply.packet.viewedID == nil)
        }
        #expect(CursorReply(packet: CursorReply(1, .sent).packet) == nil)
        #expect(CursorReply(packet: CursorReply(3, .busy, p).packet) == nil)
    }

    @Test func malformedInputRejected() {
        for dx in [Double.infinity, Double.nan, 2.5, -2.01, 0] {
            #expect(TrackpadCommand(packet: input(1, .move(dx: dx, dy: 0)).packet) == nil)
        }
        let cmd = input(5, .secondary, after: 5)
        #expect(TrackpadCommand(packet: cmd.packet) == nil)
        for rect in [CGRect.zero, CGRect(x: -0.1, y: 0, width: 0.2, height: 1), CGRect(x: 0, y: 0, width: 1, height: 1.1)] {
            #expect(TrackpadCommand(packet: input(6, .primary, viewport: rect).packet) == nil)
        }
        for i in [20, 21] {
            var data = input(1, move).packet.payload
            data[i] = 77
            #expect(TrackpadCommand(packet: Frame(kind: .trackpad, payload: data)) == nil)
        }
    }

    @Test func motionAndButtonsRequireMatchingSessionAndFreshDisplay() {
        for action in [move, .primary, .secondary] {
            var lease = start()
            let request = input(4, action)
            #expect(lease.acceptTrackpad(request, display: 101, live: true, at: 0.2) == false)
            #expect(lease.acceptTrackpad(request, display: 102, live: false, at: 0.2) == false)
            #expect(lease.acceptTrackpad(request, display: 102, live: true, at: 0.2) == true)
            #expect(lease.acceptTrackpad(request, display: 102, live: true, at: 0.4) == false)
            #expect(lease.acceptTrackpad(input(3, action), display: 102, live: true, at: 0.5) == false)
            #expect(lease.acceptTrackpad(input(5, action), display: 102, live: true, at: 2.11) == false)
            #expect(lease.expired(3.12))
            let replaced = DisplayLease(now: 0.45)
            lease = replaced
            lease.record(35, at: 0.5)
            _ = lease.confirm(35, at: 0.51)
            #expect(lease.acceptTrackpad(input(6, action), display: 102, live: true, at: 0.55) == false)
        }
    }

    @Test func movementSharesReplayProtectionButNotButtonBudget() {
        var lease = start()
        for i in 1...10 {
            #expect(lease.acceptTrackpad(input(UInt64(i), move), display: 102, live: true, at: 0.2) == true)
        }
        #expect(lease.acceptTrackpad(input(11, move), display: 102, live: true, at: 0.2) == false)
        #expect(lease.acceptTrackpad(input(12, .secondary), display: 102, live: true, at: 0.21) == true)
        let p = ScreenPoint(location: CGPoint(x: -1, y: 30), in: box)!
        let tap = ScreenClick(number: 11, display: 102, frame: 33, live: true, point: p)
        #expect(lease.acceptClick(tap, display: 102, live: true, at: 0.4) == false)
        #expect(lease.acceptTrackpad(input(13, move), display: 102, live: true, at: 0.41) == true)
        #expect(lease.acceptTrackpad(input(14, .primary), display: 102, live: true, at: 0.41) == true)
    }

    @Test func twoDistinctPrimaryTapsCanArriveTogetherButCannotRepeat() {
        var lease = start()
        #expect(lease.acceptTrackpad(input(1, .primary), display: 102, live: true, at: 0.3) == true)
        #expect(lease.acceptTrackpad(input(1, .primary), display: 102, live: true, at: 0.3) == false)
        #expect(lease.acceptTrackpad(input(2, .primary), display: 102, live: true, at: 0.3) == true)
        #expect(lease.acceptTrackpad(input(3, .primary), display: 102, live: true, at: 0.3) == false)
        #expect(lease.acceptTrackpad(input(4, .secondary), display: 102, live: true, at: 0.32) == false)
        #expect(lease.acceptTrackpad(input(5, .secondary), display: 102, live: true, at: 0.5) == true)
        #expect(lease.acceptTrackpad(input(6, .primary), display: 102, live: true, at: 0.51) == false)
    }

    @Test func movementIsRelativeAndBothButtonsUseTheCursor() {
        var path = CursorPath()
        var here = CGPoint(x: -960, y: 300)
        let expected = CGPoint(x: -720, y: 180)
        var clicks: [Int] = []
        func send(_ n: UInt64, _ action: TrackpadAction, _ time: Double) -> CursorReply {
            path.apply(input(n, action), current: here, on: box, now: time, doubleTime: 0.5) { p, count in
                here = p
                if !action.isMotion { clicks.append(count) }
                return true
            }
        }
        #expect(send(1, move, 0).point?.location(in: box) == expected)
        #expect(send(2, .primary, 0.1).point?.location(in: box) == expected)
        #expect(send(3, .primary, 0.35).point?.location(in: box) == expected)
        #expect(send(4, .secondary, 0.6).point?.location(in: box) == expected)
        #expect(clicks == [1,2,1])
        here = CGPoint(x: -120, y: 72)
        #expect(send(5, .primary, 0.9).point?.location(in: box) == here)
    }

    @Test func noClickOutsideViewportOrAfterLostMotion() {
        var path = CursorPath()
        let zoom = CGRect(x: 0, y: 0, width: 0.25, height: 0.3)
        let center = CGPoint(x: -960, y: 300)
        var posts = 0
        func send(_ request: TrackpadCommand, _ at: CGPoint) -> CursorReply.Status {
            path.apply(request, current: at, on: box, now: 1, doubleTime: 0.5) { _,_ in posts += 1; return true }.status
        }
        #expect(send(input(1, .primary), .zero) == .outside)
        #expect(send(input(2, .secondary, viewport: zoom), center) == .outside)
        #expect(send(input(4, .primary, after: 3), center) == .stale)
        #expect(posts == 0)
        #expect(send(input(5, move), .zero) == .sent)
        #expect(send(input(6, .secondary, after: 5), .zero) == .sent)
        #expect(posts == 2)
    }

    @Test func edgeClampingFineMotionAndImmediateClick() {
        var path = CursorPath()
        let start = CGPoint(x: -980, y: 20)
        var sent = CGPoint.zero
        for n in 1...4 {
            _ = path.apply(input(UInt64(n), .move(dx: 0.25/1920, dy: 0)), current: start, on: box,
                           now: Double(n)*0.01, doubleTime: 0.5) { p,_ in sent = p; return true }
        }
        #expect(abs(sent.x+979) < 0.001)
        _ = path.apply(input(5, .primary, after: 4), current: start, on: box,
                       now: 0.045, doubleTime: 0.5) { p,_ in sent = p; return true }
        #expect(abs(sent.x+979) < 0.001)
        _ = path.apply(input(6, .move(dx: 1.9, dy: -1.9)), current: start, on: box,
                       now: 1, doubleTime: 0.5) { p,_ in sent = p; return true }
        #expect(sent == CGPoint(x: -1, y: -300))
        _ = path.apply(input(7, .move(dx: -1.9, dy: 1.9)), current: start, on: box,
                       now: 2, doubleTime: 0.5) { p,_ in sent = p; return true }
        #expect(sent == CGPoint(x: -1920, y: 899))
    }
}
