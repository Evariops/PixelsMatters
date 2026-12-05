#if DEBUG || BENCH
import Darwin
import Synchronization

/// Counts the heap allocations — `malloc`, Swift, Objective-C and CoreFoundation alike — that
/// the calling thread makes while `body` runs, so tests and the bench can hold hot paths at
/// zero. It hooks libmalloc's `malloc_logger`, the entry point Instruments' allocation
/// recording uses; other threads' allocations are ignored. Debug and bench builds only.
enum Allocations {
    /// `false` if this libmalloc has no `malloc_logger` to hook.
    static var isAvailable: Bool { slot != nil }

    /// Allocations made by `body` on this thread, or `-1` when counting is unavailable.
    /// Measurements are serialised: the hook is process-wide. A logger already installed
    /// (Instruments, `MallocStackLogging`) keeps receiving every event, and is put back after.
    static func count(_ body: () -> Void) -> Int {
        guard let slot else { return -1 }
        return gate.withLock { _ in
            let installed = slot.pointee
            previous = installed
            counter.store(0, ordering: .relaxed)
            thread.store(UInt(bitPattern: pthread_self()), ordering: .releasing)
            slot.pointee = hook
            body()
            slot.pointee = installed
            thread.store(0, ordering: .releasing)
            return counter.load(ordering: .relaxed)
        }
    }

    private typealias Logger = @convention(c) (UInt32, UInt, UInt, UInt, UInt, UInt32) -> Void

    /// `MALLOC_LOG_TYPE_ALLOCATE`: set for malloc, calloc, realloc and valloc.
    private static let allocateFlag: UInt32 = 2

    private static let hook: Logger = { type, a, b, c, d, skip in
        Allocations.previous?(type, a, b, c, d, skip)
        guard type & Allocations.allocateFlag != 0,
            Allocations.thread.load(ordering: .acquiring) == UInt(bitPattern: pthread_self())
        else { return }
        Allocations.counter.add(1, ordering: .relaxed)
    }

    private static let counter = Atomic<Int>(0)
    private static let thread = Atomic<UInt>(0)
    private static let gate = Mutex(())
    /// The logger found in place, written under `gate` before the hook goes in.
    private nonisolated(unsafe) static var previous: Logger?

    private nonisolated(unsafe) static let slot: UnsafeMutablePointer<Logger?>? =
        dlsym(UnsafeMutableRawPointer(bitPattern: -2), "malloc_logger")  // RTLD_DEFAULT
        .map { $0.assumingMemoryBound(to: Logger?.self) }
}
#endif
