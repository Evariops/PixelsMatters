import Foundation
import Testing
@testable import Monitors

struct ResolutionOverrideTests {
    private let lg = PixelSize(width: 6144, height: 3456)
    private let builtIn = PixelSize(width: 3456, height: 2234)

    @Test func targetsGoFromRetinaToNativeInEvenSteps() {
        let sizes = ResolutionOverride.targetSizes(native: lg)
        #expect(sizes.first == PixelSize(width: 3072, height: 1728))
        #expect(sizes.last == lg)
        #expect(sizes.count == 65)
        #expect(zip(sizes, sizes.dropFirst()).allSatisfy { $1.width - $0.width == 48 })
        #expect(sizes.contains(PixelSize(width: 3312, height: 1863)))
    }

    @Test func builtInPanelKeepsItsAspectRatio() {
        let sizes = ResolutionOverride.targetSizes(native: builtIn)
        #expect(sizes.first == PixelSize(width: 1728, height: 1117))
        #expect(sizes.last == builtIn)
        #expect(zip(sizes, sizes.dropFirst().dropLast()).allSatisfy { $1.width - $0.width == 24 })
        #expect(sizes.allSatisfy { abs(Double($0.width) / Double($0.height) - 3456.0 / 2234.0) < 0.001 })
    }

    @Test func entriesDeclareEachSizeAt1xAnd2x() {
        let entries = Set(ResolutionOverride.entries(native: lg))
        #expect(entries.contains(PixelSize(width: 3312, height: 1863)))
        #expect(entries.contains(PixelSize(width: 6624, height: 3726)))
        // 65 sizes at 1x and 65 at 2x, 6144 × 3456 being both native 1x and 3072 at 2x.
        #expect(entries.count == 129)
    }

    /// Same bytes as BetterDisplay's entry for 6624 × 3726.
    @Test func encodesBigEndianPairs() {
        let data = ResolutionOverride.encode(PixelSize(width: 6624, height: 3726))
        #expect(data == Data([0x00, 0x00, 0x19, 0xE0, 0x00, 0x00, 0x0E, 0x8E]))
        #expect(ResolutionOverride.decode(data) == PixelSize(width: 6624, height: 3726))
        // 16-byte entries (with flags) decode to their size.
        #expect(ResolutionOverride.decode(data + Data([0, 0, 0, 9, 0, 0x20, 0, 0])) == PixelSize(width: 6624, height: 3726))
    }

    /// Apple's override for the built-in panel of a 16" MacBook Pro, reduced: a file in /Library replaces it.
    private let appleBuiltIn: [String: Any] = [
        "DisplayProductName": "Color LCD",
        "IOGFlags": 4,
        "scale-resolutions": [
            ResolutionOverride.encode(PixelSize(width: 4112, height: 2658)),
            Data([0, 0, 0x0A, 0, 0, 0, 0x06, 0x40, 0, 0, 0, 1]), // 2560 × 1600, with flags
        ],
    ]

    @Test func plistStartsFromApplesFileAndAddsOurList() throws {
        let target = ResolutionOverride.Target(vendor: 0x1E6D, product: 0x77E1, native: lg)
        #expect(target.path == "/Library/Displays/Contents/Resources/Overrides/DisplayVendorID-1e6d/DisplayProductID-77e1")
        #expect(target.systemPath == "/System/Library/Displays/Contents/Resources/Overrides/DisplayVendorID-1e6d/DisplayProductID-77e1")

        let existing: [String: Any] = ["scale-resolutions": [Data([0, 0, 0, 1, 0, 0, 0, 1])], "DisplayProductName": "My display"]
        let data = try ResolutionOverride.plist(for: target, existing: existing, system: appleBuiltIn)
        let plist = try #require(try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
        #expect(plist["DisplayVendorID"] as? Int == 7789)
        #expect(plist["DisplayProductID"] as? Int == 30689)
        #expect(plist["DisplayProductName"] as? String == "My display") // the file in place wins over Apple's
        #expect(plist["IOGFlags"] as? Int == 4)
        #expect(plist[ResolutionOverride.markerKey] as? Int == ResolutionOverride.listVersion)

        let entries = try #require(plist["scale-resolutions"] as? [Data])
        // Apple's first, as they are, then ours; the other app's list is gone.
        #expect(Array(entries.prefix(2)) == appleBuiltIn["scale-resolutions"] as? [Data])
        #expect(entries.count == 2 + 129)
        #expect(!entries.contains(Data([0, 0, 0, 1, 0, 0, 0, 1])))
    }

