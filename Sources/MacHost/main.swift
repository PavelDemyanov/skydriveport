import AppKit
import CallCore
import PairKit
import HostPolicy
import SwiftUI
import ServiceManagement
import LeaseKit

final class HostModel: ObservableObject {
    @Published var service = SettingsStore.enabled
    @Published var internet = SettingsStore.internet
    @Published var login = false
    @Published var pendingLogin = false
    @Published var minutes = SettingsStore.minutes
    @Published var idle = SettingsStore.idle
    @Published var listening = false
    @Published var paired = false
    @Published var hasScreen = false
    @Published var hasKeys = false
    @Published var hasMic = false
    @Published var installing = false
    @Published var relayAddress = ""
    @Published var relayState = RelayStatus.off
    @Published var invitation: PairWindow?
    @Published var remainingCodes = CodeBudget.limit
    @Published var copyFeedback: String?
    private let clipboard = CodeClipboard()
    private var feedbackID = UUID()
    @Published var qr: NSImage?
    @Published var notice: String?
    @Published var phase = CallServer.Phase.idle
    @Published var detail = ""
    var badge: (() -> Void)?
    let server = CallServer()
    var inCall: Bool { [.preview, .preparing, .live, .stopping].contains(phase) }
    var ready: Bool { hasScreen && hasKeys && hasMic }
    var summary: String {
        if inCall { return detail }
        if !service { return "Служба выключена" }
        if !listening { return "Ожидаю сеть" }
        if !paired { return "Подключите iPhone" }
        if ready { return "Mac готов к подключению" }
        if hasScreen && hasKeys { return "Рабочий стол доступен" }
        return "Завершите настройку"
    }
    var relayText: String {
        if !internet || !service { return "Выключен" }
        if relayAddress.isEmpty { return "Укажите адрес и токен сервера" }
        if !paired { return relayAddress + " · после привязки" }
        switch relayState {
        case .waiting: return relayAddress + " · на связи"
        case .retrying(_, let delay): return "Повтор через \(delay) с · проверьте сеть"
        case .connecting: return "Соединение с сервером…"
        default: return "Ожидание подключения"
        }
    }

    func boot(register: Bool) {
        server.onEvent = { [weak self] event in
            guard let self else { return }
            switch event {
            case .listener(let active,let problem): listening = active; if let problem { notice = problem }
            case .pair(let success): paired = success
            case .invitationEnded(let id):
                if invitation?.service == id { clearPresentation() }
            case .codeRemaining(let id, let count):
                guard invitation?.service == id else { return }
                remainingCodes = count
                if count == 0 { clipboard.clear(); copyFeedback = nil }
            case .phase(let phase,let detail): self.phase = phase; self.detail = detail
            case .relay(let status): relayState = status
            case .notice(let message): notice = message
            }
            badge?()
        }
        do {
            try SettingsStore.importIfPresent()
            let credential = try SettingsStore.pairing()
            let relay = try SettingsStore.relay()
            paired = credential != nil
            relayAddress = relay?.displayAddress ?? ""
            server.configure(paired: credential, relay: relay, enabled: service, internet: internet)
        } catch {
            notice = "Нет доступа к Связке ключей. Разблокируйте её и перезапустите SkyPort."
            service = false
        }
        if register { setLogin(true) }
        refresh()
    }
    func refresh() {
        let screen = CGPreflightScreenCaptureAccess()
        let keys = CGPreflightPostEventAccess() && AXIsProcessTrusted()
        let device = AudioDevices.find(named: PhoneMicOutput.deviceName) != nil
        let status = SMAppService.mainApp.status
        if hasScreen != screen { hasScreen = screen }
        if hasKeys != keys { hasKeys = keys }
        if hasMic != device { hasMic = device }
        if login != (status == .enabled) { login = status == .enabled }
        if pendingLogin != (status == .requiresApproval) { pendingLogin = status == .requiresApproval }
    }
    func setLogin(_ on: Bool) {
        do {
            let item = SMAppService.mainApp
            if on && item.status != .enabled { try item.register() }
            if !on && item.status != .notRegistered { try item.unregister() }
        } catch { notice = "Проверьте «Объекты входа и расширения» в настройках macOS." }
        refresh()
    }
    func setService(_ on: Bool) {
        service = on
        SettingsStore.enabled = on
        server.setService(on, internet: internet)
        badge?()
    }
    func setInternet(_ on: Bool) {
        internet = on
        SettingsStore.internet = on
        server.setService(service, internet: on)
    }
    func setRelay(_ address: String, _ token: String) -> Bool {
        do {
            let cfg = try SettingsStore.saveRelay(address: address, token: token)
            relayAddress = cfg.displayAddress
            server.newRelay(cfg)
            setInternet(true)
            notice = paired ? "Чтобы обновить доступ на iPhone, привяжите его по QR или восьми цифрам." : nil
            return true
        } catch { return false }
    }
    func showCode() {
        let local = NetworkAddresses.local().filter { internet || !SkyPort.vpn($0) }
        guard !local.isEmpty else { notice = "Нет адреса Wi-Fi или Ethernet. Подключите Mac к сети."; return }
        guard phase == .idle, listening, service, SkydiveKeys.unlocked else { return }
        let window = PairWindow(name: Host.current().localizedName ?? "Мой Mac", hosts: local)
        guard let image = PairArtwork.image(window) else {
            notice = "Не удалось создать QR-код. Повторите попытку."
            return
        }
        clipboard.clear()
        copyFeedback = nil
        remainingCodes = CodeBudget.limit
        invitation = window
        qr = image
        server.offer(window)
    }
    func copyCode() {
        guard let invitation, remainingCodes > 0, invitation.remaining() > 0, SkydiveKeys.unlocked else { return }
        copyFeedback = clipboard.copy(invitation.digits) ? "Скопировано" : "Ошибка копирования"
        let id = UUID()
        feedbackID = id
        DispatchQueue.main.asyncAfter(deadline: .now()+2.1) { [weak self] in
            if self?.feedbackID == id { self?.copyFeedback = nil }
        }
    }
    private func clearPresentation() {
        clipboard.clear()
        copyFeedback = nil
        qr = nil
        invitation = nil
    }
    func hideCode() {
        clearPresentation()
        server.cancelInvitation()
    }
    func request(_ access: Bool) {
        if access {
            let prompt = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
            _ = AXIsProcessTrustedWithOptions([prompt: true] as CFDictionary)
        } else { _ = CGRequestScreenCaptureAccess() }
        let pane = access ? "Privacy_Accessibility" : "Privacy_ScreenCapture"
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)") {
            NSWorkspace.shared.open(url)
        }
    }
    func installMic() {
        guard !installing, !inCall, !hasMic else { return }
        let installer = Bundle.main.bundleURL.appendingPathComponent("Contents/Resources/install-mic.applescript")
        installing = true
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        task.arguments = [installer.path, Bundle.main.bundlePath]
        task.standardOutput = FileHandle.nullDevice
        task.standardError = FileHandle.nullDevice
        task.terminationHandler = { [weak self] p in
            DispatchQueue.main.asyncAfter(deadline: .now()+2) {
                guard let self else { return }
                self.installing = false
                self.refresh()
                self.notice = self.hasMic ? nil : (p.terminationStatus == 0 ? "Перезапустите Mac для завершения установки микрофона." : "Микрофон не установлен. Повторите с правами администратора.")
            }
        }
        do { try task.run() } catch { installing = false; notice = "Не удалось вызвать установщик микрофона." }
    }
}

