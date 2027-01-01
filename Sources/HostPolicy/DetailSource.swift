import CallCore
import Foundation
import CoreVideo

/// An immutable snapshot tied to one base frame. Versions are local cache
/// identities, not hashes. Equal means every source luma byte was compared.
public struct PreparedDetail: Sendable {
    fileprivate struct Patch: Sendable {
        var stamp: UInt64 = 0
        var waiting = true
        var encoded: Data?
        var compact: Data?
        var background: Bool { encoded?.first == 0 }
    }
    fileprivate let grid: DetailGrid
    fileprivate let patches: [Patch]
    fileprivate let order: [Int]
}

/// Called on the encoder queue only. Does not retain a capture surface and
/// does no work on the server timer or network callbacks.
public final class DetailSource {
    private var grid: DetailGrid?
    private var previous = Data()
    private var patches: [PreparedDetail.Patch] = []
    private var stamp: UInt64 = 0
    private var priority: [Int] = []
    private var lastWindow: DetailWindow?

    public init() {}

    public func reset() {
        guard grid != nil else { return }
        previous = Data()
        grid = nil
        patches = []
        lastWindow = nil
        priority = []
    }

    public func prepare(_ image: CVPixelBuffer, window: DetailWindow) -> PreparedDetail? {
        guard CVPixelBufferGetPixelFormatType(image) == kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
              let grid = DetailGrid(width:CVPixelBufferGetWidth(image),height:CVPixelBufferGetHeight(image)),
              CVPixelBufferLockBaseAddress(image,.readOnly) == kCVReturnSuccess else { reset(); return nil }
        defer { CVPixelBufferUnlockBaseAddress(image,.readOnly) }
        let pitch = CVPixelBufferGetBytesPerRowOfPlane(image,0)
        guard let base = CVPixelBufferGetBaseAddressOfPlane(image,0), pitch >= grid.width else { reset(); return nil }
        return prepare(grid:grid, pitch:pitch, base:UnsafeRawPointer(base), window:window)
    }

    public func prepare(luma: Data, grid: DetailGrid, window: DetailWindow) -> PreparedDetail? {
        guard luma.count == grid.width*grid.height else { reset(); return nil }
        return luma.withUnsafeBytes { bytes in
            prepare(grid:grid,pitch:grid.width,base:bytes.baseAddress!,window:window)
        }
    }

    private func prepare(grid g: DetailGrid, pitch: Int, base: UnsafeRawPointer, window: DetailWindow) -> PreparedDetail {
        let fresh = grid != g || lastWindow?.display != window.display
        if fresh {
            previous = Data(count:g.width*g.height)
            patches = Array(repeating:.init(), count:g.count)
            grid = g
        }
        if fresh || lastWindow != window {
            priority = Self.order(g, window.rect)
            lastWindow = window
        }
        stamp &+= 1
        let tick = stamp
        previous.withUnsafeMutableBytes { raw in
            let old = raw.baseAddress!
            for i in patches.indices {
                let t = g.tile(i)
                let dst = old+t.y*g.width+t.x, src = base+t.y*pitch+t.x
                var changed = fresh
                if !changed {
                    for j in 0..<t.h {
                        if memcmp(dst+j*g.width,src+j*pitch,t.w) != 0 { changed = true; break }
                    }
                }
                if changed {
                    patches[i] = .init(stamp:tick)
                    for j in 0..<t.h { memcpy(dst+j*g.width,src+j*pitch,t.w) }
                }
            }
        }
        // Never block a new picture waiting for a full desktop refinement.
        // Demand two consecutive identical samples and process in view order.
        var attempted = 0, made = 0
        for i in priority {
            guard patches[i].waiting, patches[i].stamp != tick else { continue }
            if attempted >= 72 || made >= ScreenDetail.maximumTiles { break }
            attempted += 1
            patches[i].waiting = false
            let t = g.tile(i)
            Self.classify(base+t.y*pitch+t.x,pitch,t.w,t.h,into:&patches[i])
            if patches[i].encoded != nil && !patches[i].background { made += 1 }
        }
        return PreparedDetail(grid:g,patches:patches,order:priority)
    }

    /// Keep validating previously sent regions outside the viewport. Only
    /// spend *new* bytes on visible content, starting near the reading point.
    private static func order(_ g: DetailGrid, _ normalized: CGRect) -> [Int] {
        let rect = normalized.applying(.init(scaleX:CGFloat(g.width),y:CGFloat(g.height)))
        var ranked = [(Int,CGFloat)]()
        for i in 0..<g.count {
            let t = g.tile(i)
            let tile = CGRect(x:t.x,y:t.y,width:t.w,height:t.h)
            guard rect.intersects(tile) else { continue }
            let dx = (tile.midX-rect.midX)/rect.width
            let dy = (tile.midY-rect.midY)/rect.height
            // A slightly wider central band completes words on a line first.
            ranked.append((i,dx*dx+dy*dy*1.6))
        }
        ranked.sort { $0.1 == $1.1 ? $0.0 < $1.0 : $0.1 < $1.1 }
        return ranked.map(\.0)
    }

