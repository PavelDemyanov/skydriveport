import SwiftUI
import Combine
import CallCore
import PairKit
import ServiceManagement

private let sea = Color(red:0.03,green:0.71,blue:0.61)
private let azure = Color(red:0.16, green:0.43, blue:0.98)

struct MacDashboard: View {
    @ObservedObject var model: HostModel
    @State private var relaySheet = false
    @State private var diagnosis = false
    @State private var checkedAtStartup = false
    @State private var revoke = false
    @State private var confirmMic = false
    private let tick = Timer.publish(every:1.5, on:.main, in:.common).autoconnect()
    var body: some View {
        VStack(spacing: 0) {
            header
            VStack(spacing: 13) {
                group {
                    settingsRow("power","Фоновая служба",model.service ? "Рабочий стол и звонки с привязанного iPhone" : "Все подключения закрыты") {
                        Toggle("",isOn:Binding(get:{model.service},set:model.setService)).toggleStyle(.switch).labelsHidden().accessibilityLabel("Фоновая служба")
                    }
                    Divider()
                    settingsRow("arrow.clockwise","Автозапуск",model.pendingLogin ? "Разрешите в настройках macOS" : "После входа в учётную запись macOS") {
                        if model.pendingLogin { Button("Открыть"){ SMAppService.openSystemSettingsLoginItems() } }
                        else { Toggle("",isOn:Binding(get:{model.login},set:model.setLogin)).toggleStyle(.switch).labelsHidden().accessibilityLabel("Автозапуск") }
                    }
                    Divider()
                    settingsRow("globe","Через интернет",model.relayText) {
                        Button { relaySheet = true } label: { Image(systemName:"slider.horizontal.3") }.help("Настроить сервер").disabled(model.inCall)
                        Toggle("",isOn:Binding(get:{model.internet},set:model.setInternet)).toggleStyle(.switch).labelsHidden().accessibilityLabel("Через интернет")
                    }
                }
                group {
                    settingsRow("timer","Лимит сеанса","Отсчёт начинается при запуске Skydive") {
                        Picker("",selection:$model.minutes) {
                            ForEach([3,5,10,15,30,60], id:\.self) { Text("\($0) мин").tag($0) }
                        }.labelsHidden().frame(width:95).disabled(model.inCall)
                        .onChange(of:model.minutes) { SettingsStore.minutes = model.minutes }
                    }
                    Divider()
                    settingsRow("mic.slash","Пауза в речи","Остановить Skydive, если нет голоса") {
                        Picker("",selection:$model.idle) {
                            ForEach([1,2,5,10], id:\.self) { Text("\($0) мин").tag($0) }
                        }.labelsHidden().frame(width:95).disabled(model.inCall)
                        .onChange(of:model.idle) { SettingsStore.idle = model.idle }
                    }
                }
                group {
                    permission("display","Экран и системный звук",model.hasScreen,"Разрешить"){model.request(false)}
                    Divider()
                    permission("accessibility",ProcessInfo.processInfo.operatingSystemVersion.majorVersion >= 27 ? "Управление Mac и доступ к данным" : "Универсальный доступ",model.hasKeys,"Разрешить"){model.request(true)}
                    Divider()
                    permission("waveform","SkyPort Mic",model.hasMic,model.installing ? "Установка…" : "Установить"){confirmMic = true}
                }
                if let notice = model.notice {
                    HStack { Image(systemName:"exclamationmark.triangle.fill").foregroundStyle(.orange); Text(notice).font(.callout); Spacer()
                        Button { model.notice = nil } label: { Image(systemName:"xmark") }.buttonStyle(.plain)
                    }
                } else if !model.inCall && !model.detail.isEmpty {
                    Text(model.detail).font(.callout).foregroundStyle(.secondary).frame(maxWidth:.infinity,alignment:.leading).lineLimit(2)
                }
                HStack {
                    if model.paired {
                        Button("Отозвать доступ",role:.destructive) { revoke = true }.buttonStyle(.plain).foregroundStyle(.red)
                    } else {
                        Label("Тайм-аут видео · 3 с",systemImage:"shield.lefthalf.filled").font(.callout).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Проверить") { diagnosis=true }
                        .disabled(model.inCall || model.qr != nil || model.installing)
                        .help("Проверить видео и двустороннюю связь с сервером без запуска Skydive")
                    Menu {
                        Button("Обновить статус") { model.refresh() }
                        Button("Перезапустить SkyPort") {
                            let restart = Process()
                            restart.executableURL = URL(fileURLWithPath:"/usr/bin/open")
                            restart.arguments = ["-n",Bundle.main.bundlePath,"--args","--show"]
                            try? restart.run()
                            NSApp.terminate(nil)
                        }.disabled(model.inCall)
                        Button("Выйти из SkyPort") { NSApp.terminate(nil) }.keyboardShortcut("q")
                    } label: { Text("Ещё") }.fixedSize()
                }
            }.padding(.horizontal,22).padding(.vertical,17)
        }
        .frame(width:530).background(Color(nsColor:.windowBackgroundColor))
        .onReceive(tick) { _ in
            if NSApp.windows.contains(where: { $0.isVisible && $0.title == "SkyPort" }) { model.refresh() }
        }
        .onAppear {
            if !checkedAtStartup && CommandLine.arguments.contains("--check-link") {
                checkedAtStartup=true
                DispatchQueue.main.asyncAfter(deadline:.now()+0.8) {
                    if !model.inCall && model.qr == nil { diagnosis=true }
                }
            }
        }
        .onChange(of:model.inCall){ if model.inCall { diagnosis=false } }
        .sheet(isPresented:$diagnosis){ DiagnosticsView(model:model) }
        .sheet(isPresented:$relaySheet){RelayEditor(model:model)}
        .sheet(isPresented:Binding(get:{model.qr != nil},set:{if !$0 { model.hideCode() }})) { code }
        .alert("Отключить iPhone?",isPresented:$revoke) {
            Button("Отозвать", role:.destructive){ model.server.revoke() }
            Button("Отмена", role:.cancel){}
        } message: {Text("Звонок завершится. Для привязки понадобится новый QR или восьмизначный код.")}
        .alert("Установить SkyPort Mic?",isPresented:$confirmMic) {
            Button("Установить"){model.installMic()}
            Button("Отмена",role:.cancel){}
        } message:{Text("Установится виртуальный микрофон для всех пользователей Mac. Звук ненадолго прервётся. Сначала завершите запись и звонки. macOS запросит права администратора.")}
    }
    private var header: some View {
        VStack(alignment:.leading,spacing:15){
            HStack(spacing:9) {
                Image(systemName:"waveform").font(.system(size:16,weight:.bold)).foregroundStyle(.mint)
                Text("SkyPort").font(.system(size:17,weight:.semibold,design:.rounded))
                if let version = Bundle.main.infoDictionary?["CFBundleVersion"] as? String {
                    Text("сборка \(version)").font(.caption).foregroundStyle(.white.opacity(0.72))
                }
                Spacer()
                Image(systemName:"lock.fill").foregroundStyle(.mint)
                Text("Сквозное шифрование").font(.caption).foregroundStyle(.white.opacity(0.82))
            }
            HStack(alignment:.center) {
                VStack(alignment:.leading,spacing:6) {
                    Text(model.summary).font(.system(size:23,weight:.semibold)).lineLimit(1).minimumScaleFactor(0.76)
                    HStack(spacing:6){
                        Circle().fill(!model.service ? .gray : model.inCall || model.paired && model.ready ? .mint : .orange).frame(width:7,height:7)
                        Text(model.paired ? "iPhone привязан" : "По QR или восьми цифрам").font(.callout).foregroundStyle(.white.opacity(0.84))
                    }
                }
                Spacer()
                if model.inCall {
                    Button("Остановить") { model.server.hangUp() }.buttonStyle(.borderedProminent).tint(.red).controlSize(.large)
                } else {
                    Button { model.showCode() } label: {
                        Label(model.paired ? "Новый QR" : "Показать QR", systemImage:"qrcode")
                            .fontWeight(.semibold).padding(.vertical,10).padding(.horizontal,14)
                            .foregroundStyle(Color(red:0.02,green:0.13,blue:0.21))
                            .background(.white.opacity(model.service && model.listening ? 1:0.5),in:Capsule())
                    }.buttonStyle(.plain).disabled(!model.service || !model.listening || model.phase != .idle)
                    .help("Показать QR и восьмизначный код")
                }
            }
        }.foregroundStyle(.white).padding(.horizontal,25).padding(.top,40).padding(.bottom,21)
            .background(LinearGradient(colors:[Color(red:0.055,green:0.094,blue:0.20),Color(red:0.06,green:0.25,blue:0.40)],startPoint:.leading,endPoint:.trailing))
    }
    private func group<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        VStack(spacing:0,content:content).padding(.horizontal,14)
            .background(Color(nsColor:.controlBackgroundColor),in:RoundedRectangle(cornerRadius:15))
            .overlay(RoundedRectangle(cornerRadius:15).stroke(.primary.opacity(0.065)))
    }
    private func settingsRow<Content: View>(_ symbol:String,_ title:String,_ subtitle:String,@ViewBuilder _ control:()->Content)->some View {
        HStack(spacing:12){
            Image(systemName:symbol).font(.system(size:15,weight:.medium)).frame(width:25).foregroundStyle(azure)
            VStack(alignment:.leading,spacing:2) {
                Text(title).fontWeight(.medium)
                if !subtitle.isEmpty { Text(subtitle).font(.system(size:11.5)).foregroundStyle(.secondary).lineLimit(2) }
            }
            Spacer(minLength:4)
            control()
        }.frame(minHeight:subtitle.isEmpty ? 38:51)
    }
    private func permission(_ symbol:String,_ title:String,_ done:Bool,_ button:String,_ action:@escaping ()->Void) -> some View {
        settingsRow(symbol,title,"") {
            if done { Label("Готово",systemImage:"checkmark.circle.fill").foregroundStyle(sea).font(.callout) }
            else { Button(button,action:action).disabled(model.installing || model.inCall) }
        }
    }
    @ViewBuilder private var code: some View {
        if let window = model.invitation, let image = model.qr {
            PairPanel(window: window, image: image, paired: model.paired, remaining: model.remainingCodes,
                      feedback: model.copyFeedback, enrolling: model.phase == .enrolling,
                      copy: model.copyCode, refresh: model.showCode, close: model.hideCode)
        }
    }
}

private struct RelayEditor: View {
    @ObservedObject var model: HostModel
    @State private var address = ""
    @State private var token = ""
    @State private var invalid = false
    @Environment(\.dismiss) var dismiss
    var body: some View {
        VStack(alignment:.leading,spacing:14) {
            Text("Свой сервер").font(.title2.bold())
            Text("Адрес и токен передаются телефону при привязке. Сервер видит объём трафика, но не содержимое звонка.").foregroundStyle(.secondary)
            TextField("Адрес сервера",text:$address)
            SecureField("Новый токен",text:$token)
            if invalid { Text("Проверьте HTTPS-адрес и токен сервера.").foregroundStyle(.red) }
            HStack { Spacer(); Button("Отмена"){dismiss()}; Button("Сохранить"){
                if model.setRelay(address,token) { dismiss() } else { invalid = true }
            }.keyboardShortcut(.defaultAction).disabled(token.isEmpty) }
        }.padding(24).frame(width:420).onAppear { address = model.relayAddress }
    }
}
