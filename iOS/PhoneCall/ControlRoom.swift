import CallCore
import SwiftUI
import UIKit

extension UsageLimit {
    private var validPercent: Int? { percentLeft.flatMap { (0...100).contains($0) ? $0 : nil } }
    var summary: String {
        guard let value = validPercent else { return "Подтвердите дальнейший расход лимита." }
        switch period {
        case .weekly: return "Осталось \(value)% недельного лимита."
        case .fiveHours: return "Осталось \(value)% лимита на 5 часов."
        case .unspecified: return "Осталось \(value)% лимита."
        }
    }
    var shortLabel: String {
        guard let value = validPercent else { return "Лимит" }
        switch period {
        case .weekly: return "\(value)% на неделю"
        case .fiveHours: return "\(value)% на 5 ч"
        case .unspecified: return "Осталось \(value)%"
        }
    }
}

struct ControlRoom: View {
    @Environment(\.accessibilityReduceTransparency) private var opaqueControls
    @Environment(\.colorSchemeContrast) private var contrast
    @State private var resumeChoice: UsagePrompt?
    @State private var dock = FloatingDock()
    @State private var dockSize = CGSize.zero
    @State private var dockFrame = CGRect.zero
    @GestureState private var touchingDock = false
    private var dockAtTop: Bool { dock.atTop }
    @State private var tucked = false
    @State private var showingTools = false
    @State private var showVoiceHelp = false
    @ObservedObject var model: CallModel
    private var running: Bool { model.phase == .live }
    private var preview: Bool { model.phase == .preview }
    private var stopping: Bool { model.phase == .stopping }

    private var dockPinch: DockPinchGesture {
        let enabled = preview && model.fullScreen && model.visible && model.deck == nil &&
            !showingTools && model.screenMode == .direct
        return DockPinchGesture(picture:model.picture,frame:dockFrame,enabled:enabled)
    }

