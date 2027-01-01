import CallCore
import Compression
import Foundation
import Testing
import VideoToolbox

@Suite struct ScreenDetailTests {
    private let g = DetailGrid(width:192,height:96)!
    private let pixels = Data(repeating:32,count:DetailGrid.area)

    @Test func windowRoundsOutwardAndAcceptsOnlyTheDisplayUnitSquare() throws {
        let target = CGRect(x:0.183,y:0.201,width:0.625,height:0.625)
        let hint = try #require(DetailWindow(display:142,visible:target))
        #expect(hint.rect.contains(target))
        #expect(hint.packet.payload.count == 8)
        let slice = (Data([1])+hint.packet.payload).dropFirst()
        #expect(DetailWindow(packet:Frame(kind:.detailWindow,payload:slice)) == hint)
        #expect(DetailWindow(packet:Frame(kind:.video,payload:slice)) == nil)
        #expect(DetailWindow(packet:Frame(kind:.detailWindow,payload:slice.dropLast())) == nil)
        #expect(DetailWindow(display:0,visible:target) == nil)
        for rect in [CGRect.null,.infinite,.zero,CGRect(x:CGFloat.nan,y:0,width:1,height:1),
                     CGRect(x:0.6,y:0,width:-0.2,height:0.2),CGRect(x:0.99,y:0,width:0.2,height:0.2)] {
            #expect(DetailWindow(display:1,visible:rect) == nil)
        }
        for last:UInt8 in [0,129,255] {
            var raw = hint.packet.payload
            raw[7] = last
            #expect(DetailWindow(packet:Frame(kind:.detailWindow,payload:raw)) == nil)
        }
    }

    @Test func gridHandlesPortraitAndPartialEdgesWithoutExtraColumns() throws {
        let grid = try #require(DetailGrid(width:98,height:100))
        #expect(grid.columns == 2 && grid.count == 6 && grid.maskBytes == 1)
        let tile = grid.tile(5)
        #expect(tile.x == 96 && tile.y == 96 && tile.w == 2 && tile.h == 4)
        #expect(DetailGrid(width:1536,height:2160) != nil)
        #expect(DetailGrid(width:1535,height:960) == nil)
        #expect(DetailGrid(width:Int.max,height:2) == nil)
        #expect(DetailGrid(width:2160,height:2160) == nil)
    }

    @Test func paletteAndBoundedDecompression() throws {
        let values = Data((0..<DetailGrid.area).map { [UInt8(32),92,152,212][$0%4] })
        let bytes = try #require(DetailPixels.encode(values,low:32,high:212))
        #expect(DetailPixels.decode((Data([0])+bytes).dropFirst()) == values)
        #expect(DetailPixels.encode(values,low:60,high:67) == nil)
        #expect(DetailPixels.encode(values.dropLast(),low:32,high:212) == nil)
        #expect(DetailPixels.decode(Data([250,20,255])) == nil)
        #expect(DetailPixels.decode(Data([16,235,0])) == nil)
        for n in [DetailGrid.area/4-1,DetailGrid.area/4+1,DetailGrid.area*16] {
            let input = [UInt8](repeating:0,count:n)
            var output = [UInt8](repeating:0,count:1024)
            let count = compression_encode_buffer(&output,1024,input,n,nil,COMPRESSION_ZLIB)
            #expect(count > 0)
            #expect(DetailPixels.decode(Data([2,16,235])+output.prefix(count)) == nil)
        }
    }

