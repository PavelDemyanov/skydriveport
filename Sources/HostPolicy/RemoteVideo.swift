import CallCore

/// Remote video is paced by real, displayed frames. The safety deadline lives
/// exclusively in DisplayLease and cannot be extended by this controller.
public struct RemoteVideo: Sendable {
    // Some VideoToolbox implementations exceed DataRateLimits on a new IDR.
    // These limits are also checked against the actual encoded packet.
    public enum Tier: Int, CaseIterable, Sendable {
        case minimum, light, normal, clear, full
        public var longestSide: Int { [320,480,768,1120,1536][rawValue] }
        public var fps: Int { [2,4,8,12,20][rawValue] }
        public var bitsPerSecond: Int { [22_000,55_000,195_000,590_000,1_700_000][rawValue] }
        public var byteLimit: Int { [4_000,9_000,32_000,91_000,265_000][rawValue] }
        var initialQP:Int { [42,38,33,28,21][rawValue] }
        var window: Int { [4_200,9_000,24_000,56_000,138_000][rawValue] }
        public func dimensions(width: Int, height: Int, tiny: Bool = false) -> (Int, Int) {
            let ratio = min(1.0,Double(tiny ? 192 : longestSide)/Double(max(1,max(width,height))))
            return (max(2,Int(Double(width)*ratio) & ~1),max(2,Int(Double(height)*ratio) & ~1))
        }
    }
    public struct Plan: Equatable, Sendable {
        public let tier: Tier
        public let paused: Bool
        public let minimumQP: Int
        public let tiny: Bool
        public let generation: UInt64
        public let recoveryKey: Bool
        public let opening: Bool
        /// Request a fresh, small follow-up sample for a buffered display.
        public let promptDelta: Bool
        public let focusPreview: Bool
        public let refinementFPS: Int
        public let conserveFrames: Bool
    }
    private struct Entry: Sendable { let id:UInt64; let bytes:Int; let sent:Double }
    private var pending = [Entry]()
    public private(set) var tier = Tier.light
    private var goodSince:Double?
    private var successes = 0
    private var recoverAfter:Double = 0
    private var lastDrop = -Double.infinity
    private var highest = Tier.full
    private var minimumQP = Tier.light.initialQP
    private var tiny = false
    private var generation:UInt64 = 0
    private var needsKey = true
    private var provenRate = 0.0
    private var compactStart: Bool
    private var metered = false
    private var focusPreview = false

    public mutating func setFocusPreview(_ value: Bool) {
        focusPreview = compactStart && value
    }
    private var recoveryHoldUntil = 0.0

    /// A fast cellular burst does not prove that the next large keyframe
    /// will fit. Keep text refinements, but leave room for interactive data.
    public mutating func setMeteredPreview(_ value: Bool) {
        guard compactStart else { return }
        metered = value
        if value && tier == .full { switchTo(.clear); resetGood() }
    }

    /// Retire every callback from the previous encoder, including one
    /// racing the restart. Keep the route hint but no peak-rate estimate.
    public mutating func restartPreview(at now: Double) {
        guard compactStart else { return }
        let next = generation &+ 1
        let limited = metered, focus = focusPreview
        self = Self(compactStart:true)
        generation = next
        metered = limited
        focusPreview = focus
        recoveryHoldUntil = now+5
        recoverAfter = now+3
    }
    private var bestSmallDelay = Double.infinity
    private var slowerSmallFrames = 0
    private var detailCredit = 700
    private var floorRTT = 0.075
    private var lastReceipt: Double?
    private var openingAt: Double?
    private var openingCount = 0
    private var openingBytes = 0