    var body: some View {
        GeometryReader { bounds in
            let space = DisplaySpace(bounds)
            let layout = RoomLayout(space: space, full: model.fullScreen, aspect: model.imageAspect,
                                    softwareKeys: model.deck == nil ? nil : model.softwareKeys)
            ZStack(alignment: .topLeading) {
                // Keep a single mounted Metal surface and decoder through every geometry transition.
                screen(layout.style).inRegion(layout.video)
                if let rect = layout.header { header.inRegion(rect) }
                if let id = model.deck {
                    if let region = layout.keyboardPad, model.screenMode == .trackpad {
                        touchSurface.inRegion(region)
                    }
                    KeyboardShelf(software: $model.softwareKeys, size: layout.controls.size,
                                  active: model.canUseKeyboard, live: running,
                                  send: { model.typeOnMac($0, deckID: id) },
                                  notice: model.inputNotice, zoom: model.picture.quickZoom,
                                  rightClick: model.screenMode == .trackpad ? {
                                      if model.deck == id { _ = model.picture.captureTrackpad()?(.secondary) }
                                  } : nil,
                                  switchMode: model.desktop?.trackpad == true ? {
                                      guard model.deck == id else { return }
                                      model.selectMode(model.screenMode == .trackpad ? .direct : .trackpad)
                                  } : nil,
                                  close: model.closeDeck, stop: model.stop,
                                  panelArea: layout.keyboardRegion, interruptGesture: model.picture.cancelInput,
                                  clearance:layout.clearance, entry:model.keyboardEntry,
                                  recheck: { if model.deck == id { model.checkField() } },
                                  justConfirmed: {
                                      guard model.deck == id, case .manual(let token) = model.keyboardEntry else { return nil }
                                      return token
                                  })
                        .id(id)
                } else {
                    controls(layout).inRegion(layout.controls).accessibilityHidden(showingTools)
                }
                if showingTools && model.deck == nil {
                    DeskMenu(title: "Рабочий стол", id: "session.menu", area: space.division?.second ?? space.safe,
                             leading: false, fromTop: layout.style != .full || dockAtTop,
                             dismiss: { showingTools = false }) {
                        sessionOptions
                    }
                }
            }
            .frame(width: bounds.size.width, height: bounds.size.height, alignment: .topLeading)
            .gesture(dockPinch)
            .onChange(of: layout) { _, _ in model.viewportChanged() }
            .onReceive(model.picture.cursorPositions) { point in avoidCursor(point, layout) }
            .onChange(of: dockSize) { _, _ in
                if let p = model.picture.cursorInViewport { avoidCursor(p, layout) }
            }
            .onChange(of: touchingDock) { _, down in
                if !down, let p = model.picture.cursorInViewport { avoidCursor(p, layout) }
            }
            .onChange(of: showingTools) { _, opened in
                if !opened, let p = model.picture.cursorInViewport { avoidCursor(p, layout) }
            }
        }
        .background(Color.black.ignoresSafeArea())
        .onChange(of: model.visible) { _, visible in if !visible { showingTools = false } }
        .onChange(of: model.phase) { _, _ in showingTools = false }
        .onChange(of: model.deck) { _, _ in showingTools = false }
        .statusBarHidden(model.fullScreen)
        .persistentSystemOverlays(model.fullScreen ? .hidden : .visible)
        .onChange(of: model.fullScreen) { _, _ in tucked = false; dock = FloatingDock() }
        .onChange(of: model.usagePrompt) { _, now in
            if now != resumeChoice { resumeChoice = nil }
        }
        .alert("Skydive недоступен", isPresented: $showVoiceHelp) {
            Button("Закрыть",role:.cancel) {}
        } message: {
            Text((model.desktop?.unavailable ?? "") + " Можно продолжать работу с мышью и клавиатурой.")
        }
        .alert("Продолжить работу Skydive?", isPresented: Binding(
            get: { resumeChoice != nil }, set: { if !$0 { resumeChoice = nil } }
        ), presenting: resumeChoice) { choice in
            Button("Подтвердить") { model.confirmResume(choice) }
            Button("Остановить Skydive", role: .destructive) { model.stop() }
            Button("Отмена", role: .cancel) {}
        } message: { choice in
            Text(choice.limit.summary + " Расход возобновится. Дождитесь надписи «Голос» и включите микрофон вручную.")
        }
    }
    private var header: some View {
        HStack(spacing: 7) {
            title
            Spacer(minLength: 0)
            shortcuts
        }
        .foregroundStyle(.white)
    }
    private var shortcuts: some View {
        HStack(spacing: 5) { zoom; keyboard; expand; tools }
    }
    @ViewBuilder private var keyboard: some View {
        if model.hasKeyboard && (preview || running) {
            Button { model.openDeck() } label: { CircleIcon(symbol: "keyboard") }
                .buttonStyle(.plain)
                .foregroundStyle(Paint.mint)
                .disabled(!model.canUseKeyboard)
                .accessibilityLabel("Клавиатура Mac").accessibilityIdentifier("session.keyboard")
        }
    }
    private var expand: some View {
        Button { model.toggleFullScreen() } label: {
            CircleIcon(symbol: model.fullScreen ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right")
        }
        .buttonStyle(.plain)
        .accessibilityLabel(model.fullScreen ? "Выйти из полноэкранного режима" : "На весь экран")
        .accessibilityIdentifier("session.fullscreen")
    }
    private var title: some View {
        HStack(spacing: 7) {
            Circle().fill(model.visible ? Paint.mint : .orange).frame(width:8,height:8)
            VStack(alignment:.leading,spacing:3) {
                Text(model.pairedName ?? "Мой Mac").font(.headline).lineLimit(1)
                HStack(spacing:5) {
                    Image(systemName:"lock.fill").font(.caption2)
                    Text(model.route)
                    if running {
                        if model.voiceState.needsRecovery { Text("· Проверка").foregroundStyle(.orange) }
                        else if model.usagePrompt != nil { Text("· Пауза").foregroundStyle(.orange) }
                        else if model.update?.voiceMode == .typing { Text("· Текст").foregroundStyle(.orange) }
                        else if model.voiceState == .ready { Text("· Голос").foregroundStyle(Paint.mint) }
                        else if model.update?.input == .virtual { Text("· SkyPort Mic") }
                        returnSound
                    }
                }.font(.caption.weight(.medium)).foregroundStyle(Paint.quiet).lineLimit(1).minimumScaleFactor(0.75)
            }
        }.foregroundStyle(.white)
    }
    private var returnSound: some View {
        Image(systemName: model.audioMuted ? "speaker.slash.fill" : model.soundFromMac ? "speaker.wave.2.fill" : "speaker.fill")
            .foregroundStyle(model.audioMuted ? Color.orange : model.soundFromMac ? Paint.mint : Paint.quiet)
            .frame(width: 19)
            .accessibilityLabel(model.audioMuted ? "Звук выключен" : model.soundFromMac ? "С Mac поступает звук" : "С Mac пока тихо")
    }
    private func screen(_ style: RoomLayout.Style) -> some View {
        let immersive = style == .full
        let radius: CGFloat = immersive ? 0 : (style == .rail ? 10 : 16)
        return ZStack {
            Color.black
            PhoneScreen(picture:model.picture).allowsHitTesting(model.visible && !stopping)
            if running && model.deck != nil && model.clickNotice == nil {
                VStack {
                    HStack { Image(systemName: "mic.slash.fill"); countdown }
                        .font(.caption).padding(7).background(.black.opacity(0.8), in: Capsule())
                    Spacer(minLength: 0)
                }.padding(4).allowsHitTesting(false)
            }
            if let text = model.clickNotice {
                VStack {
                    Text(text).font(.footnote.weight(.medium)).foregroundStyle(.white)
                        .multilineTextAlignment(.center).padding(.horizontal,14).padding(.vertical,9)
                        .background(.black.opacity(0.85),in: Capsule())
                    Spacer()
                }.padding(10).allowsHitTesting(false)
            }
            if !model.visible || stopping {
                Paint.navy.opacity(0.94)
                VStack(spacing:13) {
                    ProgressView().tint(Paint.mint)
                    Text(stopping ? model.status : model.pendingScreen != nil ? "Меняю дисплей…" :
                         model.recoveringPreview ? "Восстанавливаю изображение…\nУправление на паузе." : "Жду изображение с Mac…")
                        .font(.subheadline.weight(.medium)).multilineTextAlignment(.center)
                }
            }
        }
        .frame(maxWidth:.infinity,maxHeight:.infinity)
        .clipShape(RoundedRectangle(cornerRadius:radius,style:.continuous))
        .overlay(RoundedRectangle(cornerRadius:radius,style:.continuous)
            .stroke(immersive ? Color.clear : model.transmitting ? Paint.mint : .white.opacity(0.18),lineWidth:model.transmitting ? 2 : 1).allowsHitTesting(false))
    }
    private var zoom: some View {
        Button { model.picture.quickZoom() } label: {
            Text(String(format:"%.1f×",model.magnification).replacingOccurrences(of:".0",with:""))
                .font(.subheadline.weight(.semibold)).monospacedDigit().foregroundStyle(.white)
                .frame(width:48,height:44).lineLimit(1).minimumScaleFactor(0.65).background(.white.opacity(0.09),in:Capsule())
        }.accessibilityIdentifier("session.zoom").accessibilityLabel(model.magnification > 1.05 ? "Вписать экран" : "Увеличить экран").accessibilityValue("\(model.magnification) крат")
    }
    private var tools: some View {
        Button {
            model.mute()
            model.picture.cancelInput()
            showingTools = true
        } label: { CircleIcon(symbol:"ellipsis") }
            .buttonStyle(.plain)
            .accessibilityLabel("Дисплей, клавиатура, мышь и голос")
            .accessibilityIdentifier("session.tools")
    }
    private func option(_ title: String, _ symbol: String, selected: Bool = false,
                        destructive: Bool = false, perform: @escaping () -> Void) -> some View {
        DeskRow(title, symbol, selected: selected, destructive: destructive) {
            showingTools = false
            perform()
        }
    }
    @ViewBuilder private var sessionOptions: some View {
        if model.hasKeyboard {
            option("Клавиатура Mac", "keyboard") { model.openDeck() }
                .disabled(!model.canUseKeyboard)
                .accessibilityIdentifier("session.menu.type")
            option("Только клавиши Mac", "rectangle.grid.1x2") { model.openDeck(software: false) }
                .disabled(!model.canUseKeyboard)
        } else if model.desktop?.trackpad == true && model.desktop?.keyboard != true {
            DeskSection("Для ввода текста обновите SkyPort на Mac.")
        }
        option("Вписать экран", "rectangle.dashed") { model.picture.fit() }
        if model.fullScreen {
            option("Свернуть панель", "chevron.compact.down") { tucked = true }
                .accessibilityIdentifier("session.menu.collapse")
            if preview {
                option(model.desktop?.open == true ? "Подключить Skydive" : "Запустить Skydive",
                       "play.fill") { model.requestStart() }.disabled(!model.canStart)
                option("Закрыть просмотр", "xmark", destructive: true) { model.stop() }
            }
        }
        if model.desktop?.tapToClick == true {
            Divider()
            DeskSection("Управление")
            ForEach(ScreenMode.allCases, id: \.self) { mode in
                if mode != .trackpad || model.desktop?.trackpad == true {
                    option(mode.title, mode.symbol, selected: mode == model.screenMode) {
                        model.selectMode(mode)
                    }.accessibilityIdentifier("session.mode." + mode.rawValue)
                }
            }
        }
        if let prompt = model.usagePrompt {
            option("Продолжить с голосом", "mic.fill") { resumeChoice = prompt }
                .disabled(!model.canControlVoice)
        }
        if let desktop = model.desktop {
            Divider()
            DeskSection("Дисплей Mac")
            ForEach(desktop.screens) { monitor in
                option(monitor.name, "display", selected: desktop.selected == monitor.id) {
                    model.select(monitor.id)
                }.disabled(!running && !preview || model.preparingAudio || model.pendingScreen != nil)
            }
            if model.hasKeyboard {
                DeskSection("Смахивание тремя пальцами")
                ForEach(SwipeTarget.allCases, id: \.self) { target in
                    option(target.title, target.symbol, selected: target == model.swipeTarget) {
                        model.swipeTarget = target
                    }
                    .accessibilityIdentifier("session.target." + target.rawValue)
                }
                Text(model.swipeTarget.hint(displays: desktop.screens.count))
                    .font(.footnote).foregroundStyle(Paint.quiet).fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 10).padding(.bottom, 6)
            }
        }
        if running {
            Divider()
            DeskSection("Звук")
            option(model.audioMuted ? "Включить динамик" : "Выключить динамик",
                   model.audioMuted ? "speaker.wave.2.fill" : "speaker.slash.fill") { model.togglePlayback() }
            if model.usagePrompt == nil {
                option(model.update?.voiceMode == .voice ? "Перейти к тексту" : "Включить голос",
                       "waveform") { model.switchVoice() }.disabled(!model.canToggleVoice)
            }
            // Dynamic health details are last so changes in text height cannot
            // shift any command the user is reaching for.
            VStack(alignment: .leading, spacing: 5) {
                Text(model.micStatus)
                if let issue = model.voiceProblem { Text(issue) }
                if model.update?.input == .virtual { Text("Skydive использует SkyPort Mic") }
                else if model.update?.systemMic == true { Text("macOS использует SkyPort Mic") }
                Text(model.soundFromMac ? "С Mac поступает звук" : "С Mac пока тихо")
            }.font(.footnote).foregroundStyle(Paint.quiet).padding(10)
        }
    }
    @ViewBuilder private func controls(_ layout: RoomLayout) -> some View {
        let size = layout.controls.size
        switch layout.style {
        case .full:
            floating(size, clearance:layout.clearance)
        case .rail:
            rail(size).dynamicTypeSize(...DynamicTypeSize.large)
        case .band:
            dashboard(size).dynamicTypeSize(...DynamicTypeSize.xLarge)
        case .panel, .stack:
            let panel = layout.style == .panel
            VStack(spacing: 8) {
                if panel {
                    if size.width >= 345 { header } else { shortcuts }
                }
                stack(height: size.height - (panel ? 54 : 0), width: size.width, panel: panel)
            }.frame(maxWidth: 610).dynamicTypeSize(...DynamicTypeSize.xLarge)
        }
    }

