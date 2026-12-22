import Dispatch
import Foundation
import Testing

@testable import Switch

/// Blocks its thread, as a question to a hung app does.
private func block(until semaphore: DispatchSemaphore) { semaphore.wait() }

@Suite("Accessibility executor")
struct AccessibilityExecutorTests {
    /// More apps hung than Swift has threads: on those, nothing else would run until they answer.
    @Test("hung apps don't keep the app's other tasks from running")
    func otherTasksRun() async {
        let hung = DispatchSemaphore(value: 0)
        let count = ProcessInfo.processInfo.activeProcessorCount + 2
        let asked = (0..<count).map { _ in
            Task.detached(executorPreference: AccessibilityExecutor.shared) { block(until: hung) }
        }
        // They wait for this one.
        let other = await Task.detached { 7 }.value
        #expect(other == 7)
        for _ in 0..<count { hung.signal() }
        for task in asked { await task.value }
    }

    @Test("a task comes back to the executor after each wait")
    func staysOff() async {
        let onPool = await Task.detached(executorPreference: AccessibilityExecutor.shared) {
            var labels: [String] = []
            for _ in 0..<3 {
                labels.append(currentQueueLabel())
                try? await Task.sleep(for: .milliseconds(1))
            }
            return labels
        }.value
        #expect(onPool.allSatisfy { $0 == "com.evariops.pixelsmatters.accessibility" })
    }
}

private func currentQueueLabel() -> String {
    String(cString: __dispatch_queue_get_label(nil), encoding: .utf8) ?? ""
}
