import CallCore
import SwiftUI

enum Paint {
    static let base = Color(red:0.03,green:0.061,blue:0.113)
    static let navy = Color(red:0.047,green:0.12,blue:0.205)
    static let glass = Color(red:0.089,green:0.155,blue:0.236)
    static let quiet = Color(red:0.664,green:0.749,blue:0.845)
    static let mint = Color(red:0.295,green:0.952,blue:0.83)
    static let cyan = Color(red:0.316,green:0.798,blue:1)
    static let coral = Color(red:1,green:0.32,blue:0.37)
    static let ink = Color(red:0.025,green:0.123,blue:0.173)
    static let action = LinearGradient(colors:[mint,Color(red:0.229,green:0.855,blue:0.925)],startPoint:.leading,endPoint:.trailing)
}
struct CallView: View {
    @StateObject private var model = CallModel()
    @Environment(\.scenePhase) private var scenePhase
    var body: some View {
        ZStack {
            Paint.base.ignoresSafeArea()
            if model.phase.inSession { ControlRoom(model:model) }
            else { Landing(model:model) }
            if scenePhase != .active {
                ZStack {
                    Paint.base.ignoresSafeArea()
                    Label("SkyPort",systemImage:"lock.fill").font(.title2.bold()).foregroundStyle(Paint.mint)
                }.transition(.identity)
            }
        }
        .onChange(of:scenePhase, initial:true) { _,state in model.scene(state) }
        .preferredColorScheme(.dark)
        .tint(Paint.mint)
        .sheet(isPresented:$model.settings,onDismiss:model.preferencesClosed) { Preferences(model:model) }
        .sheet(isPresented:$model.help) { Instructions() }
        .fullScreenCover(isPresented:$model.scanner, onDismiss: model.scannerClosed) { ScanView(model:model) }
        .fullScreenCover(isPresented:$model.codeVisible, onDismiss: model.codeClosed) {
            PairCodeView(replacing:model.pairedName != nil,issue:model.codeIssue,submit:model.submitCode) {
                model.codeVisible = false
            }
        }
        .alert("Нужна проверка",isPresented:Binding(get:{model.issue != nil && !model.scanner && !model.codeVisible},set:{ if !$0 { model.issue = nil } })) {
            Button("Закрыть",role:.cancel){model.issue = nil}
            if model.issue?.contains("настройках iPhone") == true, let url = URL(string:UIApplication.openSettingsURLString) {
                Button("Настройки"){UIApplication.shared.open(url)}
            }
        } message:{Text(model.issue ?? "")}
        .alert("Skydive уже открыт",isPresented:$model.wantsConsent) {
            Button("Взять под управление",role:.destructive){model.start(allowExisting:true)}
            Button("Остаться в просмотре",role:.cancel){}
        } message:{Text("Во время сеанса изменится вход звука Mac. При остановке или обрыве связи SkyPort закроет уже запущенный Skydive вместе с текущей задачей.")}
    }
}

private struct Landing: View {
    @ObservedObject var model: CallModel
    var body: some View {
        GeometryReader { area in
            let space = DisplaySpace(area)
            let rect = space.safe
            let sideBySide = rect.width >= 530 && rect.width > rect.height * 1.12
            ZStack(alignment: .topLeading) {
                RadialGradient(colors: [Color(red: 0.08, green: 0.25, blue: 0.44), Paint.base],
                               center: sideBySide ? .leading : .top,
                               startRadius: 0, endRadius: max(360, max(rect.width, rect.height)*0.72))
                    .ignoresSafeArea()
                if let split = space.division {
                    hero.inRegion(split.first.padded(14))
                    connectionPanel(split.second.padded(14))
                } else if sideBySide {
                    let inset = rect.padded(rect.height < 425 ? 12 : 22)
                    let (a, b) = inset.divided(atDistance: min(inset.width * 0.48, max(208, inset.width * 0.41)), from: .minXEdge)
                    hero.inRegion(a)
                    connectionPanel(CGRect(x: b.minX + 16, y: b.minY, width: b.width - 16, height: b.height))
                } else {
                    let short = rect.height < 715 || model.report != nil
                    ScrollView {
                        VStack(alignment: .leading, spacing: 0) {
                            header
                            Spacer(minLength: 10)
                            DeviceArt().frame(height: short ? min(144, rect.height*0.20) : min(rect.height*0.32, 270))
                                .frame(maxWidth: .infinity)
                            Spacer(minLength: short ? 10 : 24)
                            details(short: false)
                            Spacer(minLength: 18)
                            actions
                        }
                        .frame(maxWidth: 534).frame(minHeight: max(0, rect.height - 26))
                        .padding(.horizontal, rect.width < 345 ? 15 : 23).padding(.top, 10).padding(.bottom, 16)
                        .frame(maxWidth: .infinity)
                    }.scrollBounceBehavior(.basedOnSize)
                }
            }
        }
    }