    // A hardware decoder / display pipeline can lag the sender by multiple
    // samples at startup. Waiting 1.6 s between each makes a two-sample
    // delay longer than the entire validity of a displayed frame. Follow
    // the first IDR with a pair of cheap deltas, within a single budget.
    // If still unconfirmed on a very slow path, a third tiny delta can
    // bridge the gap to the first reply. No new IDR in front of that reply.
    // These are newly captured frames, never a replay or an acknowledgement.
    private static let openingBudget = 2_280
    private static let openingDeltaLimit = 440
    // Once the follow-ups were queued, give the whole group time to cross
    // a 1 KB/s path. Do not head-of-line block the decoder with another IDR.
    private var openingRetry: Double { openingCount <= 1 || needsKey ? 1.65 : 3.0 }
    private var bufferedDisplay = false
    private var opening: Bool { compactStart && lastReceipt == nil }
    // On a confirmed, extremely narrow path, fewer video envelopes leave
    // extra room for the visible text at the same gross data rate.
    private var conserving: Bool {
        focusPreview && tier == .minimum && !opening && !bufferedDisplay && provenRate < 1_800
    }

    /// Bound *additional* data by recent displayed throughput, not by a
    /// configured bitrate. Small fast deltas cannot authorize a big burst.
    /// Always leave a place for a fresh frame and for control traffic.
    public func detailBudget(base: Int, at now: Double) -> Int {
        guard let lastReceipt, now >= lastReceipt, now-lastReceipt < 1.65,
              base > 0, base < ceiling else { return 0 }
        let inFlight = pending.reduce(0) { $0+$1.bytes }
        // A nearly full packet is still in flight until the phone has
        // presented it. A second refinement must share the same short window.
        let window = ceiling - base - inFlight
        guard window > 0 else { return 0 }
        // A fresh delta just behind a large frame must be cheap. A
        // 39-byte marker still keeps a completed image on the screen.
        if conserving && (base >= 900 || pending.contains(where: { $0.bytes >= 900 })) {
            return min(window,FocusFragment.header)
        }
        var burst = shortPacket ?? ceiling
        if focusPreview, !bufferedDisplay, provenRate >= 6_000 {
            // A colour image can be split at any byte. Grow the active
            // window slowly with real receipts, never the configured tier.
            let safe = min(metered ? 14_000 : 25_000, Int(provenRate*0.36))
            burst = min(ceiling,max(burst,safe))
        }
        let room = min(window,burst - base - inFlight)
        // Periodic IDRs can use nearly their whole allowance while a small
        // delta is on the wire. Retaining verified detail then costs at most
        // 112 bytes. Dropping it would require resending the entire viewport.
        if room < 112 && base >= 900 && base + inFlight <= 2_500 {
            return min(window,112)
        }
        guard room > 0 else { return 0 }
        // A short bitmap is enough to keep still-valid text on keyframes.
        let credit = min(conserving ? max(722,detailCredit) : detailCredit,burst)
        let limit = compactStart && bufferedDisplay && tier == .minimum ? min(Self.openingDeltaLimit,credit) : credit
        // A periodic IDR can consume the whole ordinary refinement credit.
        // Leave space for a small pointer edit without exceeding the window.
        let cursor = focusPreview && base >= 900 ? min(limit,1_450) : 112
        let allowance = max(cursor,limit-base)
        // Leave one small delta small, so the first throughput estimate
        // has a measured round trip even on a text-heavy desktop.
        if compactStart && tier == .light && !bestSmallDelay.isFinite && base <= 448 {
            return min(room,112)
        }
        return min(room,allowance,focusPreview ? (metered ? 6800 : 8192) : (metered ? 3200 : 8192))
    }

    // Tiny updates normally track round-trip overhead. A run of slower
    // updates is an early warning before a large IDR blocks the ordered link.
    private mutating func checkSmallFrame(bytes:Int, delay:Double, now:Double) -> Bool {
        guard compactStart, bytes <= 560 else { slowerSmallFrames = 0; return false }
        let floor = bestSmallDelay
        bestSmallDelay = min(delay,bestSmallDelay)
        // Presentation time includes the GPU and mobile scheduling. Do not
        // discard all bandwidth evidence on ordinary jitter of a tiny delta.
        if focusPreview && (delay < 0.26 || delay < floor + 0.115) {
            slowerSmallFrames = 0
            return false
        }
        let jitter = max(0.008,min(0.035,1_000/Double(tier.window)))
        guard tier != .minimum, floor.isFinite, delay > floor+jitter,
              Double(max(1,bytes-90))/(delay-floor) < max(5_500,Double(tier.window)/1.8)
        else { slowerSmallFrames = 0; return false }
        slowerSmallFrames += 1
        guard slowerSmallFrames >= (focusPreview ? 3 : (jitter < 0.035 ? 4:2)) else { return false }
        slowerSmallFrames = 0
        bestSmallDelay = .infinity
        reduce(severe:Double(max(1,bytes-90))/(delay-floor) < 7_000,at:now)
        return true
    }

