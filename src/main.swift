import Cocoa

let delegate = MainActor.assumeIsolated { AppDelegate() }
let app = NSApplication.shared
app.setActivationPolicy(.accessory) // Zero Dock icon & zero Menu Bar icon
app.delegate = delegate
app.run()
