import CallCore
import HostPolicy
import Foundation
import Testing

@Suite struct DesktopInputTests {
    private func request(_ n: UInt64 = 1, frame: UInt64 = 40, display: UInt32 = 1, live: Bool = false,
                         action: DesktopAction = .text("Москва 🏔️")) -> DesktopInput {
        DesktopInput(number: n, display: display, frame: frame, live: live, action: action)
    }
    private func viewed() -> DisplayLease {
        var gate = DisplayLease(now: 0)
        gate.record(40, at: 1)
        #expect(gate.confirm(40, at: 1.12) == true)
        return gate
    }
    @Test func allActionsRoundTrip() throws {
        for mask in UInt8(0)...15 {
            for key in DesktopKey.allCases {
                let cmd = request(action: .key(key, KeyMask(rawValue: mask)))
                let packet = try #require(cmd.packet)
                #expect(DesktopInput.parse(try Frame.parse(packet.serialized())) == cmd)
            }
        }
        let actions: [DesktopAction] = [.renewPreview,.text("é 𝄞 👩🏽‍🚀 Привет! e\u{301}"),.scroll(0, -72),
                                        .scroll(42,0), .chord("c",[.shift,.command])]
        for action in actions {
            let cmd = request(action: action)
            #expect(DesktopInput.parse(try #require(cmd.packet)) == cmd)
        }
        let result = InputReceipt(1,.sent)
        let frame = try Frame(.inputReceipt, result)
        #expect(try frame.read(InputReceipt.self) == result)
        #expect(!frame.text.contains("Москва"))
    }
    @Test func inputValidation() throws {
        for value in ["", "\u{0}", "\n", "hi\r\n", "a\tb", "x\u{1B}", "\u{F701}", "\u{2028}", "\u{007F}",
                      String(repeating: "я", count: 241), "а"+String(repeating:"\u{301}",count:20)] {
            #expect(request(action: .text(value)).packet == nil)
        }
        #expect(request(action: .text(String(repeating:"🐈",count:120))).valid)
        for action in [DesktopAction.key(.left, KeyMask(rawValue: 0x80)),.scroll(.min,0),
                       .scroll(0,0),.scroll(0,481),.chord("v",[]),.chord("cc",.command),.chord("\t",.command)] {
            let invalid = request(action: action)
            #expect(!invalid.valid)
            #expect(DesktopInput.parse(try Frame(.desktopInput, invalid)) == nil)
        }
        #expect(DesktopInput.parse(Frame(kind: .desktopInput, payload: Data(repeating:0,count:2049))) == nil)
        #expect(DesktopInput.parse(try Frame(.voice, request())) == nil)
        #expect(DesktopInput.parse(Frame(kind: .desktopInput)) == nil)
        #expect(request(0).packet == nil)
        #expect(request(1,frame:0).packet == nil)
        #expect(request(1,live:true,action:.renewPreview).packet == nil)
    }
    @Test func layoutAndOneShotShortcuts() {
        #expect(DesktopAction.typing("Привет",with:[]) == .text("Привет"))
        #expect(DesktopAction.typing("👨‍👩‍👧‍👦",with:[]) == .text("👨‍👩‍👧‍👦"))
        #expect(DesktopAction.typing("ё",with:.shift) == .text("Ё"))
        #expect(DesktopAction.typing("с",with:.command) == .chord("c",.command))
        #expect(DesktopAction.typing("м",with:.command) == .chord("v",.command))
        #expect(DesktopAction.typing("Я",with:[.command,.shift]) == .chord("z",[.command,.shift]))
        #expect(DesktopAction.typing("Z",with:.control) == .chord("z",.control))
        #expect(DesktopAction.typing(" ",with:.command) == .key(.space,.command))
        #expect(DesktopAction.typing("\n",with:[]) == .key(.enter,[]))
        #expect(DesktopAction.typing("\t",with:.shift) == .key(.tab,.shift))
        #expect(DesktopAction.typing("abc",with:.command) == nil)
        #expect(DesktopAction.typing("🐕",with:.command) == nil)
        for char in "!@#$%^&*()_+{}|:\"<>?~" {
            #expect(DesktopAction.typing(String(char),with:.option)?.valid == true)
        }
    }
    @Test func requiresConfirmedPicture() {
        var gate = DisplayLease(now: 0)
        gate.record(40,at:1)
        #expect(gate.acceptDesktop(request(),display:1,live:false,at:1.04) == false)
        #expect(gate.confirm(40,at:1.05) == true)
        gate.record(41,at:1.08)
        #expect(gate.acceptDesktop(request(frame:41),display:1,live:false,at:1.12) == false)
        #expect(gate.acceptDesktop(request(),display:2,live:false,at:1.12) == false)
        #expect(gate.acceptDesktop(request(),display:1,live:true,at:1.12) == false)
        #expect(gate.acceptDesktop(request(),display:1,live:false,at:1.12) == true)
        #expect(gate.acceptDesktop(request(),display:1,live:false,at:1.14) == false)
        #expect(gate.acceptDesktop(request(2),display:1,live:false,at:3) == false)
        #expect(gate.expired(4))
    }
    @Test func inputNeverRenewsVideoOrCrossesAnAgentBoundary() {
        var gate=viewed()
        #expect(gate.acceptDesktop(request(action:.renewPreview),display:1,live:true,at:1.2) == false)
        #expect(gate.acceptDesktop(request(1,live:true),display:1,live:true,at:1.2) == true)
        let moved = TrackpadCommand(number:1, display:1, frame:40, live:true, action:.move(dx:0.1,dy:0))
        #expect(gate.acceptTrackpad(moved, display:1, live:true, at:1.3) == false)
        #expect(gate.acceptDesktop(request(3,live:true),display:1,live:true,at:2.99) == true)
        #expect(gate.expired(4))
    }
    @Test func boundedBurstsAndDuplicateRejection() {
        var gate = viewed()
        for i in 1...18 { #expect(gate.acceptDesktop(request(UInt64(i)),display:1,live:false,at:1.15) == true) }
        #expect(gate.acceptDesktop(request(19),display:1,live:false,at:1.15) == false)
        #expect(gate.acceptDesktop(request(19),display:1,live:false,at:1.35) == false)
        #expect(gate.acceptDesktop(request(20),display:1,live:false,at:1.35) == true)
        var textGate = viewed()
        let paste = DesktopAction.text(String(repeating:"🪐", count:120))
        #expect(textGate.acceptDesktop(request(1,action:paste),display:1,live:false,at:1.15) == true)
        #expect(textGate.acceptDesktop(request(2,action:paste),display:1,live:false,at:1.15) == true)
        #expect(textGate.acceptDesktop(request(3,action:paste),display:1,live:false,at:1.18) == false)
    }
}
