import os

/// Failures the menu cannot show. `log stream --predicate 'subsystem == "com.evariops.pixelsmatters"'` follows them.
enum Log {
    static let display = Logger(subsystem: "com.evariops.pixelsmatters", category: "display")
    static let ddc = Logger(subsystem: "com.evariops.pixelsmatters", category: "ddc")
    static let app = Logger(subsystem: "com.evariops.pixelsmatters", category: "app")
}
