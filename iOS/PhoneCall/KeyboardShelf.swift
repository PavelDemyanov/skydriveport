import CallCore
import SwiftUI
import UIKit

/// Local state belongs to this foreground presentation, not the paired Mac.
/// iOS decides how high its keyboard is. The only fixed heights are our 44 pt
/// keys and gaps. Compact landscape keeps the remote display above the strip.
struct KeyboardShelf: View {
    @Binding var software: Bool
    let size: CGSize
    let active: Bool
    let live: Bool
    let send: (DesktopAction) -> Bool
    let notice: (String) -> Void
    let zoom: () -> Void
    let rightClick: (() -> Void)?
    var switchMode: (() -> Void)? = nil
    let close: () -> Void
    let stop: () -> Void
    var panelArea: CGRect? = nil
    var interruptGesture: (() -> Void)? = nil
    var clearance = PanelClearance()
    var entry: KeyboardEntry = .ordinary
    var recheck: () -> Void = {}
    var justConfirmed: (() -> UUID?)? = nil
    @State private var choosing = false
    @State private var mask: KeyMask = []
    @State private var page: Bank = .basic
    @State private var resetToken = UUID()
    private enum Bank: String, CaseIterable {
        case basic = "Клавиши Mac", edit = "Быстрые команды", navigation = "Навигация", function = "F1 – F12"
        var icon: String {
            switch self {
            case .basic: return "keyboard"
            case .edit: return "doc.on.doc"
            case .navigation: return "arrow.up.and.down"
            case .function: return "f.square"
            }
        }
    }

    static func height(width: CGFloat, available: CGFloat, software: Bool) -> CGFloat {
        // The entire strip stays at the bottom, including after dismissal.
        // Only narrow portrait screens need a second row.
        let stack = width < 790 && available >= 214 && (width < 560 || width < available)
        return stack ? 102 : 54
    }
    private var stack: Bool { size.height >= 102 }
    private var usableWidth: CGFloat { size.width - clearance.leading - clearance.trailing }
    private var showMouse: Bool { !stack && usableWidth >= (live ? 830 : 790) }
    private var showMode: Bool { !stack && usableWidth >= (live ? 878 : 830) }
    private var capWidth: CGFloat {
        let utilities: CGFloat = (live ? 192 : 144) + (showMouse && rightClick != nil ? 48 : 0)
                              + (showMode && switchMode != nil ? 48 : 0)
        let w = stack ? (usableWidth-8)/8 : (usableWidth-8-utilities)/12
        return max(44, min(55, w-4))
    }

    var body: some View {
        GeometryReader { proxy in
            let region = panelArea ?? CGRect(origin: .zero, size: proxy.size)
            let top = region.maxY - size.height
            let area = CGRect(x: region.minX, y: region.minY, width: region.width,
                              height: region.height - size.height >= 168 ? region.height - size.height : region.height)
            bar.position(x: region.midX, y: top + size.height / 2)
                .accessibilityHidden(choosing)
            if choosing {
                DeskMenu(title: "Клавиши и мышь", id: "keys.menu", area: area, leading: true,
                         fromTop: false, dismiss: { choosing = false }) {
                    optionsList
                }
            }
        }
        .onChange(of: active) { _, isActive in if !isActive { choosing = false } }
    }

    private var regularKeys: some View {
        VStack(spacing: 4) {
            HStack(spacing: 4) {
                utility(software ? "keyboard.chevron.compact.down" : "keyboard",
                        software ? "Оставить только клавиши Mac" : "Показать экранную клавиатуру",
                        id: "software", highlighted: software) {
                    mask = []
                    software.toggle()
                }
                options
                if showMode, let switchMode {
                    utility(rightClick != nil ? "cursorarrow.motionlines" : "hand.tap",
                            rightClick != nil ? "Включить прямое касание" : "Включить тачпад", id: "mode") {
                        clearSelection()
                        switchMode()
                    }
                }
                if showMouse, let rightClick {
                    utility("computermouse", "Правая кнопка мыши", id: "secondary") { mask = []; rightClick() }
                }
                if stack {
                    if size.width >= (live ? 390 : 342) {
                        Spacer(minLength: 0)
                        modifiers
                        Spacer(minLength: 0)
                    } else { scrollRow { modifiers } }
                } else {
                    scrollRow {
                        if page == .basic { escapeTab }
                        modifiers
                        bankKeys
                    }
                }
                if live { utility("stop.fill", "Остановить Skydive", id: "stop", alert: true, action: stop) }
                utility("chevron.down", "Закрыть клавиши", id: "close", action: close)
            }.frame(height: 44)
            .padding(.leading,stack ? 0 : clearance.leading)
            .padding(.trailing,stack ? 0 : clearance.trailing)
            if stack {
                scrollRow {
                    if page == .basic { escapeTab }
                    bankKeys
                }
                // A scrolling row can have any key at either outside edge.
                .clipShape(endShape(left:true,right:true,base:0))
                .padding(.leading,clearance.leading)
                .padding(.trailing,clearance.trailing)
            }
        }
    }

