import CallCore
import CoreVideo
import Foundation

/// All expensive work stays on the capture queue. No capture surface escapes.
/// Values are immutable because hardware encode callbacks can arrive later.
public struct PreparedFocus: Sendable {
    let region: FocusRegion
    let stamp: UInt64
    let packed: Data
    let change: Data?
    let revision: UInt64
}

/// One coherent image of the visible desktop. The same quantizer is used on
/// the entire surface, independent of the order in which bytes are delivered.
/// No local contrast scaling or text classification. Small edits (including
/// the cursor) are relative to that image. A scroll starts a different image.
public final class FocusSource {
    private var region: FocusRegion?
    private var display: UInt32?
    private var original = Data()
    private var latest = Data()
    private var compressed: Data?
    private var delta: Data?
    private var stamp: UInt64 = 0
    private var revision: UInt64 = 0
    private var tooLarge = false
    private var settleAfter = -Double.infinity

    public init() {}

    public func reset() {
        region = nil
        display = nil
        original = Data()
        latest = Data()
        compressed = nil
        delta = nil
        tooLarge = false
        settleAfter = -Double.infinity
    }

    private func start(_ bytes: Data, at r: FocusRegion, display: UInt32) {
        region = r
        self.display = display
        original = bytes
        latest = bytes
        compressed = nil
        delta = nil
        tooLarge = false
        stamp &+= 1
        revision &+= 1
    }

    public func prepare(_ image: CVPixelBuffer, window: DetailWindow, sending: Bool, time: Double = 0) -> PreparedFocus? {
        guard CVPixelBufferGetPixelFormatType(image) == kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
              let grid = DetailGrid(width:CVPixelBufferGetWidth(image),height:CVPixelBufferGetHeight(image)),
              let request = FocusRegion(grid:grid,window:window) else { reset(); return nil }
        // Keep the entire reference while the viewer moves inside its overscan.
        // On a slow link avoid finishing a huge frame after zooming into a word.
        let r: FocusRegion
        if let prior = region, !tooLarge, display == window.display, prior.grid == grid,
           prior.covers(window.rect), !sending || request.bytes*3 >= prior.bytes*2 {
            r = prior
        } else { r = request }
        guard let raster = Self.read(image,r,prior:r == region && display == window.display ? latest:nil) else { reset(); return nil }
        return prepare(raster,at:r,display:window.display,time:time)
    }

    func prepare(_ bytes: Data, at r: FocusRegion, display: UInt32, time: Double = 0) -> PreparedFocus? {
        guard bytes.count == r.bytes, display != 0 else { reset(); return nil }
        guard r == region, self.display == display else {
            settleAfter = self.display == display && time > 0 ? time+0.16 : -Double.infinity
            start(bytes,at:r,display:display)
            return nil
        }
        // Do not compress an animation, or complete a revision for an old
        // desktop. Check both channels on the very frame that carries it.
        if bytes != latest {
            if bytes == original {
                delta = nil
            } else {
                guard Self.isSmallEdit(original,bytes),
                      let residual = FocusPixels.difference(original,bytes),
                      let packed = FocusPixels.change(residual) else {
                    // Many scrolls pause briefly between rows. Don't spend
                    // the downlink on an image that will be obsolete before
                    // it can arrive. Pointer changes do not reset this delay.
                    settleAfter = time > 0 ? time+0.32 : -Double.infinity
                    start(bytes,at:r,display:display)
                    return nil
                }
                delta = packed
            }
            latest = bytes
            revision &+= 1
        }
        guard time >= settleAfter else { return nil }
        if compressed == nil && !tooLarge {
            compressed = FocusPixels.reference(original,region:r)
            tooLarge = compressed == nil
        }
        guard let compressed else { return nil }
        return PreparedFocus(region:r,stamp:stamp,packed:compressed,change:delta,revision:revision)
    }

    private static func isSmallEdit(_ a: Data, _ b: Data) -> Bool {
        guard a.count == b.count else { return false }
        let limit = min(36_000,max(4096,a.count/33))
        return a.withUnsafeBytes { p in
            b.withUnsafeBytes { q in
                let l = p.baseAddress!.assumingMemoryBound(to:UInt8.self)
                let r = q.baseAddress!.assumingMemoryBound(to:UInt8.self)
                var n = 0
                for i in 0..<p.count where l[i] != r[i] {
                    n += 1
                    if n > limit { return false }
                }
                return true
            }
        }
    }

