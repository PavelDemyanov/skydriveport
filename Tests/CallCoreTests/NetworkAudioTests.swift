import Foundation
import Testing
@testable import CallCore

@Suite struct NetworkAudioTests {
    @Test func opusKeepsPacingAndShrinksAudio() throws {
        let mac = try #require(NetworkAudio())
        let phone = try #require(NetworkAudio())
        var source = AudioPacketizer()
        let packets = source.push(TestTone.samples(frequency:470,seconds:1,amplitude:0.38))
        var total = 0
        var audible = 0
        for packet in packets {
            let frame = try phone.encode(packet,as:.audioUp)
            total += frame.payload.count
            let result = try mac.decode(frame)
            #expect(result.sequence == packet.sequence)
            #expect(result.samples.count == CallAudio.samplesPerPacket)
            if result.samples.contains(where:{abs(Int($0)) > 1_000}) { audible += 1 }
            let reply = try mac.encode(packet,as:.audioDown)
            #expect(try phone.decode(reply).samples.count == CallAudio.samplesPerPacket)
        }
        #expect(audible >= 47)
        #expect(total < 4_800)
        phone.resetEncoder(); mac.resetDecoder()
        let zero = AudioPacket(sequence:987,samples:[Int16](repeating:0,count:480))
        let silent = try mac.decode(phone.encode(zero,as:.audioUp))
        #expect(silent.sequence == 987)
        #expect(silent.samples.allSatisfy{ abs(Int($0)) < 100 })
    }
    @Test func rejectsInvalidSizesBeforeConversion() throws {
        let codec = try #require(NetworkAudio())
        for size in [0,1,3,4,1280,65536] {
            #expect(throws:MessageError.truncated) {
                try codec.decode(Frame(kind:.audioDown,payload:Data(count:size)))
            }
        }
        #expect(throws:MessageError.truncated) { try codec.encode(AudioPacket(sequence:0,samples:[]),as:.audioUp) }
        #expect(throws:MessageError.truncated) { try codec.decode(Frame(kind:.video,payload:Data(count:50))) }
    }
}
