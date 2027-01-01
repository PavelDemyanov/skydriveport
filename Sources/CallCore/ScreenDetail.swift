import Foundation

/// A priority hint, never a request to capture another screen or a source of
/// pointer coordinates. Coarse cells avoid sending every pixel of a pan.
public struct DetailWindow: Equatable, Sendable {
    public let display: UInt32
    private let left, top, right, bottom: UInt8
    public var rect: CGRect {
        .init(x: CGFloat(left)/128, y: CGFloat(top)/128,
              width: CGFloat(right-left)/128, height: CGFloat(bottom-top)/128)
    }
    public init?(display: UInt32, visible: CGRect) {
        guard display != 0, visible.size.width > 0, visible.size.height > 0,
              visible.origin.x.isFinite, visible.origin.y.isFinite,
              visible.minX >= 0, visible.minY >= 0,
              visible.maxX <= 1.00001, visible.maxY <= 1.00001 else { return nil }
        self.display = display
        left = UInt8(floor(visible.minX * 128))
        top = UInt8(floor(visible.minY * 128))
        right = UInt8(ceil(min(1,visible.maxX) * 128))
        bottom = UInt8(ceil(min(1,visible.maxY) * 128))
        guard right > left, bottom > top else { return nil }
    }
    public var packet: Frame {
        var data = Data()
        data.appendUInt32BE(display)
        data.append(contentsOf: [left,top,right,bottom])
        return Frame(kind: .detailWindow, payload: data)
    }
    public init?(packet: Frame) {
        let p = packet.payload
        guard packet.kind == .detailWindow, p.count == 8 else { return nil }
        let i = p.startIndex
        display = p.readUInt32BE(at:i)
        (left,top,right,bottom) = (p[i+4],p[i+5],p[i+6],p[i+7])
        guard display != 0, left < right, top < bottom, right <= 128, bottom <= 128 else { return nil }
    }
}

public struct DetailGrid: Equatable, Sendable {
    public static let w = 96, h = 48
    public static let area = w*h
    public let width, height, columns, count: Int
    public var maskBytes: Int { (count+7)/8 }
    public init?(width: Int, height: Int) {
        guard (64...2160).contains(width), (64...2160).contains(height),
              width%2 == 0, height%2 == 0, width*height <= 1536*2160 else { return nil }
        self.width = width
        self.height = height
        columns = (width+Self.w-1)/Self.w
        count = columns * ((height+Self.h-1)/Self.h)
    }
    public func tile(_ index: Int) -> (x:Int,y:Int,w:Int,h:Int) {
        let x = (index%columns)*Self.w, y = (index/columns)*Self.h
        return (x,y,min(Self.w,width-x),min(Self.h,height-y))
    }
}

/// One authenticated video envelope: length, grid, preceding *video* serial,
/// an explicit allow-list of unchanged tiles and zero or more replacements,
/// then an ordinary H.264 packet. No independent detail stream or extra clocks.
public struct ScreenDetail: Equatable, Sendable {
    public static let maximum = 8192, maximumTiles = 20
    public struct Tile: Equatable, Sendable {
        public let index: Int
        public let bytes: Data
        public var cost: Int { 4 + bytes.count }
        public init(index: Int, bytes: Data) { self.index = index; self.bytes = bytes }
    }
    public let grid: DetailGrid
    public let previous: UInt64
    public let retained: Data
    public let added: [Tile]
    public static func overhead(_ grid: DetailGrid) -> Int { 14 + grid.maskBytes }
    public var cost: Int { added.reduce(Self.overhead(grid)) { $0+$1.cost } }
    public func retains(_ index: Int) -> Bool {
        guard (0..<grid.count).contains(index) else { return false }
        return retained[retained.startIndex+index/8] & UInt8(1 << (index%8)) != 0
    }

    public init?(grid: DetailGrid, previous: UInt64, retained: Data, added: [Tile]) {
        guard retained.count == grid.maskBytes, added.count <= Self.maximumTiles else { return nil }
        self.grid = grid; self.previous = previous; self.retained = retained; self.added = added
        if grid.count%8 != 0, let last = retained.last, last >> (grid.count%8) != 0 { return nil }
        var seen = Set<Int>()
        guard added.allSatisfy({ (0..<grid.count).contains($0.index) &&
            (3...DetailGrid.area/4+3).contains($0.bytes.count) && !retains($0.index) &&
            seen.insert($0.index).inserted }), cost <= Self.maximum else { return nil }
        if previous == 0 && retained.contains(where: { $0 != 0 }) { return nil }
    }

    func wrapping(_ video: Data) -> Frame {
        var data = Data(capacity: cost+video.count)
        data.detailShort(cost)
        data.detailShort(grid.width)
        data.detailShort(grid.height)
        data.appendUInt64BE(previous)
        data.append(retained)
        for t in added {
            data.detailShort(t.index)
            data.detailShort(t.bytes.count)
            data.append(t.bytes)
        }
        data.append(video)
        return Frame(kind:.detailVideo,payload:data)
    }
    static func unpack(_ data: Data) throws -> (ScreenDetail, Data) {
        let start = data.startIndex
        guard data.count >= 25 else { throw MessageError.truncated }
        let length = data.detailNumber(start)
        guard length <= maximum, length <= data.count-11,
              let grid = DetailGrid(width:data.detailNumber(start+2),height:data.detailNumber(start+4)),
              length >= overhead(grid) else { throw MessageError.truncated }
        let previous = data.readUInt64BE(at:start+6)
        var i = start+overhead(grid)
        let retained = Data(data[start+14..<i])
        var added = [Tile]()
        let end = start+length
        while i < end {
            guard end-i >= 4, added.count < maximumTiles else { throw MessageError.truncated }
            let index = data.detailNumber(i), count = data.detailNumber(i+2)
            i += 4
            guard count <= end-i else { throw MessageError.truncated }
            added.append(Tile(index:index,bytes:Data(data[i..<i+count])))
            i += count
        }
        guard let detail = Self(grid:grid,previous:previous,retained:retained,added:added) else {
            throw MessageError.truncated
        }
        return (detail,Data(data[end...]))
    }
}
private extension Data {
    mutating func detailShort(_ number:Int) {
        append(UInt8(number >> 8)); append(UInt8(truncatingIfNeeded:number))
    }
    func detailNumber(_ i:Int) -> Int { Int(self[i])*256+Int(self[i+1]) }
}
