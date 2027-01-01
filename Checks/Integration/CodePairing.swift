// Appended only to the iOS simulator fixture in its temporary build directory.
#if !targetEnvironment(simulator)
#error("Simulation only")
#endif
extension CallModel {
    private func exerciseCodePairing(_ qr: Invitation) async throws {
        let path = folder.appendingPathComponent("test.code")
        let bytes = try String(contentsOf:path,encoding:.utf8)
        try? FileManager.default.removeItem(at:path)
        guard let digits = PairDigits(bytes),
              let other = PairDigits((bytes.hasPrefix("0") ? "1" : "0") + bytes.dropFirst()) else {
            throw FixtureFault.wrongResult
        }
        let previous = Credential(key: .generate(),relay:nil)
        TestVault.onlyForThisRun = previous
        UserDefaults.standard.removeObject(forKey:"pairedName")
        pairedName = nil
        let outer = (UIApplication.shared.connectedScenes.first as? UIWindowScene)?.windows.first?.bounds.size ?? .zero
        let screen = max(outer.width,outer.height) < 805 ? 1 : 3
        func wait(_ ms: UInt64) async throws {try await Task.sleep(nanoseconds:ms*1_000_000)}
        func snap(_ name: String) async throws {
            try await wait(860)
            logCheck("SNAP " + name + " \(screen) test form")
            try await wait(880)
        }
        func request(_ value: PairDigits) async throws {
            if !codeVisible { openCode() }
            try await wait(680)
            submitCode(value)
            try await check("code form dismisses before biometrics") { self.phase == .authenticating && self.authentication != nil }
            guard let attempt = authentication, !attempt.requestedKey else { throw FixtureFault.wrongResult }
            attempt.approve()
        }
        try await snap("invite-home")
        openCode()
        try await snap("invite-entry")
        codeVisible = false
        try await wait(900)
        guard enteredCode == nil, phase == .home, authentication == nil, transport == nil else { throw FixtureFault.wrongResult }
        logCheck("PASS closing code sheet sends nothing")
        try await request(other)
        try await check("incorrect fixture code rejected",limit:18) { self.phase == .home && self.codeIssue != nil && self.codeVisible }
        guard codeIssue?.contains("не подошёл") == true, TestVault.onlyForThisRun?.secret == previous.secret,
              enteredCode == nil, TestVault.draft == nil, transport == nil else {
            logCheck("Mismatch in rejected code state: \(codeIssue ?? "none")")
            throw FixtureFault.wrongResult
        }
        try await snap("invite-retry")
        TestVault.rejectNext = true
        try await request(digits)
        try await check("failed protected storage keeps old key",limit:18) {
            self.phase == .home && self.codeIssue == SecurityFailure.store.errorDescription && self.codeVisible
        }
        guard TestVault.onlyForThisRun?.secret == previous.secret, TestVault.draft == nil else { throw FixtureFault.wrongResult }
        if CommandLine.arguments.contains("--codes-qr") {
            // Simulate storage failure while using the fixture's own valid code.
            // Verify that only manual enrollment was exhausted.
            for _ in 0..<3 {
                TestVault.rejectNext = true
                try await request(digits)
                try await check("unsaved key never replaces prior pairing",limit:18) {
                    self.phase == .home && self.codeIssue == SecurityFailure.store.errorDescription && self.codeVisible
                }
            }
            guard TestVault.onlyForThisRun?.secret == previous.secret, TestVault.draft == nil else {
                throw FixtureFault.wrongResult
            }
            codeVisible = false
            try await wait(920)
            try callForTest(.pair(qr), .local)
            try await check("QR usable after all five code slots") {
                self.phase == .home && self.pairedName == qr.name && TestVault.onlyForThisRun?.secret != previous.secret
            }
            try await wait(420)
            try callForTest(.preview,.local)
            try await check("QR credential usable after PIN budget exhaustion",limit:14) { self.canStart && !self.began }
            stop()
            try await check("preview closed without Skydive") { self.phase == .home }
            logCheck("SUCCESS Code Pairing QR fallback")
            return
        }
        try await request(digits)
        try await check("one-time enrollment by eight digits",limit:18) {
            self.phase == .home && self.pairedName == qr.name && self.issue == nil &&
            self.codeIssue == nil && !self.codeVisible && TestVault.onlyForThisRun?.secret != previous.secret
        }
        guard let received = TestVault.onlyForThisRun, received.localHosts == qr.hosts,
              received.secret != qr.secret, received.secret.count == 32, TestVault.draft == nil,
              enteredCode == nil, codeSearch == nil, codeOptions.isEmpty, transport == nil else {
            throw FixtureFault.wrongResult
        }
        try await snap("invite-paired")
        settings = true
        try await snap("invite-settings")
        replaceMac(byCode:true)
        try await check("code form opens from paired settings") { self.codeVisible && !self.settings }
        try await snap("invite-replace")
        codeVisible = false
        try await wait(920)
        guard phase == .home, TestVault.onlyForThisRun?.secret == received.secret,
              enteredCode == nil, authentication == nil, transport == nil else { throw FixtureFault.wrongResult }
        logCheck("PASS closing replacement preserves pairing")
        try callForTest(.preview,.local)
        try await check("new credential can preview",limit:14) { self.canStart && !self.began }
        stop()
        try await check("preview closed without Skydive") { self.phase == .home }
        try await wait(450)
        try callForTest(.pair(qr),.local)
        try await check("QR consumed by manual enrollment",limit:12) { self.phase == .home && self.issue != nil }
        guard TestVault.onlyForThisRun?.secret == received.secret else { throw FixtureFault.wrongResult }
        logCheck("SUCCESS Code Pairing")
    }
}
