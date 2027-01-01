// Appended to the isolated CallModel copy by run.py. Not in the app target.
#if !targetEnvironment(simulator)
#error("Duo checks are simulator-only.")
#endif
extension CallModel {
    /// Select Open, Partially Open, Closed and rotate in Device Hub. Wait
    /// for each pair of snapshots before changing the simulator's pose.
    private func exerciseDuo() async throws {
        selectMode(.trackpad)
        let live = ProcessInfo.processInfo.arguments.contains("--duo-live")
        if live {
            enableVoice(allowExisting: false)
            try await check("simulated voice ready", limit: 18) { self.readyToTalk }
            toggleContinuous()
            try await check("simulated microphone confirmed") {
                self.transmitting && self.update?.micSignal == true && (self.audio?.received ?? 0) > 0
            }
        }
        defer {
            logCheck("Duo state=\(phase) voice=\(voiceState.rawValue) visible=\(visible) continuous=\(continuous) tx=\(transmitting) age=\(time-lastView)")
        }
        let stage = phase
        let liveAudio = audio
        let base = time
        let liveConnection = transport
        let target = Set(["inner-tall", "inner-wide", "outer-tall", "outer-wide", "fold-tall", "fold-wide"])
        var visited = Set<String>()
        while time - base < 260 {
            try await Task.sleep(nanoseconds: 120_000_000)
            guard phase == stage, transport === liveConnection, audio === liveAudio,
                  clickNumber == 0, began == live, talking == live, continuous == live else {
                logCheck("Lost state at \(visited.count) \(phase) talking=\(talking)")
                throw FixtureFault.wrongResult
            }
            guard let layout = qaLayout, let window = picture.window else { continue }
            let size = window.bounds.size
            // This test harness targets only the Duo simulator. simctl needs
            // its physical display number even when the window is split.
            let outer = max(size.width, size.height) < 805
            let screen = outer ? "outer" : layout.divided ? "fold" : "inner"
            let pose = screen + (size.width > size.height ? "-wide" : "-tall")
            guard !visited.contains(pose), visible else { continue }
            try await Task.sleep(nanoseconds: 720_000_000)
            guard size == window.bounds.size, layout == qaLayout else { continue }
            if fullScreen { toggleFullScreen() }
            try await Task.sleep(nanoseconds: 620_000_000)
            guard let normal = qaLayout, normal.style != .full,
                  !normal.video.intersects(normal.controls),
                  normal.video.width > 145 && normal.video.height > 135,
                  picture.bounds.size.width > 145 && picture.bounds.size.height > 135,
                  normal.divided == layout.divided,
                  visible, lastView > time - 1.45 else { throw FixtureFault.wrongResult }
            logCheck("SNAP \(pose)-normal \(outer ? 1 : 3) \(size) \(normal.style) video=\(normal.video.size) panel=\(normal.controls.size)")
            try await Task.sleep(nanoseconds: 1_650_000_000)
            let previousStroke = picture.captureTrackpad()
            let priorScale = picture.zoomScale
            toggleFullScreen()
            try await Task.sleep(nanoseconds: 850_000_000)
            guard let large = qaLayout, large.style == .full, fullScreen, previousStroke?(.primary) != true,
                  size == window.bounds.size, abs(priorScale - picture.zoomScale) < 0.02,
                  large.video.width >= normal.video.width - 1 && large.video.height >= normal.video.height - 1,
                  picture.bounds.width > 0 && picture.bounds.height > 0, visible, lastView > time - 1.45 else {
                logCheck("Invalid fullscreen \(String(describing: qaLayout))")
                throw FixtureFault.wrongResult
            }
            logCheck("SNAP \(pose)-full \(outer ? 1 : 3) \(size) video=\(large.video.size) controls=\(large.controls.size)")
            try await Task.sleep(nanoseconds: 1_650_000_000)
            guard !live || (transmitting && update?.micSignal == true && liveAudio?.open == true)
            else { throw FixtureFault.wrongResult }
            visited.insert(pose)
            logCheck("PASS Duo \(pose), \(visited.count) of 6, same connection")
            if visited == target { break }
            // The first frame after the next geometry change must still be immersive.
            let previous = picture.viewportVersion
            let old = picture.captureTrackpad()
            while time - base < 260 && qaLayout == large && window.bounds.size == size {
                guard phase == stage, transport === liveConnection, visible, audio === liveAudio, talking == live else {
                    logCheck("Interrupted waiting for next pose, after " + pose)
                    throw FixtureFault.wrongResult
                }
                try await Task.sleep(nanoseconds: 110_000_000)
            }
            try await Task.sleep(nanoseconds: 500_000_000)
            guard fullScreen, picture.viewportVersion != previous, old?(.secondary) != true else {
                logCheck("Transition guard failed after " + pose)
                throw FixtureFault.wrongResult
            }
        }
        guard visited == target, clickNumber == 0, transport === liveConnection,
              began == live, visible, audio === liveAudio, continuous == live else { throw FixtureFault.wrongResult }
        mute()
        stop()
        try await check("confirmed stop after all six poses") {
            self.phase == .home && !self.fullScreen && self.report?.verification == (live ? .stopped : .preview)
        }
        logCheck("SUCCESS Duo")
    }
}