    private mutating func updateDetail(bytes: Int, delay: Double, now: Double) {
        lastReceipt = now
        // RTT includes rendering and the return trip. A tiny picture can
        // measure that overhead, but only a substantial one proves capacity.
        if bytes < 400 { floorRTT = min(0.20,min(delay,floorRTT+0.006)) }
        // A high, stable propagation delay is different from queue growth.
        // Never discount it when checking backpressure or display liveness.
        let baseline = bestSmallDelay.isFinite ? min(0.42,bestSmallDelay) : floorRTT
        let lag = max(0,baseline-0.18)
        let floor = min(max(floorRTT,baseline*0.88),0.84*delay)
        let usable = max(0.03,delay-floor)
        let cadence = max(0.14,min(0.32,0.80/Double(tier.fps))-0.54*lag)
        let adjusted = delay-lag
        let measured = Int(Double(max(0,bytes-125))*cadence/usable)+150
        // On a slow round trip, use actual receipts from medium-size writes,
        // even at minimum resolution. A healthy path with 420 ms of latency
        // should be able to carry more than a few hundred bytes per second.
        if focusPreview, !bufferedDisplay, tier == .minimum, bestSmallDelay.isFinite,
           bestSmallDelay >= 0.26, bytes >= 580, delay < 0.80 {
            let transit = max(0.055,delay-min(0.42,bestSmallDelay*0.91))
            let rate = Double(bytes-160)/transit
            let goal = min(1_500,max(722,Int(rate*0.36)+140))
            if rate >= 2_050 && delay < 0.72 {
                provenRate = max(provenRate,min(4_800,rate))
            }
            detailCredit = min(goal, max(722,bytes)*5/4)
            return
        }
        if adjusted >= 0.55 || delay >= 0.72 {
            detailCredit = max(520,min(measured,detailCredit/2))
        } else if adjusted > 0.43 {
            // A standalone IDR can be considerably larger than our allowance.
            // Account for its throughput without halving the next small delta.
            let cap = bytes > detailCredit+120 ? detailCredit : detailCredit*4/5
            detailCredit = max(520,min(measured,cap))
        } else if bytes >= min(650,detailCredit*2/3) && adjusted <= 0.41 {
            let estimate = max(0,min(8192,measured))
            if estimate > detailCredit {
                detailCredit = min(estimate,max(bytes,detailCredit+detailCredit/2))
            } else if usable > cadence*1.35 {
                detailCredit = max(520,(detailCredit+estimate)/2)
            }
        } else if delay < 0.24 && detailCredit < 1260 {
            detailCredit += 115
        }
    }
    // Until a normal-tier window could arrive within 600 ms, one
    // outstanding burst (including refinements) must remain small enough
    // to leave headroom for the next display receipt and input response.
    private var shortPacket:Int? {
        guard compactStart, tier.rawValue <= Tier.light.rawValue,
              provenRate < Double(Tier.normal.window)/0.6 else { return nil }
        return tier == .minimum ? 1_650 : 2_350
    }

    private var ceiling:Int {
        // Before the first receipt there is no estimate. A large IDR alone
        // could consume the whole three-second display lease on a slow link.
        if compactStart && lastReceipt == nil { return 1_650 }
        return min(tier.window, metered ? 28_000 : tier.window, max(9_000,Int(provenRate*0.9)))
    }

    private mutating func switchTo(_ next:Tier) {
        guard tier != next || tiny else { return }
        tier = next
        minimumQP = next == .light && shortPacket != nil ? 42:next.initialQP
        tiny = false
        needsKey = true
        generation &+= 1
    }

