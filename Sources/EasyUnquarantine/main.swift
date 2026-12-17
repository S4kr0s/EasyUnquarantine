import AppKit

MainActor.assumeIsolated {
    let app = NSApplication.shared, delegate = AppDelegate()
    app.delegate = delegate; app.setActivationPolicy(.regular)
    app.mainMenu = MainMenu.make(delegate: delegate)
    app.run()
}