    private var entryTitle: String {
        switch entry {
        case .ordinary: return ""
        case .checking: return "Проверяю поле…"
        case .manual: return "Защищённое поле"
        case .onMac: return "Введите на Mac"
        case .changed: return "Ввод приостановлен"
        }
    }
    private var entryDetail: String {
        switch entry {
        case .ordinary, .checking: return ""
        case .manual: return "Если точки не появляются, введите текст на Mac."
        case .onMac: return "SkyPort не может проверить это поле."
        case .changed: return "Выберите нужное поле и проверьте его снова."
        }
    }

    private var entryInfo: some View {
        let compact = !stack && usableWidth < (live ? 482 : 435)
        return HStack(spacing: 7) {
            if !compact && usableWidth > 325 {
                Image(systemName: entry == .changed ? "pause.circle.fill" : "lock.fill")
                    .font(.system(size: 16)).foregroundStyle(Paint.mint)
            }
            VStack(alignment: .leading, spacing: 1) {
                Text(entryTitle).font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(.white).lineLimit(2).minimumScaleFactor(0.78)
                    .accessibilityIdentifier("keys.field")
                if !stack && !compact && !entryDetail.isEmpty {
                    Text(entryDetail).font(.system(size: 12)).foregroundStyle(Paint.quiet)
                        .lineLimit(2).minimumScaleFactor(0.86)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.leading, 6)
        .accessibilityHint(entryDetail)
    }

    @ViewBuilder private var entryControl: some View {
        switch entry {
        case .checking:
            ProgressView().tint(Paint.mint).frame(width:44, height:44)
        case .manual:
            utility("delete.backward", "Стереть слева", id: "backspace") { key(.backspace) }
        case .changed, .onMac:
            Button(action: recheck) {
                HStack(spacing:5) {
                    Image(systemName:"arrow.clockwise")
                    if stack || usableWidth > 500 { Text("Проверить").font(.subheadline.weight(.semibold)) }
                }
                .foregroundStyle(Paint.mint).padding(.horizontal,9)
                .frame(minWidth:44,minHeight:44).background(Paint.glass, in:RoundedRectangle(cornerRadius:11))
            }.accessibilityLabel("Проверить поле").accessibilityIdentifier("keys.recheck")
        case .ordinary: EmptyView()
        }
    }

    private var fieldKeys: some View {
        VStack(spacing: 4) {
            HStack(spacing: 4) {
                utility(software ? "keyboard.chevron.compact.down" : "keyboard",
                        software ? "Свернуть клавиатуру" : "Показать экранную клавиатуру",
                        id: "software", highlighted: software) { software.toggle() }
                entryInfo
                if !stack { entryControl }
                if live { utility("stop.fill","Остановить Skydive",id:"stop",alert:true,action:stop) }
                utility("chevron.down", "Закрыть клавиши", id: "close", action: close)
            }.frame(height:44)
            .padding(.leading,stack ? 0 : clearance.leading)
            .padding(.trailing,stack ? 0 : clearance.trailing)
            if stack {
                HStack(spacing:6) {
                    Text(entryDetail).font(.system(size:13)).foregroundStyle(Paint.quiet)
                        .lineLimit(2).minimumScaleFactor(0.84).frame(maxWidth:.infinity,alignment:.leading)
                    entryControl
                }.frame(height:44)
                .padding(.leading,max(10,clearance.leading)).padding(.trailing,clearance.trailing)
            }
        }
    }

    private var bar: some View {
        // A concrete container keeps the UIKit responder alive. Group would
        // move the background to each branch and recreate it on a mode change.
        ZStack {
            if entry == .ordinary { regularKeys }
            else { fieldKeys }
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 4)
        .frame(width: size.width, height: size.height)
        .background(Color(red: 0.043, green: 0.087, blue: 0.14).ignoresSafeArea(.container, edges: .bottom))
        .overlay(alignment: .top) { Rectangle().fill(.white.opacity(0.13)).frame(height: 0.6) }
        .dynamicTypeSize(...DynamicTypeSize.xLarge)
        .background(alignment: .bottomLeading) {
            if software && active {
                NativeKeys(entry: entry, commit: typeText, erase: { key(.backspace) }, lostFocus: {
                    if software { software = false }
                }).frame(width: 1, height: 1).allowsHitTesting(false)
            }
        }
        .onChange(of: entry) { _,_ in choosing = false; clearSelection() }
        .onChange(of: size) { _,_ in clearSelection() }
        .onChange(of: active) { _,_ in clearSelection() }
        .onDisappear { clearSelection() }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("keys.bar")
    }

    private func clearSelection() { mask = []; resetToken = UUID() }
    // A Mac reply can precede SwiftUI's next render by one run-loop turn.
    // The checking responder is already secure. Only allow its very first
    // stroke to use the just-confirmed protected target of this exact deck.
    // Never redirect a key from a different target or queue it for replay.
    private var manualField: UUID? {
        switch entry {
        case .manual(let id): return id
        case .checking: return justConfirmed?()
        default: return nil
        }
    }

    private func typeText(_ value: String) {
        let chosen = mask
        mask = []
        guard active else { return }
        if let token = manualField {
            let press = ManualKey.character(value)
            guard press.action != nil else {
                notice("Вводите по одному символу. Для подтверждения нажмите кнопку на экране Mac.")
                return
            }
            _ = send(.manual(token, press))
            return
        }
        guard entry == .ordinary else {
            notice(entry == .checking ? "Проверка ещё идёт. Нажатие отменено." : entryTitle)
            return
        }
        guard let action = DesktopAction.typing(value, with: chosen) else {
            notice("Вводите одну строку до 240 знаков. Для переноса нажмите Return.")
            return
        }
        _ = send(action)
    }
    private func key(_ key: DesktopKey) {
        let chosen = mask
        mask = []
        guard active else { return }
        if key == .backspace, let token = manualField {
            _ = send(.manual(token, .backspace))
        } else if entry == .ordinary { _ = send(.key(key, chosen)) }
        else { notice(entryTitle) }
    }
    private func scrollRow<V: View>(@ViewBuilder _ content: @escaping () -> V) -> some View {
        GeometryReader { geo in
            ScrollView(.horizontal) {
                HStack(spacing: stack && usableWidth < 389 ? 2 : 4, content: content)
                    .frame(minWidth: geo.size.width, alignment: .center)
            }
            .scrollBounceBehavior(.basedOnSize)
            .scrollIndicators(.hidden)
            .frame(width: geo.size.width, height: 44)
            .id(page)
        }.frame(height: 44)
    }

    private func endShape(left:Bool, right:Bool, base:CGFloat = 11) -> UnevenRoundedRectangle {
        UnevenRoundedRectangle(topLeadingRadius:base,
                               bottomLeadingRadius:left && clearance.roundEnds ? (clearance.leading > 0 ? 24 : 18) : base,
                               bottomTrailingRadius:right && clearance.roundEnds ? (clearance.trailing > 0 ? 24 : 18) : base,
                               topTrailingRadius:base, style:.continuous)
    }
    private func symbol(_ image: String, current: Bool = false, alert: Bool = false, id:String = "") -> some View {
        Image(systemName: image).font(.system(size: 18, weight: .medium))
            .foregroundStyle(alert ? .white : current ? Paint.ink : Paint.mint)
            .frame(width: 44, height: 44)
            .background(alert ? Color(red: 0.83, green: 0.10, blue: 0.18) :
                current ? Paint.mint : Color.white.opacity(0.095),
                        in:endShape(left:!stack && id == "software",right:!stack && id == "close"))
            .contentShape(Rectangle())
    }
    private func utility(_ icon: String, _ label: String, id: String, highlighted: Bool = false,
                         alert: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) { symbol(icon, current: highlighted, alert: alert, id:id) }
            .accessibilityLabel(label)
            .accessibilityIdentifier("keys." + id)
    }
    private var options: some View {
        Button {
            clearSelection()
            interruptGesture?()
            choosing = true
        } label: {
            symbol(page == .basic ? "square.grid.2x2" : page.icon, current: page != .basic)
        }
        .accessibilityLabel("Наборы клавиш")
        .accessibilityValue(page.rawValue)
        .accessibilityIdentifier("keys.options")
    }

    @ViewBuilder private var optionsList: some View {
        ForEach(Bank.allCases, id: \.self) { bank in
            DeskRow(bank.rawValue, bank.icon, selected: page == bank) {
                choosing = false
                page = bank
                clearSelection()
            }.accessibilityIdentifier("keys.bank." + bank.rawValue)
        }
        Divider()
        DeskSection("Управление")
        if let switchMode {
            DeskRow(rightClick == nil ? "Включить тачпад" : "Включить прямое касание",
                    rightClick == nil ? "cursorarrow.motionlines" : "hand.tap") {
                choosing = false
                switchMode()
            }.accessibilityIdentifier("keys.toggleMode")
        }
        DeskRow("Изменить масштаб", "plus.magnifyingglass") {
            choosing = false
            zoom()
        }.accessibilityIdentifier("keys.menu.zoom")
        if let rightClick {
            DeskRow("Правый клик", "computermouse") {
                choosing = false
                rightClick()
            }.accessibilityIdentifier("keys.menu.secondary")
        }
        DeskRow(software ? "Свернуть клавиатуру" : "Показать клавиатуру",
                software ? "keyboard.chevron.compact.down" : "keyboard") {
            choosing = false
            software.toggle()
        }.accessibilityIdentifier("keys.menu.software")
    }

    @ViewBuilder private var escapeTab: some View {
        special(.escape, "esc", "Escape")
        special(.tab, "⇥", "Tab")
    }
    @ViewBuilder private var modifiers: some View {
        modifier(.shift, "⇧", "Shift", "shift")
        modifier(.control, "⌃", "Control", "control")
        modifier(.option, "⌥", "Option", "option")
        modifier(.command, "⌘", "Command", "command")
    }
    private func modifier(_ bit: KeyMask, _ glyph: String, _ name: String, _ id: String) -> some View {
        let selected = mask.contains(bit)
        return Button {
            if selected { mask.remove(bit) } else { mask.insert(bit) }
            UISelectionFeedbackGenerator().selectionChanged()
        } label: {
            VStack(spacing: 0) {
                Text(glyph).font(.system(size: 19, weight: .semibold))
                Text(id == "command" ? "cmd" : id == "control" ? "ctrl" : id == "option" ? "alt" : "shift")
                    .font(.system(size: 10, weight: .medium))
            }
            .foregroundStyle(selected ? Paint.ink : .white)
            .frame(width: capWidth, height: 44)
            .background(selected ? Paint.mint : Paint.glass, in: RoundedRectangle(cornerRadius: 10))
            .overlay(alignment: .topTrailing) {
                if selected { Circle().fill(Paint.ink).frame(width: 5, height: 5).padding(5) }
            }
        }
        .accessibilityLabel(name).accessibilityIdentifier("keys." + id)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityHint("Для следующего нажатия. Коснитесь повторно для отмены.")
    }
    @ViewBuilder private var bankKeys: some View {
        switch page {
        case .basic:
            special(.left, "←", "Влево", repeatable: true)
            special(.down, "↓", "Вниз", repeatable: true)
            special(.up, "↑", "Вверх", repeatable: true)
            special(.right, "→", "Вправо", repeatable: true)
            special(.backspace, "⌫", "Стереть слева", repeatable: true)
            special(.enter, "↩", "Return")
        case .edit:
            command("a", "⌘A", "Выделить всё")
            command("c", "⌘C", "Копировать на Mac")
            command("v", "⌘V", "Вставить с Mac")
            PasteButton(payloadType: String.self) { values in
                mask = []
                guard active, values.count == 1, let value = values.first, DesktopAction.acceptsText(value) else {
                    notice("Вставляйте одну строку до 240 знаков без табуляции.")
                    return
                }
                _ = send(.text(value))
            }
            .labelStyle(.iconOnly).buttonBorderShape(.roundedRectangle(radius: 10)).tint(Paint.mint)
            .frame(width: 46, height: 44)
            .accessibilityLabel("Вставить текст с iPhone").accessibilityIdentifier("keys.pastePhone")
            command("x", "⌘X", "Вырезать на Mac")
            command("z", "⌘Z", "Отменить")
            command("z", "⇧⌘Z", "Повторить", shift: true)
            command("f", "⌘F", "Найти")
            command("s", "⌘S", "Сохранить")
            command("l", "⌘L", "Адресная строка")
            command("t", "⌘T", "Новая вкладка")
        case .navigation:
            special(.home, "Home", "В начало")
            special(.end, "End", "В конец")
            special(.pageUp, "PgUp", "Страница вверх", repeatable: true)
            special(.pageDown, "PgDn", "Страница вниз", repeatable: true)
            special(.forwardDelete, "⌦", "Стереть справа", repeatable: true)
            special(.space, "␣", "Пробел")
            special(.tab, "⇥", "Tab")
            special(.enter, "↩", "Return")
        case .function:
            ForEach(DesktopKey.allCases.filter { $0.rawValue.first == "f" && $0 != .forwardDelete }, id: \.self) { k in
                special(k, k.rawValue.uppercased(), k.rawValue.uppercased())
            }
        }
    }

    private func special(_ value: DesktopKey, _ glyph: String, _ label: String, repeatable: Bool = false) -> some View {
        DesktopCap(title: glyph, width: capWidth, canRepeat: repeatable && mask.isEmpty, token: resetToken) {
            key(value)
        }
        .accessibilityLabel(label)
        .accessibilityIdentifier("keys." + value.rawValue)
    }

    private func command(_ value: String, _ glyph: String, _ label: String, shift: Bool = false) -> some View {
        DesktopCap(title: glyph, width: max(52, capWidth), canRepeat: false, token: resetToken) {
            mask = []
            if active { _ = send(.chord(value, shift ? [.command, .shift] : .command)) }
        }
        .accessibilityLabel(label).accessibilityIdentifier("keys.command." + glyph)
    }
}

/// A held arrow or delete emits separate complete presses. Releasing after
/// auto-repeat never adds a final, accidental keystroke.
private struct DesktopCap: View {
    let title: String
    let width: CGFloat
    let canRepeat: Bool
    let token: UUID
    let fire: () -> Void
    @State private var repeated = false
    var body: some View {
        Button {
            if !repeated { fire() }
            repeated = false
        } label: {
            Group {
                switch title {
                case "↩": Image(systemName: "return")
                case "⌫": Image(systemName: "delete.backward")
                case "⌦": Image(systemName: "delete.forward")
                case "⇥": Image(systemName: "arrow.right.to.line")
                case "␣": Image(systemName: "space")
                default: Text(title)
                }
            }.font(.system(size: title.count > 2 ? 14 : 19, weight: .semibold, design: .rounded))
                .lineLimit(1).minimumScaleFactor(0.75)
                .frame(width: width, height: 44).contentShape(Rectangle())
        }
        .buttonStyle(HoldStyle(repeated: $repeated, enabled: canRepeat, emit: fire))
        .id(token)
    }
    private struct HoldStyle: ButtonStyle {
        @Binding var repeated: Bool
        let enabled: Bool
        let emit: () -> Void
        func makeBody(configuration: Configuration) -> some View {
            configuration.label
                .foregroundStyle(configuration.isPressed ? Paint.ink : Color.white)
                .background(configuration.isPressed ? Paint.mint : Color.white.opacity(0.155),
                            in: RoundedRectangle(cornerRadius: 10))
                .task(id: configuration.isPressed) { @MainActor in
                    guard configuration.isPressed else { return }
                    repeated = false
                    guard enabled else { return }
                    do {
                        try await Task.sleep(nanoseconds: 420_000_000)
                        for _ in 0..<90 {
                            try Task.checkCancellation()
                            repeated = true
                            emit()
                            try await Task.sleep(nanoseconds: 85_000_000)
                        }
                    } catch { }
                }
        }
    }
}

/// Both remote menus live inside the session hierarchy. The scroll view, its
/// identifier, and the keyboard's first responder outlive frame/status updates.
/// Dismissing on the surrounding scrim consumes the tap locally.
struct DeskMenu<Content: View>: View {
    let title: String
    let id: String
    let area: CGRect
    let leading: Bool
    let fromTop: Bool
    let dismiss: () -> Void
    @ViewBuilder let content: () -> Content