    @Test func alternatingBackgroundKeepsTheOriginalRowsOnBothThemes() throws {
        for reverse in [false,true] {
            var samples = Data()
            for y in 0..<DetailGrid.h {
                let bg:UInt8 = y < 24 ? 30:42
                for x in 0..<DetailGrid.w {
                    let value:UInt8 = x%9 < 2 ? 218:bg
                    samples.append(reverse ? 250-value:value)
                }
            }
            for compact in [true,false] {
                let packet = try #require(DetailPixels.encode(samples,low:reverse ? 32:30,
                                                           high:reverse ? 220:218,compact:compact))
                #expect(DetailPixels.decode(packet) == samples)
                #expect((packet[0] & 12) == (reverse ? 8:4))
                for (offset,byte) in [(0,UInt8(0xff)),(3,255),(3,3),(4,0),(4,48),(5,112)] {
                    var invalid = packet
                    invalid[offset] = byte
                    #expect(DetailPixels.decode(invalid) == nil)
                }
            }
        }
    }

    @Test func compactLumaAndFlatRowsHaveStrictBoundaries() throws {
        let values = Data((0..<DetailGrid.area).map { $0%7 == 0 ? UInt8(213):UInt8(35) })
        let compact = try #require(DetailPixels.encode(values,low:35,high:213,compact:true))
        #expect(DetailPixels.decode(compact) == values)
        #expect(DetailPixels.decode(Data([2])+compact.dropFirst()) == nil)
        let rows = Array(repeating:UInt8(30),count:32)+Array(repeating:UInt8(42),count:16)
        let stripe = try #require(DetailPixels.rows(rows))
        #expect(stripe.count == 5)
        #expect(DetailPixels.decode(stripe) == Data(rows.flatMap { [UInt8](repeating:$0,count:DetailGrid.w) }))
        #expect(DetailPixels.rows([]) == nil)
        for value:[UInt8] in [[0,47,19],[0,49,20],[0,0,24],[0,48,90,1],[9,16,235,0]] {
            #expect(DetailPixels.decode(Data(value)) == nil)
        }
    }

    @Test func backwardCompatibleEnvelopeAndSlicedInput() throws {
        var video = VideoPacket(isKeyframe:true,presentationMicros:105,parameterSets:[Data([4]),Data([7])],avccData:Data([9]))
        let base = video.frame
        #expect(base.kind == .video)
        #expect(try VideoPacket(frame:base) == video)
        let tile = ScreenDetail.Tile(index:2,bytes:try #require(DetailPixels.encode(pixels,low:32,high:221)))
        let info = try #require(ScreenDetail(grid:g,previous:103,retained:Data([2]),added:[tile]))
        video.detail = info
        let wire = video.frame
        #expect(wire.kind == .detailVideo && wire.payload.count == info.cost+base.payload.count)
        #expect(try VideoPacket(frame:Frame.parse(wire.serialized())) == video)
        #expect(try VideoPacket(frame:Frame(kind:.detailVideo,payload:(Data([99])+wire.payload).dropFirst())) == video)
        for n in 0..<wire.payload.count {
            #expect(throws:MessageError.self) {
                try VideoPacket(frame:Frame(kind:.detailVideo,payload:wire.payload.prefix(n)))
            }
        }
        for (i,b) in [(0,UInt8(255)),(1,0),(2,255),(3,1),(14,4),(15,255),(17,255)] {
            var invalid = wire.payload
            invalid[i] = b
            #expect(throws:MessageError.self) { try VideoPacket(frame:Frame(kind:.detailVideo,payload:invalid)) }
        }
    }

    @Test func conflictingOrUnboundedInstructionsRejected() throws {
        let t = ScreenDetail.Tile(index:1,bytes:Data([24,230,3]))
        #expect(ScreenDetail(grid:g,previous:4,retained:Data([2]),added:[t]) == nil)
        #expect(ScreenDetail(grid:g,previous:0,retained:Data([4]),added:[]) == nil)
        #expect(ScreenDetail(grid:g,previous:4,retained:Data([16]),added:[]) == nil)
        #expect(ScreenDetail(grid:g,previous:0,retained:Data([0]),added:[t,t]) == nil)
        #expect(ScreenDetail(grid:g,previous:0,retained:Data(),added:[t]) == nil)
        let wide = try #require(DetailGrid(width:1536,height:960))
        for (number,size) in [(21,4),(10,1000),(1,1300)] {
            let tiles = (0..<number).map { ScreenDetail.Tile(index:$0,bytes:Data(count:size)) }
            #expect(ScreenDetail(grid:wide,previous:0,retained:Data(count:wide.maskBytes),added:tiles) == nil)
        }
    }

    @Test func cacheRequiresExactPredecessorAndClearsWithPlainVideo() throws {
        var r = DetailReceiver()
        let t = ScreenDetail.Tile(index:2,bytes:try #require(DetailPixels.encode(pixels,low:32,high:224)))
        let new = ScreenDetail(grid:g,previous:0,retained:Data([0]),added:[t])
        let reuse = ScreenDetail(grid:g,previous:4,retained:Data([4]),added:[])
        #expect(r.receive(new,serial:4)?.tiles[2] == pixels)
        #expect(r.receive(reuse,serial:5)?.tiles[2] == pixels)
        #expect(r.receive(reuse,serial:6) == nil)
        #expect(r.receive(new,serial:7)?.tileCount == 1)
        #expect(r.receive(nil,serial:8) == nil)
        #expect(r.receive(ScreenDetail(grid:g,previous:7,retained:Data([4]),added:[]),serial:9) == nil)
        _ = r.receive(new,serial:10)
        let resized = try #require(DetailGrid(width:180,height:88))
        #expect(r.receive(ScreenDetail(grid:resized,previous:10,retained:Data([4]),added:[]),serial:11) == nil)
        _ = r.receive(new,serial:12)
        #expect(r.receive(ScreenDetail(grid:g,previous:12,retained:Data([4]),added:[]),serial:12) == nil)
    }

    @Test func painterKeepsChromaAndDoesNotMutateDecoderReferences() throws {
        let grid = try #require(DetailGrid(width:98,height:100))
        var source:CVPixelBuffer?
        let attrs = [kCVPixelBufferIOSurfacePropertiesKey:[:] as [String:Any]] as CFDictionary
        let status = CVPixelBufferCreate(nil,98,100,kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,attrs,&source)
        #expect(status == kCVReturnSuccess)
        let image = try #require(source)
        CVPixelBufferLockBaseAddress(image,[])
        for plane in 0...1 {
            memset(CVPixelBufferGetBaseAddressOfPlane(image,plane)!,plane == 0 ? 120:137,
                   CVPixelBufferGetBytesPerRowOfPlane(image,plane)*CVPixelBufferGetHeightOfPlane(image,plane))
        }
        CVPixelBufferUnlockBaseAddress(image,[])
        var rx = DetailReceiver()
        let t = ScreenDetail.Tile(index:5,bytes:try #require(DetailPixels.encode(pixels,low:32,high:235)))
        let layer = rx.receive(ScreenDetail(grid:grid,previous:0,retained:Data([0]),added:[t]),serial:1)
        let painter = DetailPainter()
        let out = painter.render(image,layer:layer)
        func last(_ buffer:CVPixelBuffer, plane:Int, x:Int) -> UInt8 {
            CVPixelBufferLockBaseAddress(buffer,.readOnly)
            defer { CVPixelBufferUnlockBaseAddress(buffer,.readOnly) }
            let y = CVPixelBufferGetHeightOfPlane(buffer,plane)-1
            let row = CVPixelBufferGetBytesPerRowOfPlane(buffer,plane)
            return CVPixelBufferGetBaseAddressOfPlane(buffer,plane)!.load(fromByteOffset:y*row+x,as:UInt8.self)
        }
        #expect(last(out,plane:0,x:97) == 32)
        #expect(last(out,plane:0,x:95) == 120)
        #expect(last(out,plane:1,x:97) == 137)
        #expect(last(image,plane:0,x:97) == 120)
    }
}
