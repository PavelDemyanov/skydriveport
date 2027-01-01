import CallCore
import Foundation
import Network
import Testing
@testable import PairKit

@Suite struct ShortCodeTests {
    private let digits = PairDigits("00009217")!

    @Test func formatsAndPreservesLeadingZeroes() {
        #expect(digits.digits == "00009217")
        #expect(digits.grouped == "0000 9217")
        #expect(PairDigits("0000-9217") == digits)
        #expect(PairDigits(" 0000\u{202f}9217\n") == digits)
        #expect(PairDigits("００００ ９２１７") == digits)
        #expect(PairDigits("٠٠٠٠٩٢١٧") == digits)
        #expect(PairDigits("00000000")?.digits == "00000000")
        #expect(PairDigits.normalized("12 34") == "1234")
        #expect(PairDigits.normalized("") == "")
    }
    @Test func rejectsMixedOrOverlongData() {
        for value in ["", "1", "0000921", "000092171", "00009O17", "0000:9217",
                      "00009217!", "+00009217", "00009217\u{200b}", "①②③④⑤⑥⑦⑧",
                      "skyport:2:00009217", String(repeating:" ",count:5000)+"00009217"] {
            #expect(PairDigits(value) == nil)
        }
    }
    @Test func digitsAreNotDescribedInLogs() {
        #expect(!String(reflecting:digits).contains(digits.digits))
        #expect(!String(describing:digits).contains(digits.digits))
        for _ in 0..<50 {
            let code = PairDigits()
            #expect(code.digits.utf8.count == 8)
            #expect(PairDigits(code.grouped) == code)
        }
    }
    @Test func advertisementAndDomain() throws {
        let first = PairAdvertisement()
        let next = PairAdvertisement()
        #expect(first != next)
        #expect(first.tag.count == 4)
        #expect(PairAdvertisement(name:first.name) == first)
        #expect(PairAdvertisement(name:LocalPeer.advertisement(for:.generate())) == nil)
        for value in [first.name+"x","sp-pin-0000-"+String(repeating:"a",count:20),
                      "sp-pin-abcd-"+String(repeating:"x",count:20),"SKYPORT"] {
            #expect(PairAdvertisement(name:value) == nil)
        }
        let good = NWEndpoint.service(name:first.name,type:LocalPeer.serviceType+".",domain:"local.",interface:nil)
        #expect(PairAdvertisement(endpoint:good) == first)
        #expect(next.link(to:good) == nil)
        #expect(PairAdvertisement(endpoint:.service(name:first.name,type:LocalPeer.serviceType,domain:"example.org",interface:nil)) == nil)
        #expect(PairAdvertisement(endpoint:.service(name:first.name,type:"_ssh._tcp",domain:"local.",interface:nil)) == nil)
        #expect(PairAdvertisement(endpoint:.hostPort(host:"192.168.9.9",port:80)) == nil)
    }
    @Test func invitationLifetimeAndLegacyQR() throws {
        let now = Date(timeIntervalSince1970:1_900_000_000)
        let offer = PairWindow(name:"Mac",hosts:["192.168.1.2"],digits:digits,now:now)
        #expect(offer.remaining(at:now) == 120)
        #expect(offer.remaining(at:now+119) == 1)
        #expect(offer.remaining(at:now+120) == 0)
        #expect(offer.remaining(at:now+3600) == 0)
        let qr = try #require(offer.invitation.qr)
        let item = try Invitation.decode(qr,now:now)
        #expect(item.secret == offer.key.bytes)
        let keys = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(item)) as? [String:Any])
        #expect(Set(keys.keys) == Set(["hosts", "name", "secret", "expires"]))
    }
    @Test func globalBudgetCannotWrap() {
        var budget = CodeBudget()
        for i in 1...5 {
            let allowed = budget.reserve()
            #expect(allowed)
            #expect(budget.remaining == 5-i)
        }
        let sixth = budget.reserve()
        let next = budget.reserve()
        #expect(!sixth)
        #expect(!next)
        #expect(budget.remaining == 0)
    }
    private func exchange(other:PairDigits? = nil, differentWindow:Bool = false) throws -> (ClientHandshake, ServerHandshake) {
        let service = PairAdvertisement()
        let client = try CodeExchange(.phone, code:digits, service:service)
        let host = try CodeExchange(.mac, code:other ?? digits, service:differentWindow ? PairAdvertisement() : service)
        #expect(CodeExchange.isRequest(client.hello))
        #expect(!CodeExchange.isRequest(host.hello))
        #expect(client.hello.count <= HandshakeLimits.maxHandshakeBlob)
        #expect(host.hello.count <= HandshakeLimits.maxHandshakeBlob)
        let serverKey = try host.finish(client.hello)
        let clientKey = try client.finish(host.hello)
        #expect(throws: HandshakeError.wrongState) { try client.finish(host.hello) }
        #expect(throws: HandshakeError.wrongState) { try host.finish(client.hello) }
        return (ClientHandshake(pairing:clientKey),ServerHandshake(pairing:serverKey))
    }
    @Test func sameCodeEstablishesRegularV2Channel() throws {
        var (client,host) = try exchange()
        let reply = try host.receive(clientHello:client.clientHello())
        var (confirmation,tx) = try client.receive(serverHello:reply)
        var rx = try host.receive(clientProof:confirmation)
        let frame = Frame(kind:.enroll)
        let sealed = try tx.seal(frame)
        let received = try rx.open(sealed)
        #expect(received == frame)
        let response = try Frame(.codeCommit,UUID())
        let ack = try rx.seal(response)
        let decoded = try tx.open(ack)
        #expect(decoded == response)
    }
    @Test func wrongCodeDoesNotConfirm() throws {
        var (client,host) = try exchange(other:PairDigits("00009216"))
        let reply = try host.receive(clientHello:client.clientHello())
        #expect(throws:HandshakeError.proofMismatch) { try client.receive(serverHello:reply) }
    }
    @Test func differentInvitationsDoNotMix() throws {
        var (client,host) = try exchange(differentWindow:true)
        let reply = try host.receive(clientHello:client.clientHello())
        #expect(throws:HandshakeError.proofMismatch) { try client.receive(serverHello:reply) }
    }
    @Test func singleUseEvenOnCancelledOrMalformedResponse() throws {
        let first = try CodeExchange(.phone, code:digits, service:PairAdvertisement())
        #expect(throws:HandshakeError.malformed) { try first.finish(Data()) }
        #expect(throws:HandshakeError.wrongState) { try first.finish(Data()) }
        let other = try CodeExchange(.phone, code:digits, service:PairAdvertisement())
        #expect(throws:HandshakeError.malformed) { try other.finish(other.hello) }
    }
    @Test func grantContainsOnlyValidatedAddressesAndIndependentCredential() throws {
        let item = PairWindow(name:"Demo Mac", hosts:["10.0.0.42", "8.8.8.8"]).invitation
        let grant = CodeGrant(invitation:item,credential:Credential(key:.generate(),relay:nil))
        #expect(grant.valid)
        #expect(grant.credential.localHosts == ["10.0.0.42"])
        #expect(grant.credential.secret != item.secret)
        let wire = try Frame(.credential,grant)
        #expect(try wire.read(CodeGrant.self).id == grant.id)
        let empty = PairWindow(name:"Mac",hosts:["8.8.8.8"]).invitation
        #expect(!CodeGrant(invitation:empty, credential:grant.credential).valid)
    }
}
