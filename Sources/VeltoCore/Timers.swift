import Foundation

extension Timer {
    /// A timer in the run loop's common modes. `Timer.scheduledTimer` uses the default mode only, so it
    /// stalls while a menu is tracking or a modal panel runs; the common modes include both on the main loop.
    @discardableResult
    public static func common(every interval: TimeInterval, repeats: Bool = true, tolerance: TimeInterval = 0,
                              on runLoop: RunLoop = .main, block: @escaping @Sendable (Timer) -> Void) -> Timer {
        let timer = Timer(timeInterval: interval, repeats: repeats, block: block)
        timer.tolerance = tolerance
        runLoop.add(timer, forMode: .common)
        return timer
    }
}
