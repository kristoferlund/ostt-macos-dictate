import AppKit
import DictateCore

/// Looks for a newer release on GitHub a minute after launch, then every six
/// hours, like the Omarchy plugin. It only reads the public releases list.
@MainActor
final class Updater: ObservableObject {
    @Published private(set) var available: AvailableUpdate?
    private var task: Task<Void, Never>?
    private let releases = URL(string: "https://api.github.com/repos/kristoferlund/ostt-macos-dictate/releases?per_page=10")!

    func start() {
        guard task == nil else { return }
        task = Task { [weak self] in
            try? await Task.sleep(for: .seconds(60))
            while !Task.isCancelled {
                await self?.check()
                try? await Task.sleep(for: .seconds(6 * 60 * 60))
            }
        }
    }

    func check() async {
        guard let current = Version(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "")
        else { return }
        var request = URLRequest(url: releases, timeoutInterval: 20)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        // A failed check keeps what the last one found.
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200 else { return }
        let found = UpdateCheck.newer(in: data, than: current)
        if found != available { available = found }
    }

    func openReleasePage() {
        if let available { NSWorkspace.shared.open(available.page) }
    }
}
