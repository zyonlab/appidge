import SwiftUI
import Core
import IPCContract
import AppFeature
import NetworkExtension
import Sparkle
import UserNotifications

/// 只为一件事存在:app 退出时同步停掉透明代理会话(SwiftUI 生命周期没有等价钩子)。
/// UI 不在,接管就不该在——否则 catch-all 拦截挂在系统上没人能管,扩展一异常全系统断网,
/// 用户只能重启电脑(见 TransparentProxyController.stopCachedSessionForTermination)。
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    /// 启动最早期(UI 尚未构建、本地化尚未读取):把界面语言对齐到用户所选,必要时重启一次生效。
    func applicationWillFinishLaunching(_ notification: Notification) {
        let isRelaunching = LanguageBootstrap.applyAtLaunch()
        AppAppearance.applyStored()
        // 已有实例在跑时不问:下面的单实例检查会让这一份退出。
        if !isRelaunching, incumbent == nil { AppRelocation.offerAtLaunch() }
    }

    /// 主窗口是单个 `Window`,SwiftUI 默认关窗即退出;这是常驻菜单栏的应用,关窗后要继续接管。
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    /// 单实例强制:代理工具**不能多开**——两个实例会抢同一个扩展的 XPC 连接与透明代理会话
    /// (重复 resync、并发 start/stop 会话、活动栏重复/错乱)。已有一个更早启动的实例在跑,就激活它、
    /// 自己退出。**例外**:语言切换重启出的新实例带 `APPIDGE_LANG_RELAUNCHED`,是有意的接班者
    /// (旧实例正随即退出),不能自杀。
    func applicationDidFinishLaunching(_ notification: Notification) {
        UNUserNotificationCenter.current().delegate = self
        guard let incumbent else { return }
        incumbent.activate()
        NSApp.terminate(nil)
    }

    private var incumbent: NSRunningApplication? {
        guard ProcessInfo.processInfo.environment["APPIDGE_LANG_RELAUNCHED"] == nil else { return nil }
        guard let bundleID = Bundle.main.bundleIdentifier else { return nil }
        let current = NSRunningApplication.current
        // 只在存在「更早启动」的实例时退让 → 存活者确定是最早那个,避免两个几乎同时启动互相退出。
        return NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
            .first { other in
                guard other != current else { return false }
                guard let mine = current.launchDate, let theirs = other.launchDate else { return true }
                return theirs < mine
            }
    }

    func applicationWillTerminate(_ notification: Notification) {
        // 第一步先停笔:静默 XPC 通道,濒死实例不再推送任何配置(防「前任迟到覆盖继任」的分叉)。
        AppTermination.quiesceTransport?()
        // 再强制同步存盘(退出前把最新配置落地,防 400ms 防抖没触发就退出丢改动),再按路径处置会话。
        AppTermination.persist?()
        switch RelaunchHandoff.terminationPolicy(isHandingOff: AppTermination.isHandingOffToSuccessor) {
        case .stopAllSessions:
            // 普通退出 / Sparkle 升级重启：UI 不在，接管就不该在。升级时扩展二进制会被整个替换，
            // 把老会话跨着 provider 替换带过去正是「绑死旧 provider」的黑洞成因——必须停。
            TransparentProxyController.stopCachedSessionForTermination()
        case .keepSessionForSuccessor:
            // 语言切换交接：扩展没变，接班实例已确认启动并持有同一份全局 NE 配置。
            // 这里若照停，停掉的正是接班者刚起的那个会话（切完语言活动列表就空了的成因）。
            // 万一交接窗口出意外，接班者启动后的会话监督会把会话拉回来（sessionSupervisionDecision）。
            break
        }
    }
}

