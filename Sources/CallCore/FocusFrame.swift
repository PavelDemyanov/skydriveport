import Compression
import Foundation

/// A rectangular crop in the original NV12 coordinate space. Both ends are
/// chroma-aligned. Only a crop covering the *entire* current viewport is shown.
public struct FocusRegion: Equatable, Sendable {
    public let grid: DetailGrid
    public let x, y, width, height: Int
    public var bytes: Int { width * height * 3 / 2 }

    public init?(grid: DetailGrid, x: Int, y: Int, width: Int, height: Int) {
        guard x >= 0, y >= 0, width > 0, height > 0,
              width <= grid.width, height <= grid.height,
              x <= grid.width-width, y <= grid.height-height,
              (x | y | width | height) & 1 == 0 else { return nil }
        self.grid = grid
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }

    public init?(grid: DetailGrid, window: DetailWindow) {
        let r = window.rect
        // A little overscan absorbs changes in normalized rounding and small pans.
        let left = max(0, Int(floor(r.minX*CGFloat(grid.width))) - 20) & ~1
        let top = max(0, Int(floor(r.minY*CGFloat(grid.height))) - 20) & ~1
        let right = min(grid.width, Int(ceil(r.maxX*CGFloat(grid.width))) + 21) & ~1
        let bottom = min(grid.height, Int(ceil(r.maxY*CGFloat(grid.height))) + 21) & ~1
        self.init(grid:grid, x:left, y:top, width:right-left, height:bottom-top)
    }

    public func covers(_ rect: CGRect) -> Bool {
        guard !rect.isEmpty, !rect.isNull else { return false }
        let w = CGFloat(grid.width), h = CGFloat(grid.height)
        return rect.minX*w >= CGFloat(x)-0.001 && rect.minY*h >= CGFloat(y)-0.001 &&
            rect.maxX*w <= CGFloat(x+width)+0.001 && rect.maxY*h <= CGFloat(y+height)+0.001
    }
}

/// A fragment travels INSIDE a fresh video frame. Its bytes never reach the
/// display by themselves. A revision is relative to the original reference,
/// not the last image seen by the decoder. A missed intermediate revision
/// cannot accumulate errors, mix two screens or leave an old pointer behind.
public struct FocusFragment: Equatable, Sendable {
    public static let maxBytes = 384 * 1024
    public static let maximum = 8192
    public static let header = 39
    public let region: FocusRegion
    public let reference, revision: UInt64
    public let offset, total: Int
    public let bytes: Data
    public let present: Bool
    public var cost: Int { Self.header + bytes.count }
    public var isReference: Bool { revision == reference }

    public init?(region: FocusRegion, reference: UInt64, revision: UInt64, offset: Int,
                 total: Int, bytes: Data, present: Bool) {
        guard reference > 0, revision >= reference,
              (1...Self.maxBytes).contains(total), (0...total).contains(offset),
              bytes.count <= Self.maximum-Self.header, bytes.count <= total-offset,
              !bytes.isEmpty || present, !present || offset+bytes.count == total else { return nil }
        self.region = region
        self.reference = reference
        self.revision = revision
        self.offset = offset
        self.total = total
        self.bytes = bytes
        self.present = present
    }

    func wrapping(_ video: Data) -> Frame {
        var data = Data(capacity:cost + video.count)
        for n in [cost, region.grid.width, region.grid.height, region.x, region.y, region.width, region.height] {
            data.append(UInt8(n >> 8))
            data.append(UInt8(truncatingIfNeeded:n))
        }
        data.appendUInt64BE(reference)
        data.appendUInt64BE(revision)
        data.appendUInt32BE(UInt32(offset))
        data.appendUInt32BE(UInt32(total))
        data.append(present ? 1:0)
        data.append(bytes)
        data.append(video)
        return Frame(kind:.focusVideo,payload:data)
    }

    static func unpack(_ data: Data) throws -> (FocusFragment, Data) {
        let i = data.startIndex
        guard data.count >= Self.header+11 else { throw MessageError.truncated }
        func short(_ n:Int) -> Int { Int(data[i+n])*256 + Int(data[i+n+1]) }
        let length = short(0)
        guard (Self.header...maximum).contains(length), length <= data.count-11,
              data[i+38] <= 1, let grid = DetailGrid(width:short(2),height:short(4)),
              let region = FocusRegion(grid:grid,x:short(6),y:short(8),width:short(10),height:short(12)),
              let f = Self(region:region,reference:data.readUInt64BE(at:i+14),
                           revision:data.readUInt64BE(at:i+22),offset:Int(data.readUInt32BE(at:i+30)),
                           total:Int(data.readUInt32BE(at:i+34)),bytes:Data(data[i+header..<i+length]),
                           present:data[i+38] == 1) else { throw MessageError.truncated }
        return (f,Data(data[(i+length)...]))
    }
}

