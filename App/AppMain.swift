import SwiftUI

/// Starts the app, or in debug builds under UI tests an empty shell: tests must never start the system
/// extension, open a window or read real settings.
@main
enum AppMain {
    static func main() {
        #if DEBUG
        if ProcessInfo.processInfo.environment["APPIDGE_UI_TESTS"] == "1" { return UITestHost.main() }
        #endif
        AppidgeApp.main()
    }
}

#if DEBUG
private struct UITestHost: App {
    final class Delegate: NSObject, NSApplicationDelegate {
        func applicationWillFinishLaunching(_ notification: Notification) { NSApp.setActivationPolicy(.prohibited) }
    }

    @NSApplicationDelegateAdaptor(Delegate.self) private var delegate
    var body: some Scene { Settings { EmptyView() } }
}
#endif
