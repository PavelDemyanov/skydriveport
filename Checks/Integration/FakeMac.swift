// Isolated test executable only. No imports from the installed Skydive or desktop inputs.
import AppKit
import CallCore
import HostPolicy
import AVFoundation
import LeaseKit
import CoreText
import os

func event(_ text:String) { print(String(format:"%.3f ",sp_clock()) + text); fflush(stdout) }
enum SettingsStore {
    static let minutes = 3
    static let idle = 1
    static func save(_ new:PairingKey) throws {}
    static func revoke() throws {}
}
enum AudioDevices {
    static func defaultInput() -> UInt32? { 333 }
    static func find(named:String) -> UInt32? { 333 }
    static func inputRoute(bundlePrefix:String,expected:UInt32) -> VoiceInput {
        if sp_current().pid == 0 { return .waiting }
        // As seen with the December build: only replayd owns the input.
        if bundlePrefix == VoiceDiagnostics.captureService {
            if SkydiveKeys.tasks.count == 9 && SkydiveKeys.noConsumer { return .waiting }
            return .virtual
        }
        if SkydiveKeys.tasks.count <= 2 || SkydiveKeys.tasks.count == 8 { return .waiting }
        if SkydiveKeys.tasks.count == 9 && SkydiveKeys.noConsumer { return .waiting }
        if SkydiveKeys.tasks.count == 7 && sp_clock()-SkydiveKeys.lastLaunch > 5 { return .other }
        return .virtual
    }
}
struct InputSwitcher {
    var needsRestore:Bool { false }
    enum Result { case changed, failed }
    func callStarted() -> Result { .changed }
    func restore() -> Result { .changed }
}
final class PhoneMicOutput {
    static let deviceName = "Test sink"
    var count = 0
    var started = false
    var testedBadOutput = false
    func start() throws { started = true; count = 0; syntheticStats = AudioFlowStats() }
    func stop() { if started { event("synthetic packets received \(count)") }; started = false }
    func silence() {}
    func receive(_ audio:AudioPacket) {
        count += 1
        if SkydiveKeys.tasks.count == 2 && !SkydiveKeys.hasShown { event("FAIL microphone reached hidden session") }
        if SkydiveKeys.tasks.count == 8 { event("FAIL microphone reached unknown session") }
        if SkydiveKeys.tasks.count == 9 && count == 12 { SkydiveKeys.dropConsumer() }
        syntheticStats.recordPacket(audio.samples)
        syntheticStats.recordPhoneRender(audio.samples)
        if [3,5].contains(SkydiveKeys.tasks.count) && SkydiveKeys.paused && count > (SkydiveKeys.tasks.count == 5 ? 32 : 0) { event("FAIL microphone reached paused sink") }
        if SkydiveKeys.tasks.count == 5 && count == 8 { SkydiveKeys.enterPause() }
    }
    struct Snapshot { let engineRunning=true; var stats=AudioFlowStats() }
    var syntheticStats = AudioFlowStats()
    // After seven launches, inject the original Mac fault before a new launch.
    func isRouted(to:UInt32) -> Bool {
        if !testedBadOutput && SkydiveKeys.tasks.count == 7 && sp_current().pid == 0 {
            testedBadOutput = true
            return false
        }
        return started && to == 333
    }
    func snapshot() -> Snapshot { syntheticStats.recordRender(); var s=Snapshot(); s.stats=syntheticStats; return s }
    enum Recovery { case stopped, restarted, notNeeded }
    func recoverIfStopped() -> Recovery { .notNeeded }
}
final class DesktopPointer {
    let display: UInt32
    private var path = CursorPath()
    private var dragPath: DragPath?
    var dragging: Bool { dragPath?.pressed == true }
    var dragID: UInt64? { dragPath?.gesture }
    private var current: CGPoint
    private var bounds:CGRect { CGRect(x:display==101 ? 0 : -1920,y:0,width:1920,height:1200) }
    private func consume(_ steps:[DragPath.Step]) {
        for step in steps {
            let name:String
            switch step {
            case .position(let point): current=point; name="target"
            case .down(let point): current=point; name="down"
            case .drag(let point): current=point; name="move"
            case .up(let point): current=point; name="up"
            }
            event("fixture grab \(name) display=\(display) x=\(Int(current.x.rounded())) y=\(Int(current.y.rounded()))")
        }
    }
    func checkDrag(_ now:Double) { if dragPath?.expired(at:now) == true { cancelDrag() } }
    func cancelDrag() {
        if let actions = dragPath?.cancel() { consume(actions) }
        dragPath = nil
    }
    func drag(_ request:MouseDrag,at now:Double) -> CursorReply {
        if request.phase == .begin {
            guard let start=path.dragStart(request,current:current,on:bounds,now:now),
                  let sequence=DragPath(request,at:start,on:bounds,now:now) else { return CursorReply(request.number,.outside) }
            path=CursorPath()
            dragPath=sequence
            consume(sequence.opening)
        } else {
            guard let actions=dragPath?.advance(request,at:now) else {
                cancelDrag()
                return CursorReply(request.number,.stale)
            }
            if actions.isEmpty { event("fixture hold") }
            consume(actions)
            if !dragging { dragPath=nil }
        }
        return CursorReply(request.number,.sent,visiblePoint)
    }
    init?(_ id: UInt32) {
        display = id
        current = CGPoint(x: id == 101 ? 960 : -960, y: 600)
    }
    var visiblePoint: ScreenPoint? {
        ScreenPoint(location: current, in: CGRect(x: display == 101 ? 0 : -1920, y: 0, width: 1920, height: 1200))
    }
    func trackpad(_ request: TrackpadCommand, at now: TimeInterval) -> CursorReply {
        let bounds = CGRect(x: display == 101 ? 0 : -1920, y: 0, width: 1920, height: 1200)
        return path.apply(request, current: current, on: bounds, now: now, doubleTime: 0.5) { p, count in
            current = p
            let kind = request.action.isMotion ? "move" : request.action == .secondary ? "right" : "left"
            event("fixture pad \(kind) display=\(display) x=\(Int(p.x)) y=\(Int(p.y))")
            if request.action == .primary && display == 101 && abs(p.x-960) < 8 && abs(p.y-600) < 8 {
                SkydiveKeys.fixtureClick()
            }
            return true
        }
    }
    private let testingFields = ProcessInfo.processInfo.environment["SKYPORT_FIXTURE_FIELD"] == "1"
    private var grant = KeyboardGrant<Int>()
    private var step = 0
    func expireFocus(at now: Double) { grant.expire(at:now) }
    func keyboardFocus(_ query: KeyboardQuery, at now: Double) -> KeyboardFocus {
        guard testingFields else { return .ordinary }
        switch step {
        case 0...4: return grant.inspect(query, secure:true, field:1, at:now)
        case 5:
            event("fixture local field observed")
            return grant.inspect(query, secure:true, field:nil, at:now)
        case 7: return grant.inspect(query, secure:true, field:2, at:now)
        default: return grant.inspect(query, secure:false, field:nil, at:now)
        }
    }