    /// Check before sealing or queuing. Never let a delta referencing a dropped
    /// frame through. Rebuilding the encoder creates an independent keyframe.
    public mutating func admit(_ source:Plan, bytes:Int, keyframe:Bool, at now:Double) -> Bool {
        guard source.generation == generation, !source.paused, bytes > 0,
              !needsKey || keyframe else { return false }
        if opening, let start = openingAt, now - start < openingRetry {
            // A capture callback can race the pause plan. Never let a
            // spare IDR or a large animation fill the cold-start window.
            guard source.promptDelta, !keyframe, openingCount < 4,
                  bytes <= Self.openingDeltaLimit, openingBytes + bytes <= Self.openingBudget else {
                needsKey = true
                generation &+= 1
                return false
            }
        }
        // A periodic IDR may be the first frame after a sudden capacity
        // change. On the two low tiers keep that single write short even if
        // the wider ACK window can hold multiple outstanding frames.
        let available = keyframe ? min(ceiling,shortPacket ?? ceiling) : ceiling
        let limit = metered ? min(available, tier == .clear ? 18_000 : 12_000) : available
        if bytes <= limit {
            needsKey = false
            return true
        }
        needsKey = true
        resetGood()
        if minimumQP < 50 && !tiny {
            let increase = bytes > 2*limit ? 9 : bytes > limit+limit/3 ? 6 : 4
            minimumQP = min(50,minimumQP+increase)
        } else if tier != .minimum {
            reduce(severe:true,at:now)
        } else {
            tiny = true
        }
        generation &+= 1
        return false
    }

    public init(compactStart: Bool = false) {
        self.compactStart = compactStart
        if compactStart {
            tier = .minimum
            minimumQP = tier.initialQP
        }
    }

    public mutating func leavePreview() {
        compactStart = false
        metered = false
        focusPreview = false
        recoveryHoldUntil = 0
        bufferedDisplay = false
        bestSmallDelay = .infinity
        slowerSmallFrames = 0
    }

    public mutating func published(_ id:UInt64, bytes:Int, at now:Double) {
        if opening {
            if let start = openingAt, now-start < openingRetry {
                openingBytes += min(max(bytes,0),Self.openingBudget)
                openingCount += 1
            } else {
                openingAt = now
                openingCount = 1
                openingBytes = min(max(bytes,0),Self.openingBudget)
            }
        }
        if pending.count >= 64 { pending.removeFirst() }
        pending.append(Entry(id:id,bytes:max(0,min(bytes,8_000_000)),sent:now))
    }

