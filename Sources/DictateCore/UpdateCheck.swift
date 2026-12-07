import Foundation

/// A newer release of the app.
public struct AvailableUpdate: Equatable, Sendable {
    public let version: Version
    public let page: URL

    public init(version: Version, page: URL) {
        self.version = version
        self.page = page
    }
}

public enum UpdateCheck {
    /// The newest release in a GitHub `releases` API response, if it is newer
    /// than `current`. Drafts and tags that are not versions are skipped.
    public static func newer(in json: Data, than current: Version) -> AvailableUpdate? {
        struct Release: Decodable {
            let tag_name: String
            let html_url: URL
            let draft: Bool?
        }
        guard let releases = try? JSONDecoder().decode([Release].self, from: json) else { return nil }
        let newest = releases
            .filter { $0.draft != true }
            .compactMap { release in Version(release.tag_name).map { AvailableUpdate(version: $0, page: release.html_url) } }
            .max { $0.version < $1.version }
        guard let newest, current < newest.version else { return nil }
        return newest
    }
}
