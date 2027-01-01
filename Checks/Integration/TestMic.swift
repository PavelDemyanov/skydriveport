// A silent playback sink and synthetic microphone. No physical input or output.
import CallCore
import Foundation
final class CallAudioIO {
    var onMicPacket: ((AudioPacket)->Void)?
    var onInterrupted: (() -> Void)?
    var onReady: (() -> Void)?
    var onRepair: (() -> Void)?
    var onProblem: ((String)->Void)?
    static var interruptNextPreflight = false
    var timer: Timer?
    var open=false
    var counter: UInt32=0
    var received=0
    private let tone = (0..<480).map { Int16(1600.0 * sin(2 * Double.pi * 500 * Double($0) / 24000)) }
    func start() throws {
        DispatchQueue.main.asyncAfter(deadline:.now()+0.20) { [weak self] in
            guard let self, self.timer != nil else { return }
            if Self.interruptNextPreflight {
                Self.interruptNextPreflight = false
                self.onProblem?("Тест недоступного звука.")
            } else { self.onReady?() }
        }
        timer = Timer.scheduledTimer(withTimeInterval:0.02,repeats:true) { [weak self] _ in
            guard let self, self.open else {return}
            self.counter &+= 1
            self.onMicPacket?(AudioPacket(sequence:self.counter,samples:self.tone))
        }
    }
    func clearPlayback() {}
    func play(_ packet:AudioPacket) { received+=1 }
    func transmit(_ value:Bool) { open=value }
    func stop() { open=false; timer?.invalidate();timer=nil }
}
