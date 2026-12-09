import Foundation

/// Where a capture lands: `Capture 2026-12-05 at 21.52.03.png` in the chosen folder, as macOS
/// names its own screenshots (`à` rather than `at` in French), with ` (2)` and up when several
/// land in the same second.
enum CaptureFile {
    static func name(for date: Date, attempt: Int = 1, timeZone: TimeZone = .current) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let parts = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        let day = String(format: "%04ld-%02ld-%02ld", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
        let time = String(format: "%02ld.%02ld.%02ld", parts.hour ?? 0, parts.minute ?? 0, parts.second ?? 0)
        let stamp = String(localized: "\(day) at \(time)", comment: "A capture's file name: its date, then its time")
        return attempt > 1 ? "Capture \(stamp) (\(attempt)).png" : "Capture \(stamp).png"
    }

    /// Writes `data` under a name no file has yet, creating the folder if needed. Never
    /// overwrites: the name is claimed by the move itself, not checked beforehand. Written whole
    /// aside first, so that no capture is ever found half written, even if the app stops midway.
    static func save(_ data: Data, in folder: URL, date: Date, timeZone: TimeZone = .current) throws -> URL {
        let files = FileManager.default
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
        // A folder on the same volume, made for this; some volumes have none.
        guard let aside = try? files.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: folder, create: true)
        else { return try write(data, in: folder, date: date, timeZone: timeZone) }
        defer { try? files.removeItem(at: aside) }
        let draft = aside.appending(path: "Capture.png", directoryHint: .notDirectory)
        try data.write(to: draft)
        return try claim(in: folder, date: date, timeZone: timeZone) { try files.moveItem(at: draft, to: $0) }
    }

    /// Straight into the folder, when nowhere else will do.
    private static func write(_ data: Data, in folder: URL, date: Date, timeZone: TimeZone) throws -> URL {
        try claim(in: folder, date: date, timeZone: timeZone) { try data.write(to: $0, options: .withoutOverwriting) }
    }

    /// The first name `place` succeeds with.
    private static func claim(
        in folder: URL, date: Date, timeZone: TimeZone, _ place: (URL) throws -> Void
    ) throws -> URL {
        for attempt in 1...maxAttempts {
            let url = folder.appending(path: name(for: date, attempt: attempt, timeZone: timeZone), directoryHint: .notDirectory)
            do {
                try place(url)
                return url
            } catch CocoaError.fileWriteFileExists {
                continue
            }
        }
        throw CocoaError(.fileWriteFileExists)
    }

    private static let maxAttempts = 1000
}
