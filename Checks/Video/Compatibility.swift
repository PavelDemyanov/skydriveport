// Compile against each unmodified CallCore and exchange plain test frames.
// The legacy executable never sees a packet kind it hasn't negotiated.
import Foundation
import CallCore

@main
struct Compatibility {
    static func main() throws {
        let directory = URL(fileURLWithPath:CommandLine.arguments[2],isDirectory:true)
        func file(_ ext:String) -> URL { directory.appendingPathComponent(ext) }
        let base = VideoPacket(isKeyframe:true,presentationMicros:37,
                               parameterSets:[Data([1]),Data([2])],avccData:Data([2,4,8]))
        switch CommandLine.arguments[1] {
        case "write":
            var info = Desktop(screens:[Monitor(41,"Экран")],selected:41,open:false,limit:600,unavailable:nil)
            info.keyboard = true
            info.protectedKeys = true
            info.previewRecovery = true
            #if LEGACY
            info.textDetail = true
            #else
            info.focusFrame = true
            #endif
            try Frame(.desktop,info).serialized().write(to:file("offer"))
            try base.frame.serialized().write(to:file("base"))
        case "read":
            let frame = try Frame.parse(Data(contentsOf:file("offer")))
            let desktop = try frame.read(Desktop.self)
            precondition(desktop.selected == 41 && desktop.keyboard == true && desktop.protectedKeys == true)
            precondition(desktop.previewRecovery == true)
            #if LEGACY
            // Build 20 must not ask the new Mac for legacy rectangles.
            precondition(desktop.textDetail == nil)
            let response = PreviewSignal(.metered,display:desktop.selected)
            #else
            // A new phone ignores old tiles when the host only advertises them.
            precondition(desktop.textDetail == true && desktop.focusFrame == nil)
            let response = PreviewSignal(.metered,display:desktop.selected,focusFrame:desktop.focusFrame)
            #endif
            try response.packet!.serialized().write(to:file("negotiated"))
            let video = try VideoPacket(frame:Frame.parse(Data(contentsOf:file("base"))))
            precondition(video == base)
            try Frame(viewed:video.presentationMicros).serialized().write(to:file("viewed"))
        case "ack":
            let ack = try Frame.parse(Data(contentsOf:file("viewed")))
            precondition(ack.viewedID == 37)
            let response = try Frame.parse(Data(contentsOf:file("negotiated")))
            let signal = PreviewSignal(packet:response,display:41)
            precondition(signal?.kind == .metered)
            #if !LEGACY
            precondition(signal?.focusFrame == nil)
            #endif
        default:
            fatalError("Expected write, read or ack")
        }
    }
}