    var body: some View {
        let w = min(328, max(1, area.width - 12))
        let h = min(leading ? 428 : 478, max(1, area.height - 12))
        let x = leading ? area.minX + w/2 + 6 : area.maxX - w/2 - 6
        let y = fromTop ? area.minY + h/2 + 6 : area.maxY - h/2 - 6
        ZStack(alignment: .topLeading) {
            Color.black.opacity(0.27)
                .ignoresSafeArea(.container)
                .contentShape(Rectangle()).onTapGesture(perform: dismiss)
                .accessibilityHidden(true)
            VStack(spacing: 0) {
                HStack(spacing: 6) {
                    Text(title).font(.headline).lineLimit(1).minimumScaleFactor(0.8)
                    Spacer(minLength: 0)
                    Button(action: dismiss) {
                        Image(systemName: "xmark.circle.fill").font(.title2)
                            .foregroundStyle(Paint.quiet)
                            .frame(width: 44, height: 44).contentShape(Rectangle())
                    }.accessibilityLabel("Закрыть меню").accessibilityIdentifier(id + ".close")
                }.padding(.leading, 14).padding(.trailing, 3)
                Divider()
                ScrollView {
                    VStack(alignment: .leading, spacing: 1) { content() }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 7).padding(.vertical, 6)
                }
                .scrollDismissesKeyboard(.never)
                .scrollBounceBehavior(.basedOnSize)
                .scrollIndicators(.visible)
                .accessibilityIdentifier(id + ".list")
            }
            .foregroundStyle(.white)
            .buttonStyle(.plain)
            .dynamicTypeSize(...DynamicTypeSize.accessibility1)
            .frame(width: w, height: h)
            .background(Paint.navy.opacity(0.98), in: RoundedRectangle(cornerRadius: 19))
            .clipShape(RoundedRectangle(cornerRadius: 19))
            .overlay(RoundedRectangle(cornerRadius: 19).stroke(.white.opacity(0.18)).allowsHitTesting(false))
            .shadow(color: .black.opacity(0.32), radius: 12, y: 4)
            .accessibilityElement(children: .contain)
            .accessibilityAddTraits(.isModal)
            .accessibilityAction(.escape, dismiss)
            .position(x: x, y: y)
        }
    }
}

