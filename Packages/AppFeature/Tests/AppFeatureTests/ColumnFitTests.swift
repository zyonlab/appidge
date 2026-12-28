import Testing
@testable import AppFeature

@Suite("列宽铺满") struct ColumnFitTests {
    /// 活动页的七列。
    private let connections: [ColumnFit.Column] = [(246, 150), (230, 150), (108, 96), (160, 126), (84, 72), (84, 72), (96, 84)]
        .map { .init(preferred: $0.0, min: $0.1, max: .greatestFiniteMagnitude) }

    @Test("放不下时收窄到刚好放下,且不低于最小宽") func shrinks() {
        let widths = ColumnFit.widths(connections, available: 830)
        #expect(abs(widths.reduce(0, +) - 830) < 0.01)
        #expect(zip(widths, connections).allSatisfy { $0 >= $1.min })
    }

    @Test("连最小宽都放不下就停在最小宽") func floor() {
        #expect(ColumnFit.widths(connections, available: 100) == connections.map(\.min))
    }

    @Test("有富余时铺满,固定列不变宽") func grows() {
        let widths = ColumnFit.widths([
            .init(preferred: 84, min: 84, max: 84), .init(preferred: 700, min: 200, max: .greatestFiniteMagnitude),
            .init(preferred: 88, min: 88, max: 88)
        ], available: 1200)
        #expect(widths[0] == 84 && widths[2] == 88)
        #expect(abs(widths[1] - 1028) < 0.01)
    }

    @Test("全部到上限后不再变宽") func capped() {
        #expect(ColumnFit.widths([.init(preferred: 50, min: 40, max: 60)], available: 500) == [60])
        #expect(ColumnFit.widths([], available: 500).isEmpty)
    }
}

@Suite("安装位置") struct InstallLocationTests {
    @Test("只有「应用程序」里能装扩展") func location() {
        #expect(InstallLocation.canInstallExtension(bundlePath: "/Applications/appidge.app"))
        #expect(!InstallLocation.canInstallExtension(bundlePath: "/Volumes/appidge 0.2.35/appidge.app"))
        #expect(!InstallLocation.canInstallExtension(bundlePath: "/Users/me/Applications/appidge.app"))
        #expect(!InstallLocation.canInstallExtension(bundlePath: "/Applications-old/appidge.app"))
    }

    @Test("旧安装包不覆盖新应用") func replace() {
        #expect(InstallLocation.shouldReplace(installedBuild: "98", runningBuild: "99"))
        #expect(!InstallLocation.shouldReplace(installedBuild: "98", runningBuild: "98"))
        #expect(!InstallLocation.shouldReplace(installedBuild: "100", runningBuild: "99"))
        #expect(InstallLocation.shouldReplace(installedBuild: nil, runningBuild: "99"))
    }
}
