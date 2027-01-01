import SwiftUI
import CallCore
@MainActor final class Field:ObservableObject {
    let picture=PictureView()
    @Published var count=0
    @Published var zoom=10
    @Published var x=0
    @Published var y=0
    @Published var ready=false
    @Published var left=0
    @Published var right=0
    @Published var dx = 0.0
    var grabs = 0, drops = 0, aborts = 0, origin = -1, renewals = 0, total = 0
    var wheels = 0
    var pages = 0
    let pad = CommandLine.arguments.contains("--trackpad")
    let viewing = CommandLine.arguments.contains("--view-only")
    init() {
        picture.screenMode = pad ? .trackpad : viewing ? .viewOnly : .direct
        picture.accessibilityIdentifier = "RemoteCanvas"
        picture.prepareDrag = { [weak self] start, box in
            return { phase, motion in
                guard let self, self.pad == (start == nil), !self.viewing,
                      TrackpadCommand.unit.contains(box) else { return false }
                switch phase {
                case .begin:
                    self.grabs += 1
                    self.origin = start.map { Int(($0.x*100).rounded()) } ?? -1
                case .update: self.renewals += 1
                case .finish: self.drops += 1
                case .cancel: self.aborts += 1
                }
                self.total = Int((motion.x * 1000).rounded())
                return true
            }
        }
        picture.prepareTrackpad = { [weak self] in
            return { action, frame, viewport in
                guard let self, frame == 1, TrackpadCommand.unit.contains(viewport) else { return false }
                switch action {
                case let .move(x, _): self.dx += x
                case .primary: self.left += 1
                case .secondary: self.right += 1
                }
                return true
            }
        }
        picture.onVisible={ [weak self] _ in self?.ready=true }
        picture.zoomChanged={ [weak self] z in self?.zoom=Int(round(10*z)) }
        picture.prepareNavigation = { [weak self] in
            return { action in
                guard let self else { return false }
                switch action {
                case .wheel: self.wheels += 1
                case .page: self.pages += 1
                }
                return true
            }
        }
        picture.prepareClick = { [weak self] point,f in
            return { button in
                guard let self, f==1 else {return false}
                self.x = Int(round(point.x*100)); self.y=Int(round(point.y*100))
                if button == .primary { self.count += 1 } else { self.right += 1 }
                return true
            }
        }
    }
}
struct Demo: View {
    @StateObject var field=Field()
    @State private var resized = false
    private let split = CommandLine.arguments.contains("--foldpad")
    var body:some View {
        VStack {
            Text(field.ready ? "N\(field.count) X\(field.x) Y\(field.y) Z\(field.zoom)" : "WAIT")
                .accessibilityIdentifier("Result")
            TimelineView(.periodic(from: .now, by: 0.1)) { _ in
                let pan = Int(field.picture.contentOffset.x.rounded())
                Text(verbatim: "L\(field.left) R\(field.right) D\(Int((field.dx*1000).rounded())) P\(pan) W\(field.wheels) S\(field.pages) G\(field.grabs) U\(field.drops) A\(field.aborts) T\(field.total) O\(field.origin) H\(field.renewals)")
                    .font(.system(size:10,design:.monospaced)).minimumScaleFactor(0.7).lineLimit(1)
                    .accessibilityIdentifier("Pad")
            }
            HStack(spacing: 32) {
                Button("Scale") { field.picture.quickZoom() }
                Button("Resize") { resized.toggle() }
            }
            ZStack {
                Color.black
                PhoneScreen(picture:field.picture)
            }.frame(width: resized ? 320 : 348, height: resized || split ? 215 : 456)
                .clipShape(RoundedRectangle(cornerRadius:17,style:.continuous))
                .overlay(RoundedRectangle(cornerRadius:17,style:.continuous).stroke(.white.opacity(0.18),lineWidth:1).allowsHitTesting(false))
            if split && !resized {
                FoldPad(picture: field.picture).frame(width: 336, height: 190).background(.gray.opacity(0.24))
            }
        }.onAppear {
            DispatchQueue.main.asyncAfter(deadline:.now()+0.4) { field.picture.fixture() }
        }
    }
}
@main struct AppRoot:App {
    var body: some Scene {
        WindowGroup {
            if CommandLine.arguments.contains("--pair") { PairDemo() }
            else if CommandLine.arguments.contains("--keyboard") { KeyboardDemo() } else { Demo() }
        }
    }
}
