import AVFoundation
import SwiftUI

/// A local test with the same audio path as a call. No network object, no
/// credential, no file and no transmission callback. Output is silence.
@MainActor
private final class LocalCheck: ObservableObject {
    @Published var prompt = ""
    @Published var busy = false
    @Published var passed = false
    private var audio: CallAudioIO?
    private var task: Task<Void,Never>?
    private var began = false
    private var recovered = false

    func begin() {
        guard !busy else { return }
        busy = true
        prompt = "Запрашиваю доступ к микрофону…"
        passed = false
        began = false
        recovered = false
        task = Task { [weak self] in
            let granted = await AVAudioApplication.requestRecordPermission()
            guard let self, !Task.isCancelled, self.busy else { return }
            guard granted else { return self.end("Разрешите микрофон в настройках iPhone.") }
            let audio = CallAudioIO()
            self.audio = audio
            audio.onInterrupted = { [weak self,weak audio] in
                DispatchQueue.main.async {
                    guard let self, let audio, self.audio === audio else { return }
                    self.end("Проверку прервал другой источник звука.")
                }
            }
            audio.onProblem = { [weak self,weak audio] message in
                DispatchQueue.main.async {
                    guard let self, let audio, self.audio === audio else { return }
                    self.end(message)
                }
            }
            audio.onReady = { [weak self] in self?.began = true }
            audio.onRepair = { [weak self] in self?.recovered = true }
            do { try audio.start() }
            catch { return self.end("Не удалось открыть микрофон и выход звука.") }
            for n in (1...8).reversed() {
                guard !Task.isCancelled, self.audio === audio else { return }
                self.prompt = "Проверяю звук… \(n) с"
                do { try await Task.sleep(nanoseconds:1_000_000_000) } catch { return }
            }
            guard !Task.isCancelled, self.audio === audio else { return }
            self.passed = self.began && !self.recovered
            self.end(self.passed ? "Микрофон и выход звука работали 8 секунд без перезапуска."
                                 : "Работа звука прерывалась. Проверьте гарнитуру и повторите тест.")
        }
    }

    func end(_ message:String = "") {
        guard busy else { return }
        task?.cancel()
        task = nil
        audio?.stop()
        audio = nil
        busy = false
        prompt = message
    }
}

struct AudioCheck: View {
    @StateObject private var check = LocalCheck()
    @Environment(\.scenePhase) private var scene

    var body: some View {
        Section {
            Button {
                if check.busy { check.end() }
                else if scene == .active { check.begin() }
            } label: {
                Label(check.busy ? "Прервать проверку" : "Проверить звук iPhone",
                      systemImage:check.busy ? "stop.circle" : "waveform")
            }
            if !check.prompt.isEmpty {
                Label(check.prompt,systemImage:check.busy ? "clock" :
                    check.passed ? "checkmark.circle.fill" : "exclamationmark.triangle")
                    .font(.subheadline)
                    .foregroundStyle(check.busy ? Color.secondary : check.passed ? Color.mint : Color.orange)
                    .fixedSize(horizontal:false,vertical:true)
            }
        } header: {
            Text("Проверка без Skydive")
        } footer: {
            Text("Тест на 8 секунд включает микрофон и выводит тишину. Звук остаётся на iPhone и не сохраняется.")
        }
        .onChange(of:scene) { _,state in if state != .active { check.end() } }
        .onDisappear { check.end() }
    }
}