public enum FocusPixels {
    public static func pack(_ data: Data, limit: Int = FocusFragment.maxBytes) -> Data? {
        guard !data.isEmpty, data.count <= 1536*2160*3/2, limit > 0 else { return nil }
        let cap = min(FocusFragment.maxBytes,limit,data.count+1024)
        var encoded = Data(count:cap)
        let n = encoded.withUnsafeMutableBytes { dst in
            data.withUnsafeBytes { src in
                compression_encode_buffer(dst.baseAddress!.assumingMemoryBound(to:UInt8.self),cap,
                    src.baseAddress!.assumingMemoryBound(to:UInt8.self),src.count,nil,COMPRESSION_LZFSE)
            }
        }
        guard n > 0 else { return nil }
        encoded.count = n
        return encoded
    }

    // Four scanlines interleaved by column keep repeated vertical strokes
    // close in LZFSE's dictionary. This is a byte permutation only.
    private static func interleave(_ data: Data, width: Int, reverse: Bool) -> Data {
        var result = Data(count:data.count)
        result.withUnsafeMutableBytes { raw in
            data.withUnsafeBytes { input in
                let src = input.baseAddress!.assumingMemoryBound(to:UInt8.self)
                let dst = raw.baseAddress!.assumingMemoryBound(to:UInt8.self)
                let group = 4*width
                let end = input.count - input.count % group
                for pos in stride(from:0,to:end,by:group) {
                    if reverse {
                        for i in 0..<width {
                            dst[pos+i] = src[pos+i*4]
                            dst[pos+width+i] = src[pos+i*4+1]
                            dst[pos+width*2+i] = src[pos+i*4+2]
                            dst[pos+width*3+i] = src[pos+i*4+3]
                        }
                    } else {
                        for i in 0..<width {
                            dst[pos+i*4] = src[pos+i]
                            dst[pos+i*4+1] = src[pos+width+i]
                            dst[pos+i*4+2] = src[pos+width*2+i]
                            dst[pos+i*4+3] = src[pos+width*3+i]
                        }
                    }
                }
                if end < input.count { memcpy(dst+end,src+end,input.count-end) }
            }
        }
        return result
    }

    public static func reference(_ bytes: Data, region: FocusRegion) -> Data? {
        guard bytes.count == region.bytes else { return nil }
        return pack(interleave(bytes,width:region.width,reverse:false))
    }

    // For a small cursor, packing megabytes of zeroes would cost more than
    // the cursor itself. Sparse spans use an absolute start and a bounded
    // byte count. They are never applied unless the whole revision is valid.
    private static let spanLimit = 96*1024
    public static func change(_ residual: Data) -> Data? {
        guard !residual.isEmpty, residual.count <= 1536*2160*3/2 else { return nil }
        var runs = Data()
        let ok = residual.withUnsafeBytes { raw -> Bool in
            let src = raw.baseAddress!.assumingMemoryBound(to:UInt8.self)
            var cursor = 0
            while cursor < raw.count {
                if src[cursor] == 0 { cursor += 1; continue }
                let start = cursor
                var end = start+1
                cursor += 1
                while cursor < min(start+255,raw.count) && cursor-end < 6 {
                    if src[cursor] != 0 { end = cursor+1 }
                    cursor += 1
                }
                guard runs.count+5+end-start <= spanLimit else { return false }
                runs.appendUInt32BE(UInt32(start))
                runs.append(UInt8(end-start))
                runs.append(src+start,count:end-start)
            }
            return true
        }
        guard ok, !runs.isEmpty, let body = pack(runs,limit:12_288) else { return nil }
        var payload = Data()
        payload.appendUInt32BE(UInt32(runs.count))
        payload.append(body)
        return payload
    }

