// New navigation must never depend on launching the voice agent.
#if !targetEnvironment(simulator)
#error("Simulation only")
#endif
extension CallModel {
    private func testNavigation() async throws {
        let connection = transport
        func wait(_ ms: UInt64) async throws { try await Task.sleep(nanoseconds:ms*1_000_000) }
        func shot(_ name: String) async throws {
            try await wait(350)
            guard let window = picture.window, visible, audio == nil, !began, phase == .preview, connection === transport else {
                throw FixtureFault.wrongResult
            }
            let size = window.bounds.size
            logCheck("SNAP \(name) \(max(size.width,size.height) < 805 ? 1 : 3) \(size)")
            try await wait(1050)
        }
        func move(_ dx: Double, _ dy: Double) async throws {
            guard let move = picture.captureTrackpad(), move(.move(dx:dx,dy:dy)) else { throw FixtureFault.wrongResult }
            try await check("acknowledged movement") { self.padReplies.isEmpty && !self.needsMotion && self.clickNotice == nil }
        }
        selectMode(.trackpad)
        swipeTarget = .automatic
        try await check("host pointer available before first gesture") { self.picture.cursorInViewport != nil }
        let scene = picture.window?.windowScene
        scene?.requestGeometryUpdate(.iOS(interfaceOrientations:.landscapeRight))
        try await check("wide desktop") { self.wideWindow }
        try await wait(650)
        toggleFullScreen()
        try await wait(850)
        guard canUseKeyboard, !qaTop, desktop?.previewSeconds == nil else { throw FixtureFault.wrongResult }
        try await shot("navigation")
        picture.testCenterZoom()
        try await wait(380)
        let before = picture.contentOffset.x
        let ratio = picture.bounds.width / picture.testImageWidth
        try await move(0.32*ratio,0)
        guard picture.contentOffset.x > before + 2, let point = picture.cursorInViewport,
              point.x < picture.bounds.width * 0.82 else { throw FixtureFault.wrongResult }
        logCheck("PASS cursor leads edge at 82 percent")
        let generation = picture.viewportVersion
        try await move(1,1)
        try await check("toolbar jumped up, gesture remains valid") { self.qaTop && generation == self.picture.viewportVersion }
        try await shot("panel-top")
        qaTucked = true
        try await shot("tucked-top")
        try await move(0,-1)
        try await check("toolbar jumped down on reverse approach") { !self.qaTop && generation == self.picture.viewportVersion }
        try await shot("tucked-bottom")
        qaTucked = false
        try await shot("panel-bottom")
        picture.fit()
        try await wait(500)
        qaTools = true
        try await shot("desktop-menu")
        qaTools = false
        try await wait(350)

        let beforeScroll = clickNumber
        let prior = prepareNavigation()
        guard deck == nil, prior != nil else { throw FixtureFault.wrongResult }
        selectMode(.viewOnly)
        guard prepareNavigation() == nil, prior?(.page(.previous)) != true else { throw FixtureFault.wrongResult }
        picture.testContacts(2,dx:0,dy:20)
        picture.testContacts(3,dx:-120,dy:0)
        guard clickNumber == beforeScroll, pendingScreen == nil else { throw FixtureFault.wrongResult }
        selectMode(.trackpad)
        try await wait(120)
        picture.testContacts(2,dx:0,dy:-10)
        try await check("two-finger wheel with no keyboard") {
            self.inputReceipts.isEmpty && self.clickNumber == beforeScroll+1 && self.clickNotice == nil
        }
        selectMode(.direct)
        picture.testContacts(2,dx:0,dy:10)
        try await check("direct mode reverse scroll") {
            self.inputReceipts.isEmpty && self.clickNumber == beforeScroll+2 && self.clickNotice == nil
        }
        try await wait(180)
        let center = CGPoint(x:picture.bounds.midX + picture.testImageWidth*0.1, y:picture.bounds.midY)
        guard let click = picture.captureTap(at:center, button:.secondary) else { throw FixtureFault.wrongResult }
        click()
        try await check("direct right click at contact, no extra left") {
            self.clickNumber == beforeScroll+3 && self.awaitingClick == nil && self.clickNotice == nil
        }
        let old = prepareNavigation()
        picture.testContacts(3,dx:-74,dy:0)
        try await check("swipe left selected next display") { self.desktop?.selected == 102 && self.canUseKeyboard }
        guard old?(.wheel(0,77)) != true else { throw FixtureFault.wrongResult }
        picture.testContacts(3,dx:74,dy:0)
        try await check("swipe right selected previous display") { self.desktop?.selected == 101 && self.canUseKeyboard }
        selectMode(.trackpad)
        swipeTarget = .spaces
        picture.testContacts(3,dx:-110,dy:4)
        picture.testContacts(3,dx:114,dy:-5)
        try await check("macOS Spaces received both control-arrow commands once") {
            self.inputReceipts.isEmpty && self.clickNumber == beforeScroll+5 && self.clickNotice == nil &&
            self.desktop?.selected == 101 && self.pendingScreen == nil
        }
        swipeTarget = .automatic
        openDeck()
        try await check("keyboard keeps first responder with anchored menu") {
            self.keySink(self.picture.window)?.isFirstResponder == true
        }
        try await wait(650)
        try await shot("keys-menu")
        closeDeck()
        try await wait(520)
        guard clickNumber == beforeScroll+5, !began, audio == nil, connection === transport else {
            throw FixtureFault.wrongResult
        }
        stop()
        try await check("no launch during desktop gestures") { self.phase == .home && self.report?.verification == .preview }
        logCheck("SUCCESS Navigation")
    }
}
