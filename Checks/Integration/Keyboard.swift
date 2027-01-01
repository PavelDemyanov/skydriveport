// Appended only to the fixture CallModel. Runs on synthetic video/audio and a mock Mac event sink.
#if !targetEnvironment(simulator)
#error("Simulation only")
#endif
extension CallModel {
    private func keySink(_ view: UIView?) -> NativeKeys.Sink? {
        guard let view else { return nil }
        if let sink = view as? NativeKeys.Sink { return sink }
        for child in view.subviews { if let sink = keySink(child) { return sink } }
        return nil
    }

    private func findPad(_ view: UIView) -> FoldPadView? {
        if let pad = view as? FoldPadView { return pad }
        for child in view.subviews { if let pad = findPad(child) { return pad } }
        return nil
    }
    /// On the Duo simulator use Device Hub to rotate and change the hinge.
    /// This also catches the case where a hardware keyboard is simulated:
    /// we require the docked iOS keyboard to actually occupy screen space.
    private func keyboardOnDuo() async throws {
        selectMode(.trackpad)
        let connection = transport, start = time
        var visited = Set<String>()
        func pause(_ ms: UInt64) async throws { try await Task.sleep(nanoseconds: ms * 1_000_000) }
        let targets = Set(["inner-tall","inner-wide","outer-tall","outer-wide","fold-tall","fold-wide"])
        var waitingForSoftware = false
        while time-start < 265 && visited != targets {
            try await pause(150)
            guard phase == .preview, !began, audio == nil, connection === transport, clickNumber == 0 else {
                throw FixtureFault.wrongResult
            }
            guard visible, let window = picture.window else { continue }
            let size = window.bounds.size
            let outer = max(size.width, size.height) < 805
            let pose = (outer ? "outer" : qaLayout?.divided == true ? "fold" : "inner") +
                (size.width > size.height ? "-wide" : "-tall")
            guard !visited.contains(pose) else { continue }
            try await pause(850)
            guard size == window.bounds.size, visible else { continue }
            if fullScreen { toggleFullScreen() }
            try await pause(450)
            guard let normal = qaLayout, normal.style != .full else { continue }
            let stablePose = (outer ? "outer" : normal.divided ? "fold" : "inner") +
                (size.width > size.height ? "-wide" : "-tall")
            guard stablePose == pose else { continue }
            func snap(_ kind: String, keyboard: Bool) async throws {
                try await pause(950)
                guard let layout = qaLayout, window.bounds.size == size, deck != nil, visible,
                      !layout.video.intersects(layout.controls), layout.controls.width >= 225,
                      layout.controls.height >= 54, picture.bounds.height >= 55, picture.bounds.width > 145,
                      time - lastView < 1.6 else { throw FixtureFault.wrongResult }
                if pose == "fold-wide" {
                    guard let pad = layout.keyboardPad, !pad.intersects(layout.video),
                          !pad.intersects(layout.controls), pad.height >= 115,
                          self.findPad(window) != nil else { throw FixtureFault.wrongResult }
                }
                if keyboard {
                    guard keySink(window)?.isFirstResponder == true,
                          size.height - layout.controls.maxY > 160 else { throw FixtureFault.wrongResult }
                }
                logCheck("SNAP \(pose)-\(kind) \(outer ? 1 : 3) \(size) video=\(layout.video.size) panel=\(layout.controls.size)")
                try await pause(1200)
            }
            openDeck()
            try await pause(1150)
            while let layout = qaLayout, size.height - layout.controls.maxY <= 160, time-start < 254 {
                if !waitingForSoftware {
                    logCheck("WAIT docked iOS keyboard. In Device Hub use Device > Keyboard > Toggle Software Keyboard.")
                    waitingForSoftware = true
                }
                try await pause(250)
                guard deck != nil, visible, phase == .preview else { throw FixtureFault.wrongResult }
            }
            waitingForSoftware = false
            try await snap("keyboard",keyboard: true)
            softwareKeys = false
            try await snap("tools",keyboard: false)
            closeDeck()
            try await pause(510)
            toggleFullScreen()
            try await pause(490)
            openDeck()
            try await snap("full",keyboard:true)
            softwareKeys = false
            try await snap("compact",keyboard:false)
            guard let shelf = qaLayout, shelf.clearance.roundEnds,
                  size.height - shelf.controls.maxY <= 10,
                  !shelf.video.intersects(shelf.controls) else { throw FixtureFault.wrongResult }
            logCheck("PASS compact margins \(pose) \(shelf.clearance)")
            closeDeck()
            try await pause(550)
            selectMode(.direct)
            qaTucked = true
            qaToolbarTop = true
            try await pause(490)
            guard qaTop, let floating = qaLayout, deck == nil,
                  floating.controls.minY + floating.clearance.topInset >= 15,
                  size.width - floating.controls.maxX + floating.clearance.rightInset >= 15,
                  time - lastView < 1.6 else { throw FixtureFault.wrongResult }
            logCheck("SNAP \(pose)-restore \(outer ? 1 : 3) \(size) restore=\(floating.clearance)")
            try await pause(1250)
            qaToolbarTop = false
            qaTucked = false
            selectMode(.trackpad)
            try await pause(300)
            guard fullScreen, visible, picture.window?.bounds.size == size else { throw FixtureFault.wrongResult }
            visited.insert(pose)
            logCheck("PASS Duo keyboard \(pose), \(visited.count) of 6, ready for next pose")
        }
        guard visited == targets, clickNumber == 0, transport === connection, !began else { throw FixtureFault.wrongResult }
        stop()
        try await check("desktop closed without starting voice") {
            self.phase == .home && self.report?.verification == .preview
        }
        logCheck("SUCCESS Duo Keyboard")
    }

