#if os(macOS)
import AppKit

/// A window that waits for an answer (`runModal`), asked from inside a task.
///
/// A task on the main actor runs as a block of the main queue. `runModal` in it waits inside that
/// block, and the main queue does nothing more until the answer: the pictures of RDP and the
/// terminals, which come through it, stood still in every tab. Run from the run loop, as a click
/// or a menu item is, the same window lets the main queue go on.
@MainActor
func outsideTask<T: Sendable>(_ body: @escaping @MainActor @Sendable () -> T) async -> T {
    await withCheckedContinuation { cont in
        // The default mode only: while another such window is open this one waits its turn.
        RunLoop.main.perform(inModes: [.default]) {
            MainActor.assumeIsolated { cont.resume(returning: body()) }
        }
    }
}

extension NSAlert {
    /// `runModal` for a task: was the first button pressed?
    @MainActor
    func confirmed() async -> Bool {
        await outsideTask { self.runModal() == .alertFirstButtonReturn }
    }
}
#endif
