import AVFoundation
import CallCore
import PairKit
import Combine
import LocalAuthentication
import Network
import SwiftUI
import UIKit

@MainActor
final class CallModel: ObservableObject {
    enum Phase: Equatable {
        case home, authenticating, connecting, preview, starting, live, stopping
        var inSession: Bool { self == .preview || self == .starting || self == .live || self == .stopping }
    }
    private enum Goal {
        case pair(Invitation), code, preview, receipt(UUID)
        var pairing: Bool { switch self { case .pair, .code: return true; default: return false } }
    }
    @Published private(set) var phase: Phase = .home
    @Published private(set) var pairedName = UserDefaults.standard.string(forKey:"pairedName")
    @Published var mode = RouteMode(rawValue:UserDefaults.standard.string(forKey:"route") ?? "") ?? .automatic {
        didSet { UserDefaults.standard.set(mode.rawValue,forKey:"route") }
    }
    @Published private(set) var route = ""
    @Published private(set) var status = ""
    @Published private(set) var desktop: Desktop?
    @Published private(set) var visible = false
    @Published private(set) var pendingScreen: UInt32?
    @Published private(set) var magnification: CGFloat = 1
    @Published private(set) var fullScreen = false
    @Published private(set) var imageAspect: CGFloat = 1.6
    func toggleFullScreen() {
        guard phase.inSession else { return }
        viewportChanged()
        fullScreen.toggle()
    }
    func viewportChanged() {
        resetPointer()
        push(false)
    }
    @Published private(set) var talking = false
    @Published private(set) var continuous = false
    @Published private(set) var seconds = 0
    @Published private(set) var update:SessionUpdate?
    @Published private(set) var audioMuted = false
    @Published private(set) var soundFromMac = false
    @Published private(set) var transmitting = false
    private var speechRequest: SpeechRequest?
    private var speechNumber: UInt64 = 0
    private var speechRequestedAt: TimeInterval?
    private var lastActivity: TimeInterval?
    private var hasFreshActivity: Bool {
        guard let lastActivity else { return false }
        return time - lastActivity < 3.2
    }
    var voiceState: VoiceStatus.State {
        guard let update else { return .checking }
        if let status = update.readiness { return status.state }
        if update.usagePrompt != nil { return .paused }
        if update.voiceMode == .typing { return .typing }
        if update.speechAvailable { return .ready }
        return update.voiceMode == .voice ? .waitingInput : .unreadable
    }
    var recoveryTitle: String {
        switch voiceState {
        case .hidden: return "Окно Skydive не видно"
        case .unreadable: return "Режим пока неизвестен"
        case .access: return "Нужен доступ на Mac"
        case .waitingInput: return "Жду SkyPort Mic"
        case .wrongInput: return "Выбран другой микрофон"
        default: return "Проверяю голос…"
        }
    }
    var recoveryHint: String {
        switch voiceState {
        case .hidden:
            if update?.readiness?.reveal == nil { return "Микрофон выключен. Проверяю окно на Mac." }
            return "Покажите окно на Mac. Это не подтвердит расход лимита."
        case .unreadable: return "Проверьте окно Skydive на экране. Микрофон выключен."
        case .access: return "Разрешите SkyPort управлять Mac в настройках конфиденциальности."
        case .waitingInput: return "Голос включён. Жду, когда Skydive откроет вход звука."
        case .wrongInput: return "Передача голоса остановлена."
        default: return "Микрофон откроется только после проверки и вашего нажатия."
        }
    }
    var recoverySeconds: Int? {
        guard let update, let stop = update.readiness?.stopIn else { return nil }
        return min(stop, min(update.quiet, update.seconds))
    }
    var canShowPanel: Bool {
        canControlVoice && voiceState == .hidden && desktop?.checkedSpeech == true && update?.readiness?.reveal != nil
    }
    @Published private(set) var requestingVoice = false
    private var requestStarted: TimeInterval?
    private var sawVoiceTransition = false
    @Published private(set) var voiceTimedOut = false
    var changingVoice: Bool { !voiceTimedOut && (requestingVoice || update?.changingVoice == true) }
    var voiceProgress: String {
        if update?.changingVoice != true { return "Отправляю команду…" }
        return usagePrompt != nil ? "Проверяю голос…" : "Проверяю режим…"
    }
    var voiceProblem: String? {
        if voiceTimedOut { return "Mac не подтвердил команду. Проверьте окно Skydive или остановите сеанс." }
        guard !changingVoice, let issue = update?.voiceIssue else { return nil }
        switch issue {
        case .stillPaused: return "Skydive остался на паузе. Можно повторить вручную или остановить сеанс."
        case .stillText: return "Skydive остался в режиме «Текст». Нажмите «Включить голос»."
        case .unavailable: return "Кнопка Skydive недоступна. Проверьте окно на Mac."
        case .expired: return "Связь прервалась во время проверки. Проверьте режим на Mac."
        case .changed: return usagePrompt == nil ? "Режим уже изменился. Проверьте его на экране." :
            "Данные паузы изменились. Проверьте остаток ещё раз."
        case .unchanged: return "Skydive не подтвердил смену режима. Проверьте его на экране."
        }
    }
    var usagePrompt: UsagePrompt? { phase == .live ? update?.usagePrompt : nil }
    var canControlVoice: Bool {
        phase == .live && visible && pendingScreen == nil && active && !changingVoice && update?.changingVoice != true
            && update != nil && update?.input != .other && hasFreshActivity && time - lastView < 1.8
    }
    var canToggleVoice: Bool {
        canControlVoice && usagePrompt == nil && (voiceState == .ready || voiceState == .typing || voiceState == .waitingInput)
            && update?.voiceMode != nil
    }
    private var lastReturnSignal: TimeInterval?
    private var beganSpeaking: TimeInterval?
    var micStatus: String {
        if usagePrompt != nil { return "Skydive на паузе" }
        guard talking else { return "Микрофон выключен" }
        if !transmitting { return "Жду разрешение Mac…" }
        if update?.micSignal == true { return "Звук на SkyPort Mic" }
        if update?.micSignal == false, let beganSpeaking, time - beganSpeaking > 1.5 { return "На Mac пока тишина" }
        return "Передаю звук"
    }
    var voiceNotice: String? {
        guard phase == .live, let update else { return nil }
        if update.input == .other { return "На Mac выбран другой микрофон." }
        if let problem = voiceProblem { return problem }
        if changingVoice { return voiceProgress }
        if usagePrompt != nil { return "Skydive на паузе. Микрофон выключен." }
        if update.quiet <= 30 && update.quiet < update.seconds { return "Без речи · остановка через \(update.quiet) с" }
        if update.voiceMode == .typing { return "В Skydive выбран текст." }
        if audioMuted { return "Звук с Mac выключен в меню •••." }
        if update.input == .waiting && update.systemMic != true {
            return update.voiceMode == .voice ? "Голос включён. Жду сигнал от аудиослужбы Mac." :
                "Режим ввода не определён. Проверьте окно Skydive."
        }
        if update.input == .uncertain { return "Не удалось проверить вход Skydive." }
        return nil
    }
    @Published private(set) var preparingAudio = false
    @Published private(set) var report: StopReport?
    @Published private(set) var needsCheck = UserDefaults.standard.string(forKey:"pending") != nil
    @Published var issue: String?
    @Published var scanner = false
    @Published var codeVisible = false
    @Published var codeIssue: String?
    @Published private(set) var codeOptions = [PairAdvertisement]()
    @Published private(set) var justPaired = false
    private var codeSearch: PairDiscovery?
    private var enteredCode: PairDigits?
    private var staged: (id: UUID, name: String)?
    private var afterSettings: Bool?
    private var switchToCode = false
    @Published var wantsConsent = false
    @Published var settings = false
    @Published var help = false
    let picture = PictureView()
    private var goal = Goal.preview
    private var attempts = [ConnectionRoute]()
    private var discovery: NWBrowser?
    private var recentRouteError: String?
    private var key: PairingKey?
    private var relay: RelayConfig?
    private var transport: CallConnection?
    private var audio: CallAudioIO?
    private var accepted = false
    private var generation = UUID()
    private var previewGate = PreviewGate()
    @Published private(set) var recoveringPreview = false
    private var supportsRecovery: Bool {
        phase == .preview && !began && pendingScreen == nil && desktop?.previewRecovery == true &&
        transport?.link.kind == .relay
    }
    private var lastView: TimeInterval = 0
    private var lastAck: TimeInterval = 0
    private var lastDetailWindow: DetailWindow?
    private var since: TimeInterval = 0
    private var deadline: TimeInterval = 0
    private var firstFrameDeadline: TimeInterval = 0
    private var began = false
    private var active = true
    private var backgroundTask = UIBackgroundTaskIdentifier.invalid
    private var tickTimer: Timer?
    private var time: TimeInterval { ProcessInfo.processInfo.systemUptime }
    @Published var swipeTarget = SwipeTarget(rawValue: UserDefaults.standard.string(forKey:"threeFingerTarget") ?? "") ?? .automatic {
        didSet { UserDefaults.standard.set(swipeTarget.rawValue, forKey:"threeFingerTarget") }
    }
    @Published private var preferredScreenMode = ScreenMode(rawValue: UserDefaults.standard.string(forKey: "screenMode") ?? "") ?? .trackpad
    var screenMode: ScreenMode {
        guard desktop?.tapToClick == true else { return .viewOnly }
        if preferredScreenMode == .trackpad, desktop?.trackpad != true { return .direct }
        return preferredScreenMode
    }
    func selectMode(_ mode: ScreenMode) {
        guard mode != .trackpad || desktop?.trackpad == true else { return }
        if mode == .viewOnly { closeDeck() }
        preferredScreenMode = mode
        UserDefaults.standard.set(mode.rawValue, forKey: "screenMode")
        resetPointer()
        picture.screenMode = screenMode
    }

