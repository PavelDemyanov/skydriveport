import AVFoundation
import CallCore
import HostPolicy
import Foundation
import CoreImage

/// The reference text mask excludes headers, icons, accents and backgrounds.
/// All samples (including the old client) use the same scaler and threshold.
private let w = ReadingSample.width, h = ReadingSample.height
private let ci = CIContext(options:[.cacheIntermediates:false])
private let colors = CGColorSpaceCreateDeviceRGB()
private func save(_ source: CVPixelBuffer, as path: String) {
    let image = CIImage(cvPixelBuffer:source)
    try! ci.writePNGRepresentation(of:image,to:URL(fileURLWithPath:path),format:.RGBA8,colorSpace:colors)
}
private func f1(_ ref: CVPixelBuffer, _ test: CVPixelBuffer, light:Bool, zoomed:Bool) -> (Double,Double) {
    CVPixelBufferLockBaseAddress(ref,.readOnly)
    CVPixelBufferLockBaseAddress(test,.readOnly)
    defer {
        CVPixelBufferUnlockBaseAddress(test,.readOnly)
        CVPixelBufferUnlockBaseAddress(ref,.readOnly)
    }
    let a = CVPixelBufferGetBaseAddressOfPlane(ref,0)!.assumingMemoryBound(to:UInt8.self)
    let b = CVPixelBufferGetBaseAddressOfPlane(test,0)!.assumingMemoryBound(to:UInt8.self)
    let p = CVPixelBufferGetBytesPerRowOfPlane(ref,0), q = CVPixelBufferGetBytesPerRowOfPlane(test,0)
    var matches = 0, count = 0, middleMatches = 0, middleCount = 0
    // At 1.6x the test view is [288,1248) × [180,780). The center
    // band has dates and file IDs. Metrics use the same ranges for each run.
    let rows = zoomed ? 265..<695 : 185..<775
    let columns = zoomed ? 424..<1112 : 402..<1190
    for y in rows {
        for x in columns {
            let yes = light ? a[y*p+x] <= 123 : a[y*p+x] >= 128
            let hit = light ? b[y*q+x] <= 123 : b[y*q+x] >= 128
            let n = (yes ? 1:0) + (hit ? 1:0)
            count += n
            if yes && hit { matches += 2 }
            if (680..<1020).contains(x) && (382..<578).contains(y) {
                middleCount += n
                if yes && hit { middleMatches += 2 }
            }
        }
    }
    return (Double(matches)/Double(max(count,1)), Double(middleMatches)/Double(max(middleCount,1)))
}

private struct Receipt {
    let id:UInt64
    let at:Double
}

private final class Result: @unchecked Sendable {
    let done = DispatchSemaphore(value:0)
    var serial: UInt64 = 0
    var buffer: CVPixelBuffer?
    var packet:VideoPacket?
    var sentPlan:RemoteVideo.Plan?
    #if FOCUS
    var sample:PreparedFocus?
    #elseif !LEGACY
    var sample:PreparedDetail?
    #endif
}

@main
struct Compare {
    static func main() {
        guard CommandLine.arguments.count >= 4, let rate = Double(CommandLine.arguments[1]),rate > 0 else {
            fatalError("Compare BYTES_PER_SECOND DIRECTORY static|scroll|motion|gray|light|idle|base|drop|cell|zoom|zoomLag|zoomMove|zoomScroll|lag|miss|startup|startupLag|silent|cold|coldLag|entireLag|pulseLag [SECONDS]")
        }
        let folder = CommandLine.arguments[2], mode = CommandLine.arguments[3]
        DispatchQueue.global(qos:.userInitiated).async {
            run(rate,folder,mode)
            exit(0)
        }
        dispatchMain()
    }

