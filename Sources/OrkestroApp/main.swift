// Orkestro X entry point.
#if os(macOS)
import AppKit

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.regular)
app.run()
#else
// The app is macOS-only; on Linux only OrkestroCore and its tests are built.
print("Orkestro X runs on macOS.")
#endif