    /// The built-in panel ran 2385 × 1541 from BetterDisplay's list, which ours lacks: without it, WindowServer reset
    /// both displays' resolution and arrangement at the next start.
    @Test func theSizeInUseStaysInTheList() throws {
        let target = ResolutionOverride.Target(vendor: 0x610, product: 0xA05F, native: builtIn)
        let inUse = PixelSize(width: 4770, height: 3082)
        #expect(!ResolutionOverride.allEntries(native: builtIn, system: appleBuiltIn).contains(ResolutionOverride.encode(inUse)))

        let data = try ResolutionOverride.plist(for: target, existing: nil, system: appleBuiltIn, keeping: [inUse, builtIn])
        let plist = try #require(try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
        let entries = try #require(plist["scale-resolutions"] as? [Data])
        #expect(entries.last == ResolutionOverride.encode(inUse))
        #expect(entries.count == Set(entries).count) // the native size, already there, is not added twice

        // The extra size does not make the list look outdated.
        #expect(ResolutionOverride.status(installed: plist, system: appleBuiltIn, native: builtIn, modes: []) == .pendingActivation)
    }

    @Test func applesEntriesAreNotRepeated() {
        let system: [String: Any] = ["scale-resolutions": [ResolutionOverride.encode(builtIn)]]
        let entries = ResolutionOverride.allEntries(native: builtIn, system: system)
        #expect(entries.count == Set(entries).count)
        #expect(entries.first == ResolutionOverride.encode(builtIn))
    }

    /// What macOS builds from our entries on this Mac (Retina up to a 7680-pixel backing store, 1x up to
    /// the panel), fed to the planner: an even slider from 100 % to native.
    private func generatedModes(native: PixelSize) -> [ModeInfo] {
        var modes: [ModeInfo] = []
        var id: Int32 = 1
        for size in ResolutionOverride.entries(native: native) {
            if size.width <= 7680 && size.width % 2 == 0 {
                modes.append(ModeInfo(id: id, width: size.width / 2, height: size.height / 2, pixelWidth: size.width,
                                      pixelHeight: size.height, refreshRate: 60, ioFlags: 3, isUsable: true))
                id += 1
            }
            if size.width <= native.width {
                let flags: UInt32 = size == native ? 0x0200_0003 : 3
                modes.append(ModeInfo(id: id, width: size.width, height: size.height, pixelWidth: size.width,
                                      pixelHeight: size.height, refreshRate: 60, ioFlags: flags, isUsable: true))
                id += 1
            }
        }
        return modes
    }

    /// The panel's stock modes: 100 % and native, nothing in between.
    private func stockModes(native: PixelSize) -> [ModeInfo] {
        [
            ModeInfo(id: 1, width: native.width / 2, height: native.height / 2, pixelWidth: native.width,
                     pixelHeight: native.height, refreshRate: 60, ioFlags: 0x0200_0003, isUsable: true),
            ModeInfo(id: 2, width: native.width, height: native.height, pixelWidth: native.width,
                     pixelHeight: native.height, refreshRate: 60, ioFlags: 0x0200_0003, isUsable: true),
        ]
    }

    @Test func generatedModesGiveAnEvenSliderToNative() throws {
        let plan = ResolutionPlanner.plan(modes: generatedModes(native: lg), current: nil)
        #expect(plan.steps.first?.width == 3072)
        #expect(plan.steps.last?.width == 6144)
        #expect(plan.steps.filter { $0.width <= 3840 }.allSatisfy { $0.isHiDPI })
        #expect(plan.steps.count == 65)
        #expect(zip(plan.steps, plan.steps.dropFirst()).allSatisfy { $1.width - $0.width == 48 })
    }

    @Test func activeOnlyOnceTheModesAreThere() {
        let ours: [String: Any] = [
            "scale-resolutions": ResolutionOverride.allEntries(native: lg, system: nil),
            ResolutionOverride.markerKey: ResolutionOverride.listVersion,
        ]
        // The file on disk is not what WindowServer loaded: the modes tell.
        #expect(ResolutionOverride.status(installed: ours, system: nil, native: lg, modes: generatedModes(native: lg)) == .active)
        #expect(ResolutionOverride.status(installed: ours, system: nil, native: lg, modes: stockModes(native: lg)) == .pendingActivation)
        #expect(ResolutionOverride.status(installed: nil, system: nil, native: lg, modes: stockModes(native: lg)) == .notInstalled)
    }

