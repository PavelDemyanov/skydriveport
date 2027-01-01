import CallCore
import Foundation

/// Observations for the phone UI. They never cause an input change, send
/// a shortcut, renew the video lease, or reset the silence timeout.
public enum VoiceDiagnostics {
    public static let captureService = "com.apple.replayd"

    public static func mode(menuTitle: String) -> VoiceMode? {
        switch menuTitle.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "stop voice", "выключить голосовой режим", "остановить голосовой режим": .voice
        case "start voice", "включить голосовой режим", "запустить голосовой режим": .typing
        default: nil
        }
    }

    public static func voiceButton(_ label: String) -> Bool {
        switch label.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "expand voice input", "collapse voice input", "развернуть голосовой ввод", "свернуть голосовой ввод": true
        default: false
        }
    }

    /// The macOS capture service can be active for an unrelated app. Keep
    /// its evidence separate from Skydive's own route, especially .other.
    public static func systemMic(direct: VoiceInput, mode: VoiceMode?, service: VoiceInput) -> Bool {
        direct == .waiting && mode == .voice && service == .virtual
    }
}

/// A short visual pulse for the last non-silent render at the HAL sink.
/// A new press starts with a fresh baseline, even after a very brief release.
public struct MicSignal {
    private var baseline = 0
    private var lastSound: Double?
    public init() {}

    public mutating func reset(renders: Int) {
        baseline = renders
        lastSound = nil
    }

    public mutating func sample(renders: Int, enabled: Bool, now: Double) -> Bool {
        guard enabled, renders >= baseline else { reset(renders: renders); return false }
        if renders > baseline { lastSound = now }
        baseline = renders
        guard let lastSound else { return false }
        return now >= lastSound && now - lastSound < 1.2
    }
}
