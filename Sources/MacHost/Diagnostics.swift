import AppKit
import CallCore
import SwiftUI
import CryptoKit
import Network
import os

/// This self-test never acquires the user's pairing key. Its two temporary endpoints
/// exchange one encrypted synthetic block each, with an independent random meeting.
private final class LinkCheck: @unchecked Sendable {
    private let queue = DispatchQueue(label:"skyport.diagnostics")
    private let mac: CallLink
    private let phone: CallLink
    private let key = SymmetricKey(size:.bits256)
    private var completion:CheckedContinuation<Int?, Never>?
    private var began = 0.0
    private var joined = false
    private var phoneReady = false
    private var sent = false
    init(config: RelayConfig) {
        let id = Relay.meetingID(for:.generate())
        mac = .relay(config,role:.mac,meetingID:id)
        phone = .relay(config,role:.phone,meetingID:id)
    }
    func measure() async -> Int? {
        await withCheckedContinuation { reply in
            queue.async {
                self.completion = reply
                self.watch(self.mac)
                self.queue.asyncAfter(deadline:.now()+10) { self.finish(nil) }
            }
        }
    }
    private func watch(_ link:CallLink) {
        link.connection.stateUpdateHandler = { [weak self,weak link] status in
            guard let self,let link,self.completion != nil else { return }
            switch status {
            case .ready:
                self.pump(link)
                if link === self.mac { self.watch(self.phone) }
                else { self.phoneReady=true; self.trySend() }
            case .failed, .waiting, .cancelled: self.finish(nil)
            default: break
            }
        }
        link.start(queue:queue)
    }
    private func trySend() {
        guard joined,phoneReady,!sent else { return }
        sent = true
        began = ProcessInfo.processInfo.systemUptime
        send(mac,pattern:0xC5)
    }
    private func send(_ link:CallLink,pattern:UInt8) {
        guard let data=try? ChaChaPoly.seal(Data(repeating:pattern,count:32_768),using:key).combined else { return finish(nil) }
        link.send(data) { [weak self] failure in if failure != nil { self?.finish(nil) } }
    }
    private func pump(_ link:CallLink) {
        link.receive { [weak self,weak link] packet in
            guard let self,let link,self.completion != nil else { return }
            if packet.isClosed { return self.finish(nil) }
            if link === self.mac, packet.text == Relay.joinedMessage {
                self.joined=true
                self.trySend()
            } else if let bytes=packet.bytes {
                let pattern:UInt8 = link === self.mac ? 0xA8 : 0xC5
                guard self.sent, bytes.count == 32_768+28, let box=try? ChaChaPoly.SealedBox(combined:bytes),
                      let plain=try? ChaChaPoly.open(box,using:self.key),
                      plain==Data(repeating:pattern,count:32_768) else {return self.finish(nil)}
                if link === self.phone { self.send(link,pattern:0xA8) }
                else { return self.finish(Int((ProcessInfo.processInfo.systemUptime-self.began)*1000)) }
            }
            self.pump(link)
        }
    }
    private func finish(_ elapsed:Int?) {
        guard let reply=completion else {return}
        completion=nil
        mac.cancel()
        phone.cancel()
        reply.resume(returning:elapsed)
    }
}

private struct SampleCounts {
    var count=0
    var keyframe=false
    var first:TimeInterval?
    var last:TimeInterval?
}
/// Only SkyPort's own window. No capture of the desktop or system audio, no recording,
/// no connection from the encoder to the relay.
private func localVideo(_ id:CGWindowID) async -> Bool {
    let source=ScreenCapture()
    let encoder=VideoEncoder()
    let counts=OSAllocatedUnfairLock(initialState:SampleCounts())
    source.onVideo={ [weak encoder] buffer,stamp in encoder?.encode(buffer,time:stamp) }
    encoder.onPacket={ packet, _, _ in
        counts.withLock {
            let time=ProcessInfo.processInfo.systemUptime
            $0.keyframe = $0.keyframe || packet.isKeyframe && packet.parameterSets.count >= 2
            $0.count += 1
            if $0.first == nil { $0.first=time }
            $0.last=time
        }
    }
    do {
        try await source.start(display:nil,remote:false,ownWindow:id)
        try await Task.sleep(nanoseconds:2_500_000_000)
    } catch { await source.stop(); encoder.stop(); return false }
    await source.stop()
    encoder.stop()
    return counts.withLock { state in
        guard let first=state.first,let last=state.last else { return false }
        return state.count >= 2 && state.keyframe && last-first > 0.5
    }
}
@MainActor
private final class ProbeState: ObservableObject {
    @Published var video:Bool?
    @Published var mic:Bool?
    @Published var network:Bool?
    @Published var detail = "Проверяю соединение…"
    func run(internet:Bool,permission:Bool) async {
        let panel = NSApp.windows.first { $0.isVisible && $0.title == "SkyPort" && $0.windowNumber > 0 }
        let audioCheck = Task.detached(priority:.utility) { PhoneMicOutput.verifySilentOutput() }
        if permission, let panel { video = await localVideo(CGWindowID(panel.windowNumber)) }
        else { video=false }
        mic = await audioCheck.value
        if Task.isCancelled {return}
        if !internet { detail="Интернет выключен"; network=false; return }
        guard let cfg=try? SettingsStore.relay() else { detail="Сервер не настроен"; network=false;return }
        if let ms = await LinkCheck(config:cfg).measure() {
            detail = "64 КБ в обе стороны за \(max(1,ms)) мс"
            network = ms < 1500
            if ms >= 1500 { detail += ". Медленный канал, качество видео снижено." }
        } else { detail="Сервер не ответил. Проверьте сеть и токен."; network=false }
    }
}
struct DiagnosticsView:View {
    @ObservedObject var model:HostModel
    @StateObject private var state=ProbeState()
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        VStack(alignment:.leading,spacing:17) {
            Text("Проверка SkyPort").font(.title2.bold())
            Text("Для видео используется только окно SkyPort. На сервер отправляются тестовые данные. Skydive не запускается.").foregroundStyle(.secondary)
                .fixedSize(horizontal:false,vertical:true)
            line("Локальная служба",model.listening,model.listening ? "Готова к привязке и звонкам" : "Проверьте фоновую службу")
            line("Экран и видео",state.video,state.video == true ? "Получены новые кадры H.264" : state.video == nil ? "Проверяю кодирование…" : "Проверьте запись экрана и перезапустите SkyPort.")
            line("Управление Mac",model.hasKeys,model.hasKeys ? "Управление разрешено" : "Разрешите управление в настройках macOS.")
            line("SkyPort Mic",state.mic,state.mic == true ? "Выход подтверждён на 32 пакетах тишины" : state.mic == nil ? "Проверяю выход без смены входа…" : "Проверьте SkyPort Mic и настройки звука.")
            line("Сервер",state.network,state.detail)
            HStack { Spacer();Button("Закрыть"){dismiss()}.keyboardShortcut(.defaultAction) }
        }.frame(width:380).padding(24)
            .task { await state.run(internet:model.internet && model.service,permission:model.hasScreen) }
    }
    private func line(_ title:String,_ result:Bool?,_ detail:String)->some View {
        HStack(spacing:12){
            Group {
                if let result {
                    Image(systemName:result ? "checkmark.circle.fill":"exclamationmark.triangle.fill")
                        .font(.title3).foregroundStyle(result ? .mint:.orange)
                } else { ProgressView().controlSize(.small) }
            }.frame(width:24)
            VStack(alignment:.leading,spacing:3){
                Text(title).fontWeight(.semibold)
                Text(detail).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
            }
        }
    }
}
