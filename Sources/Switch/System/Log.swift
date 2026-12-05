import os

/// Loggers by category. Window titles are user data: never log them.
/// `log stream --predicate 'subsystem == "com.evariops.pixelsmatters"'` follows them.
enum Log {
    private static let subsystem = "com.evariops.pixelsmatters"
    static let input = Logger(subsystem: subsystem, category: "input")
    static let activation = Logger(subsystem: subsystem, category: "activation")
    static let capture = Logger(subsystem: subsystem, category: "capture")
    static let enumeration = Logger(subsystem: subsystem, category: "enumeration")
    static let lifecycle = Logger(subsystem: subsystem, category: "switcher")
    /// Open latency and capture timings, readable in Instruments (os_signpost).
    static let signposter = OSSignposter(subsystem: subsystem, category: "switcher")
}
