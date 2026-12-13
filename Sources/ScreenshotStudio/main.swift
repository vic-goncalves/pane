import AppKit

MainActor.assumeIsolated {
    let app = NSApplication.shared
    app.delegate = AppController.shared
    app.setActivationPolicy(.accessory)
    app.run()
}
