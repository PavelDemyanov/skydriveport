import Compression
import Foundation
import VideoToolbox

/// Adaptive luma only. The video always supplies colour and live motion.
/// 0 = solid scanline runs, 1 = two local levels, 2 = four local levels.
/// Every patch expands to exactly one fixed-size plane, including edge padding.
public enum DetailPixels {
    private static let packed = DetailGrid.area/4

    /// A short, exact companion for blank spaces between columns. H.264
    /// ringing can otherwise leave a ghost of the adjacent letter here.
    public static func rows(_ values: [UInt8]) -> Data? {
        guard values.count == DetailGrid.h else { return nil }
        var encoded = Data([0])
        var start = 0
        for end in 1...values.count where end == values.count || values[end] != values[start] {
            encoded.append(UInt8(end-start))
            encoded.append(values[start])
            start = end
        }
        guard encoded.count <= 25 else { return nil }
        return encoded
    }

    // A table often alternates two similar row backgrounds. A four-level
    // palette alone would flatten both to one shade and expose tile borders.
    // Send short vertical runs only where one extreme dominates every row.
    private static func background(_ source:Data, low:UInt8, high:UInt8) -> (UInt8,Data)? {
        let span = Int(high)-Int(low)
        guard span >= 72 else { return nil }
        return source.withUnsafeBytes { bytes in
            let src = bytes.bindMemory(to:UInt8.self)
            var rows = [UInt8]()
            var light:Bool?
            var varied = false
            let margin = min(19,span/6)
            for y in 0..<DetailGrid.h {
                let start = y*DetailGrid.w
                var candidate = src[start], count = 0
                for x in 0..<DetailGrid.w {
                    let v = src[start+x]
                    if count == 0 { candidate = v }
                    count += candidate == v ? 1 : -1
                }
                let nearWhite = Int(high)-Int(candidate) <= margin
                guard (nearWhite || Int(candidate)-Int(low) <= margin),
                      light == nil || light == nearWhite else { return nil }
                light = nearWhite
                varied = varied || candidate != (nearWhite ? high:low)
                rows.append(candidate)
            }
            guard varied, let runs = self.rows(rows), runs.count <= 13 else { return nil }
            return (light == true ? 8:4,Data(runs.dropFirst()))
        }
    }

    public static func encode(_ source: Data, low: UInt8, high: UInt8, compact: Bool = false) -> Data? {
        guard source.count == DetailGrid.area, Int(high)-Int(low) >= 24 else { return nil }
        let range = Int(high)-Int(low)
        let threshold0 = Int(low)+(range+3)/6
        let threshold1 = Int(low)+(range+1)/2
        let threshold2 = Int(low)+(5*range+3)/6
        var indices = [UInt8](repeating:0,count:256)
        if compact {
            for i in threshold1...255 { indices[i] = 1 }
        } else {
            for i in threshold0..<threshold1 { indices[i] = 1 }
            for i in threshold1..<threshold2 { indices[i] = 2 }
            for i in threshold2...255 { indices[i] = 3 }
        }
        let count = compact ? packed/2 : packed
        var codes = [UInt8](repeating:0,count:count)
        source.withUnsafeBytes { src in
            let bytes = src.bindMemory(to:UInt8.self)
            for i in 0..<count {
                let j = i * (compact ? 8:4)
                if compact {
                    var byte:UInt8 = 0
                    for bit in 0..<8 { byte |= indices[Int(bytes[j+bit])] << bit }
                    codes[i] = byte
                } else {
                    let l = indices[Int(bytes[j])] | (indices[Int(bytes[j+1])] << 2)
                    let r = indices[Int(bytes[j+2])] | (indices[Int(bytes[j+3])] << 2)
                    codes[i] = l | r << 4
                }
            }
        }
        // Avoid spending bandwidth on incompressible noise or photographs.
        var out = [UInt8](repeating:0,count:count*3/4)
        let n = compression_encode_buffer(&out,count*3/4,&codes,count,nil,COMPRESSION_ZLIB)
        guard n > 0 else { return nil }
        let kind:UInt8 = compact ? 1:2
        var data = Data([kind,low,high])
        if let (side,runs) = background(source,low:low,high:high) {
            data[0] |= side
            data.append(UInt8(runs.count))
            data.append(runs)
        }
        data.append(contentsOf:out.prefix(n))
        return data
    }