    // The local deck lives only for the current foreground display and stage.
    // Keep numbers for acknowledgements, never a history of characters.
    @Published private(set) var deck: UUID?
    @Published var softwareKeys = true
    private var inputFrame: UInt64 = 0
    private struct PendingKey {
        let when: Double
        let deck: UUID?
        let manual: Bool
    }
    private var inputReceipts: [UInt64: PendingKey] = [:]
    @Published private(set) var keyboardEntry: KeyboardEntry = .ordinary
    private var focusPending: (query: KeyboardQuery, sent: Double)?
    private var nextFocusCheck: Double = 0
    private var focusDeadline: Double = 0
    var hasKeyboard: Bool { desktop?.keyboard == true && screenMode != .viewOnly }
    var canUseKeyboard: Bool { hasKeyboard && clicksAllowed && inputFrame > 0 }

    func openDeck(software: Bool = true) {
        guard deck == nil, canUseKeyboard else { return }
        if phase == .live { mute() }
        viewportChanged()
        softwareKeys = software
        deck = UUID()
        checkField()
    }

    /// Opening a deck or explicitly choosing a field invalidates old status
    /// replies. This is a read-only probe, never a request to type again.
    func checkField(afterClick: Bool = false) {
        guard deck != nil else { return }
        focusPending = nil
        guard desktop?.protectedKeys == true else { keyboardEntry = .ordinary; return }
        keyboardEntry = .checking
        nextFocusCheck = afterClick ? time + 0.12 : 0
        focusDeadline = time + 2.5
        requestFocus()
    }

    private func requestFocus() {
        guard let deck, desktop?.protectedKeys == true, canUseKeyboard,
              let selected = desktop?.selected, let transport,
              awaitingClick == nil, !clickRefused, activeDrag == nil,
              keyboardEntry != .changed, keyboardEntry != .onMac,
              time >= nextFocusCheck else { return }
        if let pending = focusPending {
            guard time - pending.sent >= 1.8 else { return }
            focusPending = nil
            if case .manual = keyboardEntry { keyboardEntry = .changed; return }
            if keyboardEntry == .checking {
                keyboardEntry = .changed
                pointerNotice("Mac не ответил. Нажмите «Проверить».")
                return
            }
        }
        let query = KeyboardQuery(deck: deck, display: selected, frame: inputFrame, live: phase == .live)
        guard let packet = try? Frame(.keyboardFocus, query) else { return }
        focusPending = (query,time)
        nextFocusCheck = time + 0.85
        transport.send(packet)
    }

    private func receiveFocus(_ answer: KeyboardAnswer) {
        guard let pending = focusPending, pending.query.id == answer.id else { return }
        focusPending = nil
        guard deck == pending.query.deck, desktop?.selected == pending.query.display,
              pending.query.live == (phase == .live), canUseKeyboard,
              awaitingClick == nil, !clickRefused, time - pending.sent < 1.8 else { return }
        if answer.focus == .retry { nextFocusCheck = time + 0.15; return }
        focusDeadline = time + 2.75
        let next = keyboardEntry.updating(answer.focus)
        if keyboardEntry != next { keyboardEntry = next }
    }

    func closeDeck() {
        guard deck != nil else { return }
        deck = nil
        focusPending = nil
        keyboardEntry = .ordinary
        viewportChanged()
    }
    private func resetKeyboard() {
        closeDeck()
        inputReceipts.removeAll(keepingCapacity: true)
        inputFrame = 0
    }
    func inputNotice(_ message: String) {
        pointerNotice(message)
    }
    @discardableResult
    func typeOnMac(_ action: DesktopAction, deckID: UUID) -> Bool {
        guard deck == deckID, keyboardEntry.allows(action) else { return false }
        picture.stopWheel()
        return sendDesktop(action)
    }

    private func sendDesktop(_ action: DesktopAction, scrollTarget: ScreenPoint? = nil) -> Bool {
        guard canUseKeyboard, let screen = desktop?.selected, let transport else {
            pointerNotice("Ввод недоступен. Дождитесь свежего кадра.")
            return false
        }
        guard inputReceipts.count < 24 else {
            pointerNotice("Mac ещё не ответил. Нажатие отменено.")
            return false
        }
        // A resize (including the software keyboard opening) invalidates the
        // old cursor rendering, but must never authorize typing in an old field.
        switch action {
        case .text, .key, .chord, .manual:
            guard keyboardEntry.allows(action), activeDrag == nil else { return false }
            guard awaitingClick == nil, !clickRefused else {
                pointerNotice(clickRefused
                    ? "Повторите клик по полю на Mac. Ввод отменён."
                    : "Дождитесь подтверждения клика. Ввод отменён.")
                return false
            }
        case .scroll, .renewPreview: break
        }
        clickNumber &+= 1
        let request = DesktopInput(number: clickNumber, display: screen, frame: inputFrame,
                                   live: phase == .live, action: action, scrollTarget: scrollTarget)
        guard let frame = request.packet else {
            pointerNotice("Такой ввод не поддерживается.")
            return false
        }
        let isManual: Bool
        if case .manual = action { isManual = true } else { isManual = false }
        inputReceipts[clickNumber] = PendingKey(when:time, deck:deck, manual:isManual)
        transport.send(frame)
        return true
    }
    private func receiveInput(_ reply: InputReceipt) {
        guard let pending = inputReceipts.removeValue(forKey: reply.number), pending.deck == deck else { return }
        if pending.manual && reply.status != .sent {
            focusPending = nil
            keyboardEntry = .changed
            pointerNotice("Нажатие отменено. Проверьте поле на Mac.")
            return
        }
        if reply.status != .sent { picture.stopWheel() }
        switch reply.status {
        case .sent: break
        case .stale: pointerNotice("Ввод отменён. Дождитесь свежего кадра.")
        case .busy: pointerNotice("Mac занят. Нажатие отменено.")
        case .unavailable: pointerNotice("Проверьте доступ SkyPort к управлению Mac.")
        case .outside: pointerNotice("Сначала переведите курсор на выбранный дисплей.")
        case .protected:
            // A legacy refusal or a focus race must leave the native keyboard
            // open. Never replay the rejected character into a new destination.
            guard deck != nil else { return }
            guard keyboardEntry == .ordinary else { pointerNotice("Нажатие отменено. Проверьте поле на Mac."); return }
            if desktop?.protectedKeys == true {
                checkField()
                pointerNotice("Нажатие отменено. Проверьте поле и введите символ ещё раз.")
            } else {
                keyboardEntry = .onMac
                pointerNotice("Для защищённого ввода обновите SkyPort на Mac.")
            }
        }
    }