    private func testField(_ action: DesktopAction, live: Bool, at now: Double) -> InputReceipt.Status {
        let denied: () -> InputReceipt.Status = { event("fixture unexpected input"); return .unavailable }
        guard !live else { return denied() }
        switch (step, action) {
        case (0...3,.manual(let id,let stroke)):
            let expected: [ManualKey] = [.character("a"),.character("Б"),.character("#"),.backspace]
            guard grant.accepts(id,live:false,secure:true,field:1,at:now), expected[step] == stroke else { return denied() }
        case (4,.manual(let id,.character("x"))):
            guard !grant.accepts(id,live:false,secure:true,field:2,at:now) else { return denied() }
            step += 1
            event("fixture rejected changed responder")
            return .protected
        case (6,.text("k")):
            step += 1
            event("fixture late protection")
            return .protected
        case (7,.manual(let id,.character("7"))):
            guard grant.accepts(id,live:false,secure:true,field:2,at:now) else { return denied() }
        case (8,.text("z")): break
        default: return denied()
        }
        event("fixture field accepted " + String(step))
        step += 1
        return .sent
    }
    func desktopAction(_ action: DesktopAction, scrollTarget: ScreenPoint?, live: Bool, at now: Double) -> InputReceipt.Status {
        if testingFields { return testField(action,live:live,at:now) }
        if let scrollTarget {
            guard case .scroll = action, let target = scrollTarget.location(in: CGRect(x: display == 101 ? 0 : -1920, y: 0, width: 1920, height: 1200))
            else { return .stale }
            event("fixture targeted wheel display=\(display) x=\(Int(target.x)) y=\(Int(target.y))")
        }
        // Match only the fixed test vectors. Never print the data.
        let expected: [DesktopAction] = [.text("Привет 👩🏽‍🚀"), .text("猫"), .key(.backspace,[]),
            .chord("c",.command), .key(.tab,.shift), .key(.f12,[]), .key(.right,.option),
            .scroll(0,-56), .key(.escape,[]), .key(.left,.shift),
            .scroll(0,-11), .scroll(0,11), .key(.right,.control), .key(.left,.control)]
        if let i = expected.firstIndex(of:action) {
            event("fixture input match \(i) screen=\(display)")
            return .sent
        }
        event("fixture unexpected input")
        return .unavailable
    }
    func click(_ point: ScreenPoint, button: DirectButton) -> ClickResult.Status {
        guard let target = point.location(in: CGRect(x: display == 101 ? 0 : -1920, y: 0, width: 1920, height: 1200))
        else { return .stale }
        if testingFields {
            guard step == 5 && button == .primary && display == 101 else { event("fixture unexpected input"); return .stale }
            // Only a real click advances the test. A status query may be in
            // flight when the earlier responder disappears.
            step = 6
            event("fixture chose ordinary field")
            return .sent
        }
        current = target
        path = CursorPath()
        if button == .secondary {
            event("fixture secondary click display=\(display) x=\(Int(target.x)) y=\(Int(target.y))")
            return .sent
        }
        event("fixture primary click display=\(display) x=\(Int(target.x)) y=\(Int(target.y))")
        if display == 101 && abs(target.x - 960) < 8 && abs(target.y - 600) < 8 {
            SkydiveKeys.fixtureClick()
        }
        return .sent
    }
}
enum SkydiveKeys {
    static let unlocked = true
    static let bundleID = "test.skyport"
    static let chatGPT = Bundle.main.bundleURL
    static let hasChatGPT = true
    struct Stub {
        func activate() {}
    }
    static var runningSkydive: Stub? { sp_current().pid == 0 ? nil : Stub() }
    static var nextForced = false
    static var lastLaunch = 0.0
    static var tasks: [Process] = []
    private static let mode = OSAllocatedUnfairLock<VoiceReading?>(initialState: nil)
    static var paused: Bool {
        mode.withLock { if case .paused = $0 { return true }; return false }
    }
    static func fixtureClick() {
        mode.withLock { state in
            if case .paused(let p) = state, p.period == .weekly {
                event("fixture manual Continue")
                state = .mode(.typing)
            }
        }
    }
    static func enterPause() {
        mode.withLock { $0 = .paused(UsageLimit(.fiveHours, percentLeft: 48)) }
        event("fixture paused mid-call")
    }
    static func open() -> Bool {
        let job = Process()
        job.executableURL = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/Skydive")
        job.arguments = nextForced ? ["ignore"] : []
        nextForced.toggle()
        job.terminationHandler = { process in event("fixture exited signal \(process.terminationStatus)") }
        do { try job.run() } catch { return false }
        event("fixture launched")
        tasks.append(job)
        mode.withLock { reading in
            if tasks.count == 3 { reading = .paused(UsageLimit(.weekly, percentLeft: 49)) }
            else { reading = tasks.count == 2 ? nil : .mode(.voice) }
        }
        lastLaunch=sp_clock()
        return true
    }
    private static let shown = OSAllocatedUnfairLock(initialState: false)
    private static let restoreAt = OSAllocatedUnfairLock(initialState: 0.0)
    static var hasShown: Bool { shown.withLock { $0 } }
    static var noConsumer: Bool { restoreAt.withLock { sp_clock() < $0 } }
    static func dropConsumer() {
        restoreAt.withLock { $0 = sp_clock() + 2.4 }
        event("fixture lost input service")
    }
    static func probe(_ task: SPIdentity) -> PanelObservation {
        guard sp_matches(task) == 1 else { return .unreadable }
        if tasks.count == 2 && !hasShown { return .hidden }
        if tasks.count == 8 { return .unreadable }
        guard let reading = readVoice(task) else { return .unreadable }
        return .visible(reading)
    }
    static func showPanel(_ task: SPIdentity, valid: () -> Bool) -> Bool {
        guard sp_matches(task) == 1, tasks.count == 2, valid() else { return false }
        event("fixture show panel once")
        shown.withLock { $0 = true }
        mode.withLock { $0 = .mode(.voice) }
        return true
    }
    static func readVoice(_ task: SPIdentity) -> VoiceReading? {
        guard sp_matches(task) == 1 else { return nil }
        return mode.withLock { $0 }
    }
    static func surface(_ task: SPIdentity) -> VoiceSurface? {
        guard let observed = readVoice(task) else { return nil }
        return VoiceSurface(observed) { valid in
            guard sp_matches(task) == 1, valid() else { return false }
            return mode.withLock { reading in
                guard reading == observed else { return false }
                switch observed {
                case .paused(let limit):
                    if limit.period == .fiveHours {
                        // Simulate a successful AX return that leaves the notice on screen.
                        event("fixture Continue ignored")
                        return true
                    }
                    event("fixture Continue delivered")
                    reading = .mode(.typing)
                case .mode(.typing):
                    event("fixture pressed Start Voice")
                    reading = .mode(.voice)
                case .mode(.voice):
                    event("fixture pressed Stop Voice")
                    reading = .mode(.typing)
                }
                return true
            }
        }
    }
}

