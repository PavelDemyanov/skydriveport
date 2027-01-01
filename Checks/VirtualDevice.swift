// Smoke test with zero-valued packets, no changes to system input or output,
// no microphone recording and no real Skydive commands.
import Foundation
import CallCore
import HostPolicy

@main
struct SilenceTest {
    static func main() throws {
        let before = AudioDevices.defaultInput()
        let speaker = AudioDevices.defaultOutput()
        guard let micID = AudioDevices.find(named:PhoneMicOutput.deviceName),
              AudioDevices.inputs().contains(micID) else { print("SkyPort Mic missing"); exit(2) }
        let output = PhoneMicOutput()
        try output.start()
        for seq:UInt32 in 0..<45 {
            guard output.isRouted(to:micID) else { output.stop(); print("Wrong output route"); exit(4) }
            output.receive(AudioPacket(sequence:seq,samples:[Int16](repeating:0,count:480)))
            usleep(20_000)
        }
        let snapshot = output.snapshot()
        output.silence()
        output.stop()
        guard PhoneMicOutput.verifySilentOutput(), !output.isRouted(to:micID),
              snapshot.engineRunning, snapshot.stats.renderCalls > 10, snapshot.stats.packets == 45,
              snapshot.stats.phoneRendersWithSound == 0,
              before == AudioDevices.defaultInput(), speaker == AudioDevices.defaultOutput()
        else { print("Device verification failed"); exit(3) }
        print("PASS SkyPort Mic, \(snapshot.stats.packets) silent packets, \(snapshot.stats.renderCalls) pulls, system audio unchanged")
    }
}