    private var briefHint: String {
        switch model.screenMode {
        case .trackpad: return "Удержите и ведите для выделения или переноса."
        case .direct: return "Удержите и ведите для переноса. Отпустите на месте для меню."
        case .viewOnly: return "Клики выключены. Разведите пальцы, чтобы увеличить изображение."
        }
    }
    private var modeInfo: some View {
        HStack(spacing: 8) {
            Label(model.screenMode.title, systemImage: model.screenMode.symbol)
                .foregroundStyle(Paint.mint).font(.subheadline.bold())
            Spacer(minLength: 0)
        }.lineLimit(1).minimumScaleFactor(0.76)
    }
    private var liveInfo: some View {
        HStack(spacing: 6) {
            Label(model.micStatus, systemImage: model.transmitting ? "mic.fill" : "mic.slash.fill")
                .font(.subheadline.bold()).foregroundStyle(model.transmitting ? Paint.mint : .white)
            Spacer(minLength: 0)
            Label(remaining, systemImage: "timer").monospacedDigit().font(.subheadline.bold())
                .foregroundStyle(model.seconds < 60 ? Color.orange : .white)
                .accessibilityLabel("До остановки " + remaining)
        }.lineLimit(1).minimumScaleFactor(0.74)
    }
    private var stateCaption: String {
        if stopping || !running && !preview { return model.status }
        if preview { return model.desktop?.unavailable ?? model.screenMode.title }
        if model.voiceState.needsRecovery { return model.recoveryTitle }
        if let prompt = model.usagePrompt { return "Пауза · " + prompt.limit.shortLabel }
        return model.voiceNotice ?? model.micStatus
    }
    private var warning: Bool {
        (preview && model.desktop?.unavailable != nil) || (running && (model.voiceNotice != nil
            || model.usagePrompt != nil || model.voiceState.needsRecovery))
    }
    private var message: some View {
        Text(stateCaption)
            .foregroundStyle(warning ? Color.orange : model.transmitting ? Paint.mint : Paint.quiet)
            .font(.footnote.weight(.medium)).fixedSize(horizontal: false, vertical: true)
    }

