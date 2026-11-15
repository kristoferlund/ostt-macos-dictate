import Testing
@testable import DictateCore

@Suite struct RuntimeTests {
    @Test func packagedEngineWinsOverAnUnrelatedHomebrewVersion() {
        let helpers = "/Applications/OSTT Dictation.app/Contents/Helpers"
        #expect(Runtime.executable(helperDirectory: helpers, path: "/opt/homebrew/bin",
                                   isExecutable: { _ in true }) == helpers + "/ostt")
    }

    @Test func brokenPackagesDoNotSilentlyFallBackToHomebrew() {
        #expect(Runtime.executable(helperDirectory: "/broken/Helpers", path: "/opt/homebrew/bin",
                                   isExecutable: { $0 == "/opt/homebrew/bin/ostt" }) == nil)
    }

    @Test func sourceBuildsCanStillUseAnInstalledCli() {
        #expect(Runtime.executable(helperDirectory: nil, path: "/missing:/Users/me/.local/bin",
                                   isExecutable: { $0 == "/Users/me/.local/bin/ostt" }) == "/Users/me/.local/bin/ostt")
    }

    @Test func terminalSetupQuotesAppPathsInsteadOfExecutingTheirContents() {
        #expect(Runtime.shellQuote("/Applications/OSTT Dictation.app/ostt") == "'/Applications/OSTT Dictation.app/ostt'")
        #expect(Runtime.shellQuote("a'b;$(touch /tmp/no)") == "'a'\\''b;$(touch /tmp/no)'")
    }
}
