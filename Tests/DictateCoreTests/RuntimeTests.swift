import Testing
@testable import DictateCore

@Suite struct RuntimeTests {
    @Test func detectsTheOfficialInstallWithoutChangingFinderPath() {
        let resolve = { (installed: Bool) in
            Runtime.executable(home: "/Users/me", path: "/usr/bin",
                               isExecutable: { installed && $0 == "/Users/me/.local/bin/ostt" })
        }
        #expect(resolve(false) == nil)
        #expect(resolve(true) == "/Users/me/.local/bin/ostt")
    }

    @Test func findsHomebrewOrOtherShellInstalls() {
        #expect(Runtime.executable(home: "/Users/me", path: "/missing:/opt/homebrew/bin",
                                   isExecutable: { $0 == "/opt/homebrew/bin/ostt" }) == "/opt/homebrew/bin/ostt")
    }

    @Test func terminalSetupQuotesAppPathsInsteadOfExecutingTheirContents() {
        #expect(Runtime.shellQuote("/Applications/OSTT Dictation.app/ostt") == "'/Applications/OSTT Dictation.app/ostt'")
        #expect(Runtime.shellQuote("a'b;$(touch /tmp/no)") == "'a'\\''b;$(touch /tmp/no)'")
    }
}