    private func deskTool(_ software: Bool, short: Bool = false) -> some View {
        Button { model.openDeck(software: software) } label: {
            Label(software ? "Клавиатура" : "Клавиши Mac", systemImage: software ? "keyboard" : "rectangle.grid.1x2")
                .font(short ? .footnote.weight(.semibold) : .subheadline.bold()).lineLimit(1)
                .minimumScaleFactor(0.73)
                .foregroundStyle(software ? Paint.ink : Paint.mint)
                .frame(maxWidth: .infinity, minHeight: short ? 46 : 52)
                .background(software ? Paint.mint : Paint.glass, in: RoundedRectangle(cornerRadius: 16))
        }
        .buttonStyle(.plain)
        .disabled(!model.canUseKeyboard)
        .accessibilityIdentifier(software ? "desktop.type" : "desktop.keys")
    }

    @ViewBuilder private func desktopLaunch(short: Bool) -> some View {
        if model.desktop?.unavailable != nil {
            Button { showVoiceHelp = true } label: {
                Label(short ? "Skydive" : "Skydive недоступен", systemImage: "info.circle")
                    .font(.subheadline.weight(.semibold)).foregroundStyle(Paint.quiet).lineLimit(1).minimumScaleFactor(0.72)
                    .frame(maxWidth: .infinity, minHeight: 46)
                    .background(.white.opacity(0.1), in: RoundedRectangle(cornerRadius: 16))
            }.buttonStyle(.plain).accessibilityLabel("Почему Skydive недоступен")
        } else { voiceLaunch(short: short) }
    }
    private func voiceLaunch(short: Bool) -> some View {
        Button { model.requestStart() } label: {
            Label(model.preparingAudio ? "Звук…" : short ? "Skydive" :
                model.desktop?.open == true ? "Подключить Skydive" : "Запустить Skydive", systemImage: "play.fill")
                .font(.subheadline.weight(.semibold)).foregroundStyle(.white).lineLimit(1).minimumScaleFactor(0.72)
                .frame(maxWidth: .infinity, minHeight: 46)
                .background(.white.opacity(0.12), in: RoundedRectangle(cornerRadius: 16))
        }
        .buttonStyle(.plain).disabled(!model.canStart).opacity(model.canStart ? 1 : 0.45)
        .accessibilityIdentifier("session.start")
        .accessibilityHint("Запросит микрофон и запустит голосовой сеанс Skydive")
    }

