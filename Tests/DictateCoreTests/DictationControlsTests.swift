import Testing
@testable import DictateCore

@Suite struct DictationControlsTests {
    @Test(arguments: [false, true])
    func newInstallCopiesEvenWithAnExistingGrant(fullAccess: Bool) {
        let controls = DictationControls(setupSeen: false, fullAccess: fullAccess, automaticPaste: nil,
                                         shortcut: nil, holdKey: nil)
        #expect(!controls.automaticPaste)
        #expect(controls.shortcut == .optionSpace)
        #expect(controls.holdKey == .off)
    }

    @Test func upgradePreservesHoldOnlyWithoutClaimingAnotherShortcut() {
        let controls = DictationControls(setupSeen: true, fullAccess: true, automaticPaste: nil,
                                         shortcut: nil, holdKey: nil)
        #expect(controls.automaticPaste)
        #expect(controls.holdKey == .rightOption)
        #expect(controls.shortcut == nil)
    }

    @Test func upgradingWithoutFullControlGivesTheUserAWayToStart() {
        let controls = DictationControls(setupSeen: true, fullAccess: false, automaticPaste: nil,
                                         shortcut: nil, holdKey: .fn)
        #expect(!controls.automaticPaste)
        #expect(controls.shortcut == .optionSpace)
        #expect(controls.holdKey == .fn)
    }

    @Test func optingOutSurvivesRelaunchWithFullAccess() {
        let custom = Shortcut(keyCode: 2, modifiers: Shortcut.command | Shortcut.option)
        let controls = DictationControls(setupSeen: true, fullAccess: true, automaticPaste: false,
                                         shortcut: custom, holdKey: .rightControl)
        #expect(!controls.automaticPaste)
        #expect(controls.shortcut == custom)
        #expect(controls.holdKey == .rightControl)
    }
}