/// The only frames produced by this fixture are synthetic. It has no desktop capture API.
final class ScreenCapture: @unchecked Sendable {
    var onVideo: ((CVImageBuffer, CMTime)->Void)?
    var onAudio: (([Int16])->Void)?
    var onStopped: ((Error?) -> Void)?
    var onScreens: (([Monitor],UInt32)->Void)?
    var refining: (() -> Bool)?
    var timer: DispatchSourceTimer?
    var n = 0
    private let dense = ProcessInfo.processInfo.environment["SKYPORT_FIXTURE_DENSE"] == "1"
    private let tone = (0..<2400).map { Int16(900.0*sin(2*Double.pi*440*Double($0)/24000.0)) }
    func start(display requested:UInt32?,remote:Bool) async throws {
        let display = requested ?? 101
        onScreens?([Monitor(101,"Основной"),Monitor(102,"Дополнительный")],display)
        let q = DispatchQueue(label:"test.video")
        let timer = DispatchSource.makeTimerSource(queue:q)
        self.timer=timer
        let reading = ProcessInfo.processInfo.environment["SKYPORT_FIXTURE_READING"] == "1"
        let sample = reading ? ReadingSample.image(offset:display == 101 ? 0:7) : nil
        let moving = display == 101 && reading && ProcessInfo.processInfo.environment["SKYPORT_FIXTURE_MOTION"] == "1"
        let pages = moving ? (1...6).map { ReadingSample.image(offset:$0) } : []
        let cursors = moving ? (0..<6).map { ReadingSample.image(pointer:$0) } : []
        timer.schedule(deadline:.now()+0.12,repeating:moving ? 0.05 : 0.1)
        timer.setEventHandler { [weak self] in
            guard let self else { return }
            self.n+=1
            autoreleasepool {
                if reading && !moving && self.refining?() != true && (self.n-1)%7 != 0 { return }
                let rest = moving && (70..<240).contains(self.n) ? cursors[(self.n/3)%6] : sample
                let page = moving && (240..<390).contains(self.n) ? pages[(self.n/5)%6] : rest
                if let pb = page ?? self.draw(display:display,remote:remote) {
                    self.onVideo?(pb, CMClockGetTime(CMClockGetHostTimeClock()))
                    self.onAudio?(self.dense ? self.tone : Array(repeating:0,count:2400))
                }
            }
        }
        timer.resume()
    }
    func stop() async { timer?.cancel(); timer=nil }
    private func draw(display:UInt32,remote:Bool) -> CVPixelBuffer? {
        let width=1280,height=800
        var buffer:CVPixelBuffer?
        let attrs:[CFString:Any]=[kCVPixelBufferIOSurfacePropertiesKey:[:]]
        guard CVPixelBufferCreate(nil,width,height,kCVPixelFormatType_32BGRA,attrs as CFDictionary,&buffer)==0,
              let buffer else { return nil }
        CVPixelBufferLockBaseAddress(buffer,[])
        defer { CVPixelBufferUnlockBaseAddress(buffer,[]) }
        let space=CGColorSpaceCreateDeviceRGB()
        let info=CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
        guard let ctx=CGContext(data:CVPixelBufferGetBaseAddress(buffer),width:width,height:height,bitsPerComponent:8,
                                bytesPerRow:CVPixelBufferGetBytesPerRow(buffer),space:space,bitmapInfo:info) else { return nil }
        let colors=[CGColor(red:0.055,green:0.10,blue:0.21,alpha:1),
                    CGColor(red:0.025,green:display == 101 ? 0.41:0.23,blue:0.55,alpha:1)]
        ctx.drawLinearGradient(CGGradient(colorsSpace:space,colors:colors as CFArray,locations:nil)!,
            start:CGPoint(x:0,y:800),end:CGPoint(x:1280,y:0),options:[])
        ctx.setStrokeColor(red:0.3,green:0.98,blue:0.86,alpha:1)
        ctx.setLineWidth(4)
        for i in 0...3 {
            let r = CGFloat(69+i*32)
            ctx.strokeEllipse(in:CGRect(x:1010-r,y:390-r,width:r*2,height:r*2))
        }
        ctx.setFillColor(red:0.32,green:0.98,blue:0.81,alpha:1)
        ctx.fillEllipse(in:CGRect(x:990+CGFloat(101*cos(Double(n)/7)),y:370+CGFloat(101*sin(Double(n)/7)),width:40,height:40))
        func line(_ value:String,_ size:CGFloat,_ y:CGFloat) {
            let attrs:[NSAttributedString.Key:Any]=[.font:CTFontCreateWithName("HelveticaNeue-Medium" as CFString,size,nil),
                                                   .foregroundColor:CGColor(gray:1,alpha:1)]
            let label=CTLineCreateWithAttributedString(NSAttributedString(string:value,attributes:attrs))
            ctx.textPosition=CGPoint(x:105,y:y)
            CTLineDraw(label,ctx)
        }
        if dense && remote {
            for i in 0..<34 {
                let k = (n/3+i)%97
                line("SkyPort · Документ \(k)    Строка \(i+1)    Загрузка \(k)%   09:58     тестовый текст и значения    abcdefgh   123456789",17,CGFloat(770-i*22))
            }
            return buffer
        }
        line("SkyPort   /   Диагностика",32,635)
        line("Тест видео",78,410)
        line((remote ? "Интернет" : "Локальная сеть") + "   ·   Экран \(display-100)",40,317)
        line("H.264   /   Кадр \(n)",32,128)
        return buffer
    }
}
