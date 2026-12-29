import Foundation
import Testing
@testable import appidge

extension UITests {
    @Suite("Update checks") struct UpdateCheckTests {
        @Test("looks for a new version every 6 hours, and never installs one unasked") func schedule() {
            let info = Bundle.main.infoDictionary ?? [:]
            #expect(info["SUEnableAutomaticChecks"] as? Bool == true)
            #expect(info["SUScheduledCheckInterval"] as? Int == 6 * 60 * 60)
            #expect(info["SUAutomaticallyUpdate"] == nil)
        }
    }
}
