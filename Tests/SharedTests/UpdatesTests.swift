import Foundation
import Testing

@testable import Shared

@Suite("Versions")
struct VersionTests {
    @Test("compares number by number, not as text")
    func ordering() throws {
        let nine = try #require(Version("v0.9.0"))
        let ten = try #require(Version("0.10.0"))
        #expect(nine < ten)
        #expect(!(ten < nine))
        #expect(Version("1.2") == Version("1.2.0"))
        let short = try #require(Version("1.2"))
        let patch = try #require(Version("1.2.1"))
        #expect(short < patch)
    }

    @Test("reads nothing but numbers and dots", arguments: ["", "v", "1..2", "1.2-beta.1", "1.2/../../evil", "1.2.3.4.5", "٣.١"])
    func invalid(text: String) {
        #expect(Version(text) == nil)
    }

    @Test("a release's page is on the project's own repository")
    func page() throws {
        let version = try #require(Version("v0.2.0"))
        #expect(GitHubReleases.page(of: version)?.absoluteString == "https://github.com/Evariops/PixelsMatters/releases/tag/v0.2.0")
    }
}

@MainActor
@Suite("Update check")
final class UpdateCheckTests {
    /// GitHub, and how many times it was asked.
    private actor Server {
        private(set) var requests = 0
        private let tag: String?

        init(tag: String?) { self.tag = tag }

        func latest() throws -> String {
            requests += 1
            guard let tag else { throw URLError(.notConnectedToInternet) }
            return tag
        }
    }

    private let defaults: UserDefaults
    private var date = Date(timeIntervalSinceReferenceDate: 0)

    init() {
        let suite = "PixelsMattersTests-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
    }

    private func check(_ server: Server, current: String? = "0.1.0") -> UpdateCheck {
        UpdateCheck(
            current: current.flatMap(Version.init), defaults: defaults, now: { [self] in date },
            fetch: { try await server.latest() }
        )
    }

    @Test("asks nothing until it is turned on")
    func offByDefault() async {
        let server = Server(tag: "v0.2.0")
        let updates = check(server)
        #expect(!updates.isEnabled)
        updates.checkIfDue()
        await updates.settle()
        #expect(await server.requests == 0)
        #expect(updates.newer == nil)
    }

    @Test("tells of a newer version, and remembers it at the next launch")
    func newer() async {
        let server = Server(tag: "v0.2.0")
        let updates = check(server)
        updates.isEnabled = true
        await updates.settle()
        #expect(updates.newer?.description == "0.2.0")

        #expect(check(server).newer?.description == "0.2.0")
        // Once installed, it is no news.
        #expect(check(server, current: "0.2.0").newer == nil)
    }

    @Test("neither the same version nor an older one is an update", arguments: ["v0.1.0", "v0.0.9", "nightly"])
    func notNewer(tag: String) async {
        let updates = check(Server(tag: tag))
        updates.isEnabled = true
        await updates.settle()
        #expect(updates.newer == nil)
    }

    @Test("asks once a day, answered or not")
    func onceADay() async {
        for tag in ["v0.1.0", nil] {
            let server = Server(tag: tag)
            let updates = check(server)
            updates.isEnabled = false
            updates.isEnabled = true
            await updates.settle()
            date.addTimeInterval(UpdateCheck.interval - 1)
            updates.checkIfDue()
            await updates.settle()
            #expect(await server.requests == 1)
            date.addTimeInterval(1)
            updates.checkIfDue()
            await updates.settle()
            #expect(await server.requests == 2)
        }
    }

    @Test("forgets everything once turned off")
    func turnedOff() async {
        let updates = check(Server(tag: "v0.2.0"))
        updates.isEnabled = true
        await updates.settle()
        updates.isEnabled = false
        #expect(updates.newer == nil)
        #expect(defaults.object(forKey: "updates.latest") == nil)
        #expect(defaults.object(forKey: "updates.lastCheck") == nil)
        #expect(!check(Server(tag: nil)).isEnabled)
    }

    @Test("a build without a version has nothing to compare")
    func noVersion() async {
        let server = Server(tag: "v0.2.0")
        let updates = check(server, current: nil)
        updates.isEnabled = true
        await updates.settle()
        #expect(await server.requests == 0)
    }
}
