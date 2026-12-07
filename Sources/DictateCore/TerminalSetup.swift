import Foundation

/// An app-owned Terminal session, without Apple Events or changes to the user's
/// default profile.
public enum TerminalSetup {
    public static let installCommand = "/usr/bin/curl -fsSL https://ostt.ai/install | /bin/bash -s -- --no-deps"

    public static func script(executable: String, arguments: [String], environment: [String: String]?, completion: URL) -> String {
        // Match the app's config/credential locations, not an unrelated login
        // shell's XDG overrides. Never write API keys into the launcher script.
        let variables = ["HOME", "PATH", "XDG_CONFIG_HOME", "XDG_DATA_HOME", "XDG_STATE_HOME", "XDG_CACHE_HOME"]
        let exports = environment.map { values in
            variables.map { name in
                values[name].map { "export \(name)=\(Runtime.shellQuote($0))" } ?? "unset \(name)"
            }.joined(separator: "\n")
        } ?? ""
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
          exit "$setup_status"
        fi

        """
    }
}