    @Test func tellsOursFromAnotherAppsList() {
        let betterDisplays: [String: Any] = ["scale-resolutions": [ResolutionOverride.encode(PixelSize(width: 6624, height: 3726))]]
        #expect(ResolutionOverride.status(installed: betterDisplays, system: nil, native: lg, modes: []) == .foreign)

        // Written before the marker: exactly this version's list, and nothing of Apple's to add.
        let legacy: [String: Any] = ["scale-resolutions": ResolutionOverride.entries(native: lg).map(ResolutionOverride.encode)]
        #expect(ResolutionOverride.status(installed: legacy, system: nil, native: lg, modes: generatedModes(native: lg)) == .active)
    }

    /// The built-in panel's file of an earlier version left Apple's sizes out: it needs an update.
    @Test func ourListWithoutApplesIsOutdated() {
        let legacy: [String: Any] = ["scale-resolutions": ResolutionOverride.entries(native: builtIn).map(ResolutionOverride.encode)]
        #expect(ResolutionOverride.status(installed: legacy, system: appleBuiltIn, native: builtIn, modes: []) == .outdated)

        // A list of ours with other sizes, from a later or earlier step ratio.
        let older: [String: Any] = [
            "scale-resolutions": Array(ResolutionOverride.allEntries(native: lg, system: nil).dropFirst()),
            ResolutionOverride.markerKey: 1,
        ]
        #expect(ResolutionOverride.status(installed: older, system: nil, native: lg, modes: []) == .outdated)
    }

    // MARK: Installation

    /// With what AppleScript reports of a command that fails: its error output.
    private func runScript(_ script: String) throws -> (status: Int32, errors: String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", script]
        let errors = Pipe()
        process.standardError = errors
        try process.run()
        process.waitUntilExit()
        return (process.terminationStatus, String(decoding: errors.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self))
    }

    private func makeOverridesFolder() throws -> (base: URL, folder: URL, file: URL, checked: [String]) {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let folder = base.appendingPathComponent("Overrides/DisplayVendorID-1e6d")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let checked = [base.path, base.appendingPathComponent("Overrides").path, folder.path]
        return (base, folder, folder.appendingPathComponent("DisplayProductID-77e1"), checked)
    }

