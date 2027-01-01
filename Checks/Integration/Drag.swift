// Closed simulator only. The receiver records DragPath events, never posts to macOS.
#if !targetEnvironment(simulator)
#error("Simulation only")
#endif
extension CallModel {
    private func testDrag() async throws {
        func wait(_ ms: UInt64) async throws { try await Task.sleep(nanoseconds:ms*1_000_000) }
        func center(_ mode: ScreenMode) async throws {
            selectMode(mode)
            picture.testCenterZoom()
            try await wait(340)
            guard abs(picture.zoomScale-3.2) < 0.02, activeDrag == nil, desktop?.mouseDrag == true,
                  inputFrame != 0, self.screenMode == mode else { throw FixtureFault.wrongResult }
        }
        func confirmed(_ tag: String) async throws {
            try await check(tag) {
                self.activeDrag == nil && self.dragReplies.isEmpty && self.clickNotice == nil &&
                self.awaitingClick == nil && self.phase == .preview && self.audio == nil && !self.began
            }
        }
        let transport = self.transport
        try await wait(600)
        try await center(.trackpad)
        let before = picture.contentOffset.x
        picture.testGrab()
        let n = clickNumber
        guard activeDrag != nil else { throw FixtureFault.wrongResult }
        try await wait(1650)
        guard clickNumber >= n+4, activeDrag != nil else { throw FixtureFault.wrongResult }
        picture.testGrabMove()
        picture.testLift()
        try await confirmed("hold longer than failsafe, final target and release")
        guard picture.contentOffset.x > before + 2 else { throw FixtureFault.wrongResult }
        logCheck("PASS early follow while selecting at 3.2x")
        try await center(.direct)
        picture.testGrab(-1)
        guard activeDrag != nil else { throw FixtureFault.wrongResult }
        picture.testGrabMove()
        picture.testLift()
        try await confirmed("coalesced direct drop")
        try await center(.direct)
        picture.testGrab()
        guard activeDrag != nil else { throw FixtureFault.wrongResult }
        try await wait(230)
        picture.testInterrupt()
        picture.testLateSample()
        try await confirmed("second finger cancels and late motion ignored")
        try await center(.direct)
        picture.testGrab()
        guard activeDrag != nil else { throw FixtureFault.wrongResult }
        try await wait(200)
        select(102)
        picture.testLateSample()
        try await check("switch cancels drag and requires fresh video") { self.desktop?.selected == 102 && self.canUseKeyboard }
        try await center(.direct)
        picture.testGrab(-1)
        guard activeDrag != nil else { throw FixtureFault.wrongResult }
        try await wait(130)
        picture.testGrabMove()
        picture.testLift()
        try await confirmed("direct drop on secondary display")
        try await center(.direct)
        picture.testGrab()
        guard activeDrag != nil, transport === self.transport else { throw FixtureFault.wrongResult }
        try await wait(360)
        stop()
        try await check("close a desktop during drag") { self.phase == .home && self.report?.verification == .preview }
        logCheck("SUCCESS Drag")
    }
}