struct DeskRow: View {
    let title: String
    let icon: String
    var selected = false
    var destructive = false
    let action: () -> Void
    @Environment(\.isEnabled) private var enabled
    init(_ title: String, _ icon: String, selected: Bool = false,
         destructive: Bool = false, action: @escaping () -> Void) {
        self.title = title
        self.icon = icon
        self.selected = selected
        self.destructive = destructive
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: icon).frame(width: 22).foregroundStyle(destructive ? .red : Paint.mint)
                Text(title).fixedSize(horizontal: false, vertical: true).multilineTextAlignment(.leading)
                Spacer(minLength: 0)
                if selected { Image(systemName: "checkmark").font(.footnote.bold()).foregroundStyle(Paint.mint) }
            }
            .font(.body)
            .foregroundStyle(destructive ? Color(red: 1, green: 0.53, blue: 0.52) : .white)
            .padding(.vertical, 4).padding(.horizontal, 9)
            .frame(maxWidth: .infinity, minHeight: 44)
            .background(selected ? Paint.mint.opacity(0.12) : .clear, in: RoundedRectangle(cornerRadius: 11))
            .contentShape(Rectangle())
        }
        .opacity(enabled ? 1 : 0.50)
        .accessibilityLabel(title)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

struct DeskSection: View {
    let title: String
    init(_ title: String) { self.title = title }
    var body: some View {
        Text(title).font(.subheadline.weight(.semibold)).foregroundStyle(Paint.quiet)
            .padding(.horizontal, 10).padding(.top, 9).padding(.bottom, 3)
            .accessibilityAddTraits(.isHeader)
    }
}
