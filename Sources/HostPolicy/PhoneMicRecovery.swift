/// Restart a stopped output only on the verified virtual device, with a bounded retry count.
public enum PhoneMicRecovery {
    public static let maxRestartsPerCall = 5

    public enum Action: Equatable, Sendable {
        case nothing
        case restart(device: UInt32)
        case stop(reason: String)
    }

    public static let deviceGone =
        "Phone Mic playback stopped: the Phone Mic device is no longer available."
    public static let tooManyRestarts =
        "Phone Mic playback stopped: macOS kept stopping it, so it wasn't restarted again."

    public static func decide(wanted: Bool, engineRunning: Bool, phoneMicDevice: UInt32?,
                              restartsSoFar: Int) -> Action {
        guard wanted, !engineRunning else { return .nothing }
        guard let device = phoneMicDevice else { return .stop(reason: deviceGone) }
        guard restartsSoFar < maxRestartsPerCall else { return .stop(reason: tooManyRestarts) }
        return .restart(device: device)
    }

    /// True only if the output unit's current device is exactly Phone Mic.
    public static func isSafeToPlay(currentDevice: UInt32?, phoneMicDevice: UInt32) -> Bool {
        currentDevice == phoneMicDevice
    }

    // MARK: Confirming a restart

    /// A restart can report success while Core Audio never pulls audio again. So a restart only counts
    /// once the engine is running and pulls have increased.
    public static let restartCheckDelay = 0.5
    /// After an unconfirmed restart, at most this many more attempts with a fresh engine.
    public static let maxUnconfirmedRetries = 1

    public static let notResumed =
        "Phone Mic playback stopped: a restart didn't resume audio."

    public enum RestartCheck: Equatable, Sendable {
        case resumed
        case retry
        case giveUp(reason: String)
    }

    public static func restartResumed(engineRunning: Bool, pullsBefore: Int, pullsAfter: Int) -> Bool {
        engineRunning && pullsAfter > pullsBefore
    }

    public static func afterRestart(resumed: Bool, retriesSoFar: Int) -> RestartCheck {
        if resumed { return .resumed }
        return retriesSoFar < maxUnconfirmedRetries ? .retry : .giveUp(reason: notResumed)
    }
}