    private func checkInput() {
        if deck != nil && !canUseKeyboard { closeDeck() }
        if !inputReceipts.isEmpty {
            let cutoff = time - 2.5
            let expired = inputReceipts.values.filter { $0.when < cutoff && $0.deck == deck }
            inputReceipts = inputReceipts.filter { $0.value.when >= cutoff }
            if expired.contains(where: { $0.manual }) {
                focusPending = nil
                keyboardEntry = .changed
            }
            if !expired.isEmpty { pointerNotice("Нет подтверждения ввода. Сверьте результат на экране Mac.") }
        }
        if deck != nil {
            if time >= focusDeadline {
                switch keyboardEntry {
                case .manual, .checking:
                    focusPending = nil
                    keyboardEntry = .changed
                    pointerNotice(clickRefused ? "Повторите клик по полю на Mac." : "Проверьте поле на Mac.")
                default: break
                }
            }
            requestFocus()
        }
    }

    private struct PendingPointer {
        let action: TrackpadAction
        let version: UInt64
        let time: Double
    }
    private var padReplies = [UInt64: PendingPointer]()
    private var lastMotion: UInt64 = 0
    private var needsMotion = false

    private struct PendingDrag {
        let gesture: UInt64
        let version: UInt64
        let time: Double
        let phase: MouseDrag.Phase
    }
    private var dragReplies = [UInt64:PendingDrag]()
    private var activeDrag: UInt64?

    private func resetPointer() {
        picture.cancelInput()
        padReplies.removeAll(keepingCapacity: true)
        dragReplies.removeAll(keepingCapacity:true)
        activeDrag = nil
        lastMotion = 0
        needsMotion = false
        clickNotice = nil
    }

    // The wheel and desktop swipe work even without the keyboard strip.
    // Bind them to this foreground app, display, stage and input generation.
    // Neither a delayed gesture nor its inertia may cross one of those edges.
    private func prepareNavigation() -> PictureView.NavigationSender? {
        guard clicksAllowed, let screen = desktop?.selected else { return nil }
        let epoch = generation, stage = phase, version = picture.viewportVersion
        let mode = screenMode, prompt = usagePrompt?.id, panel = deck
        return { [weak self] operation in
            guard let self, self.generation == epoch, self.phase == stage,
                  self.desktop?.selected == screen, self.screenMode == mode, self.deck == panel,
                  self.usagePrompt?.id == prompt, self.picture.viewportVersion == version,
                  self.clicksAllowed, let desktop = self.desktop else { return false }
            switch operation {
            case .wheel(let x, let y, let target):
                guard self.canUseKeyboard, self.inputReceipts.count < 16 else { return false }
                if mode == .direct {
                    guard let target, desktop.directActions == true else { return false }
                    return self.sendDesktop(.scroll(x,y), scrollTarget:target)
                }
                guard mode == .trackpad, !self.needsMotion, target == nil else { return false }
                return self.sendDesktop(.scroll(x,y))
            case .page(let direction):
                let ids = desktop.screens.map(\.id)
                if self.swipeTarget.usesMonitors(ids.count) {
                    guard let next = direction.neighbour(of: screen, in: ids) else {
                        self.pointerNotice("Доступен один дисплей. Выберите рабочие столы в меню «•••».")
                        return false
                    }
                    self.select(next)
                    return self.pendingScreen == next
                }
                guard self.canUseKeyboard else { return false }
                return self.sendDesktop(direction.spaceShortcut)
            }
        }
    }

    private func prepareDrag(origin:ScreenPoint?, viewport:CGRect) -> DragDelivery.Sender? {
        guard desktop?.mouseDrag == true else {
            pointerNotice("Для переноса обновите SkyPort на Mac.")
            return nil
        }
        guard clicksAllowed, let screen = desktop?.selected, let call = transport, inputFrame > 0,
              activeDrag == nil, (origin != nil) == (screenMode == .direct) else { return nil }
        if origin == nil && needsMotion {
            pointerNotice("Сначала немного сдвиньте курсор.")
            return nil
        }
        let epoch = generation, stage = phase, version = picture.viewportVersion
        let mode = screenMode, prompt = usagePrompt?.id, panel = deck
        let first = clickNumber &+ 1, startFrame = inputFrame
        return { [weak self,weak call] step, travel in
            guard let self, let call, self.transport === call else { return false }
            let start = step == .begin
            if step == .cancel {
                guard self.activeDrag == first else { return false }
                self.activeDrag = nil
                self.clickNumber &+= 1
                let cancel = MouseDrag(number:self.clickNumber,gesture:first,display:screen,frame:startFrame,
                                       live:stage == .live,phase:.cancel,travel:.zero)
                call.send(cancel.packet)
                self.dragReplies = self.dragReplies.filter { $0.value.gesture != first }
                return true
            }
            guard self.generation == epoch, self.phase == stage, self.screenMode == mode,
                  self.desktop?.selected == screen, self.usagePrompt?.id == prompt, self.deck == panel,
                  version == self.picture.viewportVersion, self.clicksAllowed, self.inputFrame > 0,
                  start ? self.activeDrag == nil : self.activeDrag == first else { return false }
            if self.dragReplies.count >= 16 || self.dragReplies.values.contains(where:{ self.time-$0.time > MouseDrag.silence }) {
                self.pointerNotice("Перенос прерван. Проверьте положение объекта на Mac.")
                return false
            }
            self.clickNumber &+= 1
            let n = self.clickNumber
            let packet = MouseDrag(number:n,gesture:first,display:screen,frame:self.inputFrame,
                                   live:stage == .live,phase:step,travel:travel,
                                   origin:start ? origin : nil, viewport:start ? viewport : TrackpadCommand.unit,
                                   afterMotion:start && origin == nil ? self.lastMotion : 0)
            guard packet.valid else { return false }
            if start {
                self.activeDrag = first
                self.lastMotion = 0
                self.needsMotion = false
                self.clickNotice = nil
            } else if step == .finish {
                self.activeDrag = nil
                self.awaitingClick = (n,self.time+2)
            }
            self.dragReplies[n] = PendingDrag(gesture:first,version:version,time:self.time,phase:step)
            call.send(packet.packet)
            return true
        }
    }

    private func dragResult(_ reply:CursorReply, _ pending:PendingDrag) {
        if awaitingClick?.number == reply.number {
            awaitingClick = nil
            clickRefused = reply.status != .sent
            if !clickRefused { checkField(afterClick:true) }
        }
        guard pending.version == picture.viewportVersion,
              activeDrag == nil || activeDrag == pending.gesture else { return }
        guard reply.status == .sent, let point = reply.point else {
            if activeDrag == pending.gesture { picture.cancelInput() }
            dragReplies = dragReplies.filter { $0.value.gesture != pending.gesture }
            switch reply.status {
            case .outside: pointerNotice("Наведите курсор на объект в видимой области Mac.")
            case .busy: pointerNotice("Мышь на Mac занята.")
            case .unavailable: pointerNotice("Нет доступа к управлению Mac.")
            default: pointerNotice("Перенос прерван. Проверьте положение объекта на Mac.")
            }
            return
        }
        guard time-pending.time < MouseDrag.silence else { return }
        picture.showDragCursor(point,version:pending.version)
        if pending.phase == .finish { UIImpactFeedbackGenerator(style:.light).impactOccurred(intensity:0.45) }
    }

