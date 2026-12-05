import Foundation
import os

/// `log stream --predicate 'subsystem == "com.evariops.pixelsmatters"'` follows it. File names
/// are logged, never what a capture shows nor where it is saved.
enum Log {
    static let capture = Logger(subsystem: "com.evariops.pixelsmatters", category: "capture")

    /// An error by its domain and code alone: its description may hold a path.
    static func describe(_ error: any Error) -> String {
        if let error = error as? GrabError { return String(describing: error) }
        let error = error as NSError
        return "\(error.domain) \(error.code)"
    }
}
