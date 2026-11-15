import Foundation

/// An app-owned Terminal session, without Apple Events or changes to the user's
/// default profile. Terminal closes clean exits but leaves errors on screen.
public enum TerminalSetup {
    public static func profile(script: URL, title: String = "OSTT Dictation — Choose a Model") -> [String: Any] {
        [
            "type": "Window Settings",
            "name": "OSTT Dictation",
            "ProfileCurrentVersion": 2.07,
            "WindowTitle": title,
            "ShowShellCommandInTitle": false,
            "ShowRepresentedURLPathInTitle": false,
            "CommandString": "/bin/zsh -f " + Runtime.shellQuote(script.path),
            "RunCommandAsShell": true,
            "shellExitAction": 1,
            "ShouldRestoreContent": false,
            "Bell": false,
            "columnCount": 110,
            "rowCount": 34,
        ]
    }

    public static func script(executable: String, arguments: [String], environment: [String: String], completion: URL) -> String {
        // Match the app's config/credential locations, not an unrelated login
        // shell's XDG overrides. Never write API keys into the launcher script.
        let variables = ["HOME", "PATH", "XDG_CONFIG_HOME", "XDG_DATA_HOME", "XDG_STATE_HOME", "XDG_CACHE_HOME"]
        let exports = variables.map { name in
            environment[name].map { "export \(name)=\(Runtime.shellQuote($0))" } ?? "unset \(name)"
        }.joined(separator: "\n")
        let command = ([executable] + arguments).map(Runtime.shellQuote).joined(separator: " ")
        let receipt = Runtime.shellQuote(completion.path)
        let temporary = Runtime.shellQuote(completion.path + ".tmp")
        return """
        #!/bin/zsh -f
        \(exports)
        export TERM=xterm-256color
        unset COLORTERM
        finish() {
          local result=$?
          /usr/bin/printf '%s\\n' "$result" > \(temporary)
          /bin/mv \(temporary) \(receipt)
        }
        trap finish EXIT
        trap 'exit 129' HUP
        trap 'exit 130' INT
        trap 'exit 143' TERM
        if \(command); then
          exit 0
        else
          setup_status=$?
          /usr/bin/printf '\\nSetup did not finish. Return to OSTT Dictation and choose Try Again.\\nYou can close this window; your existing settings are kept.\\n'
          exit "$setup_status"
        fi

        """
    }
}
