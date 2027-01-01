// An isolated NSHostingView and a named pasteboard, never the owner's clipboard.
// Usage after swift build: see README. The pictured codes have no listening service.
import AppKit
import CallCore
import PairKit
import SwiftUI
import Vision
import Foundation

@main
struct PanelTest {
    @MainActor static func main() throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        let root = URL(fileURLWithPath:CommandLine.arguments[1])
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let managed = CodeClipboard(board:board)
        let code = PairDigits("0042 0815")!
        precondition(managed.copy(code))
        precondition(board.string(forType:.string) == "00420815")
        managed.clear()
        precondition(board.string(forType:.string) == nil)
        precondition(managed.copy(code))
        board.clearContents()
        board.setString("separate user item", forType:.string)
        managed.clear()
        precondition(board.string(forType:.string) == "separate user item")
        print("PASS isolated copy, leading zeros, expiry, subsequent unrelated item preserved")
        let sample = PairWindow(name:"Пример MacBook Pro",hosts:["192.168.239.239"],digits:code)
        guard let qr = PairArtwork.image(sample) else { exit(3) }
        for (name, paired, remaining, feedback, style) in [
            ("pair-mac",true,5,nil as String?,NSAppearance.Name.darkAqua),
            ("pair-copy",false,4,"Скопировано",.aqua),
            ("pair-lock",true,0,nil,.darkAqua),
            ("pair-error",true,2,"Ошибка копирования",.aqua)
        ] {
            let panel = PairPanel(window: sample, image:qr, paired:paired, remaining:remaining,
                  feedback:feedback, enrolling:false, copy:{},refresh:{},close:{})
            let view = NSHostingView(rootView:panel.background(Color(nsColor:.windowBackgroundColor)).environment(\.colorScheme, style == .aqua ? .light : .dark))
            view.appearance = NSAppearance(named:style)
            let size = view.fittingSize
            precondition(size.width <= 440 && size.height <= 670)
            let window = NSWindow(contentRect:NSRect(origin:.zero,size:size),
                                   styleMask:.borderless, backing:.buffered,defer:true)
            window.appearance = NSAppearance(named:style)
            window.contentView = view
            view.frame = NSRect(origin:.zero,size:size)
            view.layoutSubtreeIfNeeded()
            RunLoop.current.run(until: Date().addingTimeInterval(0.23))
            guard let rep = view.bitmapImageRepForCachingDisplay(in:view.bounds) else { exit(4) }
            view.cacheDisplay(in:view.bounds,to:rep)
            guard let data = rep.representation(using:.png,properties:[:]),let cg = rep.cgImage else { exit(5) }
            try data.write(to:root.appendingPathComponent(name+".png"))
            let scanner = VNDetectBarcodesRequest()
            scanner.symbologies = [.qr]
            try VNImageRequestHandler(cgImage:cg,options:[:]).perform([scanner])
            guard let text = scanner.results?.first?.payloadStringValue,
                  let item = try? Invitation.decode(text),item.secret == sample.key.bytes,
                  item.name == sample.invitation.name else {print("FAIL visible rendered QR",name); exit(6)}
            print("PASS",name,size,"rendered QR verified with Vision")
            window.contentView = nil
        }
    }
}