    /// The caller validates the acknowledgement against DisplayLease first.
    public mutating func feedback(_ id:UInt64, at now:Double) {
        guard let item = pending.first(where: { $0.id == id }), now >= item.sent else { return }
        pending.removeAll { $0.id <= id }
        // If a real receipt trails two samples, the display can be
        // pipelined. Keep it fed within the same byte and safety limits.
        bufferedDisplay = compactStart && (pending.count >= 2 || (lastReceipt == nil && !pending.isEmpty))
        let delay = now-item.sent
        let initial = compactStart && lastReceipt == nil
        updateDetail(bytes:item.bytes,delay:delay,now:now)
        if checkSmallFrame(bytes:item.bytes,delay:delay,now:now) { return }
        if item.bytes >= 1200 || (focusPreview && item.bytes >= 600 && delay < 0.32) || (compactStart && tier == .minimum && item.bytes >= 650 && delay < 0.16) {
            var observed = min(2_000_000,Double(item.bytes)/max(0.01,delay))
            if compactStart, delay < 0.28, bestSmallDelay.isFinite, item.bytes >= (focusPreview ? 600 : 1200) {
                // Short writes alone put a ceiling on bytes / RTT. Compare
                // to a small, genuinely presented frame. Discount headers,
                // the smaller payload and only part of its round trip.
                let elapsed = max(0.012,delay*0.15,delay-bestSmallDelay*0.9)
                let transfer = Double(item.bytes-(focusPreview ? 260:480))/elapsed
                observed = max(observed,min(2_000_000,transfer))
            }
            provenRate = delay >= 0.6 ? observed : max(provenRate,observed)
        }
        // Fast paths move past the small first frame immediately. A
        // 30-byte delta cannot be used as evidence for a larger frame.
        if initial && now >= recoverAfter && delay <= 0.22 && item.bytes >= 650 && provenRate > 6_000 {
            switchTo(.light)
            resetGood()
            return
        }
        guard delay < 0.6 else { reduce(severe:delay >= 1,at:now); return }
        let paceDelay = focusPreview && bestSmallDelay.isFinite ? delay - max(0,min(0.2,bestSmallDelay-0.12)) : delay
        guard paceDelay < (focusPreview ? 0.34 : 0.28) else { resetGood(); return }
        if goodSince == nil { goodSince = now }
        successes += 1
        guard let start = goodSince, successes >= 4, now-start >= (focusPreview ? 1.05:1.8), now >= recoverAfter,
              let next = Tier(rawValue:tier.rawValue+1) else { return }
        if metered && next == .full { return }
        if now < recoveryHoldUntil && next.rawValue > Tier.light.rawValue { return }
        // Mobile coverage can recover in seconds. Re-open only one step
        // at a time and still require measured throughput for each IDR.
        let hold: Double = metered ? (next == .light ? 5 : next == .normal ? 10 : 16) : 20
        if next.rawValue > highest.rawValue && now-lastDrop < hold { return }
        // Fast acknowledgements of tiny deltas do not prove capacity for
        // a larger keyframe. Advance only after measuring useful throughput.
        guard (!compactStart && next == .light) || ceiling >= tier.window/2 &&
            provenRate >= Double(tier.window)*1.25 else { return }
        // For a reading session don't trade an already sharp viewport
        // for an IDR larger than the recently proven bandwidth.
        if compactStart && next != .light {
            let minimumRate = focusPreview && next != .full ? Double(next.window)/0.96 : Double(next.window)/0.60
            if provenRate < minimumRate { return }
        }
        switchTo(next)
        resetGood()
    }

