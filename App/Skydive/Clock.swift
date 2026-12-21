import Foundation

/// The monotonic clock shared with the runner process (both read CLOCK_UPTIME_RAW).
func uptimeNs() -> Int64 { Int64(clock_gettime_nsec_np(CLOCK_UPTIME_RAW)) }

/// Runs `body` on the main thread, from any thread.
func onMain(_ body: @escaping @MainActor () -> Void) {
    DispatchQueue.main.async { MainActor.assumeIsolated(body) }
}

/// Runs `body` on the main thread after `ms`; the returned closure cancels it.
@discardableResult
func onMain(after ms: Int64, _ body: @escaping @MainActor () -> Void) -> () -> Void {
    let item = DispatchWorkItem { MainActor.assumeIsolated(body) }
    DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(Int(max(0, ms))), execute: item)
    return { item.cancel() }
}