    private static func read(_ image: CVPixelBuffer, _ r: FocusRegion, prior: Data?) -> Data? {
        guard CVPixelBufferGetPlaneCount(image) == 2,
              CVPixelBufferLockBaseAddress(image,.readOnly) == kCVReturnSuccess else { return nil }
        defer { CVPixelBufferUnlockBaseAddress(image,.readOnly) }
        var result = Data(count:r.bytes)
        let success = (prior ?? Data()).withUnsafeBytes { previous in
            result.withUnsafeMutableBytes { raw -> Bool in
                for plane in 0...1 {
                    let pitch = CVPixelBufferGetBytesPerRowOfPlane(image,plane)
                    guard let src = CVPixelBufferGetBaseAddressOfPlane(image,plane),
                          pitch >= r.x+r.width, CVPixelBufferGetHeightOfPlane(image,plane) >= (r.y+r.height)>>plane
                    else { return false }
                    let base = src.assumingMemoryBound(to:UInt8.self) + (r.y>>plane)*pitch + r.x
                    let dest = raw.baseAddress!.assumingMemoryBound(to:UInt8.self) + plane*r.width*r.height
                    let old = previous.count == r.bytes ? previous.baseAddress?.assumingMemoryBound(to:UInt8.self) : nil
                    for y in 0..<(r.height>>plane) {
                        let row = base + y*pitch
                        let out = dest + y*r.width
                        // Ignore noise in two low bits, including the chroma planes.
                        // Round once across the whole crop. No per-block palettes.
                        if let old {
                            // Reject one-unit dither crossing a quantization edge.
                            // Always compare to the transmitted level, not the last
                            // raw sample. A slow fade therefore cannot go unnoticed.
                            let priorRow = old + plane*r.width*r.height + y*r.width
                            for x in 0..<r.width {
                                let n = Int(row[x])
                                out[x] = abs(n-Int(priorRow[x])) <= 3 ? priorRow[x] : UInt8(min(252,n+2)) & 0xfc
                            }
                        } else {
                            for x in 0..<r.width { out[x] = UInt8(min(252,Int(row[x])+2)) & 0xfc }
                        }
                    }
                }
                return true
            }
        }
        return success ? result : nil
    }
}

/// Reliable ordered transport. Once the reference has arrived, unchanged
/// frames cost just one header. A new picture cancels all unsent old edits.
/// The phone must finish a whole reference/revision before it may render it.
public struct FocusDelivery {
    private var stamp: UInt64 = 0
    private var reference: UInt64 = 0
    private var revision: UInt64 = 0
    private var changeStamp: UInt64 = 0
    private var sent = 0
    private var changed = 0
    private var emptySamples = 0
    private var last: UInt64 = 0
    public private(set) var incomplete = false
    public init() {}

    public mutating func packet(_ sample: PreparedFocus?, serial: UInt64, budget: Int) -> FocusFragment? {
        guard serial > last, budget >= 0 else { return nil }
        last = serial
        guard let sample else {
            // Animated or very large images still get fresh video. Avoid
            // forcing extra screenshots forever on an incompressible view.
            emptySamples = min(6,emptySamples+1)
            incomplete = emptySamples < 6
            return nil
        }
        emptySamples = 0
        if stamp != sample.stamp || reference == 0 {
            stamp = sample.stamp
            reference = serial
            sent = 0
            changeStamp = 0
            changed = 0
        }
        let room = min(FocusFragment.maximum,budget)-FocusFragment.header
        incomplete = true
        guard room >= 0 else { return nil }
        let editing = sent == sample.packed.count && sample.change != nil
        if editing && changeStamp != sample.revision {
            changeStamp = sample.revision
            revision = serial
            changed = 0
        }
        let data = editing ? (sample.change ?? sample.packed) : sample.packed
        let offset = editing ? changed : sent
        let end = offset + min(room, data.count-offset)
        let current = end == data.count && (editing || sample.change == nil)
        guard let packet = FocusFragment(region:sample.region, reference:reference,
            revision:editing ? revision : reference,offset:offset,total:data.count,
            bytes:Data(data[offset..<end]),present:current) else { return nil }
        if editing { changed = end } else { sent = end }
        incomplete = !current
        return packet
    }
}
