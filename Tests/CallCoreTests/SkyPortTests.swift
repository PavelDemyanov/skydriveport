import Testing
import Foundation
@testable import CallCore

@Suite struct SkyPortTests {
    let now = Date(timeIntervalSince1970:1_900_000_000)
    @Test func qrRejectsUntrustedHostsAndClockSkew() throws {
        let key = PairingKey.generate()
        let invite = Invitation(name:"Mac",hosts:["192.168.3.1","8.8.8.8","172.32.0.1","10.0.0.2","::1"],key:key,now:now)
        let qr = try #require(invite.qr)
        let decoded = try Invitation.decode(qr,now:now)
        #expect(decoded.hosts == ["192.168.3.1","10.0.0.2"])
        #expect(decoded.secret == key.bytes)
        #expect(throws:PairingError.badCode) { try Invitation.decode(qr,now:now+120) }
        #expect(throws:PairingError.badCode) { try Invitation.decode(qr,now:now-181) }
        #expect(throws:PairingError.badCode) { try Invitation.decode("skyport:2:"+String(repeating:"A",count:1601),now:now) }
        #expect(throws:PairingError.badCode) { try Invitation.decode("skyport:1:AAAA",now:now) }
        let malicious = Invitation(name:"Mac",hosts:["10.0.0.1"],key:key,now:now)
        let bytes = try JSONEncoder().encode(malicious)
        let change = String(decoding:bytes,as:UTF8.self).replacingOccurrences(of:"10.0.0.1",with:"1.2.3.4")
        #expect(throws:PairingError.badCode) { try Invitation.decode("skyport:2:"+Data(change.utf8).base64EncodedString(),now:now) }
    }
    @Test func credentialsAndInvitationAreSeparate() throws {
        let token = UUID().uuidString.replacingOccurrences(of: "-", with: "")
        let service = try RelayConfig(address:"server.example",token:token)
        let oneTime = PairingKey.generate()
        let phone = Credential(key:PairingKey.generate(),relay:service)
        let invite = Invitation(name:"My Mac",hosts:["192.168.123.12"],key:oneTime)
        let contents = String(decoding:try JSONEncoder().encode(invite),as:UTF8.self)
        #expect(!contents.contains(token))
        #expect(!contents.contains("server.example"))
        #expect(phone.secret != oneTime.bytes)
        let frame = try Frame(.credential,phone)
        #expect(try frame.read(Credential.self).relay == service)
    }
    @Test func routeOrderAndForcedRoutes() {
        let list = ["100.65.0.3","10.2.0.8","192.168.1.9","10.2.0.8","www.example.org","8.8.4.4"]
        let lan:[ConnectionRoute] = [.wifi("10.2.0.8"),.wifi("192.168.1.9")]
        let cgnat:[ConnectionRoute] = [.overlay("100.65.0.3")]
        #expect(ConnectionRoute.plan(hosts:list,withRelay:true,mode:.automatic) == lan + [.relay] + cgnat)
        #expect(ConnectionRoute.plan(hosts:list,withRelay:true,mode:.local) == lan)
        #expect(ConnectionRoute.plan(hosts:list,withRelay:true,mode:.internet) == [.relay])
        #expect(ConnectionRoute.plan(hosts:list,withRelay:false,mode:.internet) == [])
        #expect(ConnectionRoute.plan(hosts:list,withRelay:true,mode:.internet,pairing:true) == lan + cgnat)
    }
    @Test func acknowledgementsStrictlySized() throws {
        #expect(Frame(viewed:.max).viewedID == UInt64.max)
        #expect(Frame(kind:.viewed,payload:Data(count:7)).viewedID == nil)
        #expect(Frame(kind:.viewed,payload:Data(count:9)).viewedID == nil)
        #expect(Frame(kind:.ping,payload:Data(count:8)).viewedID == nil)
        #expect(throws:MessageError.truncated) {
            try Frame(kind:.start,payload:Data(count:8192)).read(StartRequest.self)
        }
    }
    @Test func discardMutedSpeechWithoutBreakingSequence() throws {
        var p = AudioPacketizer()
        let firstBatch = p.push(Array(repeating:Int16(7),count:750))
        let first = try #require(firstBatch.first)
        p.discardPartial()
        let nextBatch = p.push(Array(repeating:Int16(8),count:480))
        let next = try #require(nextBatch.first)
        #expect(first.sequence+1 == next.sequence)
        #expect(next.samples.allSatisfy{ $0 == 8 })
    }
    @Test func receiptCannotBeMistakenForStart() throws {
        let id = UUID()
        let receipt = try Frame(.receipt,id)
        #expect(try receipt.read(UUID.self) == id)
        #expect(throws:(any Error).self) { try receipt.read(StartRequest.self) }
        let request = try Frame(.start,StartRequest(ticket:id,allowExisting:false))
        #expect(try request.read(StartRequest.self).allowExisting == false)
        #expect(throws:(any Error).self) { try request.read(UUID.self) }
        for state: StopReport.Verification in [.stopped,.forced,.preview,.absent,.unknown] {
            let frame = try Frame(.ended,StopReport(state,reasonForTests))
            #expect(try frame.read(StopReport.self).verification == state)
        }
    }
    private var reasonForTests: String { "Звонок завершён" }
}
