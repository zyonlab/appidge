import Testing
@testable import Core

/// 卸载过的扩展在重启电脑前仍留在系统的列表里。2026-12-29 真机:列表里全是这种残留时被当成「已停用」,
/// 于是不提交安装,还让人去系统设置里打开一个不存在的开关。
@Suite("从系统列表判断扩展状态")
struct ExtensionRecordTests {
    private let leftover = ExtensionRecord(isEnabled: false, isAwaitingApproval: false, isUninstalling: true)
    private let waiting = ExtensionRecord(isEnabled: false, isAwaitingApproval: true, isUninstalling: false)
    private let enabled = ExtensionRecord(isEnabled: true, isAwaitingApproval: false, isUninstalling: false)
    private let turnedOff = ExtensionRecord(isEnabled: false, isAwaitingApproval: false, isUninstalling: false)

    @Test("只剩等重启卸载的残留 → 等于没装,要重新安装")
    func leftoversAreNotInstalled() {
        #expect(ExtensionActivation(records: [leftover, leftover]) == .inactive)
        #expect(ExtensionActivation(records: []) == .inactive)
    }

    @Test("残留不影响真正那一条的状态")
    func leftoversDoNotHideTheRealOne() {
        #expect(ExtensionActivation(records: [leftover, waiting, leftover]) == .needsApproval)
        #expect(ExtensionActivation(records: [leftover, enabled]) == .active)
        #expect(ExtensionActivation(records: [leftover, turnedOff]) == .disabled)
    }
}
