import AppKit
import SwiftUI
import Core
import AppFeature

/// 无痕开关:菜单栏面板、状态栏和设置共用。开着就一直开着,重启 app 也不变。
@MainActor
enum IncognitoMode {
    private static let key = "incognito"

    /// 要赶在开始收连接之前调用。
    static func restore(in store: Store) {
        if UserDefaults.standard.bool(forKey: key) { store.dispatch(.setIncognito(true, now: Date())) }
    }

    static func binding(_ store: Store) -> Binding<Bool> {
        Binding(get: { store.state.isIncognito }, set: { $0 ? askToTurnOn(store) : turnOff(store) })
    }

    static func turnOff(_ store: Store) { set(false, store) }

    /// 以前的记录删不删由用户定,不自动删。
    static func askToTurnOn(_ store: Store) {
        let alert = NSAlert()
        alert.messageText = String(localized: "开启无痕？")
        alert.informativeText = String(localized: """
        开启后，连接只显示在屏幕上，不写进磁盘，关闭无痕或退出后就没了。规则和代理照常工作。
        要不要顺便删掉以前的记录？包括连接、事件、各应用的流量和抓包文件，删除后不能恢复。
        """)
        alert.addButton(withTitle: String(localized: "只开启"))
        alert.addButton(withTitle: String(localized: "开启并删除以前的记录")).hasDestructiveAction = true
        alert.addButton(withTitle: String(localized: "取消"))
        NSApp.activate()
        let answer = alert.runModal()
        guard answer != .alertThirdButtonReturn else { return }
        set(true, store)
        if answer == .alertSecondButtonReturn { store.dispatch(.clearHistory) }
    }

    static func askToClear(_ store: Store) {
        let alert = NSAlert()
        alert.messageText = String(localized: "删除以前的记录？")
        alert.informativeText = String(localized: "连接、事件、各应用的流量和抓包文件都会删除，不能恢复。规则、代理和流量总数保留。")
        alert.addButton(withTitle: String(localized: "删除")).hasDestructiveAction = true
        alert.addButton(withTitle: String(localized: "取消"))
        if alert.runModal() == .alertFirstButtonReturn { store.dispatch(.clearHistory) }
    }

    private static func set(_ isOn: Bool, _ store: Store) {
        UserDefaults.standard.set(isOn, forKey: key)
        store.dispatch(.setIncognito(isOn, now: Date()))
    }
}