    private static func classify(_ base: UnsafeRawPointer, _ pitch: Int, _ w: Int, _ h: Int,
                                 into patch: inout PreparedDetail.Patch) {
        let src = base.assumingMemoryBound(to:UInt8.self)
        var low = UInt8.max, high = UInt8.min, edges = 0, flat = 0
        var plain = true
        for j in 0..<h {
            let row = src+j*pitch
            var previous = row[0]
            for x in 0..<w {
                let value = row[x]
                low = min(low,value)
                high = max(high,value)
                if abs(Int(value)-Int(previous)) >= 15 { edges += 1 }
                if value == previous { flat += 1 }
                if value != row[0] { plain = false }
                previous = value
            }
        }
        if plain {
            patch.encoded = DetailPixels.rows((0..<DetailGrid.h).map { src[min($0,h-1)*pitch] })
            return
        }
        // Keep textured photos and smooth gradients in the colour base.
        guard Int(high)-Int(low) >= 24, edges >= 8, edges < w*h/2, flat >= w*h/3 else { return }
        var copy = Data(repeating:low,count:DetailGrid.area)
        copy.withUnsafeMutableBytes { raw in
            for j in 0..<h { memcpy(raw.baseAddress!+j*DetailGrid.w,src+j*pitch,w) }
        }
        patch.encoded = DetailPixels.encode(copy,low:low,high:high)
        if let fine = patch.encoded, fine.count > 85,
           let reduced = DetailPixels.encode(copy,low:low,high:high,compact:true),
           reduced.count*5 < fine.count*4 {
            patch.compact = reduced
        }
    }
}

/// Selection runs *after* H.264 admission and charges actual wire bytes. A
/// discarded encode can never grant reuse of its unsent pixels. Reset when a
/// send fails, the view changes screens, or the feature is not negotiated.
public struct DetailDelivery {
    private var grid: DetailGrid?
    private var sent: [UInt64] = []
    private var coarse = Set<Int>()
    private var last: UInt64 = 0
    private var noProgress = 0
    public private(set) var incomplete = false
    public init() {}

    public mutating func packet(_ sample: PreparedDetail?, serial: UInt64, budget: Int) -> ScreenDetail? {
        guard let sample, serial > last else { self = Self(); return nil }
        let g = sample.grid
        if g != grid {
            sent = Array(repeating:0,count:g.count)
            coarse.removeAll()
            grid = g
            last = 0
            noProgress = 0
        }
        let overhead = ScreenDetail.overhead(g)
        guard budget >= overhead else { self = Self(); return nil }
        var retained = Data(count:g.maskBytes)
        for i in sent.indices where sent[i] != 0 {
            if sent[i] == sample.patches[i].stamp {
                retained[i/8] |= UInt8(1 << (i%8))
            } else {
                sent[i] = 0
                coarse.remove(i)
            }
        }
        var remaining = min(ScreenDetail.maximum,budget)-overhead
        var additions = [ScreenDetail.Tile]()
        let constrained = budget < 1_600
        func room() -> Bool { remaining >= 7 && additions.count < ScreenDetail.maximumTiles }
        func add(_ i:Int, _ data:Data) {
            let tile = ScreenDetail.Tile(index:i,bytes:data)
            additions.append(tile)
            remaining -= tile.cost
        }
        // First send legible strokes. Only use the very short two-level
        // form under pressure. Don't spend bytes on a blank desktop.
        var needsText = false
        for i in sample.order where sent[i] == 0 {
            let patch = sample.patches[i]
            if patch.waiting { needsText = true; continue }
            guard let fine = patch.encoded, !patch.background else { continue }
            let small = constrained ? patch.compact : nil
            let data = small ?? fine
            guard room(), data.count+4 <= remaining else { needsText = true; continue }
            add(i,data)
            sent[i] = patch.stamp
            if small != nil { coarse.insert(i) }
        }
        // Plain pixels bordering a refined column can retain ringing from
        // the base video. Fill just those neighbours with exact row runs.
        var needsFill = false
        for i in sample.order where sent[i] == 0 && sample.patches[i].background {
            let column = i%g.columns
            let nearby = [i-1,i+1,i-g.columns,i+g.columns].contains { n in
                sent.indices.contains(n) && abs(column-n%g.columns) <= 1 &&
                    sent[n] != 0 && !sample.patches[n].background
            }
            guard nearby, let data = sample.patches[i].encoded else { continue }
            guard room(), data.count+4 <= remaining else { needsFill = true; continue }
            add(i,data)
            sent[i] = sample.patches[i].stamp
        }
        // Upgrade only after every visible word has been serviced and the
        // connection has spare capacity. Never charge for the same tile twice.
        var needsUpgrade = false
        if !needsText && !needsFill && !coarse.isEmpty && !constrained {
            for i in sample.order where coarse.contains(i) {
                guard let data = sample.patches[i].encoded else { continue }
                guard room(), data.count+4 <= remaining else { needsUpgrade = true; break }
                retained[i/8] &= ~UInt8(1 << (i%8))
                add(i,data)
                coarse.remove(i)
            }
        }
        // If nothing fits (or the only waiting tile never settles), return
        // to the normal fresh-still cadence instead of spinning forever.
        noProgress = additions.isEmpty ? min(4,noProgress+1) : 0
        incomplete = noProgress < 4 && (needsText || needsFill || needsUpgrade)
        let keep = retained.contains { $0 != 0 }
        guard keep || !additions.isEmpty else { last = 0; return nil }
        guard let result = ScreenDetail(grid:g,previous:keep ? last : 0,retained:retained,added:additions) else {
            self = Self()
            return nil
        }
        last = serial
        return result
    }
}
