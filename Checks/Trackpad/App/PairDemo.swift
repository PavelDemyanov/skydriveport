#if !targetEnvironment(simulator)
#error("Simulation only")
#endif
import SwiftUI
import PairKit

struct PairDemo: View {
    @State private var response: String?
    var body: some View {
        if let response {
            Text(response).accessibilityIdentifier("pairResult")
        } else {
            PairCodeView(replacing:CommandLine.arguments.contains("--replace"), issue:nil, submit:{ value in
                response = value.digits == "00420815" ? "ok" : "bad"
            }, close: { response = "closed" })
        }
    }
}