    private var hero: some View {
        VStack(spacing: 0) {
            header
            DeviceArt().frame(maxWidth: .infinity, maxHeight: .infinity).padding(.horizontal, 12)
        }
    }

    private func connectionPanel(_ panel: CGRect) -> some View {
        ScrollView {
            VStack(spacing: panel.height < 380 ? 13 : 26) {
                details(short: panel.height < 400)
                actions
            }
            .frame(maxWidth: 485, minHeight: panel.height)
            .frame(maxWidth: .infinity)
        }.scrollBounceBehavior(.basedOnSize).inRegion(panel)
    }
    @ViewBuilder private func details(short: Bool) -> some View {
        if let name = model.pairedName { paired(name) }
        else { welcome(short: short) }
    }
    private var header: some View {
        HStack(spacing:8) {
            Image(systemName:"waveform").font(.title2.weight(.bold)).foregroundStyle(Paint.mint)
            Text("SkyPort").font(.system(.title2,design:.rounded,weight:.bold)).lineLimit(1).minimumScaleFactor(0.7)
            Spacer()
            Button { model.help = true } label: { CircleIcon(symbol:"questionmark") }
                .accessibilityLabel("Помощь и версия SkyPort").disabled(model.isBusy)
            if model.pairedName != nil {
                Button { model.settings = true } label: { CircleIcon(symbol:"slider.horizontal.3") }
                    .disabled(model.isBusy).accessibilityLabel("Настройки")
            }
        }.buttonStyle(.plain).dynamicTypeSize(...DynamicTypeSize.xxLarge)
    }
    private func welcome(short: Bool) -> some View {
        VStack(alignment:.leading,spacing:13) {
            Text("Подключите Mac").font(.system(short ? .title2 : .largeTitle, design: .rounded, weight: .bold))
                .lineLimit(2).minimumScaleFactor(0.8)
            if !short {
                Text("Управляйте Mac с помощью тачпада и клавиатуры или говорите со Skydive.")
                    .font(.body).foregroundStyle(Paint.quiet).fixedSize(horizontal: false, vertical: true).lineSpacing(2)
            }
            VStack(alignment: .leading, spacing: short ? 9 : 12) {
                setup("wifi", "Подключите iPhone и Mac к одной сети.")
                Divider().overlay(.white.opacity(0.08))
                setup("qrcode", "В SkyPort на Mac выберите «Показать QR» или «Новый QR».")
            }.padding(short ? 12 : 15).glassPanel()
            Text("При привязке новый iPhone заменит предыдущий.")
                .font(.footnote).foregroundStyle(Paint.quiet).fixedSize(horizontal: false, vertical: true)
        }
    }
    private func setup(_ icon: String,_ title: String) -> some View {
        HStack(alignment:.center,spacing:15) {
            Image(systemName:icon).font(.system(size:20,weight:.medium)).frame(width:26)
                .foregroundStyle(Paint.mint).accessibilityHidden(true)
            Text(title).font(.subheadline).lineSpacing(2).fixedSize(horizontal:false,vertical:true)
            Spacer(minLength:0)
        }
    }
    private func paired(_ name: String) -> some View {
        VStack(alignment:.leading,spacing:12) {
            Label(model.justPaired ? "iPhone привязан" : "Привязанный Mac",systemImage:"checkmark.shield.fill")
                .font(.subheadline.weight(.medium)).foregroundStyle(Paint.mint)
            Text(name).font(.system(.title,design:.rounded,weight:.bold))
                .lineLimit(2).minimumScaleFactor(0.7)
            if let report = model.report {
                VStack(alignment:.leading,spacing:6) {
                    let uncertain = report.verification == .unknown
                    Label(report.title,systemImage:uncertain ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                        .foregroundStyle(uncertain ? .orange : Paint.mint).font(.headline)
                    Text(report.reason).font(.subheadline).lineSpacing(2).foregroundStyle(Paint.quiet)
                        .fixedSize(horizontal:false,vertical:true)
                    if model.needsCheck {
                        Button { model.verifyStop() } label:{
                            Label("Проверить на Mac",systemImage:"arrow.clockwise").font(.headline)
                                .frame(minHeight:40)
                        }.disabled(model.isBusy)
                    }
                }.frame(maxWidth:.infinity,alignment:.leading).padding(15).glassPanel()
            } else {
                Text("На рабочем столе доступны мышь, клавиатура и прокрутка. Skydive запускается отдельно.")
                    .foregroundStyle(Paint.quiet).fixedSize(horizontal:false,vertical:true)
            }
            HStack(spacing:11) {
                Image(systemName:"point.3.connected.trianglepath.dotted").foregroundStyle(Paint.mint)
                Text("Связь").foregroundStyle(.white)
                Spacer(minLength:6)
                Menu {
                    Picker("Подключение",selection:$model.mode) {
                        ForEach(RouteMode.allCases) { mode in Text(mode.title).tag(mode) }
                    }
                } label: {
                    HStack { Text(model.mode.title).lineLimit(1).minimumScaleFactor(0.75); Image(systemName:"chevron.up.chevron.down").font(.caption) }
                }.disabled(model.isBusy)
            }.font(.subheadline.weight(.medium)).padding(.horizontal,16).frame(minHeight:54).glassPanel()
        }
    }
    @ViewBuilder private var actions: some View {
        VStack(spacing:12) {
            if model.isBusy {
                HStack(spacing:12) {
                    if model.codeOptions.isEmpty { ProgressView().tint(Paint.mint) }
                    Text(model.status).font(.headline).multilineTextAlignment(.center)
                }.frame(maxWidth:.infinity,minHeight:52).glassPanel()
                ForEach(model.codeOptions) { mac in
                    Button { model.selectInvitation(mac) } label: {
                        Label("Mac · " + mac.tag, systemImage:"laptopcomputer").font(.headline)
                            .frame(maxWidth:.infinity,minHeight:48).glassPanel()
                    }
                }
                Button("Отмена"){model.stop()}.frame(minHeight:44)
            } else {
                let paired = model.pairedName != nil
                Button { if paired { model.connect() } else { model.scanner = true } } label: {
                    Label(paired ? "Рабочий стол" : "Сканировать QR",systemImage:paired ? PhoneBiometry.device.symbol : "qrcode.viewfinder")
                        .font(.headline).frame(maxWidth:.infinity,minHeight:58)
                }.buttonStyle(BrightButton()).accessibilityIdentifier("home.primary")
                if !paired {
                    Button(action:model.openCode) {
                        Label("Ввести код",systemImage:"number.square").font(.headline)
                            .frame(maxWidth:.infinity,minHeight:50).glassPanel()
                    }.accessibilityIdentifier("home.code").accessibilityHint("Восемь цифр с Mac без камеры")
                }
                Label("\(PhoneBiometry.device.name) и сквозное шифрование",systemImage:"lock.fill")
                    .font(.footnote.weight(.medium)).foregroundStyle(Paint.quiet)
            }
        }
    }
}

struct CircleIcon: View {
    let symbol: String
    var body: some View {
        Image(systemName:symbol).font(.system(size:17,weight:.semibold)).foregroundStyle(.white)
            .frame(width:44,height:44).background(.white.opacity(0.08),in:Circle())
            .overlay(Circle().stroke(.white.opacity(0.1)))
    }
}
struct BrightButton: ButtonStyle {
    func makeBody(configuration:Configuration) -> some View {
        configuration.label.foregroundStyle(Paint.ink)
            .background(Paint.action,in:RoundedRectangle(cornerRadius:19,style:.continuous))
            .opacity(configuration.isPressed ? 0.79:1).contentShape(Rectangle())
    }
}
extension View {
    func glassPanel() -> some View {
        background(Paint.glass.opacity(0.68),in:RoundedRectangle(cornerRadius:21,style:.continuous))
            .overlay(RoundedRectangle(cornerRadius:21,style:.continuous).stroke(.white.opacity(0.08)))
    }
}

private struct DeviceArt: View {
    private var outline: LinearGradient {
        LinearGradient(colors:[.white,Paint.cyan.opacity(0.75),Color.blue.opacity(0.68)],startPoint:.topLeading,endPoint:.bottomTrailing)
    }
    var body: some View {
        ZStack {
            ForEach([188,252,322],id:\.self) { side in
                Circle().stroke(Paint.cyan.opacity(0.13),lineWidth:1).frame(width:CGFloat(side))
            }
            Circle().fill(Paint.cyan.opacity(0.21)).frame(width:185,height:185).blur(radius:42)
            VStack(spacing:0) {
                ZStack {
                    RoundedRectangle(cornerRadius:16,style:.continuous)
                        .fill(LinearGradient(colors:[Color(red:0.11,green:0.32,blue:0.54),Paint.base],startPoint:.bottomLeading,endPoint:.topTrailing))
                        .overlay(RoundedRectangle(cornerRadius:16,style:.continuous).stroke(outline,lineWidth:3.5))
                    HStack(spacing:5) {
                        ForEach(Array([8,17,30,19,49,67,34,21,39,22,10].enumerated()),id:\.offset) { _,n in
                            Capsule().fill(Paint.action).frame(width:6,height:CGFloat(n))
                        }
                    }.shadow(color:Paint.mint.opacity(0.55),radius:12)
                }.frame(width:217,height:140)
                Capsule().fill(outline).frame(width:258,height:7).offset(y:1)
            }.offset(x:-10)
            ZStack {
                RoundedRectangle(cornerRadius:15).fill(Paint.navy)
                RoundedRectangle(cornerRadius:15).stroke(outline,lineWidth:3)
                Capsule().fill(Paint.base).frame(width:22,height:5).offset(y:-43)
                Circle().fill(Paint.mint).frame(width:34,height:34)
                Image(systemName:"mic.fill").font(.system(size:17)).foregroundStyle(Paint.ink)
                Capsule().fill(.white.opacity(0.7)).frame(width:22,height:2).offset(y:47)
            }.frame(width:58,height:111).offset(x:98,y:37).shadow(color:.black.opacity(0.3),radius:10,y:8)
        }
        .frame(width:330,height:230)
        .modifier(ScaleArt())
        .accessibilityHidden(true)
    }
}
private struct ScaleArt:ViewModifier {
    func body(content:Content) -> some View {
        GeometryReader { g in
            content.scaleEffect(min(g.size.width / 330,g.size.height / 230))
                .position(x:g.size.width/2,y:g.size.height/2)
        }
    }
}

private struct AppVersionRow: View {
    private let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "—"
    private let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "—"

