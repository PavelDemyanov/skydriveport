#if !targetEnvironment(simulator)
#error("Simulation only")
#endif
import CallCore
import SwiftUI

struct KeyboardDemo: View {
    @State private var software = true
    @State private var count = 0
    @State private var last = "Ready"
    @State private var open = true
    @State private var tick = 0
    @State private var entry: KeyboardEntry = CommandLine.arguments.contains("--field") ? .manual(UUID()) : .ordinary

    private func test(_ action: DesktopAction) -> Bool {
        count += 1
        switch action {
        case .manual(_, .character("a")): last = "single"
        case .manual(_, .character("b")): last = "second"
        case .manual(_, .backspace): last = "erase"
        case .text("a"): last = "letter"
        case .text("A"): last = "uppercase"
        case .key(let key,let mask): last = key.rawValue + "-" + String(mask.rawValue)
        case .chord("c",.command): last = "copy"
        case .scroll: last = "scroll"
        default: last = "other"
        }
        return true
    }
    var body: some View {
        GeometryReader { proxy in
            let h = KeyboardShelf.height(width: proxy.size.width, available: proxy.size.height, software: software)
            ZStack(alignment: .top) {
                Text("\(count) \(last)").accessibilityIdentifier("keyResult")
                    .accessibilityValue(String(tick))
                if CommandLine.arguments.contains("--field") {
                    HStack {
                        Button("Change") { entry = .changed }
                        Button("Local") { entry = .onMac }
                        Button("Secret") { entry = .manual(UUID()) }
                    }.padding(.top,30)
                }
                if open {
                    KeyboardShelf(software: $software, size: CGSize(width:proxy.size.width,height:h), active: true,
                        live: true, send: test, notice: { _ in last = "rejected" }, zoom: {}, rightClick: { last = "mouse" },
                        switchMode: { last = "switch" },
                        close: { open = false; last = "closed" }, stop: { open = false; last = "stopped" },
                        entry: entry, recheck:{ entry = .ordinary })
                }
            }.frame(maxWidth:.infinity)
            .task {
                while !Task.isCancelled {
                    try? await Task.sleep(nanoseconds: 80_000_000)
                    if !Task.isCancelled { tick += 1 }
                }
            }
        }.preferredColorScheme(.dark)
    }
}