    private func prepareTrackpad() -> PictureView.PadSender? {
        guard clicksAllowed, screenMode == .trackpad, let screen = desktop?.selected else { return nil }
        let epoch = generation, stage = phase, pauseID = usagePrompt?.id, version = picture.viewportVersion
        return { [weak self] action, frame, viewport in
            guard let self, self.generation == epoch, self.phase == stage, self.screenMode == .trackpad,
                  self.desktop?.selected == screen, self.usagePrompt?.id == pauseID,
                  version == self.picture.viewportVersion, self.clicksAllowed, let call = self.transport else { return false }
            let now = self.time
            guard self.padReplies.count < 12 else {
                if action.isMotion { self.needsMotion = true } else { self.rejectClick() }
                self.pointerNotice("Связь с Mac задерживается. Дождитесь курсора.")
                return false
            }
            if !action.isMotion && self.needsMotion {
                self.rejectClick()
                self.pointerNotice("Сначала немного сдвиньте курсор.")
                return false
            }
            self.clickNumber &+= 1
            let n = self.clickNumber
            let input = TrackpadCommand(number: n, display: screen, frame: frame, live: stage == .live,
                                        action: action, viewport: action.isMotion ? TrackpadCommand.unit : viewport,
                                        afterMotion: action.isMotion ? 0 : self.lastMotion)
            guard input.valid else { return false }
            self.padReplies[n] = PendingPointer(action: action, version: version, time: now)
            if action.isMotion {
                self.lastMotion = n
                self.needsMotion = false
            } else {
                self.awaitingClick = (n, now+3)
            }
            call.send(input.packet)
            return true
        }
    }

    private func pointerNotice(_ message: String) {
        clickNotice = message
        dismissNoticeAt = time+2.5
    }
    private func cursorResult(_ reply: CursorReply) {
        if let pending = dragReplies.removeValue(forKey:reply.number) {
            dragResult(reply,pending)
            return
        }
        if reply.number == awaitingClick?.number {
            clickRefused = reply.status != .sent
            awaitingClick = nil
            if !clickRefused { checkField(afterClick:true) }
            if clickRefused && padReplies[reply.number] == nil { pointerNotice("Клик отменён. Нажмите на поле ещё раз.") }
        }
        guard let pending = padReplies.removeValue(forKey: reply.number), screenMode == .trackpad else { return }
        if reply.number == lastMotion, reply.status != .sent { needsMotion = true }
        guard pending.version == picture.viewportVersion, time-pending.time < 2 else { return }
        switch reply.status {
        case .sent:
            guard let point = reply.point else { return }
            if !pending.action.isMotion, clickNotice != nil { clickNotice = nil }
            picture.showCursor(point, action: pending.action, version: pending.version)
            if !pending.action.isMotion { UIImpactFeedbackGenerator(style: .light).impactOccurred(intensity: 0.55) }
        case .outside: pointerNotice("Курсор вне кадра. Проведите пальцем, чтобы его увидеть.")
        case .stale: pointerNotice("Кадр устарел. Дождитесь свежего изображения.")
        case .busy: pointerNotice("Мышь на Mac занята.")
        case .unavailable: pointerNotice("Нет доступа к управлению Mac.")
        }
    }
    @Published private(set) var clickNotice: String?
    private var clickNumber: UInt64 = 0
    private var awaitingClick: (number: UInt64, until: TimeInterval)?
    private var clickRefused = false
    private func rejectClick() {
        awaitingClick = nil
        clickRefused = true
    }
    private var dismissNoticeAt: TimeInterval = 0
    private var clicksAllowed: Bool {
        screenMode != .viewOnly && active && visible &&
        (phase == .preview || phase == .live) && pendingScreen == nil &&
        !preparingAudio && !wantsConsent && !changingVoice && update?.changingVoice != true &&
        time-lastView < 1.8 && issue == nil && transport != nil
    }
    private func prepareClick(_ point: ScreenPoint, frame: UInt64) -> ((DirectButton) -> Bool)? {
        guard clicksAllowed, screenMode == .direct, let screen = desktop?.selected else { return nil }
        let epoch = generation, stage = phase, pauseID = usagePrompt?.id
        return { [weak self] button in
            guard let self, self.generation == epoch, self.phase == stage,
                  let desktop = self.desktop, desktop.selected == screen, self.usagePrompt?.id == pauseID,
                  self.screenMode == .direct, self.clicksAllowed, let transport = self.transport else { return false }
            guard let kind = button.message(for:desktop) else {
                self.pointerNotice("Для этого нажатия обновите SkyPort на Mac.")
                return false
            }
            self.clickNumber &+= 1
            let tap = ScreenClick(number: self.clickNumber, display: screen, frame: frame,
                                  live: stage == .live, point: point)
            guard let packet = try? Frame(kind, tap) else { return false }
            self.clickNotice = nil
            self.awaitingClick = (tap.number, self.time+3)
            transport.send(packet)
            return true
        }
    }
    private func clickResult(_ reply: ClickResult) {
        guard reply.number == awaitingClick?.number else { return }
        clickRefused = reply.status != .sent
        awaitingClick = nil
        if !clickRefused { checkField(afterClick:true) }
        dismissNoticeAt = time+2.5
        switch reply.status {
        case .sent:
            clickNotice = nil
            UIImpactFeedbackGenerator(style: .light).impactOccurred(intensity: 0.55)
        case .stale: clickNotice = "Кадр устарел. Клик отменён."
        case .busy: clickNotice = "Mac занят. Клик отменён."
        case .unavailable: clickNotice = "Нет доступа к управлению Mac."
        }
    }
    var canStart: Bool {
        visible && active && !previewGate.waiting && time-lastView < 1.8 &&
        !preparingAudio && phase == .preview && pendingScreen == nil && desktop?.unavailable == nil
    }
    var readyToTalk: Bool {
        canControlVoice && usagePrompt == nil && update?.speechAvailable == true &&
            (desktop?.checkedSpeech != true || update?.readiness?.permit != nil)
    }
    var isBusy: Bool { phase != .home }

    init() {
        picture.onVisible = { [weak self] id in self?.shown(id) }
        picture.prepareClick = { [weak self] point, frame in self?.prepareClick(point, frame: frame) }
        picture.prepareNavigation = { [weak self] in self?.prepareNavigation() }
        picture.prepareDrag = { [weak self] origin, box in self?.prepareDrag(origin:origin,viewport:box) }
        picture.prepareTrackpad = { [weak self] in self?.prepareTrackpad() }
        picture.zoomChanged = { [weak self] value in
            DispatchQueue.main.async { self?.magnification = value }
        }
        if needsCheck {
            report = StopReport(.unknown, "Предыдущий сеанс завершился без ответа Mac. Проверьте его состояние.")
        }
    }
    func scanned(_ text: String) {
        guard scanner, !switchToCode, phase == .home else { return }
        scanner = false
        do {
            let item = try Invitation.decode(text)
            scannedItem = item
        } catch { issue = "Код недействителен или устарел. Покажите новый QR-код на Mac." }
    }
    func connect() { authenticate(.preview) }
    func verifyStop() {
        guard let id = UserDefaults.standard.string(forKey:"pending").flatMap(UUID.init(uuidString:)) else { return }
        authenticate(.receipt(id))
    }
    func forget() {
        guard phase == .home else { return }
        do {
            try Access.remove()
            UserDefaults.standard.removeObject(forKey:"pairedName")
            setPending(nil)
            pairedName = nil
            report = nil
            mode = .automatic
            settings = false
        } catch { issue = "Не удалось удалить ключ из Связки ключей." }
    }
    private func setPending(_ id: UUID?) {
        UserDefaults.standard.set(id?.uuidString,forKey:"pending")
        needsCheck = id != nil
    }
    private var authentication: BiometricAttempt?
    private var authTimeout: DispatchWorkItem?
    private var scannedItem: Invitation?

