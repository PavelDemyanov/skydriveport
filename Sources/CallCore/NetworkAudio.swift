import AVFoundation
import Foundation

/// One encoder/decoder pair per authenticated remote connection. Both operate
/// on that connection's serial queue. The audio graph always sees 20 ms PCM.
public final class NetworkAudio {
    public static let offer = Data("skyport-opus-24-20-v1".utf8)
    private let pcm: AVAudioFormat
    private let opus: AVAudioFormat
    private let encoder: AVAudioConverter
    private let decoder: AVAudioConverter
    private static let limit = 1275

    public init?() {
        var asbd = AudioStreamBasicDescription(mSampleRate:CallAudio.sampleRate, mFormatID:kAudioFormatOpus,
            mFormatFlags:0,mBytesPerPacket:0,mFramesPerPacket:UInt32(CallAudio.samplesPerPacket),
            mBytesPerFrame:0,mChannelsPerFrame:1,mBitsPerChannel:0,mReserved:0)
        guard let pcm = AVAudioFormat(commonFormat:.pcmFormatInt16,sampleRate:CallAudio.sampleRate,channels:1,interleaved:true),
              let opus = AVAudioFormat(streamDescription:&asbd),
              let encoder = AVAudioConverter(from:pcm,to:opus),
              let decoder = AVAudioConverter(from:opus,to:pcm) else { return nil }
        self.pcm = pcm; self.opus = opus
        self.encoder = encoder; self.decoder = decoder
        encoder.primeMethod = .none
        decoder.primeMethod = .none
        encoder.bitRate = 16_000
    }

    public func resetEncoder() { encoder.reset() }
    public func resetDecoder() { decoder.reset() }

    public func encode(_ packet:AudioPacket, as kind:MessageKind) throws -> Frame {
        let count = CallAudio.samplesPerPacket
        guard kind == .audioDown || kind == .audioUp, packet.samples.count == count,
              let source = AVAudioPCMBuffer(pcmFormat:pcm,frameCapacity:AVAudioFrameCount(count)),
              let samples = source.int16ChannelData?[0] else { throw MessageError.truncated }
        source.frameLength = AVAudioFrameCount(count)
        packet.samples.withUnsafeBufferPointer { samples.update(from:$0.baseAddress!,count:count) }
        let result = AVAudioCompressedBuffer(format:opus,packetCapacity:1,maximumPacketSize:Self.limit)
        var used = false
        var error: NSError?
        let status = encoder.convert(to:result,error:&error) { _, flag in
            if used { flag.pointee = .noDataNow; return nil }
            used = true
            flag.pointee = .haveData
            return source
        }
        guard error == nil, status != .error, result.packetCount == 1,
              (1...Self.limit).contains(Int(result.byteLength)) else { throw MessageError.truncated }
        var encoded = Data()
        encoded.appendUInt32BE(packet.sequence)
        encoded.append(result.data.assumingMemoryBound(to:UInt8.self),count:Int(result.byteLength))
        return Frame(kind:kind,payload:encoded)
    }

    public func decode(_ frame:Frame) throws -> AudioPacket {
        let bytes = frame.payload
        let count = CallAudio.samplesPerPacket
        let size = bytes.count-4
        guard frame.kind == .audioDown || frame.kind == .audioUp, (1...Self.limit).contains(size),
              let result = AVAudioPCMBuffer(pcmFormat:pcm,frameCapacity:AVAudioFrameCount(count)) else {
            throw MessageError.truncated
        }
        let compressed = AVAudioCompressedBuffer(format:opus,packetCapacity:1,maximumPacketSize:Self.limit)
        bytes.dropFirst(4).copyBytes(to:compressed.data.assumingMemoryBound(to:UInt8.self),count:size)
        compressed.byteLength = UInt32(size)
        compressed.packetCount = 1
        compressed.packetDescriptions?.pointee = .init(mStartOffset:0,mVariableFramesInPacket:UInt32(count),
                                                         mDataByteSize:UInt32(size))
        var used = false
        var error: NSError?
        let status = decoder.convert(to:result,error:&error) { _, flag in
            if used { flag.pointee = .noDataNow; return nil }
            used = true
            flag.pointee = .haveData
            return compressed
        }
        // The native Opus decoder trims its own look-ahead on its first buffer.
        // Prepend silence to keep the existing 20 ms wire sequence and pacing.
        let frames = Int(result.frameLength)
        guard error == nil, status != .error, used, (1...count).contains(frames),
              let samples = result.int16ChannelData?[0] else { throw MessageError.truncated }
        var decoded = [Int16](repeating:0,count:count-frames)
        decoded.append(contentsOf:UnsafeBufferPointer(start:samples,count:frames))
        return AudioPacket(sequence:bytes.readUInt32BE(at:bytes.startIndex),samples:decoded)
    }
}
