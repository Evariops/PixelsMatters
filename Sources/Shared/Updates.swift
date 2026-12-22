import Foundation
import Observation
import os

/// The version of a release: "0.1.0", or its tag, "v0.1.0". The missing numbers of "1.2" are zeros.
package struct Version: Comparable, CustomStringConvertible, Sendable {
    private let numbers: [Int]
    package let description: String

    /// Nil for anything but numbers and dots: a pre-release isn't one to offer.
    package init?(_ text: String) {
        let text = text.hasPrefix("v") ? String(text.dropFirst()) : text
        let parts = text.split(separator: ".", omittingEmptySubsequences: false)
        let numbers = parts.compactMap { part in
            part.allSatisfy { $0.isASCII && $0.isNumber } ? Int(part) : nil
        }
        guard numbers.count == parts.count, numbers.count <= 4 else { return nil }
        self.numbers = numbers + Array(repeating: 0, count: 4 - numbers.count)
        description = text
    }

    package static func == (lhs: Version, rhs: Version) -> Bool { lhs.numbers == rhs.numbers }

    package static func < (lhs: Version, rhs: Version) -> Bool {
        lhs.numbers.lexicographicallyPrecedes(rhs.numbers)
    }
}

/// Whether a newer version is out, asked of GitHub at most once a day, and only if the user turns it on: it is the
/// app's only network request. It tells; it neither downloads nor installs anything.
///
/// Without it, a security fix reaches nobody: the app is on no store, and nothing else says a new version exists.
@MainActor
@Observable
package final class UpdateCheck {
    /// The tag of the latest release.
    package typealias Fetch = @Sendable () async throws -> String

    package static let interval: TimeInterval = 24 * 3600
    private static let enabledKey = "updates.isEnabled"
    private static let lastCheckKey = "updates.lastCheck"
    private static let latestKey = "updates.latest"

    /// The version out there, when it is newer than this one.
    package private(set) var newer: Version?

    package var isEnabled: Bool {
        didSet {
            guard isEnabled != oldValue else { return }
            defaults.set(isEnabled, forKey: Self.enabledKey)
            if isEnabled {
                checkIfDue()
            } else {
                task?.cancel()
                task = nil
                defaults.removeObject(forKey: Self.lastCheckKey)
                defaults.removeObject(forKey: Self.latestKey)
                newer = nil
            }
        }
    }

    @ObservationIgnored private let current: Version?
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let now: () -> Date
    @ObservationIgnored private let fetch: Fetch
    @ObservationIgnored private var task: Task<Void, Never>?

    /// `current` is nil without a bundle, under `swift run`: there is nothing to compare then, nor to ask.
    package init(
        current: Version?, defaults: UserDefaults = .standard, now: @escaping () -> Date = Date.init,
        fetch: @escaping Fetch = GitHubReleases.latestTag
    ) {
        self.current = current
        self.defaults = defaults
        self.now = now
        self.fetch = fetch
        isEnabled = defaults.bool(forKey: Self.enabledKey)
        if isEnabled { compare(defaults.string(forKey: Self.latestKey)) }
    }

    /// Called at launch and each time the menu opens: a Mac may stay on for weeks. A failed request waits for the
    /// next day like the others, rather than being repeated at each opening while the Mac is offline.
    package func checkIfDue() {
        guard isEnabled, current != nil, task == nil else { return }
        // A date in the future is a clock that was set back.
        if let last = defaults.object(forKey: Self.lastCheckKey) as? Date,
           case let elapsed = now().timeIntervalSince(last), elapsed >= 0, elapsed < Self.interval { return }
        defaults.set(now(), forKey: Self.lastCheckKey)
        task = Task { [fetch] in
            let tag: String
            do {
                tag = try await fetch()
            } catch {
                guard !Task.isCancelled else { return }
                task = nil
                Self.log.error("Update check: \(error.localizedDescription, privacy: .public)")
                return
            }
            guard !Task.isCancelled else { return }
            task = nil
            defaults.set(tag, forKey: Self.latestKey)
            compare(tag)
        }
    }

    /// Waits for the request in flight. For tests.
    package func settle() async {
        await task?.value
    }

    private func compare(_ tag: String?) {
        newer = tag.flatMap(Version.init).flatMap { latest in current.flatMap { latest > $0 ? latest : nil } }
    }

    private static let log = Logger(subsystem: "com.evariops.pixelsmatters", category: "app")
}

package enum GitHubReleases {
    struct UnexpectedAnswer: Error {}

    private struct Release: Decodable {
        var tagName: String
    }

    /// Neither cookies nor cache, and nothing in the request about the Mac or its user, whose system version and
    /// languages URLSession adds by default: GitHub sees an IP address and the app's name.
    package static func latestTag() async throws -> String {
        guard let url = URL(string: "https://api.github.com/repos/Evariops/PixelsMatters/releases/latest") else { throw UnexpectedAnswer() }
        var request = URLRequest(url: url, timeoutInterval: 20)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("PixelsMatters", forHTTPHeaderField: "User-Agent")
        request.setValue("en", forHTTPHeaderField: "Accept-Language")
        let session = URLSession(configuration: .ephemeral)
        defer { session.finishTasksAndInvalidate() }
        let (data, response) = try await session.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw UnexpectedAnswer() }
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return try decoder.decode(Release.self, from: data).tagName
    }

    /// The page of a version, built here rather than taken from the answer: the app opens nothing GitHub names.
    package static func page(of version: Version) -> URL? {
        URL(string: "https://github.com/Evariops/PixelsMatters/releases/tag/v\(version)")
    }
}