    func openCode() {
        guard phase == .home, !scanner, !settings else { return }
        enteredCode = nil
        issue = nil
        codeIssue = nil
        codeVisible = true
    }
    func replaceMac(byCode: Bool) {
        afterSettings = byCode
        settings = false
    }
    func preferencesClosed() {
        guard let byCode = afterSettings else { return }
        afterSettings = nil
        guard phase == .home, active else { return }
        if byCode { openCode() } else { scanner = true }
    }
    func enterInsteadOfScanning() {
        guard scanner, scannedItem == nil else { return }
        switchToCode = true
        scanner = false
    }
    func submitCode(_ digits: PairDigits) {
        guard phase == .home, codeVisible, active else { return }
        codeIssue = nil
        enteredCode = digits
        codeVisible = false
    }
    func codeClosed() {
        guard phase == .home, active, enteredCode != nil else { enteredCode = nil; return }
        authenticate(.code)
    }
    func scannerClosed() {
        if switchToCode {
            switchToCode = false
            scannedItem = nil
            if active { openCode() }
            return
        }
        guard let item = scannedItem else { return }
        scannedItem = nil
        guard phase == .home else { return }
        authenticate(.pair(item))
    }

    private func cancelAuthentication() {
        authTimeout?.cancel()
        authTimeout = nil
        authentication?.invalidate()
        authentication = nil
    }
    private func authenticate(_ requested: Goal) {
        guard phase == .home, authentication == nil else { return }
        let epoch = UUID()
        generation = epoch
        justPaired = false
        phase = .authenticating
        status = "Подтвердите вход · \(PhoneBiometry.device.name)"
        issue = nil
        if !needsCheck { report = nil }
        let attempt = BiometricAttempt()
        authentication = attempt
        let timeout = DispatchWorkItem { [weak self] in
            guard let self, self.generation == epoch, self.phase == .authenticating else { return }
            self.returnHome(SecurityFailure.timeout.errorDescription)
        }
        authTimeout = timeout
        DispatchQueue.main.asyncAfter(deadline: .now()+20, execute: timeout)
        attempt.start(loadKey: !requested.pairing) { [weak self] result in
            DispatchQueue.main.async {
                guard let self, self.generation == epoch, self.phase == .authenticating else { return }
                self.cancelAuthentication()
                switch result {
                case .failure(let failure): self.returnHome(failure.errorDescription)
                case .success(let credential): self.authenticated(requested, credential: credential)
                }
            }
        }
    }
    private func authenticated(_ requested: Goal, credential: Credential?) {
        if case .code = requested { return findInvitation() }
        do {
            let hosts: [String]
            let secret: PairingKey
            let route: RelayConfig?
            if case .pair(let item) = requested {
                guard Double(item.expires) > Date().timeIntervalSince1970 else { throw PairingError.badCode }
                hosts = item.hosts
                secret = try PairingKey(bytes:item.secret)
                route = nil
            } else {
                guard let credential else { throw SecurityFailure.unavailableKey }
                secret = try PairingKey(bytes:credential.secret)
                hosts = credential.localHosts ?? []
                route = credential.relay
            }
            goal = requested
            key = secret
            relay = route
            attempts = ConnectionRoute.plan(hosts:hosts,withRelay:route != nil,mode:mode,pairing:requested.pairing)
            phase = .connecting
            recentRouteError = nil
            findMac()
        } catch {
            if requested.pairing { returnHome("Срок действия кода истёк. Создайте новый на Mac.") }
            else { returnHome((error as? SecurityFailure ?? .damaged).errorDescription) }
        }
    }
    private func findInvitation() {
        guard enteredCode != nil else { return returnHome("Введите восемь цифр с Mac.") }
        goal = .code
        phase = .connecting
        key = nil
        relay = nil
        attempts = []
        codeOptions = []
        recentRouteError = nil
        status = "Ищу Mac с открытым кодом…"
        let search = PairDiscovery()
        codeSearch = search
        search.choose = { [weak self,weak search] list in
            guard let self, let search, self.codeSearch === search else { return }
            self.status = "Выберите метку из окна на Mac"
            self.codeOptions = list
        }
        search.failed = { [weak self,weak search] reason in
            guard let self, let search, self.codeSearch === search else { return }
            self.returnHome(reason)
        }
        search.found = { [weak self,weak search] name, link in
            guard let self, let search, self.codeSearch === search,
                  let digits = self.enteredCode, self.phase == .connecting else { link.cancel(); return }
            self.enteredCode = nil
            self.codeSearch = nil
            self.codeOptions = []
            self.status = "Проверяю код на Mac…"
            self.route = "Локальная сеть"
            do {
                let call = try CallConnection(link: link, code: digits, service: name, answerTimeout: 9)
                self.connect(call,timeout:9)
            } catch {
                link.cancel()
                self.returnHome("Не удалось начать привязку. Повторите попытку.")
            }
        }
        search.start()
    }
    func selectInvitation(_ name: PairAdvertisement) {
        guard case .code = goal, phase == .connecting, codeOptions.contains(name) else { return }
        codeSearch?.select(name)
    }

    private func findMac() {
        let fallback = "Не удалось найти Mac. Проверьте Wi-Fi и фоновую службу."
        guard LocalPeer.shouldBrowse(paired:!goal.pairing,mode:mode) else {
            return next(fallback)
        }
        status = "Ищу Mac в сети Wi-Fi…"
        let parameters = NWParameters()
        parameters.prohibitedInterfaceTypes = [.cellular]
        let browser = NWBrowser(for:.bonjour(type:LocalPeer.serviceType,domain:"local."),using:parameters)
        discovery = browser
        browser.browseResultsChangedHandler = { [weak self,weak browser] results, _ in
            DispatchQueue.main.async {
                guard let self, let browser, self.discovery === browser, let key = self.key,
                      self.phase == .connecting else { return }
                for result in results {
                    guard let link = LocalPeer.link(to:result.endpoint,key:key) else { continue }
                    self.stopDiscovery()
                    self.route = "Локальная сеть"
                    self.status = "Подключаюсь · " + self.route
                    self.connect(link:link,key:key,timeout:2.4)
                    return
                }
            }
        }
        browser.stateUpdateHandler = { [weak self,weak browser] state in
            if case .failed = state {
                DispatchQueue.main.async {
                    guard let self, let browser, self.discovery === browser else { return }
                    self.stopDiscovery()
                    self.next(fallback)
                }
            }
        }
        browser.start(queue:.main)
        DispatchQueue.main.asyncAfter(deadline:.now()+1.1) { [weak self,weak browser] in
            guard let self, let browser, self.discovery === browser else { return }
            self.stopDiscovery()
            self.next(fallback)
        }
    }
    private func stopDiscovery() {
        let browser = discovery
        discovery = nil
        browser?.cancel()
    }
    private func next(_ failure: String) {
        guard !attempts.isEmpty, let key else { return returnHome(recentRouteError ?? failure) }
        let attempt = attempts.removeFirst()
        route = attempt.title
        status = goal.pairing ? "Привязываю Mac…" : "Подключаюсь · " + route
        let link: CallLink
        let timeout: TimeInterval
        switch attempt {
        case .wifi(let address), .overlay(let address):
            link = .direct(host:address,port:SkyPort.port,disableCellular:!SkyPort.vpn(address))
            timeout = goal.pairing ? 9 : attempts.isEmpty ? 5 : 1.6
        case .relay:
            guard let relay else { return next(failure) }
            link = .relay(relay,role:.phone,meetingID:Relay.meetingID(for:key))
            timeout = RelayOpening.deadline
        }
        connect(link:link,key:key,timeout:timeout)
    }
    private func connect(link:CallLink,key:PairingKey,timeout:TimeInterval) {
        connect(CallConnection(link:link,pairing:key,answerTimeout:timeout),timeout:timeout)
    }
    private func connect(_ call: CallConnection, timeout: TimeInterval) {
        accepted = false
        transport = call
        call.onProgress = { [weak self,weak call] message in
            DispatchQueue.main.async {
                guard let self, let call, self.transport === call, self.phase == .connecting, !self.accepted else { return }
                self.status = message
            }
        }
        call.onFrame = { [weak self,weak call] frame in
            DispatchQueue.main.async {
                guard let self, let call, self.transport === call else { return }
                do { try self.handle(frame) }
                catch { self.lost("Ошибка проверки данных от Mac.") }
            }
        }
        call.onClosed = { [weak self,weak call] reason, refused in
            DispatchQueue.main.async {
                guard let self, let call, self.transport === call else { return }
                if case .code = self.goal, self.phase == .connecting {
                    let failure = self.staged != nil ? "Mac не подтвердил сохранение. Проверьте привязку и при необходимости обновите коды на Mac." :
                        (refused ? "Код не подошёл. Сверьте восемь цифр с окном на Mac." :
                                   "Не удалось связаться с Mac. Проверьте сеть и срок действия кода или обновите коды.")
                    self.returnHome(failure)
                } else if !self.accepted && self.phase == .connecting {
                    self.transport = nil
                    if call.link.kind == .relay {
                        self.recentRouteError = refused ? "Сервер ответил, но Mac не подтвердил привязку." : reason
                    }
                    self.next(refused ? "Mac не подтвердил привязку. Проверьте, что выбран нужный компьютер." : reason)
                } else if !self.began && self.phase == .preview {
                    let path = call.link.kind == .relay ? "интернет" : "локальную сеть"
                    let detail = self.lastView > 0 ? "Перестали поступать новые кадры с Mac." : "Не удалось получить первый кадр с Mac."
                    self.lost(detail + " Соединение через " + path + " прервалось. Проверьте сеть и повторите просмотр.")
                } else { self.lost(reason) }
            }
        }
        call.start()
        DispatchQueue.main.asyncAfter(deadline:.now()+timeout+7) { [weak self,weak call] in
            guard let self, let call, self.transport === call, self.phase == .connecting else { return }
            self.lost("Mac не завершил подключение.")
        }
    }
    private func didPair(_ name: String) {
        pairedName = name.isEmpty ? "Мой Mac" : name
        UserDefaults.standard.set(pairedName,forKey:"pairedName")
        setPending(nil)
        report = nil
        mode = .automatic
        returnHome()
        justPaired = true
        let cycle = generation
        DispatchQueue.main.asyncAfter(deadline: .now()+5) { [weak self] in
            if self?.generation == cycle { self?.justPaired = false }
        }
    }