    /// Synthetic data over the real transport. The fixture never posts events
    /// or requests credentials, and its log contains only action numbers.
    private func exerciseField() async throws {
        let session = transport
        func wait(_ ms: UInt64) async throws { try await Task.sleep(nanoseconds:ms*1_000_000) }
        func shot(_ label: String) async throws {
            try await wait(750)
            guard let window = picture.window, let qaLayout, phase == .preview, visible,
                  session === transport, !qaLayout.video.intersects(qaLayout.controls),
                  picture.bounds.height >= 55, time - lastView < 1.6 else { throw FixtureFault.wrongResult }
            let d = max(window.bounds.width,window.bounds.height) < 805 ? 1 : 3
            logCheck("SNAP \(label) \(d) screen=\(window.bounds.size) video=\(qaLayout.video.size) panel=\(qaLayout.controls.size)")
            try await wait(1860)
        }
        try await check("protected capability") { self.canUseKeyboard && self.desktop?.protectedKeys == true }
        selectMode(.direct)
        if !fullScreen { toggleFullScreen() }
        try await wait(380)
        openDeck()
        try await check("secure keyboard before first reply") {
            self.heldAnswer != nil && self.keySink(self.picture.window)?.isFirstResponder == true
        }
        guard let id = deck, let sink = keySink(picture.window), sink.isSecureTextEntry,
              let heldAnswer, sink.entry == .checking else { throw FixtureFault.wrongResult }
        awaitingFirst = false
        self.heldAnswer = nil
        receiveFocus(heldAnswer)
        guard case .manual(let token) = keyboardEntry else { throw FixtureFault.wrongResult }
        func ready() -> Bool {
            self.deck == id && self.softwareKeys && self.phase == .preview && !self.began && self.audio == nil &&
            self.keySink(self.picture.window) === sink && sink.isFirstResponder && sink.textStorage.length == 0
        }
        let count = clickNumber
        let applied = sink.entry == keyboardEntry
        guard !applied, sink.entry == .checking else { throw FixtureFault.wrongResult }
        sink.insertText("a")
        logCheck("First stroke, rendered=\(applied) request=\(clickNumber == count+1) checking=\(clickNotice == "Проверяю поле…")")
        guard clickNumber == count+1, clickNotice == nil else { throw FixtureFault.wrongResult }
        try await check("first protected key acknowledged, responder retained") {
            ready() && self.clickNumber == count+1 && self.inputReceipts.isEmpty && self.keyboardEntry == .manual(token)
        }
        try await shot("private-tall")
        sink.insertText("Б")
        sink.insertText("#")
        sink.deleteBackward()
        try await check("manual Unicode and deletion acknowledged") {
            ready() && self.clickNumber == count+4 && self.inputReceipts.isEmpty && self.keyboardEntry == .manual(token)
        }
        guard !typeOnMac(.text("blocked"),deckID:id), !typeOnMac(.key(.enter,[]),deckID:id),
              !typeOnMac(.chord("v",.command),deckID:id),
              !typeOnMac(.manual(UUID(),.backspace),deckID:id) else { throw FixtureFault.wrongResult }
        sink.insertText("many")
        sink.insertText("\n")
        sink.setMarkedText("ね", selectedRange:NSRange(location:1,length:0))
        sink.unmarkText()
        guard ready(), clickNumber == count+4 else { throw FixtureFault.wrongResult }
        try await wait(2620)
        let scene = picture.window?.windowScene
        scene?.requestGeometryUpdate(.iOS(interfaceOrientations:.landscapeRight))
        try await check("same protected responder after rotation") { self.wideWindow && ready() }
        try await shot("private-wide")
        sink.insertText("x")
        try await check("focus lost mid-stroke, no replay") {
            ready() && self.clickNumber == count+5 && self.inputReceipts.isEmpty && self.keyboardEntry == .changed
        }
        sink.insertText("y")
        guard clickNumber == count+5 else { throw FixtureFault.wrongResult }
        try await wait(2600)
        try await shot("private-changed")
        checkField()
        try await check("unavailable system responder stays local") { self.keyboardEntry == .onMac && ready() }
        sink.insertText("g")
        guard clickNumber == count+5 else { throw FixtureFault.wrongResult }
        try await wait(2600)
        try await shot("private-local")
        let center = CGPoint(x:picture.bounds.midX, y:picture.bounds.midY)
        guard let tap = picture.captureTap(at:center) else { throw FixtureFault.wrongResult }
        tap()
        guard clickNumber == count+6 else { throw FixtureFault.wrongResult }
        do {
            try await check("refocused ordinary input") { self.keyboardEntry == .ordinary && ready() && !sink.isSecureTextEntry }
        } catch {
            logCheck("FAILED ordinary=\(keyboardEntry == .ordinary) open=\(deck == id) native=\(softwareKeys) retained=\(keySink(picture.window) === sink) focus=\(sink.isFirstResponder) restricted=\(sink.isSecureTextEntry)")
            throw error
        }
        sink.insertText("k")
        try await check("newly protected ordinary key refused, no keyboard collapse") {
            if case .manual(let next) = self.keyboardEntry {
                return ready() && sink.isSecureTextEntry && next != token && self.clickNumber == count+7
            }
            return false
        }
        guard !typeOnMac(.manual(token,.backspace),deckID:id) else { throw FixtureFault.wrongResult }
        logCheck("Second field, rendered=\(sink.entry == keyboardEntry)")
        sink.insertText("7")
        try await check("closing prompt cannot retarget private text") {
            ready() && self.clickNumber == count+8 && self.inputReceipts.isEmpty && self.keyboardEntry == .changed
        }
        sink.insertText("j")
        guard clickNumber == count+8 else { throw FixtureFault.wrongResult }
        checkField()
        try await check("return to ordinary field without reopening") {
            self.keyboardEntry == .ordinary && ready() && !sink.isSecureTextEntry
        }
        sink.insertText("z")
        try await check("ordinary text acknowledged once") {
            ready() && self.clickNumber == count+9 && self.inputReceipts.isEmpty
        }
        closeDeck()
        guard !typeOnMac(.manual(token,.backspace),deckID:id) else { throw FixtureFault.wrongResult }
        stop()
        try await check("end of fields session") { self.phase == .home && self.report?.verification == .preview }
        logCheck("SUCCESS Fields")
    }