    var body: some View {
        LabeledContent {
            Text("Версия \(version) · сборка \(build)")
                .monospacedDigit()
                .textSelection(.enabled)
        } label: {
            Label("SkyPort", systemImage: "waveform")
                .fontWeight(.semibold)
        }
        .accessibilityElement(children: .combine)
    }
}

private struct Preferences: View {
    @Environment(\.dismiss) var dismiss
    @ObservedObject var model: CallModel
    @State private var revoke = false
    @State private var replace = false
    var body: some View {
        NavigationStack {
            List {
                Section("Ваш Mac") {
                    Label(model.pairedName ?? "Мой Mac",systemImage:"laptopcomputer")
                    Picker("Связь",selection:$model.mode) {
                        ForEach(RouteMode.allCases) { mode in Text(mode.title).tag(mode) }
                    }
                }
                Section {
                    Text("В автоматическом режиме SkyPort сначала проверит прямое соединение, затем ваш сервер. «Через интернет» позволяет проверить сервер даже дома.")
                }
                Section {
                    Button { model.replaceMac(byCode:true) } label: {
                        Label("Ввести код",systemImage:"number.square")
                    }.accessibilityIdentifier("settings.code").accessibilityHint("Привязать Mac по восьми цифрам")
                    Button { replace = true } label: {
                        Label("Сканировать новый QR-код",systemImage:"qrcode.viewfinder")
                    }
                    Button("Забыть Mac",role:.destructive){revoke = true}
                } footer: {
                    Text("Чтобы отозвать доступ потерянного iPhone, откройте SkyPort на Mac и нажмите «Отозвать доступ».")
                }
                AudioCheck()
                Section("Конфиденциальность") {
                    Label("\(PhoneBiometry.device.name) при каждом подключении", systemImage: PhoneBiometry.device.symbol)
                    Label("Ключ доступен только на этом iPhone",systemImage:"key.fill")
                    Label("Запись звонков не ведётся",systemImage:"record.circle")
                }
                Section { AppVersionRow() }
            }
            .navigationTitle("Настройки")
            .toolbar { ToolbarItem(placement:.confirmationAction){Button("Готово"){dismiss()}} }
            .alert("Забыть Mac?",isPresented:$revoke) {
                Button("Удалить ключ",role:.destructive){model.forget()}
                Button("Отмена",role:.cancel){}
            } message: {Text("Для привязки понадобится новый QR или восьмизначный код.")}
            .alert("Привязать Mac заново?",isPresented:$replace) {
                Button("Продолжить"){
                    model.replaceMac(byCode:false)
                }
                Button("Отмена",role:.cancel){}
            } message:{Text("После успешной привязки прежний ключ будет удалён с iPhone.")}
        }
    }
}
private struct Instructions: View {
    @Environment(\.dismiss) var dismiss
    var body: some View {
        NavigationStack {
            List {
                Section { AppVersionRow() }
                Section("1. Подготовьте Mac") {
                    Text("Откройте SkyPort. Разрешите запись экрана и универсальный доступ, установите SkyPort Mic. Оставьте Mac включённым и разблокированным.")
                    Text("В ChatGPT проверьте, что Skydive настроен, а для открытия выбрано ⌃Пробел.")
                }
                Section("2. Привяжите iPhone") {
                    Text("Подключите оба устройства к одной сети. На Mac нажмите «Показать QR» или «Новый QR». Отсканируйте QR или выберите «Ввести код», введите или вставьте восемь цифр и подтвердите привязку. Оба кода действуют две минуты. Подтвердите вход на iPhone (\(PhoneBiometry.device.name)). Новая привязка заменит предыдущий телефон.")
                }
                Section("Без камеры") {
                    Text("Если iPhone уже привязан, нажмите значок ползунков → «Ввести код». При нескольких Mac выберите метку из окна с QR. Копирование на Mac переносит только цифры. Если они не появились в буфере iPhone, наберите их вручную.")
                    Text("После пяти попыток можно обновить коды на Mac или использовать QR. Для привязки нужна общая локальная сеть. После этого рабочий стол доступен и через интернет.")
                }
                Section("3. Управляйте курсором") {
                    Text("Нажмите «Рабочий стол». В режиме «Тачпад» ведите пальцем в любой части рамки. Двигайтесь медленнее для точного наведения. Бирюзовое кольцо показывает положение курсора на Mac.")
                    Text("Один тап нажимает левую кнопку в позиции курсора. Тап двумя пальцами нажимает правую. Два быстрых тапа одним пальцем дают двойной клик.")
                    Text("Наведите курсор на нужное окно и ведите двумя пальцами вместе. Страница движется вслед за пальцами. Чтобы остановить инерцию, коснитесь экрана.")
                    Text("Проведите тремя пальцами влево для следующего экрана или вправо для предыдущего. При одном дисплее переключаются рабочие столы macOS, при нескольких — дисплеи Mac. Выбор можно изменить в меню «•••».")
                    Text("Разведите пальцы для увеличения. Кнопка «1×» приближает экран, повторное нажатие возвращает его целиком. В режиме тачпада картинка сдвигается заранее, когда курсор приближается к краю.")
                }
                Section("Если сотовая связь прерывается") {
                    Text("При смене сети SkyPort немного подождёт подключения. Во время просмотра Mac подбирает качество по скорости связи.")
                    Text("Если изображение задержалось, управление встанет на паузу. Дождитесь свежего кадра. Проверьте результат последнего действия перед повторным нажатием.")
                    Text("Для восстановления просмотра нужна сборка 20 или новее на обоих устройствах. Если соединение закрылось, снова нажмите «Рабочий стол». При работе Skydive защита от обрыва остаётся включённой.")
                }
                Section("Если через интернет трудно прочитать текст") {
                    Text("Увеличьте нужное место и остановите прокрутку. Когда загрузится чёткое изображение, вся видимая область обновится сразу. Чем меньше область, тем быстрее она обычно загружается. На очень медленной связи это может занять десятки секунд.")
                    Text("Для этого режима нужна сборка 21 или новее на обоих устройствах. Он включается автоматически при работе с удалённым рабочим столом до запуска Skydive.")
                }
                Section("Как выделять и переносить") {
                    Text("В режиме «Тачпад» наведите курсор на свободное место рядом с папками и поднимите палец. Снова коснитесь тачпада, дождитесь вибрации и ведите по диагонали. Отпустите, когда рамка охватит нужные папки.")
                    Text("Наведите курсор на значок одной из выделенных папок. Снова удержите палец и ведите к месту назначения. Жёлтое кольцо показывает, куда перемещается курсор. Отпустите для переноса.")
                    Text("В режиме «Прямое касание» удерживайте сам объект около половины секунды. Ведите для переноса или отпустите на месте для правого клика. Чтобы сдвинуть увеличенную картинку, ведите без задержки.")
                    Text("Если цель за краем увеличенного кадра, задержите палец у нужного края. Когда появится цель, сдвиньте палец от края и отпустите над ней.")
                    Text("Чтобы прервать перетаскивание, добавьте второй палец и поднимите оба. При прерывании SkyPort пытается вернуть указатель в исходную точку и отпускает кнопку. Проверьте результат на экране.")
                }
                Section("Клавиатура и режимы") {
                    Text("Для ввода нажмите в поле на Mac, затем нажмите значок клавиатуры. Печатайте на любом языке. Речь при открытии клавиатуры отключается.")
                    Text("Когда появится замок и надпись «Защищённое поле», наберите один символ и проверьте, появилась ли точка. Вводите вручную. Вставка и сочетания клавиш отключены. Для подтверждения нажмите кнопку в окне Mac.")
                    Text("Если поле изменилось, выберите его заново и нажмите «Проверить». При надписи «Введите на Mac» или если точка не появилась, завершите ввод на самом компьютере. SkyPort не повторяет пропущенные клавиши.")
                    Text("Для сочетания выберите ⇧, ⌃, ⌥ или ⌘ и нажмите нужную клавишу. Подсветка гаснет после одного нажатия. При удержании стрелок или удаления включается повтор.")
                    Text("В меню из четырёх квадратов можно сменить режим мыши и выбрать команды ⌘A, ⌘C, ⌘V, отмену, навигацию и F1–F12. ⌘V вставляет из буфера Mac. Значок вставки рядом с ⌘V отправляет с iPhone одну строку до 240 знаков.")
                    Text("Сверните клавиатуру кнопкой слева, чтобы оставить только клавиши Mac. Кнопка ⌄ закроет всю панель. Пока Skydive не запущен, у рабочего стола нет таймера. Если свернуть приложение или заблокировать устройство, сеанс завершится.")
                    Text("В меню «•••» можно сменить дисплей или режим. В «Прямом касании» тап даёт левый клик под пальцем. Для правого клика удержите и отпустите палец на месте.")
                    Text("Сведите или разведите два пальца для масштаба. Ведите их вместе, чтобы прокрутить содержимое под ними. Смахните тремя вбок для смены экрана. В режиме «Только просмотр» ввод на Mac выключен. Для быстрого изменения масштаба в этих двух режимах коснитесь экрана дважды.")
                }
                Section("Экран и поворот") {
                    Text("Кнопка с двумя стрелками разворачивает видео на весь экран. Масштаб и выбранный участок сохраняются при повороте и смене дисплея iPhone. Чтобы вернуться, нажмите встречные стрелки.")
                    Text("Плавающая панель уходит с пути курсора. Для ручного переноса нажмите стрелку вверх или вниз. В меню ••• можно свернуть панель и выбрать дисплей Mac. Чтобы вернуть кнопки, нажмите на полупрозрачное «•••». Во время звонка красная кнопка остановки остаётся под рукой.")
                    Text("На полусложенном Duo кнопки и тачпад находятся под видео или справа от него. При вводе текста в широком окне справа остаётся тачпад. Жесты работают на нём и на самом видео. После закрытия клавиатуры полноэкранное видео занимает обе половины.")
                }
                Section("4. Позвоните") {
                    Text("В настройках SkyPort можно на 8 секунд проверить звук iPhone без запуска Skydive.")
                    Text("Удерживайте микрофон или включите «Без рук». Надпись «Звук на SkyPort Mic» означает, что звук попал на виртуальный микрофон. Распознавание речи проверьте по ответу Skydive. Значок динамика загорается, когда iPhone получает звук с Mac. Если в Skydive выбран текст, нажмите «Включить голос» один раз. Дождитесь надписи «Голос».")
                }
                Section("Пауза по лимиту") {
                    Text("Если окно Skydive скрыто, нажмите «Показать Skydive». Микрофон останется выключенным, пока не будут подтверждены режим и вход звука. Если за 20 секунд связь с голосовым режимом не восстановится, SkyPort завершит управляемый сеанс. В текстовом режиме и на паузе действуют обычные таймеры.")
                    Text("При паузе передача речи выключается. Чтобы возобновить расход лимита, наведите курсор на «Continue» и коснитесь экрана. В режиме «Прямое касание» нажмите саму кнопку. Если после этого остался «Текст», нажмите «Включить голос», дождитесь надписи «Голос» и включите микрофон. В меню «•••» можно выбрать «Продолжить с голосом» и подтвердить оба действия сразу.")
                    Text("Можно остановить сеанс красной кнопкой. Таймеры защиты продолжают работать во время паузы. Для недельного и пятичасового лимита могут появиться два отдельных запроса.")
                }
                Section("Остановка") {
                    Text("Нажмите красную кнопку и дождитесь подтверждения. При сворачивании приложения или потере видео Mac завершит управляемый процесс. Если связь оборвалась, проверьте результат после восстановления сети.")
                    Text("Пока Skydive открыт, он может расходовать лимит даже при выключенном микрофоне. Доступную длительность можно изменить на Mac.")
                }
            }.navigationTitle("Как пользоваться")
            .toolbar { ToolbarItem(placement:.confirmationAction){Button("Готово"){dismiss()}} }
        }
    }
}
private struct ScanView: View {
    @ObservedObject var model: CallModel
    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            Scanner(found:{model.scanned($0)}, failure:{message in
                model.scanner = false
                DispatchQueue.main.asyncAfter(deadline:.now()+0.48){model.issue = message}
            }).ignoresSafeArea()
            GeometryReader { area in
                let space = DisplaySpace(area)
                let safe = space.safe
                let image = space.division?.first ?? safe
                let panel = space.division?.second ?? safe
                let split = space.division != nil
                let short = panel.height < 475
                let length = max(80, min(332, image.width-54, image.height-(split ? 42 : short ? 155 : 226)))
                RoundedRectangle(cornerRadius: 22).stroke(Paint.mint, lineWidth: 3)
                    .frame(width: length, height: length)
                    .position(x: image.midX, y: image.midY)
                    .accessibilityHidden(true).allowsHitTesting(false)
                VStack(spacing: 8) {
                    HStack {
                        Text("Привязка Mac").font(short ? .headline : .title2.bold()).lineLimit(1).minimumScaleFactor(0.78)
                        Spacer()
                        Button { model.scanner = false } label: { CircleIcon(symbol: "xmark") }
                            .accessibilityLabel("Закрыть")
                    }.padding(.horizontal, 12).padding(.vertical, 5)
                        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 20))
                    Spacer(minLength: 0)
                    Button(action:model.enterInsteadOfScanning) {
                        Label("Ввести код",systemImage:"number.square").font(.headline)
                            .padding(.horizontal,18).frame(minHeight:44)
                            .background(.ultraThinMaterial,in:Capsule())
                    }.accessibilityIdentifier("scanner.code")
                    Text(short ? "Наведите камеру на QR-код SkyPort." : "Наведите камеру на QR-код\nв окне SkyPort на Mac.")
                        .font(.headline).multilineTextAlignment(.center).padding(short ? 10 : 15)
                        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 18))
                }
                .frame(maxWidth: 540)
                .dynamicTypeSize(...DynamicTypeSize.xxLarge)
                .inRegion(panel.padded(short ? 8 : 16))
            }
        }
    }
}
