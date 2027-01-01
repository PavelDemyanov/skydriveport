import Testing
@testable import CallCore

@Suite struct PhoneAudioHealthTests {
    @Test func requiresSeveralIndependentCallbacksInBothDirections() {
        var policy = PhoneAudioHealth(now:0)
        #expect(policy.inspect(now:0.1,running:true,input:10,output:0) == .wait)
        for sample in 1...3 {
            #expect(policy.inspect(now:Double(sample)*0.2,running:true,input:UInt64(sample+10),output:UInt64(sample)) == .wait)
        }
        #expect(policy.inspect(now:0.8,running:true,input:20,output:20) == .ready)
        #expect(policy.inspect(now:0.9,running:true,input:21,output:21) == .wait)
    }

    @Test func noRepairForTransientStopOrDuplicateTicks() {
        var policy = PhoneAudioHealth(now:0)
        for k in 0..<100 {
            #expect(policy.inspect(now:0.05+Double(k)*0.0001,running:false,input:0,output:0) == .wait)
        }
        #expect(policy.inspect(now:0.22,running:false,input:0,output:0) == .wait)
        #expect(policy.inspect(now:0.22,running:false,input:0,output:0) == .wait)
        for i in 1...20 {
            let action = policy.inspect(now:0.22+Double(i)*0.2,running:true,input:UInt64(i),output:UInt64(i))
            #expect(action == (i == 4 ? .ready : .wait))
        }
    }

    @Test func stoppedEngineResumesOnceThenRebuildsOnce() {
        var policy = PhoneAudioHealth(now:0)
        var actions: [PhoneAudioHealth.Action] = []
        for i in 1...120 {
            let action = policy.inspect(now:Double(i)/10,running:false,input:0,output:0)
            if action != .wait { actions.append(action) }
        }
        #expect(actions == [.resume,.rebuild,.stop])
    }

    @Test(arguments:[true,false])
    func stalledDirectionWithRunningFlagIsNotReady(microphone:Bool) {
        var policy = PhoneAudioHealth(now:0)
        var actions: [PhoneAudioHealth.Action] = []
        for i in 1...60 {
            let n = UInt64(i)
            let action = policy.inspect(now:Double(i)*0.2,running:true,input:microphone ? n : 0,output:microphone ? 0 : n)
            if action != .wait { actions.append(action) }
        }
        #expect(actions == [.rebuild,.rebuild,.stop])
    }

    @Test func repeatedFlappingDoesNotExhaustAHealthyLaterCall() {
        var policy = PhoneAudioHealth(now:0)
        for i in 1...3 { _ = policy.inspect(now:Double(i)/5,running:false,input:0,output:0) }
        var actions: [PhoneAudioHealth.Action] = []
        for i in 4...37 {
            let action = policy.inspect(now:Double(i)/5,running:true,input:UInt64(i),output:UInt64(i))
            if action != .wait { actions.append(action) }
        }
        #expect(actions == [.ready])
        #expect(policy.inspect(now:7.6,running:false,input:37,output:37) == .wait)
        #expect(policy.inspect(now:8.0,running:false,input:37,output:37) == .resume)
    }
}