final class HostDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private let model = HostModel()
    private var item: NSStatusItem!
    private var panel: NSWindow?
    private var observers = [NSObjectProtocol]()
    func applicationDidFinishLaunching(_ notification: Notification) {
        signal(SIGPIPE, SIG_IGN)
        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.button?.target = self
        item.button?.action = #selector(showPanel)
        item.button?.sendAction(on: [.leftMouseUp,.rightMouseUp])
        model.badge = { [weak self] in self?.updateStatus() }
        let args = CommandLine.arguments
        model.boot(register: args.contains("--enable-login"))
        updateStatus()
        let center = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.willSleepNotification, NSWorkspace.sessionDidResignActiveNotification, NSWorkspace.screensDidSleepNotification] {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in self?.suspend() })
        }
        for name in [NSWorkspace.didWakeNotification, NSWorkspace.sessionDidBecomeActiveNotification, NSWorkspace.screensDidWakeNotification] {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in self?.model.server.allowSession(true) })
        }
        let distributed = DistributedNotificationCenter.default()
        observers.append(distributed.addObserver(forName: .init("com.apple.screenIsLocked"), object:nil, queue:.main) { [weak self] _ in self?.suspend() })
        observers.append(distributed.addObserver(forName:.init("com.apple.screenIsUnlocked"), object:nil, queue:.main) { [weak self] _ in self?.model.server.allowSession(true) })
        if args.contains("--show") || !UserDefaults.standard.bool(forKey:"seen") {
            UserDefaults.standard.set(true, forKey:"seen")
            showPanel()
        }
    }
    private func suspend() {
        model.hideCode()
        model.server.allowSession(false)
    }
    func updateStatus() {
        let image = NSImage(systemSymbolName: model.inCall ? "waveform.circle.fill" : model.service ? "display.and.arrow.down" : "display.trianglebadge.exclamationmark",
                            accessibilityDescription: "SkyPort") ?? NSImage(systemSymbolName:"display",accessibilityDescription:"SkyPort")
        image?.isTemplate = true
        item.button?.image = image
        item.button?.title = model.inCall ? "  iPhone" : ""
        item.button?.toolTip = "SkyPort · " + model.summary
    }
    @objc func showPanel() {
        if panel == nil {
            let view = MacDashboard(model: model)
            let w = NSWindow(contentViewController: NSHostingController(rootView:view))
            w.title = "SkyPort"
            w.titleVisibility = .hidden
            w.titlebarAppearsTransparent = true
            w.styleMask = [.titled,.closable,.miniaturizable,.fullSizeContentView]
            w.isReleasedWhenClosed = false
            w.isMovableByWindowBackground = true
            w.isRestorable = false
            w.delegate = self
            w.center()
            panel = w
        }
        model.refresh()
        NSApp.activate(ignoringOtherApps: true)
        panel?.makeKeyAndOrderFront(nil)
    }
    func windowWillClose(_ notification: Notification) { model.hideCode() }
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showPanel(); return true
    }
    func applicationDidBecomeActive(_ notification: Notification) { model.refresh() }
    func applicationShouldTerminate(_ sender:NSApplication) -> NSApplication.TerminateReply {
        guard model.inCall else { return .terminateNow }
        model.server.shutdown { sender.reply(toApplicationShouldTerminate:true) }
        return .terminateLater
    }
    func applicationWillTerminate(_ notification: Notification) { model.hideCode(); model.server.close() }
}
let app = NSApplication.shared
let delegate = HostDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
let menu = NSMenu(), edit = NSMenu(title: "Правка")
let heading = NSMenuItem()
for (title,action,key) in [("Вырезать","cut:","x"),("Копировать","copy:","c"),("Вставить","paste:","v"),("Выделить всё","selectAll:","a")] {
    edit.addItem(withTitle:title, action:Selector((action)), keyEquivalent:key)
}
heading.submenu = edit
menu.addItem(heading)
app.mainMenu = menu
app.run()
