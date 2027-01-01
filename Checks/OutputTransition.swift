// Optional regression check only. Never included in the app or normal tests.
// Starts no user apps, never receives input audio. Use only on an idle Mac.
// Refuses to switch while input is in use, restores twice (defer + independent process).
import Foundation
import CoreAudio
import AVFoundation
import CallCore
import HostPolicy
import Darwin

@main
struct CheckedSwitch {
    static func main() {
        if Array(CommandLine.arguments.dropFirst()) == ["--restore-only"] {
            guard isatty(0) == 0, isatty(1) == 0 else {exit(22)}
            var marker: UInt8 = 0
            guard read(0,&marker,1) == 1, marker == 81 else {exit(22)}
            guardInput()
            return
        }
        guard Array(CommandLine.arguments.dropFirst()) == ["--exercise-free-input"] else {
            print("No changes made. The optional --exercise-free-input test temporarily selects SkyPort Mic.")
            return
        }
        let q = DispatchQueue(label:"local.skyport.silent-test")
        q.async {
            do { try check(); exit(0) }
            catch { print("FAIL",error); exit(1) }
        }
        dispatchMain()
    }

    static func idle() -> Bool {
        var a=AudioObjectPropertyAddress(mSelector:kAudioHardwarePropertyProcessObjectList,mScope:kAudioObjectPropertyScopeGlobal,mElement:kAudioObjectPropertyElementMain)
        var size:UInt32=0
        guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject),&a,0,nil,&size)==noErr, size>0, size<65536 else {return false}
        var ids=[AudioDeviceID](repeating:0,count:Int(size)/4)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject),&a,0,nil,&size,&ids)==noErr else {return false}
        for id in ids.prefix(Int(size)/4) {
            a.mSelector=kAudioProcessPropertyIsRunningInput;size=4
            var running:UInt32=0
            guard AudioObjectGetPropertyData(id,&a,0,nil,&size,&running)==noErr, running==0 else {return false}
        }
        return true
    }
    static func restoreIfOurs(_ from:AudioDeviceID, _ to: AudioDeviceID, uid:String) -> Bool {
        for _ in 0..<4 {
            if AudioDevices.defaultInput()==to && AudioDevices.uid(of:to)==uid {return true}
            if AudioDevices.defaultInput() == from && AudioDevices.uid(of:from)=="SkyPortMic_UID",
               AudioDevices.uid(of:to)==uid, AudioDevices.inputs().contains(to) {
                _=AudioDevices.setDefaultInput(to)
            }
            usleep(40_000)
        }
        return AudioDevices.defaultInput()==to
    }
    static func guardInput() {
        guard let start=AudioDevices.defaultInput(),let uid=AudioDevices.uid(of:start),
            let virtual=AudioDevices.find(named:"SkyPort Mic"), start != virtual, idle() else {exit(22)}
        var reply=start
        guard write(1,&reply,4)==4 else {exit(23)}
        var trigger=pollfd(fd:0,events:Int16(POLLIN),revents:0)
        // EOF, parent's explicit request or timeout independently restores the old input.
        _=poll(&trigger,1,1900)
        if !restoreIfOurs(virtual,start,uid:uid) {exit(25)}
    }
    enum Failure: Error { case busy, notArmed, cancelled, regression }
    static func check() throws {
        guard let before=AudioDevices.defaultInput(),let uid=AudioDevices.uid(of:before),
            let speaker=AudioDevices.defaultOutput(),let device=AudioDevices.find(named:"SkyPort Mic"),
            AudioDevices.inputs().contains(device),before != device,speaker != device,
            idle() else { throw Failure.busy }
        let output=PhoneMicOutput()
        let child=Process(),signal=Pipe(),ack=Pipe()
        child.executableURL=URL(fileURLWithPath:CommandLine.arguments[0])
        child.arguments=["--restore-only"]
        child.standardInput=signal;child.standardOutput=ack
        try child.run()
        try signal.fileHandleForWriting.write(contentsOf:Data([81]))
        var id=UInt32(0)
        guard read(ack.fileHandleForReading.fileDescriptor,&id,4)==4, id==before,child.isRunning,
              AudioDevices.defaultInput()==before, idle() else {
            try? signal.fileHandleForWriting.close()
            child.waitUntilExit()
            throw Failure.notArmed
        }
        defer {
            output.stop()
            let restored=restoreIfOurs(device,before,uid:uid)
            try? signal.fileHandleForWriting.close()
            child.waitUntilExit()
            print("Restored input",restored,AudioDevices.defaultInput()==before,"unchanged output",AudioDevices.defaultOutput()==speaker,"independent guard status",child.terminationStatus)
            if child.terminationStatus != 0 || !restored || AudioDevices.defaultInput() != before ||
                AudioDevices.defaultOutput() != speaker {exit(24)}
        }
        let begin=ProcessInfo.processInfo.systemUptime
        try output.start()
        guard idle(),child.isRunning,AudioDevices.defaultInput()==before,ProcessInfo.processInfo.systemUptime-begin<0.5,
              AudioDevices.setDefaultInput(device)==noErr else {throw Failure.cancelled}
        var last:Bool?
        var num=0
        for seq:UInt32 in 0..<50 {
            guard child.isRunning, idle(), AudioDevices.defaultInput()==device, AudioDevices.defaultOutput()==speaker,
                  ProcessInfo.processInfo.systemUptime-begin<1.6 else {throw Failure.cancelled}
            let ok=output.isRouted(to:device)
            let snap=output.snapshot()
            if ok != last || seq%10==0 {
                print(String(format:"%.3f",ProcessInfo.processInfo.systemUptime-begin),"route:",ok,"running:",snap.engineRunning,"renders:",snap.stats.renderCalls)
            }
            last=ok
            if ok {num+=1}
            output.receive(AudioPacket(sequence:seq,samples:[Int16](repeating:0,count:CallAudio.samplesPerPacket)))
            usleep(20_000)
        }
        output.silence()
        let stats = output.snapshot().stats
        print("Matched",num,"of 50 checks","pulls",stats.renderCalls)
        guard num == 50, output.isRouted(to:device), stats.renderCalls > 10, stats.packets == 50,
              stats.phoneRendersWithSound == 0 else {throw Failure.regression}
    }
}