    public static func decode(_ encoded: Data) -> Data? {
        guard (3...packed+3).contains(encoded.count), let tag = encoded.first else { return nil }
        let kind = tag & 3, side = tag & ~3
        guard side == 0 || side == 4 || side == 8 else { return nil }
        let i = encoded.startIndex
        if kind == 0 {
            guard side == 0, encoded.count <= 25, encoded.count%2 == 1 else { return nil }
            var data = Data(capacity:DetailGrid.area)
            for j in stride(from:i+1,to:encoded.endIndex,by:2) {
                let size = Int(encoded[j])*DetailGrid.w
                guard size > 0, size <= DetailGrid.area-data.count else { return nil }
                data.append(Data(repeating:encoded[j+1],count:size))
            }
            return data.count == DetailGrid.area ? data:nil
        }
        guard kind == 1 || kind == 2, encoded.count > 3 else { return nil }
        let low = Int(encoded[i+1]), high = Int(encoded[i+2])
        guard high-low >= 24 else { return nil }
        var start = 3
        var backgrounds = [UInt8]()
        if side != 0 {
            let length = Int(encoded[i+3])
            guard (2...12).contains(length), length%2 == 0, encoded.count > 4+length else { return nil }
            for j in stride(from:i+4,to:i+4+length,by:2) {
                let repeats = Int(encoded[j]), value = encoded[j+1]
                guard repeats > 0, repeats <= DetailGrid.h-backgrounds.count,
                      abs(Int(value)-(side == 4 ? low:high)) <= 19 else { return nil }
                backgrounds.append(contentsOf:repeatElement(value,count:repeats))
            }
            guard backgrounds.count == DetailGrid.h else { return nil }
            start = 4+length
        }
        let count = kind == 1 ? packed/2:packed
        // One sentinel byte also rejects streams expanding beyond a tile.
        var codes = [UInt8](repeating:0,count:count+1)
        let n = encoded.withUnsafeBytes { raw in
            compression_decode_buffer(&codes,count+1,raw.baseAddress!.assumingMemoryBound(to:UInt8.self)+start,
                                      raw.count-start,nil,COMPRESSION_ZLIB)
        }
        guard n == count else { return nil }
        let palette = [UInt8(low),UInt8(low+(high-low+1)/3),UInt8(high-(high-low+1)/3),UInt8(high)]
        var data = Data(count:DetailGrid.area)
        data.withUnsafeMutableBytes { raw in
            let bytes = raw.bindMemory(to:UInt8.self)
            for i in 0..<count {
                let c = codes[i]
                if kind == 1 {
                    for bit in 0..<8 { bytes[8*i+bit] = (c >> bit)&1 == 0 ? UInt8(low):UInt8(high) }
                } else {
                    bytes[4*i] = palette[Int(c&3)]
                    bytes[4*i+1] = palette[Int((c>>2)&3)]
                    bytes[4*i+2] = palette[Int((c>>4)&3)]
                    bytes[4*i+3] = palette[Int(c>>6)]
                }
            }
            if !backgrounds.isEmpty {
                let extreme = UInt8(side == 4 ? low:high)
                for y in 0..<DetailGrid.h where backgrounds[y] != extreme {
                    let offset = y*DetailGrid.w
                    for x in offset..<offset+DetailGrid.w where bytes[x] == extreme { bytes[x] = backgrounds[y] }
                }
            }
        }
        return data
    }
}

/// One decoder per display. Consume metadata in ordered wire sequence even
/// when VideoToolbox is recovering. Never carry pixels over a missing link.
public struct DetailReceiver {
    public struct Layer: Sendable {
        public let grid: DetailGrid
        public let tiles: [Data?]
        public var tileCount: Int { tiles.reduce(0) { $0 + ($1 == nil ? 0 : 1) } }
    }
    private var grid: DetailGrid?
    private var serial: UInt64 = 0
    private var tiles: [Data?] = []
    public init() {}
    public mutating func receive(_ detail: ScreenDetail?, serial next: UInt64) -> Layer? {
        guard let detail, next > 0, next > serial, detail.previous < next else {
            self = Self()
            return nil
        }
        if detail.previous != serial || detail.grid != grid {
            tiles = Array(repeating:nil,count:detail.grid.count)
        } else {
            for i in tiles.indices where !detail.retains(i) { tiles[i] = nil }
        }
        grid = detail.grid
        serial = next
        for t in detail.added { tiles[t.index] = DetailPixels.decode(t.bytes) }
        guard tiles.contains(where:{ $0 != nil }) else { return nil }
        return Layer(grid:detail.grid,tiles:tiles)
    }
}

