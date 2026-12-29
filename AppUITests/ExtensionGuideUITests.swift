import AppKit
import Testing
import Core
@testable import appidge

extension UITests {
    /// Someone who already used appidge never sees the first-run guide again, so these steps must stand on their own.
    @MainActor @Suite("Allowing the extension again") struct ExtensionGuideUI {
        @Test("says where the switch is and offers to open it") func steps() async {
            let store = setup()
            store.dispatch(.extensionActivationChanged(.needsApproval))
            let screen = Screen(ExtensionGuideSheet(store: store), size: NSSize(width: 500, height: 420))
            await screen.wait(for: "登录项与扩展 → 网络扩展")
            #expect(screen.isEnabled("打开系统设置"))
            #expect(screen.isEnabled("以后再说"))
        }

        @Test("the banner leads to the steps") func banner() async {
            var isShown = false
            let screen = Screen(ExtensionApprovalBanner(text: "待批准") { isShown = true }, size: NSSize(width: 900, height: 60))
            await screen.wait(for: "查看步骤")
            await screen.press("查看步骤")
            #expect(isShown)
        }

        @Test("opens by itself only while approval is needed, and not right after the first-run guide") func offer() {
            #expect(MainWindow.offersExtensionGuide(.needsApproval, hasSeenSteps: false))
            #expect(!MainWindow.offersExtensionGuide(.needsApproval, hasSeenSteps: true))
            #expect(!MainWindow.offersExtensionGuide(.disabled, hasSeenSteps: false))
            #expect(!MainWindow.offersExtensionGuide(.active, hasSeenSteps: false))
        }
    }
}
