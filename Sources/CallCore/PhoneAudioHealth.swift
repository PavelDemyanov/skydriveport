/// Sample progress on the main run loop. Notifications can be reentrant while
/// an audio graph is being built, stopped or reconfigured, so never use their
/// count as evidence that the audio hardware failed.
public struct PhoneAudioHealth: Sendable {
    public enum Action: Equatable, Sendable {
        case wait, ready, resume, rebuild, stop
    }

    private var input: UInt64 = 0
    private var output: UInt64 = 0
    private var lastInput: Double
    private var lastOutput: Double
    private var stoppedSince: Double?
    private var steadySince: Double?
    private var progressSamples = 0
    private var repairs = 0
    private var settled = false
    private var ended = false
    private var lastInspection: Double

    public init(now: Double) {
        lastInspection = now
        lastInput = now
        lastOutput = now
    }

    /// The frame counts are cumulative for this call and include muted audio.
    /// No sample data, device names, timestamps from wall time or locations.
    public mutating func inspect(now: Double, running: Bool, input: UInt64, output: UInt64) -> Action {
        guard !ended, now > lastInspection else { return .wait }
        lastInspection = now
        let inbound = input != self.input
        let outbound = output != self.output
        if inbound { lastInput = now }
        if outbound { lastOutput = now }
        self.input = input
        self.output = output

        if running { stoppedSince = nil }
        else if stoppedSince == nil { stoppedSince = now }

        // Require independent progress over a window. Old callbacks from the
        // previous graph cannot satisfy this preflight in a single sample.
        if running && inbound && outbound {
            if steadySince == nil { steadySince = now }
            progressSamples += 1
            if now - (steadySince ?? now) >= 5 { repairs = 0 }
            if !settled, progressSamples >= 4, now - (steadySince ?? now) >= 0.50 {
                settled = true
                return .ready
            }
        } else {
            steadySince = nil
            progressSamples = 0
        }

        let stopped = stoppedSince.map { now - $0 >= 0.32 } ?? false
        let stalled = now - min(lastInput, lastOutput) >= 1.10
        guard stopped || stalled else { return .wait }
        guard repairs < 2 else { ended = true; return .stop }
        repairs += 1
        stoppedSince = nil
        lastInput = now
        lastOutput = now
        settled = false
        steadySince = nil
        progressSamples = 0
        return stopped && repairs == 1 ? .resume : .rebuild
    }
}