    private func handle(_ frame: Frame) throws {
        if frame.kind == .ended {
            let proof = try frame.read(StopReport.self)
            if goal.pairing { return returnHome(proof.reason) }
            if began || { if case .receipt = goal { return true }; return false }() {
                if proof.verification != .unknown { setPending(nil) }
            }
            if needsCheck, proof.verification == .preview {
                report = StopReport(.unknown,"Mac завершил просмотр, но не подтвердил остановку предыдущего сеанса.")
            } else { report = proof }
            return returnHome()
        }
        if frame.kind == .bye { return lost("Mac завершил соединение.") }
        guard phase != .stopping else { return }
        switch frame.kind {
        case .accepted where phase == .connecting && !accepted:
            accepted = true
            key = nil
            relay = nil
            attempts = []
            switch goal {
            case .pair, .code: transport?.send(Frame(kind:.enroll))
            case .receipt(let id):
                status = "Проверяю остановку…"
                transport?.send(try Frame(.receipt,id))
            case .preview:
                transport?.send(Frame(kind:.preview))
                phase = .preview
                status = "Жду изображение с Mac…"
                UIApplication.shared.isIdleTimerDisabled = true
                firstFrameDeadline = time + 9
                startClock()
            }
        case .credential where accepted && phase == .connecting:
            var credential: Credential
            let grant: CodeGrant?
            switch goal {
            case .pair(let item):
                grant = nil
                credential = try frame.read(Credential.self)
                guard credential.secret != item.secret else { throw MessageError.truncated }
                credential.localHosts = item.hosts
            case .code:
                let proposal = try frame.read(CodeGrant.self)
                guard proposal.valid, staged == nil else { throw MessageError.truncated }
                grant = proposal
                credential = proposal.credential
            default: throw MessageError.truncated
            }
            guard credential.secret.count == 32,
                  (credential.relayURL == nil && credential.relayToken == nil) || credential.relay != nil else {
                throw MessageError.truncated
            }
            do {
                if let grant {
                    try Access.stage(credential)
                    staged = (grant.id,grant.name)
                    status = "Подтверждаю привязку…"
                    transport?.send(try Frame(.codeSaved,grant.id))
                } else if case .pair(let item) = goal {
                    try Access.store(credential)
                    didPair(item.name)
                }
            } catch { return returnHome(SecurityFailure.store.errorDescription) }
        case .codeCommit where accepted && phase == .connecting:
            guard case .code = goal, let staged, try frame.read(UUID.self) == staged.id else {
                throw MessageError.truncated
            }
            Access.commitStaged()
            self.staged = nil
            didPair(staged.name)
        case .desktop where phase == .preview || phase == .live:
            let info = try frame.read(Desktop.self)
            guard info.screens.contains(where: { $0.id == info.selected }),
                  (1...3600).contains(info.limit) else { throw MessageError.truncated }
            resetKeyboard()
            awaitingClick = nil
            clickRefused = false
            desktop = info
            resetPointer()
            picture.screenMode = screenMode
            picture.viaRelay = transport?.link.kind == .relay
            visible = false
            pendingScreen = nil
            lastAck = 0
            lastView = 0
            firstFrameDeadline = time + (began ? 3 : 8)
            lastDetailWindow = nil
            previewGate = PreviewGate()
            recoveringPreview = false
            picture.begin()
            if supportsRecovery, let transport {
                let mode: PreviewSignal.Kind = transport.metered ? .metered : .regular
                if let packet = PreviewSignal(mode,display:info.selected,focusFrame:info.focusFrame).packet { transport.send(packet) }
            }
            if info.cursorObservation == true {
                transport?.send(try Frame(.observeCursor, info.selected))
            }
        case .previewSignal:
            guard supportsRecovery, let desktop,
                  let signal = PreviewSignal(packet:frame,display:desktop.selected) else { return }
            switch signal.kind {
            case .reset:
                shieldPreview()
                previewGate.reset(after:signal.frame,at:time)
                picture.resumeStream(after:signal.frame)
                lastAck = 0
            case .restored:
                previewGate.confirmed(signal.frame)
                revealPreviewIfReady()
            default: break
            }
        case .focusVideo where phase.inSession:
            guard pendingScreen == nil, desktop?.focusFrame == true else { return }
            let packet = try VideoPacket(frame:frame)
            if previewGate.accepts(packet.presentationMicros) { picture.enqueue(packet) }
        case .video where phase.inSession:
            guard pendingScreen == nil, desktop != nil else { return }
            let packet = try VideoPacket(frame:frame)
            if previewGate.accepts(packet.presentationMicros) { picture.enqueue(packet) }
        case .audioDown where phase == .starting || phase == .live:
            guard frame.payload.count == 4 + CallAudio.samplesPerPacket*2 else { throw MessageError.truncated }
            let packet = try AudioPacket(frame: frame)
            if AudioFlowStats.hasSound(packet.samples) {
                lastReturnSignal = time
                if !soundFromMac { soundFromMac = true }
            }
            if !audioMuted { audio?.play(packet) }
        case .keyboardFocus where phase == .preview || phase == .live:
            guard desktop?.protectedKeys == true, frame.payload.count <= 512,
                  let answer = try? frame.read(KeyboardAnswer.self) else { return }
            receiveFocus(answer)
        case .inputReceipt where phase == .preview || phase == .live:
            receiveInput(try frame.read(InputReceipt.self))
        case .cursorPosition where phase == .preview || phase == .live:
            guard active, visible, pendingScreen == nil, desktop?.cursorObservation == true,
                  let screen = desktop?.selected, padReplies.isEmpty, activeDrag == nil, dragReplies.isEmpty,
                  let sample = try? frame.read(CursorObservation.self),
                  sample.matches(display: screen, lastViewed: inputFrame) else { return }
            picture.observeCursor(sample.point)
        case .cursor where phase == .preview || phase == .live:
            if let reply = CursorReply(packet: frame) { cursorResult(reply) }
        case .clickResult where phase == .preview || phase == .live:
            clickResult(try frame.read(ClickResult.self))
        case .activity where phase == .live:
            let info = try frame.read(SessionUpdate.self)
            guard (0...3600).contains(info.seconds),(0...600).contains(info.quiet) else { throw MessageError.truncated }
            if let pct = info.usagePrompt?.limit.percentLeft, !(0...100).contains(pct) { throw MessageError.truncated }
            if let status = info.readiness {
                guard status.stopIn.map({ (0...20).contains($0) }) ?? true,
                      (status.state == .ready) == (status.permit != nil),
                      status.speaking == nil || status.state == .ready,
                      status.reveal == nil || status.state == .hidden else { throw MessageError.truncated }
            }
            lastActivity = time
            let prior = update
            update = info
            if prior?.usagePrompt?.id != info.usagePrompt?.id { closeDeck(); resetPointer() }
            if voiceTimedOut && info.changingVoice != true &&
                (prior?.changingVoice == true || prior?.voiceMode != info.voiceMode || prior?.usagePrompt != info.usagePrompt) {
                voiceTimedOut = false
            }
            if requestingVoice {
                if info.changingVoice == true { sawVoiceTransition = true }
                else if sawVoiceTransition || prior?.usagePrompt != info.usagePrompt || prior?.voiceMode != info.voiceMode {
                    finishVoiceRequest()
                }
            }
            if seconds > info.seconds { seconds = info.seconds }
            reconcileSpeech(info)
        case .active where phase == .starting:
            resetPointer()
            phase = .live
            lastActivity = time
            transport?.send(try Frame(.mute,true))
            status = "Проверяю окно и звук…"
        case .status: status = frame.text
        default: break
        }
    }
    // Cancel input captured against the old picture, including delayed taps,
    // a drag, keyboard focus, and any pending permission callback. Never
    // reconnect or restart an agent. The existing display keeps its zoom.
    private func shieldPreview() {
        guard supportsRecovery, !previewGate.waiting else { return }
        previewGate.suspend(at:time)
        recoveringPreview = true
        visible = false
        generation = UUID()
        wantsConsent = false
        preparingAudio = false
        audio?.stop()
        audio = nil
        resetKeyboard()
        resetPointer()
        awaitingClick = nil
        clickRefused = false
        lastDetailWindow = nil
    }
    private func revealPreviewIfReady() {
        guard active, supportsRecovery, previewGate.resumeIfReady(at:time,lastView:lastView) else { return }
        recoveringPreview = false
        visible = true
        lastDetailWindow = nil
    }
    private func shown(_ serial: UInt64) {
        guard phase.inSession, phase != .stopping, active, pendingScreen == nil else { return }
        guard previewGate.accepts(serial) else { return }
        lastView = time
        if let ratio = picture.imageAspect, abs(ratio / imageAspect - 1) > 0.02 { imageAspect = ratio }
        if !visible && !previewGate.waiting { visible = true }
        // A 125 ms frame followed by a quiet desktop must not sit in
        // the host's queue for a whole still-capture interval. Cap ACKs
        // at ten per second only in negotiated desktop preview.
        let detail = phase == .preview && desktop?.focusFrame == true
        if lastView - lastAck >= (detail ? 0.10 : 0.16) {
            lastAck = lastView
            transport?.send(Frame(viewed:serial))
            inputFrame = serial
            if previewGate.waiting {
                previewGate.sentReceipt(serial)
                revealPreviewIfReady()
                if previewGate.waiting { return }
            }
            if detail, let desktop,
               let rect = picture.visibleViewport(),
               let hint = DetailWindow(display:desktop.selected,visible:rect),
               hint != lastDetailWindow {
                lastDetailWindow = hint
                transport?.send(hint.packet)
            }
        }
    }
    func requestStart() {
        guard canStart else { return }
        closeDeck()
        if desktop?.open == true { wantsConsent = true }
        else { start(allowExisting:false) }
    }
    func start(allowExisting: Bool) {
        guard canStart, desktop?.open == allowExisting, !began else { return }
        closeDeck()
        let epoch = generation
        preparingAudio = true
        Task { [weak self] in
            let granted = await AVAudioApplication.requestRecordPermission()
            guard let self, self.generation == epoch, self.phase == .preview else { return }
            self.preparingAudio = false
            guard granted else {
                self.issue = "Разрешите SkyPort использовать микрофон в настройках iPhone."
                return
            }
            guard self.time - self.lastView < 2, self.canStart, self.active else {
                self.issue = "Дождитесь свежей картинки с Mac и нажмите ещё раз."
                return
            }
            self.enableVoice(allowExisting:allowExisting)
        }
    }
    private func enableVoice(allowExisting: Bool) {
        guard let call = transport, let desktop, audio == nil, !began, phase == .preview else { return }
        let mic = CallAudioIO()
        preparingAudio = true
        mic.onReady = { [weak self,weak mic,weak call] in
            DispatchQueue.main.async {
                guard let self, let mic, let call, self.audio === mic, self.transport === call,
                      self.phase == .preview, self.preparingAudio, !self.began else { return }
                self.preparingAudio = false
                guard self.active, self.canStart, self.time - self.lastView < 2,
                      self.desktop?.open == allowExisting else {
                    mic.stop()
                    self.audio = nil
                    self.issue = "Дождитесь свежей картинки с Mac и нажмите ещё раз."
                    return
                }
                let ticket = UUID()
                guard let frame = try? Frame(.start,StartRequest(ticket:ticket,allowExisting:allowExisting,checkedSpeech:desktop.checkedSpeech)) else {
                    mic.stop()
                    self.audio = nil
                    self.issue = "Не удалось подготовить запрос на запуск."
                    return
                }
                self.since = self.time
                self.seconds = desktop.limit
                self.setPending(ticket)
                self.phase = .starting
                self.began = true
                self.status = "Запускаю Skydive…"
                call.send(frame)
            }
        }
        mic.onRepair = { [weak self, weak mic] in
            DispatchQueue.main.async {
                guard let self, let mic, self.audio === mic else { return }
                self.mute()
            }
        }
        mic.onMicPacket = { [weak call] packet in call?.send(packet.frame(.audioUp)) }
        mic.onInterrupted = { [weak self,weak mic] in
            DispatchQueue.main.async {
                guard let self, let mic, self.audio === mic else { return }
                self.audioFailure("iOS прервала работу со звуком.")
            }
        }
        mic.onProblem = { [weak self,weak mic] problem in
            DispatchQueue.main.async {
                guard let self, let mic, self.audio === mic else { return }
                self.audioFailure(problem)
            }
        }
        audio = mic
        do {
            try mic.start()
        } catch {
            audioFailure("Не удалось запустить звук на iPhone. Проверьте микрофон.")
        }
    }
    private func audioFailure(_ problem:String) {
        preparingAudio = false
        if !began, phase == .preview {
            audio?.stop()
            audio = nil
            issue = problem + " Skydive не запускался через SkyPort."
        } else {
            issue = problem
            stop()
        }
    }
    func select(_ id: UInt32) {
        guard phase == .live || phase == .preview, pendingScreen == nil, !preparingAudio, !previewGate.waiting,
              desktop?.selected != id, let frame = try? Frame(.screen,id) else { return }
        resetKeyboard()
        mute()
        visible = false
        pendingScreen = id
        lastView = 0
        firstFrameDeadline = time + (began ? 3 : 8)
        picture.clear()
        transport?.send(frame)
    }
    func togglePlayback() {
        audioMuted.toggle()
        if audioMuted { audio?.clearPlayback() }
    }
    func showPanel() {
        guard canShowPanel, let ticket = update?.readiness?.reveal,
              let frame = try? Frame(.showPanel, ticket) else { return }
        requestVoice(frame)
    }
    func switchVoice() {
        guard canToggleVoice, let mode = update?.voiceMode,
              let frame = try? Frame(.voice, mode) else { return }
        requestVoice(frame)
    }
    /// Only the user's explicit confirmation for this exact prompt can resume usage.
    func confirmResume(_ prompt: UsagePrompt) {
        guard canControlVoice, prompt == usagePrompt,
              let frame = try? Frame(.resumeVoice, prompt.id) else { return }
        requestVoice(frame)
    }
    private func requestVoice(_ frame: Frame) {
        mute()
        voiceTimedOut = false
        requestingVoice = true
        requestStarted = time
        sawVoiceTransition = false
        transport?.send(frame)
    }
    private func finishVoiceRequest() {
        requestStarted = nil
        sawVoiceTransition = false
        requestingVoice = false
    }
    func push(_ pressed: Bool) {
        guard !continuous else { return }
        speak(pressed)
    }
    func toggleContinuous() {
        if continuous { mute() }
        else if readyToTalk { continuous = true; speak(true) }
    }
    func mute() { continuous = false; speak(false) }
    private func speak(_ on: Bool) {
        guard on != talking else { return }
        guard on else {
            audio?.transmit(false)
            speechRequestedAt = nil
            speechRequest = nil
            transmitting = false
            talking = false
            beganSpeaking = nil
            if let message = try? Frame(.mute, true) { transport?.send(message) }
            return
        }
        guard readyToTalk, let transport else { return }
        if desktop?.checkedSpeech == true {
            guard let permit = update?.readiness?.permit else { return }
            speechNumber += 1
            let request = SpeechRequest(permit: permit, number: speechNumber)
            guard let frame = try? Frame(.beginSpeech, request) else { return }
            speechRequest = request
            speechRequestedAt = time
            talking = true
            transport.send(frame)
        } else if let packet = try? Frame(.mute, false) {
            transport.send(packet)
            talking = true
            beginTransmission()
        }
    }
    private func beginTransmission() {
        guard !transmitting, talking, readyToTalk else { return }
        speechRequestedAt = nil
        audio?.transmit(true)
        beganSpeaking = time
        transmitting = true
    }
    private func reconcileSpeech(_ info: SessionUpdate) {
        guard readyToTalk else { mute(); return }
        guard talking, let request = speechRequest else { return }
        guard info.readiness?.permit == request.permit else { mute(); return }
        if info.readiness?.speaking == request.id { beginTransmission() }
        else if transmitting { mute() }
    }
    private func stopMedia() {
        resetKeyboard()
        awaitingClick = nil
        clickRefused = false
        mute()
        picture.clear()
        visible = false
        audio?.stop()
        audio = nil
        UIApplication.shared.isIdleTimerDisabled = false
    }
    func stop() {
        guard phase != .stopping else { return }
        if !phase.inSession { return returnHome() }
        phase = .stopping
        deadline = time + (began ? 16 : 4)
        status = began ? "Проверяю остановку…" : "Отключаюсь…"
        transport?.send(Frame(kind:.bye))
        stopMedia()
    }
    func scene(_ phase: ScenePhase) {
        active = phase == .active
        if !active {
            resetKeyboard()
            resetPointer()
            mute()
            if began && self.phase.inSession { stop() }
            else if self.phase == .preview, let audio {
                // Invalidate a pending audio preflight before leaving the app.
                self.audio = nil
                preparingAudio = false
                audio.stop()
            }
        }
        if phase == .background {
            scannedItem = nil
            enteredCode = nil
            afterSettings = nil
            switchToCode = false
            codeVisible = false
            codeIssue = nil
            scanner = false
            if self.phase.inSession {
                if began && backgroundTask == .invalid {
                    backgroundTask = UIApplication.shared.beginBackgroundTask(withName:"Подтверждение остановки") { [weak self] in
                        DispatchQueue.main.async { self?.lost("iOS приостановила приложение.") }
                    }
                }
                stop()
            } else if isBusy { returnHome() }
        }
    }
    private func startClock() {
        tickTimer?.invalidate()
        let clock = Timer(timeInterval:0.22,repeats:true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
        tickTimer = clock
        RunLoop.main.add(clock, forMode:.common)
    }
    private func tick() {
        if phase == .stopping {
            if time >= deadline { lost("Не получено подтверждение от Mac.") }
            return
        }
        guard phase.inSession else { return }
        checkInput()
        if !dragReplies.isEmpty && dragReplies.values.contains(where:{ time-$0.time >= MouseDrag.silence }) {
            if activeDrag != nil { picture.cancelInput() }
            dragReplies = dragReplies.filter { time-$0.value.time < MouseDrag.silence }
            pointerNotice("Нет подтверждения переноса. Проверьте экран Mac.")
        }
        if !padReplies.isEmpty {
            let cutoff = time-2
            if let move = padReplies[lastMotion], move.time < cutoff { needsMotion = true }
            padReplies = padReplies.filter { $0.value.time >= cutoff }
        }
        if let pending = awaitingClick, time > pending.until {
            rejectClick()
            clickNotice = "Ответ не получен. Проверьте экран Mac."
            dismissNoticeAt = time+2.5
        }
        if clickNotice != nil && time > dismissNoticeAt { clickNotice = nil }
        if phase == .live && !hasFreshActivity {
            mute()
            if let lastActivity, time - lastActivity > 6 { return stop() }
        }
        if let requested = speechRequestedAt, time - requested >= 2.4 {
            mute()
            clickNotice = "Mac не подтвердил микрофон. Повторите нажатие."
            dismissNoticeAt = time + 3
        }
        if let start = requestStarted, time - start > 5.5 {
            mute()
            finishVoiceRequest()
            voiceTimedOut = true
        }
        if let signal = lastReturnSignal, time - signal > 1.2 {
            lastReturnSignal = nil
            soundFromMac = false
        }
        if supportsRecovery && previewGate.waiting {
            if previewGate.expired(at:time) {
                return lost("Изображение не восстановилось. Проверьте сеть и снова откройте рабочий стол.")
            }
        } else if lastView > 0 {
            if time-lastView > 1.8, visible {
                if supportsRecovery, let desktop, inputFrame > 0,
                   let packet = PreviewSignal(.refresh,display:desktop.selected,frame:inputFrame).packet {
                    shieldPreview()
                    transport?.send(packet)
                    return
                }
                resetKeyboard()
                resetPointer()
                mute()
                visible = false
            }
            if time-lastView >= SkyPort.pictureTimeout { return stop() }
        } else if time > firstFrameDeadline { return stop() }
        if began {
            let remaining = max(0,(desktop?.limit ?? 0) - Int(time-since))
            if remaining < seconds { seconds = remaining }
            if remaining == 0 || phase == .starting && time-since > 22 { stop() }
        }
    }
    private func lost(_ reason: String) {
        if began || needsCheck {
            report = StopReport(.unknown,reason + " Когда связь восстановится, запросите проверку на Mac.")
            returnHome()
        } else { returnHome(reason) }
    }
    private func returnHome(_ message: String? = nil) {
        let manual: Bool
        if case .code = goal { manual = true } else { manual = false }
        generation = UUID()
        cancelAuthentication()
        if staged != nil { Access.discardStaged(); staged = nil }
        codeSearch?.cancel()
        codeSearch = nil
        codeOptions = []
        enteredCode = nil
        scannedItem = nil
        stopDiscovery()
        recentRouteError = nil
        let old = transport
        transport = nil
        old?.close(sendBye:accepted && phase != .stopping)
        accepted = false
        attempts = []
        goal = .preview
        key = nil
        relay = nil
        tickTimer?.invalidate()
        tickTimer = nil
        stopMedia()
        phase = .home
        previewGate = PreviewGate()
        recoveringPreview = false
        fullScreen = false
        began = false
        since = 0
        lastView = 0
        lastAck = 0
        preparingAudio = false
        update = nil
        lastActivity = nil
        resetPointer()
        voiceTimedOut = false
        finishVoiceRequest()
        audioMuted = false
        lastReturnSignal = nil
        soundFromMac = false
        beganSpeaking = nil
        desktop = nil
        pendingScreen = nil
        wantsConsent = false
        status = ""
        if let message {
            if manual && active {
                codeIssue = message
                codeVisible = true
            } else { issue = message }
        }
        if backgroundTask != .invalid {
            UIApplication.shared.endBackgroundTask(backgroundTask)
            backgroundTask = .invalid
        }
    }
}
