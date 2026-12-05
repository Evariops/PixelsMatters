import os

/// `log stream --predicate 'subsystem == "com.evariops.pixelsmatters"'` follows it. File names
/// are logged, never what a capture shows.
enum Log {
    static let screenshot = Logger(subsystem: "com.evariops.pixelsmatters", category: "screenshot")
}
