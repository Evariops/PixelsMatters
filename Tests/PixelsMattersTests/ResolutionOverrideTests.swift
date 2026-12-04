import Foundation
import Testing
@testable import PixelsMatters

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

    @Test func plistReplacesTheListAndKeepsOtherKeys() throws {
        let target = ResolutionOverride.Target(vendor: 0x1E6D, product: 0x77E1, native: lg)
        #expect(target.path == "/Library/Displays/Contents/Resources/Overrides/DisplayVendorID-1e6d/DisplayProductID-77e1")

        let existing: [String: Any] = ["scale-resolutions": [Data([0, 0, 0, 1, 0, 0, 0, 1])], "DisplayProductName": "My display"]
        let data = try ResolutionOverride.plist(for: target, existing: existing)
        let plist = try #require(try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
        #expect(plist["DisplayVendorID"] as? Int == 7789)
        #expect(plist["DisplayProductID"] as? Int == 30689)
        #expect(plist["DisplayProductName"] as? String == "My display")
        #expect(ResolutionOverride.sizes(in: plist) == Set(ResolutionOverride.entries(native: lg)))
    }

    /// What macOS builds from our entries on this Mac (Retina up to a 7680-pixel backing store, 1x up to
    /// the panel), fed to the planner: an even slider from 100 % to native.
    @Test func generatedModesGiveAnEvenSliderToNative() throws {
        var modes: [ModeInfo] = []
        var id: Int32 = 1
        for size in ResolutionOverride.entries(native: lg) {
            if size.width <= 7680 && size.width % 2 == 0 {
                modes.append(ModeInfo(id: id, width: size.width / 2, height: size.height / 2, pixelWidth: size.width,
                                      pixelHeight: size.height, refreshRate: 60, ioFlags: 3, isUsable: true))
                id += 1
            }
            if size.width <= lg.width {
                let flags: UInt32 = size == lg ? 0x0200_0003 : 3
                modes.append(ModeInfo(id: id, width: size.width, height: size.height, pixelWidth: size.width,
                                      pixelHeight: size.height, refreshRate: 60, ioFlags: flags, isUsable: true))
                id += 1
            }
        }
        let plan = ResolutionPlanner.plan(modes: modes, current: nil)
        #expect(plan.steps.first?.width == 3072)
        #expect(plan.steps.last?.width == 6144)
        #expect(plan.steps.filter { $0.width <= 3840 }.allSatisfy { $0.isHiDPI })
        #expect(plan.steps.count == 65)
        #expect(zip(plan.steps, plan.steps.dropFirst()).allSatisfy { $1.width - $0.width == 48 })
    }

    @Test func tellsOursFromAnotherAppsList() {
        let ours = Set(ResolutionOverride.entries(native: lg))
        let betterDisplays: Set = [PixelSize(width: 6624, height: 3726)]
        #expect(ResolutionOverride.status(installed: nil, loaded: nil, native: lg) == .notInstalled)
        #expect(ResolutionOverride.status(installed: betterDisplays, loaded: betterDisplays, native: lg) == .foreign)
        #expect(ResolutionOverride.status(installed: ours, loaded: betterDisplays, native: lg) == .pendingActivation)
        #expect(ResolutionOverride.status(installed: ours, loaded: ours, native: lg) == .active)
    }

    @Test func writesInPlaceOnlyWhenTheFileIsWritable() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }

        let file = folder.appendingPathComponent("DisplayProductID-77e1")
        try Data(repeating: 0xFF, count: 100).write(to: file)
        #expect(try OverrideInstaller.writeInPlace(Data([1, 2, 3]), to: file.path))
        #expect(FileManager.default.contents(atPath: file.path) == Data([1, 2, 3])) // truncated, not overlaid

        try FileManager.default.setAttributes([.posixPermissions: 0o444], ofItemAtPath: file.path)
        #expect(try !OverrideInstaller.writeInPlace(Data([4]), to: file.path))
        #expect(try !OverrideInstaller.writeInPlace(Data([4]), to: folder.appendingPathComponent("missing").path))
    }

    @Test func quotingSurvivesQuotesAndBackslashes() {
        #expect(OverrideInstaller.shellQuoted("a'b") == "'a'\\''b'")
        #expect(OverrideInstaller.appleScriptQuoted("say \"hi\" \\ ok") == "\"say \\\"hi\\\" \\\\ ok\"")
    }
}