    private func exerciseKeyboard() async throws {
        let session = transport
        func wait(_ ms: UInt64) async throws { try await Task.sleep(nanoseconds: ms*1_000_000) }
        func shot(_ label: String) async throws {
            try await wait(800)
            guard let window = picture.window, let qaLayout, phase == .preview || phase == .live,
                  visible, session === transport, !qaLayout.video.intersects(qaLayout.controls),
                  picture.bounds.width > 145, picture.bounds.height >= 55, time - lastView < 1.6 else {
                logCheck("FAILED image at \(label) \(picture.bounds.size)")
                throw FixtureFault.wrongResult
            }
            let d = max(window.bounds.width,window.bounds.height) < 805 ? 1 : 3
            logCheck("SNAP \(label) \(d) screen=\(window.bounds.size) video=\(qaLayout.video.size) panel=\(qaLayout.controls.size)")
            try await wait(1080)
        }
        try await check("desktop capability before voice") { self.canUseKeyboard && self.desktop?.previewSeconds == nil }
        selectMode(.viewOnly)
        openDeck()
        guard deck == nil, !canUseKeyboard else { throw FixtureFault.wrongResult }
        selectMode(.trackpad)
        try await shot("desktop")
        // A cancelled or delayed focus click cannot leak text into the old field.
        // Simulate out-of-order results even if the pointer UI has been resized.
        awaitingClick = (5000, time+3)
        openDeck()
        guard let first = deck, !typeOnMac(.text("blocked"),deckID:first) else { throw FixtureFault.wrongResult }
        cursorResult(CursorReply(5000, .busy))
        viewportChanged()
        guard !typeOnMac(.key(.enter,[]),deckID:first) else { throw FixtureFault.wrongResult }
        awaitingClick = (5001, time+3)
        cursorResult(CursorReply(5000, .sent))
        guard !typeOnMac(.chord("c",.command),deckID:first) else { throw FixtureFault.wrongResult }
        clickResult(ClickResult(5001, .stale))
        guard !typeOnMac(.text("blocked"),deckID:first) else { throw FixtureFault.wrongResult }
        awaitingClick = (5002, time+3)
        clickResult(ClickResult(5002, .sent))
        logCheck("PASS pending, cancelled and superseded focus clicks block input across resize")
        try await check("software keyboard focus") { self.keySink(self.picture.window)?.isFirstResponder == true }
        try await shot("keyboard")
        guard let sink = keySink(picture.window) else { throw FixtureFault.wrongResult }
        let count = clickNumber
        selectMode(.direct)
        try await wait(230)
        guard screenMode == .direct && deck == first && sink.isFirstResponder else { throw FixtureFault.wrongResult }
        selectMode(.trackpad)
        try await wait(230)
        guard screenMode == .trackpad && deck == first && sink.isFirstResponder else { throw FixtureFault.wrongResult }
        logCheck("PASS switch between trackpad and direct without losing keyboard focus")
        sink.insertText("Привет 👩🏽‍🚀")
        sink.setMarkedText("ね", selectedRange: NSRange(location:1,length:0))
        guard clickNumber == count+1 else { throw FixtureFault.wrongResult }
        sink.setMarkedText("猫", selectedRange: NSRange(location:1,length:0))
        sink.unmarkText()
        sink.deleteBackward()
        guard sink.textStorage.length == 0, clickNumber == count+3 else { throw FixtureFault.wrongResult }
        guard typeOnMac(.chord("c",.command),deckID:first), typeOnMac(.key(.tab,.shift),deckID:first),
              typeOnMac(.key(.f12,[]),deckID:first), typeOnMac(.key(.right,.option),deckID:first),
              typeOnMac(.scroll(0, -56),deckID:first) else { throw FixtureFault.wrongResult }
        try await check("text, composition, deletion, shortcuts, wheel acknowledged") { self.inputReceipts.isEmpty }
        guard clickNotice == nil, !began, audio == nil, !talking && !needsCheck else { throw FixtureFault.wrongResult }
        let scene=picture.window?.windowScene
        scene?.requestGeometryUpdate(.iOS(interfaceOrientations:.landscapeRight))
        try await check("keyboard rotates") { self.wideWindow }
        try await shot("keyboard-wide")
        guard self.deck == first, keySink(picture.window)?.isFirstResponder == true else { throw FixtureFault.wrongResult }
        softwareKeys = false
        try await shot("tools-wide")
        closeDeck()
        guard !typeOnMac(.key(.enter,[]),deckID:first), !began else { throw FixtureFault.wrongResult }
        try await wait(400)
        toggleFullScreen()
        try await wait(450)
        openDeck()
        try await shot("keys-full")
        guard let second = deck, second != first else { throw FixtureFault.wrongResult }
        scene?.requestGeometryUpdate(.iOS(interfaceOrientations:.portrait))
        try await check("full portrait keyboard") { !self.wideWindow }
        try await shot("keys-full-tall")
        selectMode(.viewOnly)
        guard deck == nil, !typeOnMac(.text("blocked"),deckID:second) else { throw FixtureFault.wrongResult }
        selectMode(.direct)
        guard desktop?.previewSeconds == nil, !began, audio == nil else { throw FixtureFault.wrongResult }
        logCheck("PASS desktop without preview countdown or renewal")
        toggleFullScreen()
        try await wait(450)
        openDeck(software:false)
        try await shot("tools-tall")
        guard let tel = deck else { throw FixtureFault.wrongResult }
        select(102)
        guard deck == nil, !typeOnMac(.text("blocked"),deckID:tel) else { throw FixtureFault.wrongResult }
        try await check("new display requires fresh frame") { self.desktop?.selected == 102 && self.canUseKeyboard }
        openDeck(software:false)
        try await check("new display keyboard checked") { self.keyboardEntry == .ordinary }
        guard let id = deck, typeOnMac(.key(.escape,[]),deckID:id) else { throw FixtureFault.wrongResult }
        try await check("secondary display acknowledged") { self.inputReceipts.isEmpty }
        closeDeck()
        enableVoice(allowExisting:false)
        try await check("fixture voice authorized",limit:18) { self.readyToTalk }
        toggleContinuous()
        try await check("synthetic microphone") { self.transmitting && self.update?.micSignal == true }
        openDeck()
        try await check("live keyboard checked") { self.keyboardEntry == .ordinary }
        guard let liveID = deck, !talking, !transmitting, !continuous,
              !typeOnMac(.renewPreview,deckID:liveID),
              typeOnMac(.key(.left, .shift),deckID:liveID) else { throw FixtureFault.wrongResult }
        try await shot("keys-live")
        guard inputReceipts.isEmpty, clickNotice == nil, !talking, !transmitting else { throw FixtureFault.wrongResult }
        stop()
        guard deck == nil, !typeOnMac(.key(.enter,[]),deckID:liveID) else { throw FixtureFault.wrongResult }
        try await check("confirmed stop with keyboard") { self.phase == .home && self.report?.verification == .stopped }
        logCheck("SUCCESS Keyboard")
    }
}
