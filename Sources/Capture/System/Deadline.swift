import Foundation

enum Deadline {
    /// What `work` gives, or nil once `limit` has passed. `work` is then cancelled and left behind
    /// rather than waited for: ScreenCaptureKit may never answer, nor hear that it is cancelled.
    static func value<Value: Sendable>(
        within limit: Duration, of work: @escaping @Sendable () async -> Value?
    ) async -> Value? {
        let (results, continuation) = AsyncStream.makeStream(of: Value?.self)
        let task = Task {
            continuation.yield(await work())
            continuation.finish()
        }
        let timer = Task {
            try? await Task.sleep(for: limit)
            continuation.finish()
        }
        defer {
            task.cancel()
            timer.cancel()
        }
        for await result in results { return result }
        return nil
    }
}
