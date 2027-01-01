import Foundation
import CallCore
import PairKit
import HostPolicy
import LeaseKit

signal(SIGPIPE,SIG_IGN)
guard CommandLine.arguments.count == 3 else { exit(11) }
let file = URL(fileURLWithPath:CommandLine.arguments[1])
let config: RelayConfig?
if CommandLine.arguments[2] == "local" { config = nil }
else {
    guard let token = readLine(), token.count >= 16 else { exit(12) }
    config = try RelayConfig(address:CommandLine.arguments[2],token:token)
}
let server = CallServer()
let window = PairWindow(name:"MacBook Pro",hosts:["192.168.239.239"])
let key = window.key
server.onEvent = { e in
    switch e {
    case let .listener(ok,_):
        if ok {
            server.offer(window)
            try! window.service.name.write(to:file.deletingPathExtension().appendingPathExtension("service"),atomically:true,encoding:.utf8)
            try! window.digits.digits.write(to:file.deletingPathExtension().appendingPathExtension("code"),atomically:true,encoding:.utf8)
            let qr = window.invitation.qr!
            try! qr.write(to:file,atomically:true,encoding:.utf8)
            event("fixture listening")
        }
    case .codeRemaining(_, let remaining): event("test code slots \(remaining)")
    case .pair(let success): event("enrolled \(success)")
    case .phase(let phase,let detail): event("phase \(phase) \(detail)")
    case .notice: event("notice")
    case .relay(let status): if status == .waiting { event("relay waiting") }
    default: break
    }
}
server.configure(paired:nil,relay:config,enabled:true,internet:config != nil)
DispatchQueue.main.asyncAfter(deadline:.now()+370) { server.shutdown {exit(0)} }
RunLoop.main.run()
