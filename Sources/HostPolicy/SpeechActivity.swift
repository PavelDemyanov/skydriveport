/// A local energy gate, not speech recognition. At least four 20 ms frames with
/// meaningful signal are required. A click cannot postpone the idle limit.
public struct SpeechActivity {
    private var consecutive = 0
    private var previous: Double?
    public init() {}
    public mutating func hear(_ samples: [Int16], at time: Double) -> Bool {
        if let previous, time - previous > 0.16 || time < previous { consecutive = 0 }
        previous = time
        guard !samples.isEmpty else { consecutive = 0; return false }
        let sum = samples.reduce(Int64.zero) { total,x in total + Int64(x)*Int64(x) }
        if sum >= Int64(samples.count) * 195 * 195 {
            consecutive = min(consecutive + 1,4)
        } else { consecutive = max(0,consecutive - 2); return false }
        return consecutive >= 4
    }
}
