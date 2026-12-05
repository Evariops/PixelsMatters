import Foundation

/// Where a capture lands: `Capture 2026-12-05 at 21.52.03.png` in the chosen folder, as macOS
/// names its own screenshots, with ` (2)` and up when several land in the same second.
enum CaptureFile {
    static func name(for date: Date, attempt: Int = 1, timeZone: TimeZone = .current) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let parts = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        let stamp = String(
            format: "%04d-%02d-%02d at %02d.%02d.%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0,
            parts.hour ?? 0, parts.minute ?? 0, parts.second ?? 0)
        return attempt > 1 ? "Capture \(stamp) (\(attempt)).png" : "Capture \(stamp).png"
    }

    /// Writes `data` under a name no file has yet, creating the folder if needed. Never
    /// overwrites: the name is claimed by the write itself, not checked beforehand.
    static func save(_ data: Data, in folder: URL, date: Date, timeZone: TimeZone = .current) throws -> URL {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for attempt in 1...maxAttempts {
            let url = folder.appending(path: name(for: date, attempt: attempt, timeZone: timeZone), directoryHint: .notDirectory)
            do {
                try data.write(to: url, options: .withoutOverwriting)
                return url
            } catch CocoaError.fileWriteFileExists {
                continue
            }
        }
        throw CocoaError(.fileWriteFileExists)
    }

    private static let maxAttempts = 1000
}
