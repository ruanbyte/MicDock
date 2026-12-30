import Testing
@testable import MicDeskApp

@Test func linkDoubleIsExclusiveAndExpiredKeysNeverExecute() {
    var buttons = LinkGestures()
    #expect(buttons.poll([1], revision: 0, now: 1, doubleEnabled: true).isEmpty)
    #expect(buttons.poll([1,1.3], revision: 0, now: 1.4, doubleEnabled: true) == [.double])
    #expect(buttons.poll([1,1.3], revision: 0, now: 2, doubleEnabled: true).isEmpty)
    #expect(buttons.poll([3], revision: 0, now: 3, doubleEnabled: true).isEmpty)
    #expect(buttons.poll([], revision: 0, now: 3.6, doubleEnabled: true) == [.single])
    #expect(buttons.poll([4], revision: 0, now: 4, doubleEnabled: true).isEmpty)
    #expect(buttons.poll([], revision: 1, now: 4.6, doubleEnabled: true).isEmpty)
    #expect(buttons.poll([5], revision: 1, now: 6, doubleEnabled: false).isEmpty)
    #expect(buttons.poll([7], revision: 1, now: 7, doubleEnabled: false) == [.single])
}

@Test func tripleSuppressesBothShorterGestures() {
    var buttons = LinkGestures()
    func poll(_ stamps: [Double], _ now: Double, _ revision: Int = 0) -> [LinkPress] {
        buttons.poll(stamps, revision: revision, now: now, doubleEnabled: true, tripleEnabled: true)
    }
    #expect(poll([1,1.25],1.25).isEmpty)
    #expect(poll([1,1.25,1.55],1.55) == [.triple])
    #expect(poll([],2.2).isEmpty)
    #expect(poll([3,3.2],3.2).isEmpty)
    #expect(poll([],3.8) == [.double])
    #expect(poll([4],4).isEmpty)
    #expect(poll([],4.6) == [.single])
    #expect(poll([5,5.2],5.2).isEmpty)
    #expect(poll([],5.8,1).isEmpty)
}

import MicDeskCore

@Test(arguments: MicModel.allCases)
func transmitterPolicyOverridesSavedBindings(_ model: MicModel) {
    var keys = LinkGestures()
    func poll(_ t: Double) -> [LinkPress] {
        keys.poll([t], revision: 0, now: t, doubleEnabled: true, tripleEnabled: true, policy: model.linkKeyPolicy)
    }
    let first = poll(1)
    let second = poll(1.23)
    let third = poll(1.51)
    let next = poll(2.5)
    switch model {
    case .original:
        #expect((first + second + third + next).isEmpty)
    case .third, .mini2, .mini2S:
        #expect(first == [.single] && second.isEmpty && third.isEmpty && next == [.single])
    case .second, .mini:
        #expect(first.isEmpty && second.isEmpty && third == [.triple] && next.isEmpty)
    }
}
