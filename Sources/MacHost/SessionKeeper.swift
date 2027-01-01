import AppKit
import CallCore
import Foundation
import LeaseKit

/// The secondary process has no network access or secrets. Its sole input is this pipe.
/// It owns the final stop even if SkyPort dies while launching Skydive.
final class SessionKeeper {
    enum Failure: Error { case unavailable, refused }
    private let worker = Process()
    private let pipe = Pipe()
    private let response = Pipe()
    private var stopped = false
    private var lastRenewed: Double = 0
    private(set) var owner: SPIdentity
    private(set) var began = false
    private let queue: DispatchQueue
    var onExit: ((StopReport.Verification) -> Void)?

    init(queue: DispatchQueue, owner: SPIdentity, limit: Int) throws {
        self.owner = owner
        self.queue = queue
        let url = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/SkyPortKeeper")
        guard FileManager.default.isExecutableFile(atPath: url.path) else { throw Failure.unavailable }
        worker.executableURL = url
        worker.arguments = [String(limit), String(owner.pid), String(owner.birth)]
        worker.standardInput = pipe
        worker.standardOutput = response
        worker.standardError = FileHandle.nullDevice
        worker.terminationHandler = { [weak self] task in
            let code = task.terminationReason == .exit ? task.terminationStatus : -1
            queue.async { self?.completed(code: code) }
        }
        try worker.run()
        var fd = pollfd(fd: response.fileHandleForReading.fileDescriptor, events: Int16(POLLIN), revents: 0)
        var ready: UInt8 = 0
        guard poll(&fd, 1, 1500) > 0, read(fd.fd, &ready, 1) == 1, ready == 65 else {
            try? pipe.fileHandleForWriting.close()
            throw Failure.refused
        }
    }

    private func signal(_ value: UInt8) -> Bool {
        guard worker.isRunning, !stopped else { return false }
        do {
            try pipe.fileHandleForWriting.write(contentsOf: Data([value]))
            return true
        } catch { return false }
    }

    func arm() throws {
        guard !began, signal(79) else { throw Failure.refused }
        began = true
    }

    func renew() -> Bool {
        guard began else { return false }
        let now = sp_clock()
        if now - lastRenewed < 0.18 { return true }
        lastRenewed = now
        return signal(82)
    }

    func observeLaunch(_ target: SPIdentity) {
        if owner.pid == 0 { owner = target }
    }

    func stop() {
        guard !stopped else { return }
        _ = signal(83)
        stopped = true
        try? pipe.fileHandleForWriting.close()
    }

    private func completed(code: Int32) {
        var result = code
        if began && (result < 0 || result == 2 || result == 4) {
            // The watchdog itself may have died. Use only a captured identity for the fallback.
            if owner.pid != 0 { result = sp_finish(owner) }
            else if result < 0 {
                let current = sp_current()
                if current.pid != 0 { result = sp_finish(current) }
            }
        }
        let verified = sp_current().pid == 0
        let state: StopReport.Verification = verified && result == 0 ? .stopped :
            verified && result == 1 ? .forced : .unknown
        onExit?(state)
    }
}