/// 退出时的同步存盘钩子。`applicationWillTerminate` 在 AppDelegate 里、拿不到 `store`;由 App 的
/// `.task` 在窗口出现时注入一个捕获了 store 的同步存盘闭包(规则/代理只能在主窗口里改,窗口没开过
/// 就没有需要抢救的改动,所以在 `.task` 注入已足够)。只在主线程读写,满足 Swift 6 严格并发。
@MainActor
enum AppTermination {
    static var persist: (() -> Void)?
    /// 退出第一步:同步静默 XPC 通道(invalidate 连接、停掉重连),让濒死实例从此刻起不可能再向
    /// 扩展推送任何配置——双实例窗口(语言切换交接/快速重开)里「前任迟到的推送覆盖继任的全量
    /// 推送」正是配置分叉的成因之一。App init 时注入(捕获 transport)。
    static var quiesceTransport: (() -> Void)?
    /// 本次退出是不是「语言切换交接给接班实例」。只有 `LanguageBootstrap.relaunch()` 在**确认**
    /// 接班实例已启动后才置真；置真时退出不停接管会话（见 `applicationWillTerminate`）。
    /// 默认 false —— 任何其它退出路径（普通退出、Sparkle 升级重启）都照常停光会话。
    static var isHandingOffToSuccessor = false
}

/// 主窗口选中的顶层分段(活动/应用/规则/代理)提升为**跨窗口共享状态**:主窗口的分段 Picker 与
/// 菜单栏的「打开入口」都绑到同一份,菜单栏点某个入口就能把主窗口切到对应 tab。轻量 `@Observable`
/// `@MainActor`——只在主线程读写,满足 Swift 6 严格并发,不引入跨 actor 共享可变引用。
@MainActor
@Observable
final class MainTabSelection {
    var section: MainWindow.MainTab = .activity
    /// 活动页的过滤词。菜单栏面板点一个应用时也会改它。
    var filter = ""
}

/// 主窗口根内容三档切换：已激活（licensed/grace/试用中）→ 主界面或引导；未激活**且相位已
/// 落定** → 授权门；相位未落定（启动最初几百毫秒，Keychain 授权记录/试用锚点还在读）→ 占位页。
/// 落定前不渲染授权门——初始 `.unlicensed` 只是「还没读」，不是「真没授权」，直接渲染会让
/// 试用期用户每次启动都闪一下"输入许可证"锁屏。落定必然发生（`.trialResolved` 是本地读锚点、
/// 读失败也回灌空数组），不会卡在占位页（见 ``Core/AppState/isLicensePhaseResolved``）。
struct RootContentView: View {
    var store: Store
    var agent: AgentCenter
    var profiles: ProfilesModel
    var tabSelection: MainTabSelection

    /// 天空淡出,露出界面。窗口关掉再开时直接是界面。
    @State private var showsSky: Bool
    @State private var openedAt = ContinuousClock.now
    /// 这次打开走过首次引导:进主窗口后不再自动弹同样的扩展步骤。
    @State private var wentThroughOnboarding = false

    init(store: Store, agent: AgentCenter, profiles: ProfilesModel, tabSelection: MainTabSelection) {
        self.store = store
        self.agent = agent
        self.profiles = profiles
        self.tabSelection = tabSelection
        _showsSky = State(initialValue: Self.isLoading(store.state))
    }

    private static func isLoading(_ state: AppState) -> Bool { !state.isLicenseActive && !state.isLicensePhaseResolved }
    private var isLoading: Bool { Self.isLoading(store.state) }

    var body: some View {
        ZStack {
            // 天空开始淡出才挂上界面,不然工具栏会先浮在天空上。
            if !showsSky { content.transition(.identity) }
            // 不写 zIndex 的话,淡出时会掉到界面底下,看着就是一下子没了。
            if showsSky { LaunchSky().onTapGesture { if !isLoading { liftSky() } }.transition(.skyLift).zIndex(1) }
        }
        .task(id: isLoading) {
            guard showsSky, !isLoading else { return }
            let remaining = LaunchSky.minimumDuration - (ContinuousClock.now - openedAt)
            if !Motion.isReduced, remaining > .zero, (try? await Task.sleep(for: remaining)) == nil { return }
            liftSky()
        }
    }

    private func liftSky() {
        withAnimation(Motion.isReduced ? nil : .easeInOut(duration: 0.5)) { showsSky = false }
    }

    @ViewBuilder private var content: some View {
        if store.state.isLicenseActive {
            if store.state.hasCompletedOnboarding {
                MainWindow(
                    store: store, agent: agent, profiles: profiles, tabSelection: tabSelection, hasSeenExtensionSteps: wentThroughOnboarding
                )
            } else {
                OnboardingView(store: store).onAppear { wentThroughOnboarding = true }
            }
        } else if store.state.isLicensePhaseResolved {
            LicenseGateView(store: store)
        }
    }
}