    public mutating func plan(at now:Double) -> Plan {
        guard let oldest = pending.first, let newest = pending.last else { return makePlan(false) }
        let age = now-oldest.sent
        if opening, let start = openingAt {
            if now-start >= openingRetry { return makePlan(false, recovery:true) }
            let elapsed = now-start
            let early = openingCount < 3 && elapsed <= (openingCount == 1 ? 0.82 : 1.20)
            let bridge = openingCount == 3 && elapsed >= 1.55 && elapsed <= 2.1
            let follow = !needsKey && (early || bridge) &&
                openingBytes + 185 <= Self.openingBudget && now-newest.sent >= 0.18
            return makePlan(!follow, delta:follow)
        }
        // A confirmed but pipelined stream also needs samples after
        // periodic IDRs. Count frames still waiting for presentation, not
        // just those waiting for the transport. Keep a hard byte limit.
        if compactStart && bufferedDisplay && tier == .minimum, !needsKey,
           let lastReceipt, now-lastReceipt < 1.8, pending.count <= 5,
           pending.reduce(0, { $0 + $1.bytes }) < 3_000 {
            let prompt = age > 1.45 || newest.bytes >= 900
            return makePlan(now-newest.sent < (prompt ? 0.18:0.37), delta:prompt)
        }
        // Pause high-rate bursts before queuing another IDR behind a
        // congested link. Re-evaluate on every display receipt / timer tick.
        // On cellular leave room for the largest encodable sample even if
        // the next capture is a spontaneous keyframe.
        if compactStart && tier.rawValue >= Tier.normal.rawValue && age < 0.85 {
            if age >= (metered ? 0.36 : 0.55) { return makePlan(true) }
            if metered {
                let inFlight = pending.reduce(0) { $0 + $1.bytes }
                let reserve = tier == .clear ? 18_000 : 12_000
                if inFlight >= max(1,ceiling-reserve) { return makePlan(true) }
            }
        }
        // A large frame on a very slow link can take over 1.5 s to
        // acknowledge. Send just one small, fresh follow-up before its ACK
        // so its own send timestamp is not already stale at the next ACK.
        // Never delay an explicit resync or spend a second full detail budget.
        if conserving, !needsKey, let big = pending.last(where: { $0.bytes >= 900 }),
           now-big.sent < 1.8 {
            let follow = newest.id == big.id && now-big.sent >= 0.42 &&
                pending.reduce(0, { $0+$1.bytes }) <= 2_500
            return makePlan(!follow, delta:follow)
        }
        // A 600-byte fragment plus high RTT can take over one second
        // to be presented. Do not put an IDR in front of that receipt.
        // Never delay an opening, a requested key, or any voice session.
        if conserving, !needsKey, age >= 0.85, age < 1.29,
           pending.count <= 2, pending.allSatisfy({ $0.bytes <= 760 }),
           let lastReceipt, now-lastReceipt < 1.40 { return makePlan(true) }
        if age >= 0.85 {
            // Avoid two consecutive resolution switches and two expensive
            // keyframes inside one stalled mobile round trip.
            let stalled = metered && tier.rawValue >= Tier.normal.rawValue
            reduce(severe:stalled || age >= 1.05,at:now)
        }
        // A 1.3 KB keyframe on a 1.5 KB/s link may itself take over a
        // second to display. Don't keep inserting replacement IDRs in
        // front of its receipt. This does not change DisplayLease.
        if shortPacket != nil && newest.bytes >= 900 && age >= 0.85 {
            // The same write needs more time on a long-haul path. Estimate
            // that extra time only from small frames actually presented,
            // never from the age of the stalled packet itself.
            let extra = bestSmallDelay.isFinite ? min(0.45,max(0,bestSmallDelay-0.18)) : 0
            if now-newest.sent < 1.40+extra { return makePlan(true) }
        }
        // Never stack two almost-full low-rate frames on a suddenly slow
        // stream. Reserve space for the next H.264 delta, even when the last
        // tile did not fill its allowance by a few bytes.
        let threshold = focusPreview && provenRate >= 10_000 ? ceiling*3/4 :
            (shortPacket.map { $0 - min(560,$0/3) } ?? (compactStart ? ceiling*3/4:ceiling))
        let full = pending.count >= max(2,tier.fps/2) || pending.reduce(0) { $0+$1.bytes } >= threshold
        // Resume at a low cadence even when an acknowledgement was lost.
        // Never generate an acknowledgement or re-use an old image here.
        // Two small unpresented deltas may mean the decoder lost its
        // reference. Wait from the first missed frame. Restarting the
        // waiting period after every delta can leave too little time for
        // a keyframe to cross a 1 KB/s link before the display expires.
        let smallDeltas = compactStart && tier == .minimum && pending.count >= 2 &&
            pending.allSatisfy { $0.bytes <= 720 }
        let retry = age >= 0.85 && smallDeltas ? 0.35 : 0.85
        let paused = (full || age >= 0.85) && now-newest.sent < retry
        return makePlan(paused, recovery: !paused && age >= 0.85)
    }
    private func makePlan(_ pause:Bool, recovery:Bool = false, delta:Bool = false) -> Plan {
        let burstFPS: Int
        if !opening, focusPreview, !bufferedDisplay {
            burstFPS = provenRate >= 18_000 ? 12 : provenRate >= 4_000 ? 8 : provenRate >= 2200 ? 4 : 2
        } else { burstFPS = 0 }
        return Plan(tier:tier, paused:pause, minimumQP:minimumQP,tiny:tiny,generation:generation,
                    recoveryKey:recovery,opening:opening,promptDelta:delta,focusPreview:focusPreview,
                    refinementFPS:max(tier.fps,burstFPS),conserveFrames:conserving)
    }

    private mutating func resetGood() { goodSince = nil; successes = 0 }
    private mutating func reduce(severe:Bool,at now:Double) {
        resetGood()
        guard severe || now-lastDrop >= 0.7 else { return }
        if tier != .minimum { switchTo(severe ? .minimum : Tier(rawValue:tier.rawValue-1)!) }
        if severe { provenRate = 0; detailCredit = 520 }
        highest = tier
        lastDrop = now
        recoverAfter = now+4
    }
}