    static func applying(_ bytes: Data, to reference: Data) -> Data? {
        guard bytes.count > 4, bytes.count <= 12_292 else { return nil }
        let length = Int(bytes.readUInt32BE(at:bytes.startIndex))
        guard (6...spanLimit).contains(length),
              let runs = unpack(Data(bytes.dropFirst(4)),size:length) else { return nil }
        var pixels = reference
        let valid = pixels.withUnsafeMutableBytes { raw -> Bool in
            let dst = raw.baseAddress!.assumingMemoryBound(to:UInt8.self)
            var i = 0, end = 0
            while i < runs.count {
                guard runs.count-i >= 6 else { return false }
                let start = Int(runs.readUInt32BE(at:i))
                let count = Int(runs[i+4])
                i += 5
                guard start >= end, count > 0, count <= runs.count-i,
                      start <= raw.count-count else { return false }
                for j in 0..<count { dst[start+j] ^= runs[i+j] }
                end = start+count
                i += count
            }
            return true
        }
        return valid ? pixels : nil
    }

    static func decodeReference(_ data: Data, region: FocusRegion) -> Data? {
        guard let raster = unpack(data,size:region.bytes) else { return nil }
        return interleave(raster,width:region.width,reverse:true)
    }

    private static func unpack(_ data: Data, size: Int) -> Data? {
        guard !data.isEmpty, data.count <= FocusFragment.maxBytes else { return nil }
        // One sentinel byte detects even a one-byte overrun of the predicted raster.
        var decoded = Data(count:size+1)
        let n = decoded.withUnsafeMutableBytes { dst in
            data.withUnsafeBytes { src in
                compression_decode_buffer(dst.baseAddress!.assumingMemoryBound(to:UInt8.self),size+1,
                    src.baseAddress!.assumingMemoryBound(to:UInt8.self),src.count,nil,COMPRESSION_LZFSE)
            }
        }
        guard n == size else { return nil }
        decoded.count = size
        return decoded
    }

    /// Bytewise difference in both planes, including chroma. The same operation
    /// restores a replacement raster without changing the reference in place.
    public static func difference(_ a: Data, _ b: Data) -> Data? {
        guard !a.isEmpty, a.count == b.count else { return nil }
        var result = Data(count:a.count)
        result.withUnsafeMutableBytes { dest in
            a.withUnsafeBytes { p in
                b.withUnsafeBytes { q in
                    let out = dest.baseAddress!.assumingMemoryBound(to:UInt8.self)
                    let lhs = p.baseAddress!.assumingMemoryBound(to:UInt8.self)
                    let rhs = q.baseAddress!.assumingMemoryBound(to:UInt8.self)
                    for i in 0..<p.count { out[i] = lhs[i] ^ rhs[i] }
                }
            }
        }
        return result
    }
}

public struct FocusReceiver {
    public struct Layer: Sendable {
        public let region: FocusRegion
        public let pixels: Data
    }
    private var reference: UInt64 = 0
    private var revision: UInt64 = 0
    private var size = 0
    private var assembling = Data()
    private var base: Layer?
    private var edited: Layer?
    private var region: FocusRegion?
    private var last: UInt64 = 0
    public init() {}

    /// Consume every fragment in transport order, even while the video decoder
    /// waits for an IDR. An absent fragment never means "reuse the last frame".
    public mutating func receive(_ f: FocusFragment?, serial: UInt64) -> Layer? {
        guard serial > last else { return nil }
        last = serial
        guard let f, f.reference <= f.revision, f.revision <= serial else { return nil }
        if f.reference != reference {
            guard f.reference > reference, f.isReference, f.offset == 0 else { return nil }
            reference = f.reference
            revision = 0
            region = f.region
            base = nil
            edited = nil
        }
        guard f.region == region else { return nil }
        // The reference itself becomes current again when a caret vanishes.
        if f.isReference, let base {
            guard f.bytes.isEmpty, f.present else { return nil }
            return base
        }
        guard f.isReference || base != nil else { return nil }
        if f.revision != revision {
            guard f.revision > revision, f.offset == 0 else { return nil }
            revision = f.revision
            size = f.total
            assembling = Data()
            edited = nil
        }
        guard f.total == size else { return nil }
        if let edited { return f.present && f.bytes.isEmpty ? edited : nil }
        guard f.offset == assembling.count, !f.bytes.isEmpty else { return nil }
        assembling.append(f.bytes)
        guard assembling.count == size else { return nil }
        defer { assembling = Data() }
        if f.isReference {
            guard let pixels = FocusPixels.decodeReference(assembling,region:f.region) else { return nil }
            base = Layer(region:f.region,pixels:pixels)
            return f.present ? base : nil
        }
        guard let base, let raster = FocusPixels.applying(assembling,to:base.pixels) else { return nil }
        edited = Layer(region:f.region,pixels:raster)
        return f.present ? edited : nil
    }
}
