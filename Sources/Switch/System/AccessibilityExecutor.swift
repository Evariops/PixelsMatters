import Dispatch

/// Where Accessibility is asked, off the main thread. Each question waits for the app asked: half a
/// second when it hangs, and there are several to a window. Swift's own threads are as many as the
/// Mac has cores, shared by every task of the app, and none is added while they wait: a few hung
/// apps would hold them all, captures and thumbnails included. Dispatch adds one when one waits.
final class AccessibilityExecutor: TaskExecutor {
    static let shared = AccessibilityExecutor()

    private let queue = DispatchQueue(
        label: "com.evariops.pixelsmatters.accessibility", attributes: .concurrent)

    func enqueue(_ job: consuming ExecutorJob) {
        // Activating a window is what the user waits for; learning which there are is not.
        let isAwaited = job.priority.rawValue >= TaskPriority.userInitiated.rawValue
        let job = UnownedJob(job)
        let executor = asUnownedTaskExecutor()
        queue.async(qos: isAwaited ? .userInitiated : .utility) {
            job.runSynchronously(on: executor)
        }
    }
}