    private static func run(_ rate:Double,_ folder:String,_ mode:String) {
        try! FileManager.default.createDirectory(atPath:folder,withIntermediateDirectories:true)
        let metrics = Result()
        #if FOCUS
        let decoder = VideoDecoder { base,serial,sharp,_ in
            metrics.serial = serial
            metrics.buffer = sharp ?? base
            metrics.done.signal()
        }
        #else
        let decoder = VideoDecoder { image,serial in
            metrics.serial = serial
            metrics.buffer = image
            metrics.done.signal()
        }
        #endif
        let light = mode == "light"
        let raw = ReadingSample.image(gray:mode=="gray",light:light)
        let cell = mode == "cell"
        let movingCursor = mode == "zoomMove"
        let cursors = movingCursor ? (0..<6).map { ReadingSample.image(pointer:$0) } : []
        let zoomed = mode.hasPrefix("zoom")
        let whole = mode == "entireLag" || mode == "pulseLag"
        let motion = mode == "motion" || cell ? (1...6).map { ReadingSample.image(offset:$0) } : []
        let latency = mode == "lag" || mode.hasSuffix("Lag") ? 0.210 : 0.060
        let updated = ReadingSample.image(offset:6)
        save(raw,as:folder+"/source.png")
        let encoder = VideoEncoder()
        var lease = DisplayLease(now:0)
        #if LEGACY
        let ackSpacing = 0.16
        var controller = RemoteVideo()
        encoder.onPacket = { packet,plan in metrics.packet = packet; metrics.sentPlan = plan }
        #else
        let ackSpacing = mode == "base" ? 0.16:0.10
        var controller = RemoteVideo(compactStart:true)
        #if !PRIOR_PREVIEW
        if cell || zoomed || whole { controller.setMeteredPreview(true) }
        #endif
        #if FOCUS
        controller.setFocusPreview(mode != "base")
        var delivery = FocusDelivery()
        #else
        var delivery = DetailDelivery()
        #endif
        let zoom = whole ? 1.0 : (zoomed ? 2.2 : 1.6)
        let edge = (1-1/zoom)/2
        let window = DetailWindow(display:1,visible:CGRect(x:edge,y:edge,width:1/zoom,height:1/zoom))!
        encoder.onPacket = { packet,plan,sample in
            metrics.packet = packet; metrics.sentPlan = plan; metrics.sample = sample
        }
        #endif
        var acks = [Receipt](), sent = 0, byteCount = 0, detailCount = 0, denied = 0
        // Simulate a decoder that lost its reference and cannot present any
        // subsequent deltas until an independent frame is received.
        var lostReference = false, didMiss = false, resynchronized = false
        // Model a cold presentation path. In startup, the decoder cannot
        // present each buffer until two newer ones have arrived. In
        // cold, it needs three samples within 1.4 seconds to begin display.
        // Silent decodes everything but never signals presentation.
        let startup = mode == "startup" || mode == "startupLag"
        let cold = mode == "cold" || mode == "coldLag"
        let exercise = startup || cold || mode == "silent"
        var initial = [(UInt64, Double)]()
        var presented = false
        var firstReceipt:Double?
        var onWire = 0.0, lastShown = -1.0, lastAck = -1.0, worstGap = 0.0, stopped = false
        var times = [Double]()
        var sampleNumber = 1, captureTick = -100
        var previousImage:CVPixelBuffer?
        var best = 0.0, bestMiddle = 0.0
        print("id,time,visible,delay,plan,QP,key,base,extra,full,center")
        guard let seconds = Int(CommandLine.arguments.dropFirst(4).first ?? "20"), (20...600).contains(seconds) else {
            fatalError("SECONDS must be in 20...600")
        }
        for tick in 0...(seconds * 20) {
            let now = Double(tick)*0.05
            while let first = acks.first, first.at <= now {
                acks.removeFirst()
                if lease.confirm(first.id,at:first.at) {
                    controller.feedback(first.id,at:first.at)
                    if firstReceipt == nil { firstReceipt = first.at }
                    #if !LEGACY
                    if mode != "base" { encoder.prioritize(window) }
                    #endif
                }
            }
            if lease.expired(now) { stopped = true; break }
            let plan = controller.plan(at:now)
            // Mirror the host timer which updates the plan even on a static screen.
            encoder.apply(plan)
            if plan.paused { continue }
            #if FOCUS
            // Exercise a forced independent frame while a large reference
            // is still crossing a narrow link, even when automatic IDRs wait.
            if mode == "pulseLag", tick > 0, tick % 480 == 0 { encoder.requestKeyframe() }
            #endif
            if mode == "idle" || exercise || whole {
                #if LEGACY
                if tick%16 != 0 { continue }
                #else
                if tick%5 != 0 || !encoder.wantsFreshScreen && tick-captureTick < 14 { continue }
                captureTick = tick
                #endif
            }
            // Switch content once or sweep six rows. After a sudden
            // capacity drop keep the existing queue, including its delay.
            let source:CVPixelBuffer
            if movingCursor && (40..<480).contains(tick) {
                source = cursors[(tick/3)%6]
            } else if cell && (240..<390).contains(tick) {
                source = motion[((tick-240)/5) % motion.count]
            } else if !motion.isEmpty && !cell && tick >= 120 {
                source = motion[min((tick-120)/5,motion.count-1)]
            } else { source = (mode == "scroll" || mode == "zoomScroll") && tick >= 168 ? updated:raw }
            let speed = cell ? ((240..<390).contains(tick) ? rate : 720_000.0) :
                (mode == "drop" && (tick < 120 || tick >= 280) ? 32000.0:rate)
            metrics.packet = nil
            let begin = ProcessInfo.processInfo.systemUptime
            encoder.encode(source,time:CMTime(value:CMTimeValue(2000+tick),timescale:20))
            encoder.drainInFixture()
            let elapsed = ProcessInfo.processInfo.systemUptime-begin
            guard var packet = metrics.packet, let actual = metrics.sentPlan else { continue }
            times.append(elapsed*1000)
            let bytes = packet.avccData.count + packet.parameterSets.reduce(160) { $0+$1.count }
            guard controller.admit(actual,bytes:bytes,keyframe:packet.isKeyframe,at:now) else {
                #if !LEGACY
                encoder.refining(true)
                #endif
                denied += 1; continue
            }
            sent += 1
            let id = UInt64(sent)
            packet.presentationMicros = id
            var extra = 0
            #if !LEGACY
            let room = controller.detailBudget(base:bytes,at:now)
            #if FOCUS
            packet.focus = delivery.packet(metrics.sample,serial:id,budget:room)
            encoder.refining(delivery.incomplete)
            extra = packet.focus?.cost ?? 0
            #else
            packet.detail = delivery.packet(metrics.sample,serial:id,budget:room)
            if metrics.sample != nil { encoder.refining(delivery.incomplete) }
            extra = packet.detail?.cost ?? 0
            #endif
            #endif
            let wire = packet.frame
            let size = wire.payload.count+1+16+4+4
            onWire = max(now,onWire)+Double(size)/speed
            let arrival = onWire+latency
            byteCount += size
            detailCount += extra
            lease.record(id,at:now)
            controller.published(id,bytes:bytes+extra,at:now)
            if mode == "miss" && !didMiss && now >= 7 && !packet.isKeyframe {
                didMiss = true
                lostReference = true
                decoder.loseReferenceInFixture()
            }
            // The ordered, authenticated transport still delivers metadata
            // for a skipped reference. Suppress presentation and ACKs only.
            decoder.decode(try! VideoPacket(frame:Frame.parse(wire.serialized())))
            if lostReference {
                if !packet.isKeyframe { continue }
                lostReference = false
                resynchronized = true
            }
            precondition(metrics.done.wait(timeout:.now()+2) == .success && metrics.serial == id)
            let displayed = ReadingSample.resized(metrics.buffer!,w,h)
            var shown:UInt64? = id
            if !presented && (startup || cold) {
                initial.append((id,arrival))
                if cold { initial.removeAll { arrival-$0.1 > 1.40 } }
                shown = nil
                if initial.count >= 3 {
                    shown = initial[0].0
                    if cold { presented = true }
                    initial.removeFirst()
                }
            }
            if mode != "silent",let shown,arrival-lastAck >= ackSpacing {
                lastAck = arrival
                acks.append(.init(id:shown,at:arrival+latency+Double(34)/speed))
            }
            let (full,center) = f1(source,displayed,light:light,zoomed:zoomed)
            best = max(best,full)
            bestMiddle = max(bestMiddle,center)
            if lastShown >= 0 { worstGap = max(worstGap,arrival-lastShown) }
            lastShown = arrival
            print(String(format:"%d,%.3f,%.3f,%.3f,%d,%d,%d,%d,%d,%.5f,%.5f",
                         sent,now,arrival,arrival-now,plan.tier.longestSide,plan.minimumQP,
                         packet.isKeyframe ? 1:0,size-extra,extra,full,center))
            while sampleNumber <= 20 && Double(sampleNumber) < arrival {
                if [1,2,4,6,8,9,10,12,16,20].contains(sampleNumber), let previousImage {
                    save(previousImage,as:folder+"/s\(sampleNumber).png")
                }
                sampleNumber += 1
            }
            previousImage = displayed
        }
        if let previousImage { save(previousImage,as:folder+"/end.png") }
        encoder.stop()
        times.sort()
        let p95 = times.isEmpty ? 0 : times[times.count*95/100]
        let note = String(format:"sent %d avg %.0f B/s detail %d missed %d gap %.2fs best %.3f center %.3f encode.p95 %.2fms stop %@",
                          sent,Double(byteCount)/max(1,lastShown),detailCount,denied,worstGap,best,bestMiddle,p95,stopped ? "yes":"no")
        FileHandle.standardError.write(Data((note+"\n").utf8))
        if exercise {
            let time = firstReceipt.map { String(format:"%.3f",$0) } ?? "none"
            FileHandle.standardError.write(Data("first-confirmed \(time)\n".utf8))
        }
        if whole && (stopped || best < 0.95) {
            FileHandle.standardError.write(Data("No complete stable display before the test ended\n".utf8))
            exit(1)
        }
        if mode == "miss" && (!didMiss || !resynchronized || stopped) {
            FileHandle.standardError.write(Data("Missing decoder recovery before display deadline\n".utf8))
            exit(1)
        }
    }
}