    /// The stop action always stays outside the scrolling instructions.
    private func stack(height: CGFloat, width: CGFloat, panel: Bool) -> some View {
        let pad = panel && height >= 285 && model.screenMode == .trackpad && model.visible && model.pendingScreen == nil
        let short = height < 184
        let tiny = height < 157
        let workspace = preview && model.hasKeyboard && height >= 119
        return VStack(spacing: short ? 6 : 10) {
            if workspace {
                if height >= 153 { modeInfo }
                if pad { touchSurface }
                else if height >= 197 {
                    ScrollView {
                        Text(height >= 230 && width >= 340 ? model.screenMode.hint : briefHint)
                            .font(.footnote).foregroundStyle(Paint.quiet).fixedSize(horizontal:false, vertical:true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }.scrollBounceBehavior(.basedOnSize)
                } else { Spacer(minLength: 0) }
                HStack(spacing: 8) { deskTool(true,short:short); deskTool(false,short:short) }
            } else if preview {
                if let blocker = model.desktop?.unavailable {
                    ScrollView { Label(blocker, systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true) }
                } else {
                    if pad {
                        modeInfo
                        touchSurface
                    } else {
                        ScrollView {
                            VStack(alignment: .leading, spacing: 7) {
                                modeInfo
                                Text(height >= 230 && width >= 343 ? model.screenMode.hint : briefHint)
                                    .font(height > 220 ? .subheadline : .footnote)
                                    .foregroundStyle(Paint.quiet).fixedSize(horizontal: false, vertical: true)
                            }.padding(.horizontal, 2)
                        }.scrollBounceBehavior(.basedOnSize)
                    }
                    if !tiny { launch(short) }
                }
            } else if running && (model.voiceState.needsRecovery || model.usagePrompt != nil) {
                guardPanel(compact: height < 216 || width < 318)
                    .frame(maxHeight: pad ? 166 : nil)
                if pad && height > 331 { touchSurface }
            } else if running {
                liveInfo
                if pad {
                    if let notice = model.voiceNotice {
                        Text(notice).font(.footnote.weight(.semibold)).foregroundStyle(.orange).lineLimit(2)
                    }
                    touchSurface
                } else if height > 166 {
                    ScrollView {
                        if let notice = model.voiceNotice {
                            Label(notice, systemImage: "exclamationmark.triangle.fill")
                                .font(.footnote.weight(.medium)).foregroundStyle(.orange)
                                .fixedSize(horizontal: false, vertical: true)
                        } else {
                            Text("Skydive может расходовать лимит даже в тишине.")
                                .font(.footnote).foregroundStyle(Paint.quiet)
                        }
                    }.scrollBounceBehavior(.basedOnSize)
                }
                if model.update?.voiceMode == .typing { enableVoice(short) }
                else if model.changingVoice || model.update == nil { progress }
                else { HStack(spacing: 10) { pushToTalk(short); handsfree(short) } }
            } else if !stopping { progress }
            if workspace {
                HStack(spacing: 8) {
                    desktopLaunch(short: width < 303)
                    stop(true).frame(width: min(132,width*0.37))
                }
            } else if tiny && preview && model.desktop?.unavailable == nil {
                HStack(spacing: 8) { launch(true); stop(true) }
            } else {
                stop(short)
            }
        }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
    }

    private var touchSurface: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 22).fill(
                LinearGradient(colors: [Paint.glass, Paint.navy.opacity(0.9)], startPoint: .top, endPoint: .bottom))
            RoundedRectangle(cornerRadius: 22).strokeBorder(Paint.quiet.opacity(0.32))
            VStack(spacing: 8) {
                Image(systemName: "cursorarrow.motionlines").font(.title2).foregroundStyle(Paint.mint)
                Text("Ведите пальцем здесь").font(.subheadline.bold()).foregroundStyle(.white)
                ViewThatFits(in: .vertical) {
                    VStack(spacing: 4) {
                        Text("Для переноса удержите палец и ведите")
                        Text("Два пальца — прокрутка · Три — смена экрана")
                    }.fixedSize(horizontal: false, vertical: true)
                    Text("Удержите и ведите для переноса")
                        .lineLimit(2).minimumScaleFactor(0.8)
                }
                .font(.caption).foregroundStyle(Paint.quiet).multilineTextAlignment(.center)
            }.padding(.horizontal, 10).allowsHitTesting(false).accessibilityHidden(true)
            FoldPad(picture: model.picture)
        }
        .frame(maxWidth: .infinity, minHeight: 88, maxHeight: .infinity)
        .clipShape(RoundedRectangle(cornerRadius: 22))
    }
    private var progress: some View {
        HStack(spacing: 8) {
            ProgressView().tint(Paint.mint)
            Text(running ? "Проверяю режим…" : model.status).font(.subheadline.weight(.medium)).lineLimit(2)
        }.frame(maxWidth: .infinity, minHeight: 44)
    }

    private func guardPanel(compact: Bool) -> some View {
        VStack(spacing: compact ? 5 : 8) {
            HStack(spacing: 6) {
                Image(systemName: model.usagePrompt == nil ? "mic.slash.fill" : "pause.circle.fill")
                Text(model.voiceState.needsRecovery ? model.recoveryTitle : "Skydive на паузе")
                    .font(.subheadline.bold()).lineLimit(2).minimumScaleFactor(0.82)
                Spacer(minLength: 0)
                countdown
            }.foregroundStyle(.orange)
            if !compact || (!model.canShowPanel && model.screenMode != .viewOnly) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 4) {
                        if let prompt = model.usagePrompt {
                            Text(prompt.limit.summary).font(.subheadline.weight(.semibold))
                        }
                        if let note = model.voiceProblem { Text(note).foregroundStyle(.orange) }
                        else if !model.changingVoice {
                            Text(compactHint).foregroundStyle(model.usagePrompt == nil ? Paint.quiet : Paint.mint)
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading).font(.footnote.weight(.medium))
                        .fixedSize(horizontal: false, vertical: true)
                }.scrollBounceBehavior(.basedOnSize)
            }
            if model.canShowPanel {
                Button { model.showPanel() } label: {
                    Label("Показать Skydive", systemImage: "macwindow").font(.subheadline.bold())
                        .frame(maxWidth: .infinity, minHeight: 46)
                }.buttonStyle(BrightButton()).accessibilityIdentifier("voice.reveal")
            } else if model.changingVoice {
                HStack { ProgressView().tint(Paint.mint); Text(model.voiceProgress).font(.footnote) }
            } else if let prompt = model.usagePrompt, model.screenMode == .viewOnly {
                Button { resumeChoice = prompt } label: {
                    Text("Продолжить с голосом").font(.subheadline.bold()).frame(maxWidth: .infinity, minHeight: 46)
                }.buttonStyle(BrightButton()).disabled(!model.canControlVoice)
            } else if compact && model.voiceState.needsRecovery && model.screenMode == .viewOnly {
                message
            }
        }
        .padding(compact ? 6 : 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Paint.glass, in: RoundedRectangle(cornerRadius: 19))
    }

    private func rail(_ size: CGSize) -> some View {
        VStack(spacing: 6) {
            HStack(spacing: 4) {
                if model.hasKeyboard { keyboard } else { zoom }
                expand
                tools
            }
            if running {
                HStack(spacing: 5) { countdown; returnSound.font(.caption) }
            }
            ScrollView {
                VStack(spacing: 7) {
                    if running, model.voiceState.needsRecovery {
                        recoveryRail
                    } else if let prompt = model.usagePrompt {
                        pauseRail(prompt)
                    } else {
                        if preview && (model.hasKeyboard || model.desktop?.unavailable == nil) {
                            Label(model.screenMode.title, systemImage: model.screenMode.symbol)
                                .font(.footnote.bold()).foregroundStyle(Paint.mint)
                            if model.hasKeyboard { deskTool(false, short: true) }
                            if size.height > 328 {
                                Text("Режим можно изменить в меню •••").foregroundStyle(Paint.quiet).font(.caption)
                            }
                        } else { message }
                    }
                }
                .frame(maxWidth: .infinity)
                .multilineTextAlignment(.center)
                .padding(.vertical, 4)
            }.scrollBounceBehavior(.basedOnSize)
            if preview {
                if model.hasKeyboard { desktopLaunch(short:true) }
                else if model.desktop?.unavailable == nil { launch(true) }
            } else if running && !model.voiceState.needsRecovery && model.usagePrompt == nil {
                if model.update?.voiceMode == .typing { enableVoice(true) }
                else if model.changingVoice || model.update == nil { ProgressView().tint(Paint.mint) }
                else if size.height < 330 {
                    HStack { holdIcon; micIcon }
                } else { pushToTalk(true); handsfree(true) }
            }
            stop(true)
        }
    }

    private func dashboard(_ size: CGSize) -> some View {
        let spacious = size.width > 680
        return VStack(spacing: 8) {
            HStack(spacing: 12) {
                title
                Spacer(minLength: 0)
                if running { countdown }
                shortcuts
            }
            HStack(spacing: 10) {
                if preview && model.hasKeyboard {
                    deskTool(true, short:true)
                    deskTool(false, short:true)
                    desktopLaunch(short: !spacious)
                } else if preview {
                    VStack(alignment: .leading, spacing: 3) {
                        if model.desktop?.unavailable == nil {
                            Label(model.screenMode.title, systemImage: model.screenMode.symbol)
                                .foregroundStyle(Paint.mint).font(.subheadline.bold())
                            Text(spacious ? briefHint : "Режимы в меню •••")
                                .font(.caption).foregroundStyle(Paint.quiet).lineLimit(2)
                        } else { message }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                    if model.desktop?.unavailable == nil { launch(true).frame(width: spacious ? 182 : 125) }
                } else if running && (model.voiceState.needsRecovery || model.usagePrompt != nil) {
                    HStack(spacing: 10) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(stateCaption).foregroundStyle(.orange).font(.subheadline.bold())
                            Text(compactHint).foregroundStyle(Paint.quiet).font(.caption).lineLimit(2)
                        }.frame(maxWidth: .infinity, alignment: .leading)
                        restoreAction
                    }
                } else if running {
                    message.frame(maxWidth: .infinity, alignment: .leading)
                    if model.update?.voiceMode == .typing { enableVoice(true).frame(width: 126) }
                    else if model.changingVoice || model.update == nil { ProgressView().tint(Paint.mint) }
                    else {
                        pushToTalk(true).frame(width: spacious ? 172 : 116)
                        handsfree(true)
                    }
                } else if !stopping { progress }
                else { Spacer() }
                stop(true).frame(width: spacious ? 140 : 113)
            }
        }.frame(maxWidth: 1090).foregroundStyle(.white)
    }
    private var compactHint: String {
        if model.voiceState.needsRecovery { return model.recoveryHint }
        switch model.screenMode {
        case .trackpad: return "Наведите курсор на Continue и коснитесь экрана."
        case .direct: return "Коснитесь Continue на экране Mac."
        case .viewOnly: return "Подтвердите расход, чтобы продолжить."
        }
    }
    @ViewBuilder private var restoreAction: some View {
        if model.canShowPanel {
            Button { model.showPanel() } label: {
                Label("Открыть", systemImage: "macwindow").font(.footnote.bold()).frame(width: 116, height: 46)
            }.buttonStyle(BrightButton()).accessibilityIdentifier("voice.reveal")
        } else if let prompt = model.usagePrompt, model.screenMode == .viewOnly {
            Button { resumeChoice = prompt } label: {
                Text("Продолжить").font(.footnote.bold()).frame(width: 116, height: 46)
            }.buttonStyle(BrightButton()).disabled(!model.canControlVoice)
        }
    }
    private var countdown: some View {
        Label(model.recoverySeconds.map { "\($0) с" } ?? remaining, systemImage: "timer")
            .font(.footnote.weight(.bold)).monospacedDigit()
            .foregroundStyle(model.seconds < 60 || model.recoverySeconds != nil ? Color.orange : Color.white)
            .accessibilityLabel("До остановки " + (model.recoverySeconds.map { "\($0) с" } ?? remaining))
    }

    private func avoidCursor(_ point: CGPoint, _ layout: RoomLayout) {
        guard model.fullScreen, layout.video.intersects(layout.controls), model.deck == nil, model.visible,
              !showingTools, !touchingDock, !stopping, !showVoiceHelp, resumeChoice == nil,
              !(model.talking && !model.continuous) else { return }
        let cursor = CGPoint(x: layout.video.minX + point.x, y: layout.video.minY + point.y)
        // Full-screen video may span the hinge. Do not react to a pointer
        // working on the other half of a partially open phone.
        if layout.divided && !layout.controls.insetBy(dx:-48, dy:-48).contains(cursor) { return }
        var next = dock
        next.avoid(cursor, area: layout.controls, panel: dockSize)
        // Do not touch the input generation or replace the video surface.
        if next != dock { dock = next }
    }

    /// No gestures on the remote surface reveal or dismiss local controls.
    /// The pill can move out of the way of the menu bar and Dock.
    private func floating(_ size: CGSize, clearance: PanelClearance) -> some View {
        let compact = size.width < 345
        let single = tucked && preview
        let muted = single && !touchingDock && !opaqueControls && contrast == .standard
        return VStack(alignment: .trailing, spacing: 6) {
            if running && warning && !tucked {
                HStack(spacing: 8) {
                    Image(systemName: model.usagePrompt == nil ? "exclamationmark.triangle.fill" : "pause.circle.fill")
                    Text(stateCaption).font(.footnote.weight(.semibold)).lineLimit(2).minimumScaleFactor(0.8)
                    if model.canShowPanel || (model.usagePrompt != nil && model.screenMode == .viewOnly) {
                        restoreAction
                    } else if model.update?.voiceMode == .typing {
                        enableVoice(true).frame(width: 100)
                    }
                }
                .foregroundStyle(.orange).padding(8)
                .background(Paint.navy.opacity(0.97), in: RoundedRectangle(cornerRadius: 18))
                .frame(maxWidth: min(390, size.width), alignment: .trailing)
            }
            HStack(spacing: 4) {
                if tucked {
                    Button { tucked = false } label: {
                        Image(systemName:"ellipsis").font(.system(size:17,weight:.semibold))
                            .foregroundStyle(Color.white.opacity(muted ? 0.73 : 1))
                            .shadow(color:.black.opacity(0.5),radius:1)
                            .frame(width:44,height:44)
                            .contentShape(Rectangle())
                    }
                    .accessibilityLabel("Развернуть панель").accessibilityIdentifier("session.restore")
                } else {
                    expand
                    if preview || size.width > 490 { zoom }
                    if preview || size.width > 323 { keyboard }
                    tools
                }
                if !tucked && (!compact || preview || size.width >= 269) {
                    Button {
                        dock.moveManually()
                    } label: { CircleIcon(symbol: dockAtTop ? "arrow.down.to.line" : "arrow.up.to.line") }
                    .accessibilityLabel(dockAtTop ? "Перенести панель вниз" : "Перенести панель вверх")
                    .accessibilityIdentifier("session.move")
                }
                if !preview {
                    if running {
                        if !compact || tucked { countdown.padding(.horizontal, 4) }
                        if !tucked && size.width >= 390 && model.readyToTalk && !model.continuous { holdIcon }
                        micIcon
                    } else if !stopping { ProgressView().tint(Paint.mint).frame(width: 44) }
                    Button { model.stop() } label: {
                        ZStack {
                            Circle().fill(Color(red: 0.82, green: 0.095, blue: 0.18))
                            if stopping { ProgressView().tint(.white) }
                            else { Image(systemName: "stop.fill").foregroundStyle(.white) }
                        }.frame(width: 46, height: 46)
                    }.disabled(stopping).accessibilityLabel("Остановить Skydive").accessibilityIdentifier("session.stop")
                }
            }
            .buttonStyle(.plain)
            .padding(single ? 3 : 5)
            .background {
                Capsule().fill(Paint.base.opacity(muted ? 0.39 : opaqueControls ? 1 : 0.93))
                    .overlay(Capsule().stroke(.white.opacity(muted ? 0.18 : 0.22)))
                    .contentShape(Rectangle()).onTapGesture {}
            }
            .onGeometryChange(for:CGRect.self) { $0.frame(in:.global) } action: { dockFrame = $0 }
            .shadow(color: .black.opacity(muted ? 0.12 : 0.28), radius: 5, y: 1)
        }
        // Count the offset in the avoidance rectangle without resizing the video.
        .padding(.top, single && dockAtTop ? clearance.topInset : 0)
        .padding(.trailing, single && dockAtTop ? clearance.rightInset : 0)
        .dynamicTypeSize(...DynamicTypeSize.large)
        .onGeometryChange(for: CGSize.self) { $0.size } action: { dockSize = $0 }
        .simultaneousGesture(DragGesture(minimumDistance: 0).updating($touchingDock) { _, down, _ in down = true })
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: dockAtTop ? .topTrailing : .bottomTrailing)
    }
    private var holdIcon: some View {
        Image(systemName: "waveform")
            .font(.title3.bold()).foregroundStyle(model.talking ? Paint.ink : Paint.mint)
            .frame(width: 46, height: 46)
            .background(model.talking ? Paint.mint : Paint.glass, in: Circle())
            .overlay(PressArea(canPress: model.readyToTalk && !model.continuous, changed: model.push))
            .accessibilityElement(children: .ignore).accessibilityLabel("Удерживайте для передачи речи")
    }
    private var micIcon: some View {
        Button {
            if model.talking { model.mute() } else { model.toggleContinuous() }
        } label: {
            Image(systemName: model.talking ? "mic.fill" : "mic.slash.fill")
                .font(.title3).foregroundStyle(model.talking ? Paint.ink : Color.white)
                .frame(width: 46, height: 46)
                .background(model.talking ? Paint.mint : Paint.glass, in: Circle())
        }
        .buttonStyle(.plain).disabled(!model.readyToTalk && !model.talking)
        .accessibilityLabel(model.talking ? "Выключить микрофон" : "Включить постоянную передачу речи")
        .accessibilityIdentifier("session.mic")
    }

    private var recoveryRail: some View {
        VStack(spacing: 8) {
            if model.voiceState == .checking || model.voiceState == .waitingInput { ProgressView().tint(Paint.mint) }
            Text(model.recoveryTitle).font(.footnote.bold()).foregroundStyle(.orange)
            if model.canShowPanel { restoreAction }
            else { Text(model.recoveryHint).font(.caption).foregroundStyle(Paint.quiet) }
        }.accessibilityIdentifier("voice.recovery")
    }

    private func pauseRail(_ prompt: UsagePrompt) -> some View {
        VStack(spacing: 6) {
            Label("Пауза", systemImage: "pause.circle.fill").font(.footnote.bold()).foregroundStyle(.orange)
            Text(model.voiceProblem == nil ? prompt.limit.shortLabel : "Проверьте •••")
                .font(.caption.weight(.medium))
            if model.changingVoice {
                ProgressView("Проверка").tint(Paint.mint).font(.footnote)
            } else if model.screenMode != .viewOnly {
                Text(compactHint).font(.caption.bold()).foregroundStyle(Paint.mint).accessibilityIdentifier("usage.tap")
            } else { restoreAction }
        }
    }

    private var remaining: String {
        let value = max(0, min(model.seconds, model.update?.quiet ?? model.seconds))
        return String(format: "%02d:%02d", value/60, value%60)
    }

    private func enableVoice(_ wide: Bool) -> some View {
        Button { model.switchVoice() } label: {
            Label(model.changingVoice ? (wide ? "Проверка" : model.voiceProgress) : wide ? "Голос" : "Включить голос", systemImage:"mic.fill")
                .font(wide ? .footnote.bold() : .headline)
                .lineLimit(1).minimumScaleFactor(0.74)
                .frame(maxWidth: .infinity, minHeight: wide ? 46 : 54)
        }.buttonStyle(BrightButton()).disabled(!model.canToggleVoice)
    }

    private func launch(_ wide: Bool) -> some View {
        Button { model.requestStart() } label:{
            let label = model.preparingAudio ? (wide ? "Звук…" : "Проверяю звук iPhone…") : wide ? "Skydive" :
                model.desktop?.open == true ? "Подключить Skydive" : "Запустить Skydive"
            Label(label,systemImage:"play.fill").font(wide ? .footnote.weight(.bold):.headline)
                .frame(maxWidth:.infinity,minHeight:wide ? 52 : 56).lineLimit(1).minimumScaleFactor(0.68)
        }.buttonStyle(BrightButton()).disabled(!model.canStart).opacity(model.canStart ? 1:0.45)
        .accessibilityIdentifier("session.start")
    }
    private func stop(_ wide:Bool) -> some View {
        Button { model.stop() } label: {
            Label(stopping ? "Жду Mac…" : preview ? "Закрыть" : wide ? "Стоп" : "Остановить Skydive",
                  systemImage:preview ? "xmark" : "stop.fill")
            .font(wide ? .subheadline.bold():.headline)
            .foregroundStyle(.white)
            .frame(maxWidth:.infinity,minHeight:wide ? 46 : 54)
            .background(preview ? .white.opacity(0.12) : Color(red:0.82,green:0.095,blue:0.18),in:RoundedRectangle(cornerRadius:18))
        }.buttonStyle(.plain).disabled(stopping).accessibilityLabel(preview ? "Закрыть просмотр" : "Остановить Skydive")
        .accessibilityIdentifier("session.stop")
    }
    private func handsfree(_ wide: Bool) -> some View {
        Button { model.toggleContinuous() } label: {
            VStack(spacing:4) {
                Image(systemName:model.continuous ? "mic.slash.fill":"mic.badge.plus")
                    .font(.system(size:20,weight:.medium))
                Text(model.continuous ? "Выключить" : "Без рук").font(.caption.weight(.semibold))
            }
            .foregroundStyle(model.continuous ? Paint.ink: .white)
            .frame(width:wide ? 108 : 99,height:wide ? 54 : 74)
            .background(model.continuous ? Paint.mint : Paint.glass,in:RoundedRectangle(cornerRadius:18))
        }.buttonStyle(.plain).disabled(!model.readyToTalk && !model.continuous)
        .accessibilityLabel(model.continuous ? "Выключить микрофон":"Включить постоянную передачу речи")
        .accessibilityIdentifier("session.mic")
    }
    private func pushToTalk(_ wide: Bool) -> some View {
        VStack(spacing:5) {
            Image(systemName:model.talking ? "waveform":"mic.fill").font(.title2)
            Text(model.talking && !model.transmitting ? "Жду Mac…" : model.continuous ? "Микрофон вкл." : model.talking ? "Говорите" : wide ? "Удерживайте" : "Держите и говорите")
                .font(wide ? .caption.bold():.subheadline.bold()).lineLimit(1).minimumScaleFactor(0.7)
        }.foregroundStyle(model.transmitting ? Paint.ink : Paint.mint)
        .frame(maxWidth:.infinity,minHeight:wide ? 62 : 74)
        .background(model.transmitting ? Paint.mint : Paint.mint.opacity(0.14),in:RoundedRectangle(cornerRadius:18))
        .overlay(RoundedRectangle(cornerRadius:18).stroke(Paint.mint.opacity(0.48)))
        .overlay(PressArea(canPress:model.readyToTalk && !model.continuous,changed:model.push))
        .accessibilityElement(children:.ignore).accessibilityLabel("Удерживайте для передачи речи")
        .accessibilityHint("Для непрерывной передачи нажмите «Без рук».")
    }
}

/// UIControl cancellation also covers interrupted gestures and a finger dragged outside.
private struct PressArea: UIViewRepresentable {
    let canPress: Bool
    let changed: (Bool) -> Void
    func makeUIView(context:Context) -> HoldControl { HoldControl() }
    func updateUIView(_ c: HoldControl,context:Context) {
        c.changed = changed
        c.isEnabled = canPress
    }
    static func dismantleUIView(_ c:HoldControl,coordinator:()) { c.changed?(false) }
}
private final class HoldControl: UIControl {
    var changed: ((Bool)->Void)?
    override func beginTracking(_ touch:UITouch,with event:UIEvent?) -> Bool {
        guard isEnabled else { return false }
        changed?(true)
        return true
    }
    override func continueTracking(_ touch:UITouch,with event:UIEvent?) -> Bool {
        guard isEnabled, bounds.contains(touch.location(in:self)) else { changed?(false); return false }
        return true
    }
    override func endTracking(_ touch:UITouch?,with event:UIEvent?) { changed?(false) }
    override func cancelTracking(with event:UIEvent?) { changed?(false) }
}
