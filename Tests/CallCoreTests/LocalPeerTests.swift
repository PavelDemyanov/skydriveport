import Foundation
import Network
import Testing
@testable import CallCore

@Suite struct LocalPeerTests {
    @Test func namesAreEphemeralAndBoundToExactlyOneKey() {
        let key = PairingKey.generate()
        let first = LocalPeer.advertisement(for:key)
        let second = LocalPeer.advertisement(for:key)
        #expect(first != second)
        #expect(first.utf8.count <= 63)
        #expect(LocalPeer.matches(first,key:key))
        #expect(LocalPeer.matches(second,key:key))
        #expect(!LocalPeer.matches(first,key:.generate()))
        #expect(!LocalPeer.matches(first + " (2)",key:key))
        #expect(!LocalPeer.matches(String(repeating:"я",count:28),key:key))
        #expect(!LocalPeer.matches("sp-" + String(repeating:"0",count:53),key:key))
        #expect(!first.contains(Relay.meetingID(for:key).prefix(12)))
    }
    @Test func localDiscoveryIsOffForPairingAndInternetOnly() {
        #expect(!LocalPeer.shouldBrowse(paired:false,mode:.automatic))
        #expect(!LocalPeer.shouldBrowse(paired:true,mode:.internet))
        #expect(LocalPeer.shouldBrowse(paired:true,mode:.local))
        #expect(LocalPeer.shouldBrowse(paired:true,mode:.automatic))
    }
    @Test func dontFollowPublicOrForeignAdvertisements() {
        let key = PairingKey.generate()
        let n = LocalPeer.advertisement(for:key)
        let good = NWEndpoint.service(name:n,type:LocalPeer.serviceType,domain:"local.",interface:nil)
        let bad = NWEndpoint.service(name:n,type:LocalPeer.serviceType,domain:"example.org.",interface:nil)
        #expect(LocalPeer.link(to:good,key:key)?.kind == .direct)
        #expect(LocalPeer.link(to:good,key:.generate()) == nil)
        #expect(LocalPeer.link(to:bad,key:key) == nil)
        #expect(LocalPeer.link(to:.hostPort(host:"example.org",port:443),key:key) == nil)
    }
}
