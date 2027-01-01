// Appended only to the isolated iOS simulator fixture in a temporary build directory.
#if !targetEnvironment(simulator)
#error("Test fixtures are simulator-only")
#endif
// Substituted by run.py in the disposable simulator copy only. No
// credentials are ever returned, and no system biometric settings change.
private final class FixtureBiometricAttempt {
    private var completion: ((Result<Credential?, SecurityFailure>) -> Void)?
    private(set) var invalidated = false
    private(set) var requestedKey = false
    func start(loadKey: Bool, completion: @escaping (Result<Credential?,SecurityFailure>) -> Void) {
        requestedKey = loadKey
        self.completion = completion
    }
    func invalidate() { invalidated = true }
    func approve() { completion?(.success(nil)) }
    func finish(_ fault: SecurityFailure) { completion?(.failure(fault)) }
}
enum FixtureFault: Error { case timeout, wrongResult }
private extension Credential {
    var fixtureRelay: RelayConfig? {
        if let relay { return relay }
        guard let relayURL,relayURL.hasPrefix("ws://127.0.0.1:"),let relayToken else { return nil }
        return try? RelayConfig(address:relayURL,token:relayToken)
    }
}
enum TestVault {
    static var onlyForThisRun:Credential?
    static var draft: Credential?
    static var rejectNext = false
    static func receive(_ credential:Credential) throws { onlyForThisRun = credential }
    static func stage(_ credential: Credential) throws {
        if rejectNext { rejectNext = false; throw SecurityFailure.store }
        draft = credential
    }
    static func commitStaged() { onlyForThisRun = draft; draft = nil }
    static func discardStaged() { draft = nil }
}
extension CallModel {
    private var folder: URL { FileManager.default.urls(for:.documentDirectory,in:.userDomainMask)[0] }
    private func logCheck(_ name:String) {
        let path = folder.appendingPathComponent("results.txt")
        let past = (try? String(contentsOf:path,encoding:.utf8)) ?? ""
        try? (past + name + "\n").write(to:path,atomically:true,encoding:.utf8)
    }
    private func check(_ name:String,limit:Double=8,_ predicate:() -> Bool) async throws {
        let end = time + limit
        while !predicate() {
            if time > end {
                logCheck("FAILED \(name) in \(phase), visible=\(visible), issue=\(issue ?? "none"), title=\(report?.title ?? "none"), reason=\(report?.reason ?? "none")")
                throw FixtureFault.timeout
            }
            try await Task.sleep(nanoseconds:50_000_000)
        }
        logCheck("PASS " + name)
    }
    private func callForTest(_ operation:Goal, _ route:RouteMode) throws {
        guard phase == .home else { throw FixtureFault.wrongResult }
        issue=nil
        report=nil
        self.mode=route
        if case .pair(let invite) = operation {
            key=try PairingKey(bytes:invite.secret)
            relay=nil
            attempts=[.wifi("127.0.0.1")]
        } else {
            guard let fixture=TestVault.onlyForThisRun else { throw FixtureFault.wrongResult }
            key=try PairingKey(bytes:fixture.secret)
            relay=fixture.fixtureRelay
            attempts=route == .internet ? [.relay] : [.wifi("127.0.0.1")]
        }
        goal=operation
        phase = .connecting
        if case .preview = operation, route == .local,
           ProcessInfo.processInfo.arguments.contains("--discover") {
            attempts = []  // Only authenticated Bonjour discovery can satisfy this test.
            findMac()
        } else { next("Не сработал тестовый маршрут.") }
    }
    private func padSequence(_ title: String) async throws {
        guard desktop?.trackpad == true, screenMode == .trackpad else { throw FixtureFault.wrongResult }
        try await Task.sleep(nanoseconds: 360_000_000)
        let prior = clickNumber
        guard let old = picture.captureTrackpad() else { throw FixtureFault.wrongResult }
        selectMode(.viewOnly)
        guard !old(.primary), picture.captureTrackpad() == nil else { throw FixtureFault.wrongResult }
        selectMode(.trackpad)
        guard !old(.secondary), picture.captureTap(at: picture.center) == nil,
              let motion = picture.captureTrackpad(), motion(.move(dx: 0.125, dy: -0.0625)),
              let button = picture.captureTrackpad(), button(.primary) else { throw FixtureFault.wrongResult }
        try await check("ordered move and left click " + title) {
            self.clickNumber == prior+2 && self.padReplies.isEmpty && self.clickNotice == nil && !self.needsMotion
        }
        try await Task.sleep(nanoseconds: 250_000_000)
        guard let right = picture.captureTrackpad(), right(.secondary) else { throw FixtureFault.wrongResult }
        try await check("right click at retained cursor " + title) {
            self.clickNumber == prior+3 && self.padReplies.isEmpty && self.clickNotice == nil && self.awaitingClick == nil
        }
    }
    private func centerClick(_ title:String) async throws {
        let restore = screenMode
        if restore != .direct { selectMode(.direct) }
        defer { if restore != .direct { selectMode(restore) } }
        try await Task.sleep(nanoseconds:380_000_000)
        let center = CGPoint(x:picture.bounds.midX, y:picture.bounds.midY)
        let prior = clickNumber
        guard let send = picture.captureTap(at:center) else {
            logCheck("FAILED no tap on visible canvas " + title)
            throw FixtureFault.wrongResult
        }
        try await Task.sleep(nanoseconds:255_000_000)
        send()
        try await check(title) {
            self.clickNumber == prior+1 && self.awaitingClick == nil && self.clickNotice == nil
        }
    }
    private var wideWindow: Bool {
        guard let size = picture.window?.bounds.size else { return false }
        return size.width > size.height
    }
    private func checkFull(_ label: String) async throws {
        let scale = picture.zoomScale, count = clickNumber, before = picture.bounds.size
        let guarded = phase, prompt = usagePrompt, activeTransport = transport
        let version = picture.viewportVersion
        let stale = picture.captureTrackpad()
        toggleFullScreen()
        try await check("immersive " + label) {
            self.fullScreen && self.picture.bounds.size != before &&
            self.picture.viewportVersion != version && self.visible && self.phase == guarded
        }
        try await Task.sleep(nanoseconds: 950_000_000)
        guard stale?(.primary) != true, clickNumber == count, abs(scale-picture.zoomScale) < 0.02,
              transport === activeTransport, usagePrompt == prompt else { throw FixtureFault.wrongResult }
        toggleFullScreen()
        try await check("restore " + label) {
            !self.fullScreen && self.picture.bounds.size == before && abs(scale-self.picture.zoomScale) < 0.02 &&
            self.phase == guarded && self.visible && self.transport === activeTransport && self.usagePrompt == prompt
        }
        try await Task.sleep(nanoseconds: 420_000_000)
    }
    private func testAuthentication() async throws {
        guard PhoneBiometry(.faceID) == .face, PhoneBiometry(.touchID) == .touch,
              PhoneBiometry(.none) == .unavailable,
              SecurityFailure.biometric(LAError.biometryLockout.rawValue) == .locked,
              SecurityFailure.biometric(LAError.biometryNotEnrolled.rawValue) == .notEnrolled,
              SecurityFailure.biometric(LAError.systemCancel.rawValue) == .interrupted,
              SecurityFailure.biometric(LAError.userCancel.rawValue) == .cancelled,
              SecurityFailure.biometric(LAError.authenticationFailed.rawValue) == .refused,
              SecurityFailure.keychain(errSecInteractionNotAllowed) == .unavailableKey,
              SecurityFailure.keychain(errSecItemNotFound) == .lost,
              SecurityFailure.keychain(errSecUserCanceled) == .cancelled,
              SecurityFailure.keychain(errSecNotAvailable) == .unavailableKey,
              SecurityFailure.keychain(errSecAuthFailed) != .lost else { throw FixtureFault.wrongResult }
        logCheck("PASS biometric types and keychain error mapping")
        connect()
        guard let old = authentication, old.requestedKey else { throw FixtureFault.wrongResult }
        stop()
        guard phase == .home, old.invalidated else { throw FixtureFault.wrongResult }
        connect()
        guard let current = authentication, old !== current else { throw FixtureFault.wrongResult }
        old.finish(.locked)
        try await Task.sleep(nanoseconds:140_000_000)
        guard authentication === current, phase == .authenticating, issue == nil else { throw FixtureFault.wrongResult }
        logCheck("PASS stale biometric callback cannot affect the next attempt")
        scene(.inactive)
        guard authentication === current && !current.invalidated else { throw FixtureFault.wrongResult }
        scene(.active)
        current.finish(.cancelled)
        try await check("biometric cancel releases context silently") {
            self.phase == .home && self.issue == nil && current.invalidated && self.authentication == nil
        }
        connect()
        guard let bg = authentication else { throw FixtureFault.wrongResult }
        scene(.background)
        bg.finish(.refused)
        scene(.active)
        try await Task.sleep(nanoseconds:80_000_000)
        guard bg.invalidated, phase == .home, issue == nil else { throw FixtureFault.wrongResult }
        logCheck("PASS background cancels authentication and late result")
        connect()
        guard let stuck = authentication, let timeout = authTimeout else { throw FixtureFault.wrongResult }
        timeout.perform()
        guard stuck.invalidated, phase == .home, issue == SecurityFailure.timeout.errorDescription else { throw FixtureFault.wrongResult }
        issue = nil
        connect()
        guard let retry = authentication else { throw FixtureFault.wrongResult }
        retry.finish(.locked)
        try await check("biometric timeout recovers and lockout has its own instructions") {
            self.phase == .home && self.issue == SecurityFailure.locked.errorDescription && self.transport == nil
        }
        issue = nil
        try await Task.sleep(nanoseconds:400_000_000)
    }
    func exercise() async {
        do {
            try await Task.sleep(nanoseconds:600_000_000)
            try await testAuthentication()
            let qr = folder.appendingPathComponent("test.qr")
            let text = try String(contentsOf:qr,encoding:.utf8)
            try? FileManager.default.removeItem(at:qr)
            let invitation = try Invitation.decode(text)
            if ProcessInfo.processInfo.arguments.contains("--codes") {
                try await exerciseCodePairing(invitation)
                return
            }
            try callForTest(.pair(invitation),.local)
            try await check("one-time enrollment") { self.phase == .home && TestVault.onlyForThisRun != nil }
            let direct:RouteMode = .local
            let remote:RouteMode = TestVault.onlyForThisRun?.fixtureRelay == nil ? .local : .internet
            logCheck(remote == .internet ? "relay configured" : "local only")
            try await Task.sleep(nanoseconds:900_000_000)
            let full = ProcessInfo.processInfo.arguments.contains("--long")
            for i in 1...(full ? 11 : 4) {
                let onlyRemote = ["--reading", "--navigation", "--keyboard", "--fields", "--endurance", "--drag", "--drag-ui"].contains { ProcessInfo.processInfo.arguments.contains($0) }
                let route = i == 1 && !onlyRemote ? direct : remote
                try callForTest(.preview,route)
                try await check("preview \(i)",limit:14) { self.canStart && self.desktop?.open == (i == 3) }
                if ProcessInfo.processInfo.arguments.contains("--reading") {
                    let existing = transport
                    guard desktop?.focusFrame == true, route == .internet else { throw FixtureFault.wrongResult }
                    picture.window?.windowScene?.requestGeometryUpdate(.iOS(interfaceOrientations:.landscapeRight))
                    try await check("reading landscape") { self.wideWindow }
                    toggleFullScreen()
                    try await Task.sleep(nanoseconds:750_000_000)
                    let magnification: CGFloat = ProcessInfo.processInfo.arguments.contains("--zoom") ? 2.2 : 1.6
                    picture.testCenterZoom(magnification)
                    // Still require a first live, interactive frame within the
                    // normal deadline. Waiting for all *colour* bytes is separate.
                    let trickle = ProcessInfo.processInfo.arguments.contains("--trickle")
                    let sharpening = time
                    try await check("detail over relay",limit:trickle ? 100:12) { self.picture.testNativeReading }
                    logCheck("Full viewport ms " + String(Int((time-sharpening)*1000)))
                    let prior = inputFrame
                    try await centerClick("center with details")
                    if ProcessInfo.processInfo.arguments.contains("--cell") {
                        // Cross the capacity cliff after the fast tier has
                        // had time to engage. No interaction with a real Mac.
                        let begin = time
                        var count = 0
                        while time-begin < 21 {
                            guard transport === existing, phase == .preview, audio == nil, !began else {
                                logCheck("FAILED moving preview: " + (report?.reason ?? issue ?? "lost"))
                                throw FixtureFault.wrongResult
                            }
                            if visible, let glide = picture.captureTrackpad(),
                               glide(.move(dx:count%2 == 0 ? 1.0/128 : -1.0/128,dy:0)) { count += 1 }
                            try await Task.sleep(nanoseconds:90_000_000)
                        }
                        logCheck("PASS moving preview, sent " + String(count))
                        try await check("new frames after rate recovery",limit:8) {
                            self.visible && self.time-self.lastView < 1 && self.picture.testNativeReading
                        }
                    } else if ProcessInfo.processInfo.arguments.contains("--handoff") {
                        try await Task.sleep(nanoseconds:500_000_000)
                        guard let move = picture.captureTrackpad() else { throw FixtureFault.wrongResult }
                        for j in 0..<18 {
                            guard move(.move(dx:j%2 == 0 ? 1.0/128 : -1.0/128,dy:0))
                            else { throw FixtureFault.wrongResult }
                            try await Task.sleep(nanoseconds:65_000_000)
                        }
                        logCheck("HOLD phone downlink")
                        try await check("input suspended while screen is stale",limit:4) {
                            self.phase == .preview && !self.visible && !self.canStart &&
                            !self.canUseKeyboard && self.picture.captureTrackpad() == nil
                        }
                        guard !move(.primary), transport === existing else { throw FixtureFault.wrongResult }
                        if ProcessInfo.processInfo.arguments.contains("--blackout") {
                            try await check("long interruption ended",limit:10) {
                                self.phase == .home && self.transport == nil && !self.began && self.audio == nil
                            }
                            logCheck("SUCCESS Reading")
                            return
                        }
                        let frozen = inputFrame
                        try await check("same connection resumed",limit:10) {
                            self.transport === existing && self.phase == .preview && self.visible &&
                            self.inputFrame > frozen && self.time-self.lastView < 1 && self.canStart
                        }
                        guard !move(.primary), let next = picture.captureTrackpad(),
                              next(.move(dx:1.0/128,dy:0)) else { throw FixtureFault.wrongResult }
                        try await check("cursor works after recovery",limit:6) {
                            self.padReplies.isEmpty && self.picture.testNativeReading && self.visible
                        }
                    } else { try await Task.sleep(nanoseconds:6_200_000_000) }
                    guard transport === existing, phase == .preview, audio == nil, !began, visible,
                          picture.testNativeReading, inputFrame > prior, time-lastView < 2,
                          abs(picture.zoomScale-magnification) < 0.01 else { throw FixtureFault.wrongResult }
                    logCheck("SNAP reading 1 displayed")
                    if full {
                        // Cross several independent keyframes at very low speed.
                        let firstSerial = inputFrame
                        for _ in 0..<45 {
                            try await Task.sleep(nanoseconds:1_000_000_000)
                            guard transport === existing, phase == .preview, audio == nil, !began, visible,
                                  time-lastView < 3, abs(picture.zoomScale-magnification) < 0.01 else {
                                throw FixtureFault.wrongResult
                            }
                        }
                        guard inputFrame > firstSerial, picture.testNativeReading else { throw FixtureFault.wrongResult }
                        logCheck("SNAP reading-final 1 displayed")
                    }
                    try await Task.sleep(nanoseconds:1_300_000_000)
                    select(102)
                    try await check("fresh detail on display 102",limit:trickle ? 196:14) {
                        self.visible && self.desktop?.selected == 102 && self.picture.testNativeReading
                    }
                    guard transport === existing, phase == .preview, !began, audio == nil else { throw FixtureFault.wrongResult }
                    try await Task.sleep(nanoseconds:2_500_000_000)
                    logCheck("SNAP reading-other 1 displayed")
                    try await Task.sleep(nanoseconds:1_000_000_000)
                    stop()
                    try await check("reading closed without agent") {
                        self.phase == .home && self.report?.verification == .preview
                    }
                    logCheck("SUCCESS Reading")
                    return
                }
                let hands = ProcessInfo.processInfo.arguments.contains("--drag-ui")
                if hands || ProcessInfo.processInfo.arguments.contains("--menus") {
                    picture.accessibilityIdentifier = "RemoteCanvas"
                    let existing = transport, initial = clickNumber
                    selectMode(.trackpad)
                    let scene = picture.window?.windowScene
                    scene?.requestGeometryUpdate(.iOS(interfaceOrientations: .landscapeRight))
                    try await check("landscape ready") { self.wideWindow }
                    try await Task.sleep(nanoseconds:750_000_000)
                    logCheck("PASS ready for interaction")
                    var keyboardSeen = false, fullSeen = false
                    // The simulator-only UI test moves the pill, scrolls each
                    // menu and closes the keyboard before choosing view only.
                    for _ in 0..<900 {
                        try await Task.sleep(nanoseconds:200_000_000)
                        guard phase == .preview, transport === existing, !began, audio == nil,
                              hands || clickNumber == initial, desktop?.previewSeconds == nil else {
                            throw FixtureFault.wrongResult
                        }
                        if deck != nil { keyboardSeen = true }
                        if fullScreen { fullSeen = true }
                        if fullSeen && (hands || keyboardSeen) && screenMode == .viewOnly && !fullScreen { break }
                    }
                    guard fullSeen, hands || keyboardSeen, screenMode == .viewOnly, !fullScreen,
                          !hands || (clickNumber > initial && activeDrag == nil) else {
                        throw FixtureFault.wrongResult
                    }
                    stop()
                    try await check("end of interactive session") {
                        self.phase == .home && self.report?.verification == .preview
                    }
                    selectMode(.trackpad)
                    logCheck("SUCCESS Interactive")
                    return
                }
                if ProcessInfo.processInfo.arguments.contains("--drag") {
                    try await testDrag()
                    return
                }
                if ProcessInfo.processInfo.arguments.contains("--navigation") {
                    try await testNavigation()
                    return
                }
                if ProcessInfo.processInfo.arguments.contains("--endurance") {
                    let connected = transport
                    selectMode(.trackpad)
                    let started = time
                    for duration in [10, 290, 307] {
                        while time - started < Double(duration) {
                            try await Task.sleep(nanoseconds:1_000_000_000)
                            guard phase == .preview, transport === connected, !began, audio == nil,
                                  desktop?.previewSeconds == nil else { throw FixtureFault.wrongResult }
                        }
                        logCheck("PASS continuous desktop at \(duration) seconds")
                    }
                    guard let send = picture.captureTrackpad(), send(.move(dx:0.125,dy:-0.0625))
                    else { throw FixtureFault.wrongResult }
                    try await check("pointer still accepted after five minutes") {
                        self.padReplies.isEmpty && self.clickNotice == nil && self.lastMotion != 0
                    }
                    stop()
                    try await check("desktop closed without starting voice") {
                        self.phase == .home && self.report?.verification == .preview
                    }
                    logCheck("SUCCESS Unlimited Desktop")
                    return
                }
                if ProcessInfo.processInfo.arguments.contains("--duo-keys") {
                    try await keyboardOnDuo()
                    return
                }
                if ProcessInfo.processInfo.arguments.contains("--fields") {
                    try await exerciseField()
                    return
                }
                if ProcessInfo.processInfo.arguments.contains("--keyboard") {
                    try await exerciseKeyboard()
                    return
                }
                if ProcessInfo.processInfo.arguments.contains("--duo") || ProcessInfo.processInfo.arguments.contains("--duo-live") {
                    try await exerciseDuo()
                    return
                }
                if route == .internet {
                    guard desktop?.opus == true else { throw FixtureFault.wrongResult }
                    logCheck("PASS Opus negotiated")
                }
                if i == 1 {
                    if ProcessInfo.processInfo.arguments.contains("--discover") {
                        try await check("Bonjour with empty saved host list") { self.route == "Локальная сеть" }
                    }
                    try await Task.sleep(nanoseconds:800_000_000)
                    selectMode(.direct)
                    try await centerClick("single tap in local preview")
                    let center = CGPoint(x:picture.bounds.midX, y:picture.bounds.midY)
                    let border = CGPoint(x:center.x, y:picture.bounds.minY + 3)
                    guard picture.captureTap(at:border) == nil else { throw FixtureFault.wrongResult }
                    selectMode(.viewOnly)
                    guard picture.captureTap(at:center) == nil else { throw FixtureFault.wrongResult }
                    selectMode(.direct)
                    guard let stale = picture.captureTap(at:center) else { throw FixtureFault.wrongResult }
                    picture.setZoomScale(2.4,animated:false)
                    stale()
                    guard clickNumber == 1 else { throw FixtureFault.wrongResult }
                    logCheck("PASS letterbox, disabled taps and stale zoom ignored")
                    try await check("zoom") { self.magnification > 2.2 }
                    try await centerClick("tap after zoom")
                    try await checkFull("portrait")
                    picture.fit()
                    try await check("fit") { self.magnification < 1.1 }
                    selectMode(.trackpad)
                    try await padSequence("local preview")
                    guard let oldPad = picture.captureTrackpad() else { throw FixtureFault.wrongResult }
                    let scene=UIApplication.shared.connectedScenes.first as? UIWindowScene
                    scene?.requestGeometryUpdate(.iOS(interfaceOrientations:.landscapeRight))
                    try await check("landscape") { self.wideWindow }
                    try await Task.sleep(nanoseconds:1_300_000_000)
                    guard !oldPad(.primary), !oldPad(.move(dx:0.1,dy:0)) else { throw FixtureFault.wrongResult }
                    try await checkFull("landscape")
                    try await centerClick("landscape tap")
                    scene?.requestGeometryUpdate(.iOS(interfaceOrientations:.portrait))
                    try await check("portrait") { !self.wideWindow }
                    enableVoice(allowExisting:false)
                    guard preparingAudio && !began else { throw FixtureFault.wrongResult }
                    stop()
                    try await check("preview closed without agent") { self.phase == .home && self.report?.verification == .preview }
                    try await Task.sleep(nanoseconds:700_000_000)
                    try await check("cancelled audio preflight never started agent") {
                        self.phase == .home && self.audio == nil && !self.began && !self.needsCheck
                    }
                    continue
                }
                try await Task.sleep(nanoseconds:1_000_000_000)
                if i == 2 {
                    try await padSequence("remote preview")
                    guard let glide = picture.captureTrackpad() else { throw FixtureFault.wrongResult }
                    let prior = clickNumber
                    for j in 0..<36 {
                        guard glide(.move(dx: j%2 == 0 ? 1.0/128 : -1.0/128, dy: 0))
                        else { logCheck("FAILED sustained movement at sample " + String(j)); throw FixtureFault.wrongResult }
                        try await Task.sleep(nanoseconds: 56_000_000)
                    }
                    try await check("sustained motion with continuous frame receipts") {
                        self.clickNumber == prior + 36 && self.padReplies.isEmpty && self.clickNotice == nil &&
                        !self.needsMotion && self.visible && self.time-self.lastView < 1.8
                    }
                    if ProcessInfo.processInfo.arguments.contains("--stress") {
                        picture.setZoomScale(2.4,animated:false)
                        try await check("remote zoom before adaptation") { self.magnification > 2.2 }
                        for _ in 0..<38 {
                            try await Task.sleep(nanoseconds:500_000_000)
                            guard phase == .preview, time-lastView < 1.8, magnification > 2.2 else {
                                logCheck("FAILED continuous preview, age=\(time-lastView) phase=\(phase) zoom=\(magnification)")
                                throw FixtureFault.wrongResult
                            }
                        }
                        picture.fit()
                        logCheck("PASS 20 s dense preview with stable zoom")
                    }
                    CallAudioIO.interruptNextPreflight = true
                    enableVoice(allowExisting:false)
                    try await check("failed audio preflight retained preview without launch") {
                        self.issue?.contains("недоступного звука") == true && self.phase == .preview &&
                        self.audio == nil && !self.began && !self.needsCheck && self.canStart
                    }
                    issue = nil
                    try await Task.sleep(nanoseconds:600_000_000)
                }
                if i == 3 {
                    requestStart()
                    guard wantsConsent, !began else { throw FixtureFault.wrongResult }
                    wantsConsent = false
                    logCheck("PASS existing process needs separate takeover")
                }
                enableVoice(allowExisting:i == 3)
                try await check("audio preflight before start \(i)") {
                    self.phase == .preview && self.preparingAudio && !self.began && !self.needsCheck
                }
                if i == 9 {
                    try await check("wrong output after input switch rejected before launch") {
                        self.phase == .home && !self.needsCheck && self.report?.verification == .absent &&
                            self.report?.reason.contains("после смены входа") == true
                    }
                    continue
                }
                try await check("guard armed, agent live \(i)",limit:18) {self.phase == .live}
                if i == 2 {
                    try await check("voice already on, system capture, no automatic toggle") {
                        self.update?.input == .waiting && self.update?.systemMic == true &&
                        self.readyToTalk && self.update?.voiceMode == .voice && self.voiceNotice == nil && !self.talking
                    }
                    try await checkFull("live")
                } else if i == 3 {
                    try await check("missing panel revokes mic despite shared system capture") {
                        self.update?.input == .waiting && self.update?.systemMic != true && self.update?.voiceMode == nil &&
                            self.voiceState == .hidden && self.canShowPanel && !self.readyToTalk
                    }
                    guard let ticket = update?.readiness?.reveal else { throw FixtureFault.wrongResult }
                    push(true)
                    toggleContinuous()
                    transport?.send(try Frame(.showPanel,UUID()))
                    transport?.send(try Frame(.mute,false))
                    transport?.send(try Frame(.beginSpeech,SpeechRequest(permit: UUID())))
                    transport?.send(AudioPacket(sequence: 1, samples:Array(repeating:123, count:480)).frame(.audioUp))
                    try await Task.sleep(nanoseconds:1_100_000_000)
                    guard !transmitting, !talking, canShowPanel, voiceState == .hidden else { throw FixtureFault.wrongResult }
                    showPanel()
                    showPanel()
                    transport?.send(try Frame(.showPanel,ticket))
                    try await check("one reveal returns to voice without starting mic") {
                        self.readyToTalk && !self.talking && !self.transmitting && !self.canShowPanel
                    }
                } else if i == 10 {
                    try await check("unknown mode blocked while monitor stays healthy") {
                        self.voiceState == .unreadable && self.recoverySeconds != nil && !self.readyToTalk && !self.canShowPanel
                    }
                    let started=time
                    push(true)
                    toggleContinuous()
                    transport?.send(try Frame(.mute,false))
                    transport?.send(AudioPacket(sequence: 9, samples:Array(repeating:830, count:480)).frame(.audioUp))
                    try await check("unavailable session ends after 20 seconds",limit:26) {
                        self.phase == .home && self.report?.verification == .forced &&
                          self.report?.reason.contains("20 секунд") == true && !self.needsCheck
                    }
                    guard time-started > 15 && time-started < 25 else { throw FixtureFault.wrongResult }
                    logCheck(String(format:"blocked observed %.2f seconds", time-started))
                    try await Task.sleep(nanoseconds:800_000_000)
                    continue
                } else {
                    try await check("route \(i)") { self.update?.input == .virtual }
                }
                if i == 4 {
                    try await check("weekly usage pause before speech") {
                        self.usagePrompt?.limit == UsageLimit(.weekly, percentLeft:49) &&
                            self.update?.voiceMode == nil && !self.readyToTalk && !self.canToggleVoice
                    }
                    guard let challenge = usagePrompt else { throw FixtureFault.wrongResult }
                    // Normal controls, an old phone, and a stale confirmation must all be harmless.
                    push(true)
                    toggleContinuous()
                    switchVoice()
                    confirmResume(UsagePrompt(challenge.limit))
                    transport?.send(Frame(kind: .voice))
                    transport?.send(try Frame(.resumeVoice, UUID()))
                    transport?.send(try Frame(.mute, false))
                    transport?.send(AudioPacket(sequence: 1, samples: Array(repeating: 1500, count: 480)).frame(.audioUp))
                    transport?.send(try Frame(.mute, true))
                    try await Task.sleep(nanoseconds:1_500_000_000)
                    guard !talking, !continuous, !requestingVoice, usagePrompt == challenge,
                          update?.micSignal == false else { throw FixtureFault.wrongResult }
                    logCheck("PASS no mic or stale resume during pause")
                    let scene=UIApplication.shared.connectedScenes.first as? UIWindowScene
                    scene?.requestGeometryUpdate(.iOS(interfaceOrientations:.landscapeRight))
                    try await check("wide pause panel") { self.wideWindow }
                    try await Task.sleep(nanoseconds:2_100_000_000)
                    scene?.requestGeometryUpdate(.iOS(interfaceOrientations:.portrait))
                    try await check("portrait pause panel") { !self.wideWindow && self.canControlVoice }
                    try await Task.sleep(nanoseconds:700_000_000)
                    if ProcessInfo.processInfo.arguments.contains("--stress") {
                        try await centerClick("click Continue on paused screen")
                        try await check("manual click leaves text, never sends automatic Start Voice") {
                            self.usagePrompt == nil && self.update?.voiceMode == .typing && !self.talking &&
                              self.canToggleVoice && !self.readyToTalk
                        }
                        switchVoice()
                    } else {
                        confirmResume(challenge)
                        confirmResume(challenge)
                        try await check("Mac acknowledged and is checking voice") {
                            self.update?.changingVoice == true && !self.readyToTalk && !self.talking
                        }
                    }
                    try await check("confirmed resume waits for voice, phone mic still closed") {
                        self.usagePrompt == nil && self.update?.voiceMode == .voice && self.readyToTalk &&
                            !self.talking && !self.continuous
                    }
                    transport?.send(try Frame(.resumeVoice,challenge.id))
                }
                try await check("ready requires both mode and route \(i)") { self.readyToTalk && self.update?.readiness?.permit != nil }
                try await check("down audio \(i)") {(self.audio?.received ?? 0) > 3}
                let dense = ProcessInfo.processInfo.arguments.contains("--stress")
                try await check("return signal matches synthetic output \(i)") { self.soundFromMac == dense }
                let oldPermit=update?.readiness?.permit
                push(true)
                guard !transmitting, (audio?.counter ?? 0)==0 else { throw FixtureFault.wrongResult }
                try await check("push to talk \(i)") {
                    self.transmitting && self.update?.readiness?.speaking != nil && (self.audio?.counter ?? 0) > 7
                }
                if i == 11 {
                    try await check("route loss revokes microphone and capability") {
                        self.voiceState == .waitingInput && !self.readyToTalk && !self.talking &&
                        !self.transmitting && self.update?.readiness?.permit == nil
                    }
                    try await check("recovery requires a new gesture and a new grant") {
                        self.readyToTalk && !self.talking && !self.transmitting && self.update?.readiness?.permit != oldPermit
                    }
                    guard let oldPermit else { throw FixtureFault.wrongResult }
                    transport?.send(try Frame(.beginSpeech,SpeechRequest(permit:oldPermit)))
                    try await Task.sleep(nanoseconds:1_050_000_000)
                    guard update?.readiness?.speaking == nil else { throw FixtureFault.wrongResult }
                    stop()
                    try await check("recovered process stopped") { self.phase == .home && self.report?.verification == .stopped }
                    continue
                }
                if i == 2 {
                    try await check("Mac confirms non-silent microphone render") {
                        self.update?.micSignal == true && self.micStatus == "Звук на SkyPort Mic"
                    }
                    try await Task.sleep(nanoseconds:750_000_000)
                }
                if i == 6 {
                    try await check("five-hour pause revokes mic during speech") {
                        self.usagePrompt?.limit == UsageLimit(.fiveHours, percentLeft: 48) &&
                        !self.talking && !self.continuous && !self.readyToTalk && self.update?.micSignal == false
                    }
                    guard let short = usagePrompt else { throw FixtureFault.wrongResult }
                    confirmResume(short)
                    try await check("ignored Continue clears progress and retains pause") {
                        self.usagePrompt?.limit == short.limit && self.usagePrompt?.id != short.id &&
                        self.update?.voiceIssue == .stillPaused && self.voiceProblem != nil &&
                        !self.changingVoice && !self.readyToTalk && !self.talking && self.canControlVoice
                    }
                    transport?.send(try Frame(.resumeVoice, short.id))
                    try await Task.sleep(nanoseconds:1_250_000_000)
                    guard !self.changingVoice, !self.readyToTalk, self.voiceProblem != nil else { throw FixtureFault.wrongResult }
                }
                push(false)
                if i == 2 {
                    let before=audio?.counter
                    try await Task.sleep(nanoseconds:300_000_000)
                    try await check("muted") { !self.talking && self.audio?.counter == before }
                    try await check("mute clears signal") { self.update?.micSignal == false }
                    // Release and press again without waiting for either reply.
                    push(true)
                    let released = speechRequest
                    push(false)
                    push(true)
                    let current = speechRequest
                    guard let current, let released, released.number < current.number else {
                        throw FixtureFault.wrongResult
                    }
                    try await check("rapid re-press accepts only the new request") {
                        self.transmitting && self.update?.readiness?.speaking == current.id
                    }
                    push(false)
                    transport?.send(try Frame(.beginSpeech, released))
                    try await Task.sleep(nanoseconds:500_000_000)
                    try await check("replayed release cannot reopen the mic") {
                        !self.transmitting && self.update?.readiness?.speaking == nil
                    }
                    toggleContinuous()
                    switchVoice()
                    try await check("manual text switch mutes and clears system attribution") {
                        self.update?.voiceMode == .typing && self.update?.systemMic != true &&
                        self.voiceNotice == "В Skydive выбран текст." && !self.talking && !self.continuous
                    }
                    try await Task.sleep(nanoseconds:1_100_000_000)
                    switchVoice()
                    try await check("manual voice switch restored without opening mic") {
                        self.readyToTalk && self.update?.voiceMode == .voice && self.update?.systemMic == true && !self.talking
                    }
                    togglePlayback()
                    try await check("speaker mute is visible") { self.voiceNotice?.contains("Звук с Mac выключен") == true }
                    togglePlayback()
                    select(102)
                    try await check("screen switch") { self.visible && self.desktop?.selected == 102 && !self.talking }
                    try await centerClick("click on secondary display over relay")
                    try await padSequence("live second display")
                    toggleContinuous()
                    try await Task.sleep(nanoseconds:1_300_000_000)
                    logCheck("stop requested")
                    stop()
                    try await check("stop verified") {self.phase == .home && self.report?.verification == .stopped}
                } else if i == 3 {
                    // Simulate fresh IP traffic, microphone and pings but no display acknowledgments.
                    picture.onVisible = { [weak self] _ in if let self { self.lastView = self.time } }
                    toggleContinuous()
                    let start=time
                    try await check("forced termination on lost display") {
                        let reason = self.report?.reason ?? ""
                        return self.phase == .home && self.report?.verification == .forced &&
                               (reason.contains("видео") || reason.contains("защитой"))
                    }
                    guard time-start > 2.45 && time-start < 5.2 else {throw FixtureFault.wrongResult}
                    logCheck(String(format:"expiry observed %.2f seconds", time-start))
                    picture.onVisible = { [weak self] id in self?.shown(id) }
                } else if i == 4 {
                    transport?.link.cancel()
                    try await check("loss marked unconfirmed") {self.phase == .home && self.report?.verification == .unknown && self.needsCheck}
                    try await Task.sleep(nanoseconds:1_500_000_000)
                    guard let ticket=UserDefaults.standard.string(forKey:"pending").flatMap(UUID.init(uuidString:)) else {
                        throw FixtureFault.wrongResult
                    }
                    try callForTest(.receipt(ticket),remote)
                    try await check("receipt verified after disconnect") {self.phase == .home && self.report?.verification == .stopped && !self.needsCheck}
                } else if i == 5 {
                    let start=time
                    try await check("idle warning",limit:48) { (self.update?.quiet ?? 100) <= 30 && self.voiceNotice?.contains(String(self.update?.quiet ?? 100)) == true }
                    try await check("idle limit while network is healthy",limit:45) {
                        self.phase == .home && self.report?.verification == .forced && self.report?.reason.contains("Нет речи") == true
                    }
                    logCheck(String(format:"idle observed %.2f seconds", time-start))
                } else if i == 6 {
                    scene(.inactive)
                    try await check("suspension stopped session") { self.phase == .home && self.report?.verification == .stopped }
                    scene(.active)
                } else if i == 7 {
                    toggleContinuous()
                    try await check("continuous speech acknowledged") { self.transmitting }
                    try await Task.sleep(nanoseconds:220_000_000)
                    audio?.transmit(false) // audio stalls, picture acknowledgments continue
                    try await check("microphone stream lost") {
                        self.phase == .home && self.report?.verification == .forced &&
                        self.report?.reason.contains("звука с iPhone") == true
                    }
                } else {
                    try await check("unexpected physical microphone") {
                        self.phase == .home && self.report?.verification == .stopped &&
                        self.report?.reason.contains("другой микрофон") == true
                    }
                }
                try await Task.sleep(nanoseconds:850_000_000)
            }
            if full {
                // Screen and click access alone must not start a billable voice session.
                try callForTest(.preview, remote)
                try await check("preview without AX still shows the screen and blocks launch", limit:14) {
                    self.phase == .preview && self.visible && !self.canStart &&
                        self.desktop?.unavailable?.contains("Универсальный доступ") == true
                }
                requestStart()
                guard !began && !preparingAudio && !needsCheck else { throw FixtureFault.wrongResult }
                stop()
                try await check("no takeover or audio change without AX") {
                    self.phase == .home && self.report?.verification == .preview
                }
            }
            TestVault.onlyForThisRun=nil
            logCheck("SUCCESS")
        } catch { stop(); logCheck("FAILURE") }
    }
}
