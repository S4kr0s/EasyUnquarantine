import AppKit

// Top-level code runs on the main thread; Swift 5 mode just doesn't know it.
MainActor.assumeIsolated {
    let app = NSApplication.shared
    let delegate = AppDelegate()
    app.delegate = delegate
    app.setActivationPolicy(.regular)
    app.mainMenu = MainMenu.make(delegate: delegate)
    app.run()
}