    /// The script root runs, run here as the user: a link planted at the target is replaced, never written through.
    @Test func installScriptReplacesLinksWithoutFollowingThem() throws {
        let (base, folder, file, checked) = try makeOverridesFolder()
        defer { try? FileManager.default.removeItem(at: base) }
        let victim = base.appendingPathComponent("victim")
        try Data("secret".utf8).write(to: victim)
        let script = OverrideInstaller.installScript(
            data: Data("new content".utf8), folder: folder.path, file: file.path, checkedFolders: checked, owner: getuid()
        )

        #expect(link(victim.path, file.path) == 0)
        let run = try runScript(script)
        #expect(run.status == 0)
        #expect(run.errors.isEmpty)
        #expect(FileManager.default.contents(atPath: file.path) == Data("new content".utf8))
        #expect(FileManager.default.contents(atPath: victim.path) == Data("secret".utf8))

        try FileManager.default.removeItem(at: file)
        try FileManager.default.createSymbolicLink(at: file, withDestinationURL: victim)
        #expect(try runScript(script).status == 0)
        // A regular file now: attributesOfItem does not follow links.
        #expect(try FileManager.default.attributesOfItem(atPath: file.path)[.type] as? FileAttributeType == .typeRegular)
        #expect(FileManager.default.contents(atPath: file.path) == Data("new content".utf8))
        #expect(FileManager.default.contents(atPath: victim.path) == Data("secret".utf8))
        // Nothing left behind.
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path) == [file.lastPathComponent])
    }

    @Test func installScriptRefusesAFolderOthersCanWrite() throws {
        let (base, folder, file, checked) = try makeOverridesFolder()
        defer { try? FileManager.default.removeItem(at: base) }
        try FileManager.default.setAttributes([.posixPermissions: 0o775], ofItemAtPath: folder.path)
        let script = OverrideInstaller.installScript(
            data: Data("new".utf8), folder: folder.path, file: file.path, checkedFolders: checked, owner: getuid()
        )
        let run = try runScript(script)
        #expect(run.status == 3)
        #expect(run.errors.contains("unsafe folder"))
        #expect(!FileManager.default.fileExists(atPath: file.path))
    }

    @Test func removeScriptTakesTheFileAndItsEmptyFolder() throws {
        let (base, folder, file, checked) = try makeOverridesFolder()
        defer { try? FileManager.default.removeItem(at: base) }
        let script = OverrideInstaller.removeScript(folder: folder.path, file: file.path, checkedFolders: checked, owner: getuid())
        let victim = base.appendingPathComponent("victim")
        try Data("secret".utf8).write(to: victim)
        try FileManager.default.createSymbolicLink(at: file, withDestinationURL: victim)
        // Another product of the same manufacturer.
        let other = folder.appendingPathComponent("DisplayProductID-1")
        try Data("other".utf8).write(to: other)

        #expect(try runScript(script).status == 0)
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path) == [other.lastPathComponent])
        #expect(FileManager.default.contents(atPath: victim.path) == Data("secret".utf8))

        try FileManager.default.removeItem(at: other)
        try Data("ours".utf8).write(to: file)
        #expect(try runScript(script).status == 0)
        #expect(!FileManager.default.fileExists(atPath: folder.path))
    }

    @Test func removeScriptRefusesAFolderOthersCanWrite() throws {
        let (base, folder, file, checked) = try makeOverridesFolder()
        defer { try? FileManager.default.removeItem(at: base) }
        try Data("ours".utf8).write(to: file)
        try FileManager.default.setAttributes([.posixPermissions: 0o775], ofItemAtPath: folder.path)
        let script = OverrideInstaller.removeScript(folder: folder.path, file: file.path, checkedFolders: checked, owner: getuid())
        #expect(try runScript(script).status == 3)
        #expect(FileManager.default.fileExists(atPath: file.path))
    }

    /// What Remove puts back: the last file of another app, never one of ours.
    @Test func removingGoesBackToTheOtherAppsFile() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let target = ResolutionOverride.Target(vendor: 0x1E6D, product: 0x77E1, native: lg)
        #expect(OverrideInstaller.previousOverride(of: target, in: folder) == nil)

        func save(_ plist: [String: Any], as name: String) throws -> Data {
            let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
            try data.write(to: folder.appendingPathComponent("\(name).plist"))
            return data
        }
        let prefix = "DisplayVendorID-1e6d_DisplayProductID-77e1_"
        let ours: [String: Any] = [
            "scale-resolutions": ResolutionOverride.allEntries(native: lg, system: nil), ResolutionOverride.markerKey: 1,
        ]
        _ = try save(ours, as: prefix + "2026-12-01")
        #expect(OverrideInstaller.previousOverride(of: target, in: folder) == nil)
        _ = try save(["scale-resolutions": [Data([0])]], as: prefix + "2026-12-02")
        let last = try save(["scale-resolutions": [Data([1])]], as: prefix + "2026-12-03")
        _ = try save(ours, as: prefix + "2026-12-04")
        _ = try save(["scale-resolutions": [Data([2])]], as: "DisplayVendorID-610_DisplayProductID-a05f_2026-12-05")
        #expect(OverrideInstaller.previousOverride(of: target, in: folder) == last)
    }

    @Test func readsWhatOsascriptAnswers() {
        guard case .cancelled = OverrideInstaller.failure(from: "65:140: execution error: User canceled. (-128)\n", status: 1) else {
            Issue.record("a dismissed dialog is not a failure")
            return
        }
        guard case let .failed(message) = OverrideInstaller.failure(
            from: "65:140: execution error: unsafe folder: /Library/Displays (3)\n", status: 1
        ) else {
            Issue.record("not a dismissed dialog")
            return
        }
        #expect(message == "unsafe folder: /Library/Displays (3)")
    }

    @Test func keepsTheFirstBackupAndTheLatest() {
        let names = (1...8).map { "DisplayVendorID-610_DisplayProductID-a05f_2026-12-0\($0).plist" }
        #expect(OverrideInstaller.prunedBackups(names) == Array(names[1...3]))
        #expect(OverrideInstaller.prunedBackups(Array(names.prefix(5))).isEmpty)
    }

    @Test func quotingSurvivesQuotes() {
        #expect(OverrideInstaller.shellQuoted("a'b") == "'a'\\''b'")
    }
}
