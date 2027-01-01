import CallCore
import HostPolicy
import Testing

@Suite struct Screenshot {
    @Test func missingPanelBlocksVoice() {
        var control = VoiceControl()
        for i in 0...48 { control.observe(nil, at: Double(i)) }
        #expect(control.blocksMic, "Missing control panel and no input route after 48 seconds")
    }
    @Test func disappearingPanelRevokesVoice() {
        var control = VoiceControl()
        control.observe(.mode(.voice), at: 1)
        control.expire(at: 5)
        #expect(control.mode == nil)
        #expect(control.blocksMic, "A previously active capture lost the control panel")
    }
}