/// Upscale a fresh decoded base into a separate NV12 surface. Never overwrite
/// decoder references, the previous drawable, or the original chroma plane.
public final class DetailPainter: @unchecked Sendable {
    private let lock = NSLock()
    private var session: VTPixelTransferSession?
    private var pool: CVPixelBufferPool?
    private var grid: DetailGrid?
    public init() {}
    deinit { if let session { VTPixelTransferSessionInvalidate(session) } }

    public func render(_ input: CVPixelBuffer, layer: DetailReceiver.Layer?) -> CVPixelBuffer {
        guard let layer else { return input }
        return render(input,grid:layer.grid) { image in
            let pitch = CVPixelBufferGetBytesPerRowOfPlane(image,0)
            let g = layer.grid
            guard let base = CVPixelBufferGetBaseAddressOfPlane(image,0), pitch >= g.width else { return false }
            for (i,tile) in layer.tiles.enumerated() {
                guard let tile else { continue }
                let rect = g.tile(i)
                tile.withUnsafeBytes { bytes in
                    var src = bytes.baseAddress!
                    var dst = base + rect.y*pitch + rect.x
                    for _ in 0..<rect.h {
                        memcpy(dst,src,rect.w)
                        src += DetailGrid.w
                        dst += pitch
                    }
                }
            }
            return true
        }
    }

    /// The new path never combines independent blocks. Both colour planes
    /// come from the same complete, verified region as the current base.
    public func render(_ input: CVPixelBuffer, focus: FocusReceiver.Layer) -> CVPixelBuffer? {
        let r = focus.region
        guard focus.pixels.count == r.bytes else { return nil }
        let result = render(input,grid:r.grid) { image in
            guard CVPixelBufferGetPlaneCount(image) == 2 else { return false }
            return focus.pixels.withUnsafeBytes { source in
                for plane in 0...1 {
                    let pitch = CVPixelBufferGetBytesPerRowOfPlane(image,plane)
                    guard pitch >= r.x+r.width, let base = CVPixelBufferGetBaseAddressOfPlane(image,plane),
                          CVPixelBufferGetHeightOfPlane(image,plane) >= (r.y+r.height)>>plane else { return false }
                    let src = source.baseAddress! + plane*r.width*r.height
                    let dest = base + (r.y>>plane)*pitch + r.x
                    for y in 0..<(r.height>>plane) { memcpy(dest+y*pitch,src+y*r.width,r.width) }
                }
                return true
            }
        }
        return result === input ? nil : result
    }

    private func render(_ input: CVPixelBuffer, grid g: DetailGrid,
                        update: (CVPixelBuffer) -> Bool) -> CVPixelBuffer {
        let width = CVPixelBufferGetWidth(input), height = CVPixelBufferGetHeight(input)
        let ratio = Double(width*g.height)/Double(max(1,height*g.width))
        guard (0.98...1.02).contains(ratio), g.width >= width, g.height >= height,
              CVPixelBufferGetPixelFormatType(input) == kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange else { return input }
        return lock.withLock {
            if session == nil {
                guard VTPixelTransferSessionCreate(allocator:nil,pixelTransferSessionOut:&session) == noErr else { return input }
            }
            if pool == nil || grid != g {
                let options: [CFString:Any] = [
                    kCVPixelBufferWidthKey:g.width,kCVPixelBufferHeightKey:g.height,
                    kCVPixelBufferIOSurfacePropertiesKey:[:] as [String:Any],
                    kCVPixelBufferMetalCompatibilityKey:true,
                    kCVPixelBufferPixelFormatTypeKey:kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
                ]
                guard CVPixelBufferPoolCreate(nil,nil,options as CFDictionary,&pool) == kCVReturnSuccess else { return input }
                grid = g
            }
            let aux = [kCVPixelBufferPoolAllocationThresholdKey:5] as CFDictionary
            var image: CVPixelBuffer?
            guard let session, let pool,
                  CVPixelBufferPoolCreatePixelBufferWithAuxAttributes(nil,pool,aux,&image) == kCVReturnSuccess,
                  let image, VTPixelTransferSessionTransferImage(session,from:input,to:image) == noErr,
                  CVPixelBufferLockBaseAddress(image,[]) == kCVReturnSuccess else { return input }
            defer { CVPixelBufferUnlockBaseAddress(image,[]) }
            return update(image) ? image : input
        }
    }
}
