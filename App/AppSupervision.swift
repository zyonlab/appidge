import SwiftUI
import Core
import IPCContract
import AppFeature
import NetworkExtension
import Sparkle
import UserNotifications

/// `AppidgeApp` 的后台工作:会话监督与自愈、启动恢复、存盘、授权同步、effect 处理。
extension AppidgeApp {
    /// 读 app 包内嵌扩展(`Contents/Library/SystemExtensions/*.systemextension`)的 `CFBundleVersion`
    /// ——期望运行的最新版本。读不到返回 nil(不做版本握手,退回旧行为)。
    static func bundledExtensionVersion() -> String? {
        bundledExtensionInfoValue { $0["CFBundleVersion"] as? String }
    }

    /// 读内嵌扩展声明的版本化 `NEMachServiceName`(名字唯一真相源是扩展 Info.plist,
    /// 见 XPCTransportConfig 注释)。读不到返回 nil → 候选表退回 legacy 单候选。
    static func bundledExtensionMachServiceName() -> String? {
        bundledExtensionInfoValue {
            ($0["NetworkExtension"] as? [String: Any])?["NEMachServiceName"] as? String
        }
    }

    static func bundledExtensionInfoValue<T>(_ read: ([String: Any]) -> T?) -> T? {
        let dir = Bundle.main.bundleURL.appendingPathComponent("Contents/Library/SystemExtensions", isDirectory: true)
        guard let items = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil),
              let ext = items.first(where: { $0.pathExtension == "systemextension" }) else { return nil }
        let info = ext.appendingPathComponent("Contents/Info.plist")
        guard let dict = NSDictionary(contentsOf: info) as? [String: Any] else { return nil }
        return read(dict)
    }

    /// 启动后确认接管会话真的在跑；不在就拉起来。判定是 Core 纯函数
    /// ``Core/AppState/sessionSupervisionDecision(isSessionConnected:)``，本方法只查状态 + 执行副作用。
    ///
    /// 为什么需要：会话可能在 app 不知情的情况下被停掉——最典型是切换界面语言，老实例退出时
    /// 会停掉**全部**已知会话，而 NE 配置按 app 全局只有一份，于是接班者刚起的会话被前任停掉
    /// （症状：切完语言活动列表就空了）。交接标记让这条路径不再发生，但监督是不依赖交接成功的兜底。
    ///
    /// 会话状态要等 NE 真正连上才稳定，故给一个短暂的宽限窗口再判，避免刚起就误判成「没连上」。
    @MainActor
    func superviseSession() {
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(3))
            let connected = await TransparentProxyController.isRunning()
            guard store.state.sessionSupervisionDecision(isSessionConnected: connected) == .startSession
            else { return }
            TransparentProxyController.start()
        }
    }

    /// 版本握手自愈「升级后会话绑死旧 provider=黑洞」。判定全部在 Core 的纯函数里（可测），
    /// 本方法只执行副作用。
    ///
    /// **必须允许反复调用**：自愈原先只挂在 `.extensionVersionReported` 这一个 action 边沿上，
    /// 而扩展 XPC 一连上就发版本，往往早于下面 `store.onAction` 的接线（中间隔着 ipcReceiver.start
    /// 之后的数个 await）；加上该 action 本身有去重，扩展再报同一版本也不会重新触发——
    /// 于是「升级后那一次启动」这个唯一需要自愈的场景被永久错过，表现为打开应用没有活动连接。
    /// 现在改为读当前 state 做判定，幂等由 `staleBindingHealMemo` 保证，可在任意时机安全补评估。
    @MainActor
    func maybeHealStaleBinding() {
        let decision = store.state.staleBindingHealDecision(memo: staleBindingHealMemo)
        staleBindingHealMemo.recordDecision(decision)
        switch decision {
        case .none:
            return
        case .rebindNow:
            TransparentProxyController.restart()
        case .restartForUnreachableChannel:
            // 扩展在跑但 XPC 通道不可达(监听器注册失败):重启接管一次。stop→start 的 sessionless
            // 窗口让扩展侧自检判死的坏进程退出、launchd 重生新进程重新注册 mach service(闭环见
            // Extension/ProxyExtensionProviderXPCHealth.swift)。一次为限,防重生后仍失败的无限环;
            // 之后由活动页/设置的显式警告引导用户手动「重启接管」。
            // 顺带重提交激活(幂等):「通道不可达」的另一个已实锤成因是**替换悬挂**——升级包的
            // 激活请求从未提交,旧扩展还在监听旧版本号的 mach 名。只重启会话修不了它,而版本
            // 握手自愈又依赖这条死了的通道上报版本(catch-22),这里是唯一能兜住的自动路径。
            SystemExtensionActivator.shared.activate()
            TransparentProxyController.restart()
        case .reactivateExtension:
            // 系统已明说新版本要重启电脑才生效：重启隧道是徒劳的（改不了系统注册哪个版本）。
            // 先停会话释放旧 provider 的占用，再重新提交 activation——给替换一次「不必重启电脑
            // 就完成」的机会；完成后会话由 onStateChange/会话监督重新起来。
            // 仍不行则维持旧版本接管（功能完整，停掉反而断网），由 UI 如实告知需要重启电脑。
            Task { @MainActor in
                TransparentProxyController.stop()
                try? await Task.sleep(for: .seconds(2))
                SystemExtensionActivator.shared.activate()
                try? await Task.sleep(for: .seconds(3))
                TransparentProxyController.start()
            }
        case .scheduleForcedRestart:
            // 延迟一小段再动手：给 NE 自己完成 provider 切换的机会，避免和系统的重绑打架。
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(8))
                // 期间可能已自行恢复（版本追平）——那就不必强制重启，交给 .rebindNow 那条路径。
                guard store.state.extensionNeedsRebind,
                      store.state.isLicenseActive,
                      store.state.hasCompletedOnboarding else { return }
                TransparentProxyController.restart()
            }
        }
    }

    /// 未购买时的启动弹窗调度：相位落到试用/到期就弹一次（一次为限，Proxifier 式每次启动提示）；
    /// 落到「非试用」（已购买/吊销/未激活门）则收起弹窗。相位由 Core 在授权恢复后异步落定，
    /// 故此方法既在装配尾部评估一次、又挂在 `onChange` 上捕获后续落定。授权 UI 绝不阻塞主功能。
    @MainActor
    func maybePresentTrialPrompt(_ state: TrialState) {
        // 第一次进来先走引导,别让购买弹窗盖在上面;从下次启动开始再提示。
        if case .trial = state, !store.state.hasCompletedOnboarding { trialPromptEvaluated = true }
        guard !trialPromptEvaluated else {
            // 已评估过：若已离开试用（激活/吊销等），收起可能仍开着的弹窗。
            if state == .notInTrial { showTrialPrompt = false }
            return
        }
        switch state {
        case .trial, .expired:
            trialPromptEvaluated = true
            // 等启动的天空淡出再弹,别盖在动画上。
            Task {
                try? await Task.sleep(for: LaunchSky.minimumDuration + .milliseconds(600))
                showTrialPrompt = TrialState.from(store.state.licensePhase) != .notInTrial
            }
        case .notInTrial:
            break // 尚未落定（或本就已购买）——等 onChange 再评估。
        }
    }

    /// 启动时把上次保存的配置（扫描到的目录、分配过规则的进程、是否已完成引导）
    /// 灌回 store。只用 Core.Action 里已有的 case（见
    /// AppFeature.PersistedConfiguration.restorationActions() 的 TDD 覆盖），没有
    /// 新增任何 Core.Action。没有保存过配置（首次启动，或读取失败）就什么也不做，
    /// 让 onboarding 走它本来的路。
    @MainActor
    func restorePersistedConfiguration() async {
        guard let configuration = await FilePersistenceStore().load() else { return }
        // 从 Keychain 回填密码，重启后恢复的代理不用重输。
        for action in await configuration.restorationActions(rehydratingCredentialsFrom: credentialStore) {
            store.dispatch(action)
        }
    }

    /// 启动时把上次落盘的连接日志（最近若干条）回灌进 store，重启后仍能看到历史连接。
    /// 每条走既有的 `connectionEventReceived`（按 id upsert），顺序 oldest→newest 与内存
    /// 环形缓冲一致。读不到（首次启动/无文件）就什么也不做。
    ///
    /// 回灌前统一过一遍 `normalizedForRestore()`:仍停在 `opened` 阶段的记录不可能真的还活着
    /// (上一次 app/扩展进程已经没了,不会再收到 close 事件)，原样回灌会让"活动"页永远显示一批
    /// 绿色圆点、误导用户以为它们还在跑。
    @MainActor
    func restoreRecentConnectionLog() async {
        let recent = await connectionLogFileStore.loadRecent(limit: 200)
        for entry in recent {
            store.dispatch(.connectionEventReceived(entry.normalizedForRestore()))
        }
    }

    /// 决定哪些 action 改动了 `PersistedConfiguration` 覆盖的字段(进程规则/细粒度规则表/目录/
    /// 代理服务器/路由模式/UDP 选项/引导完成态)——这些改动只挂在 `scenePhase` 切后台才存盘的话,应用在
    /// 切后台之前被重装/崩溃/强制重启,改动就静默丢了(这正是 WeChat 规则被重启打回"直连"、
    /// 手动加的 a.out 精确规则重启就消失的根因)。其余 action(流量统计、诊断结果、连接日志等)
    /// 都是运行时状态,`PersistedConfiguration` 里本来就没有对应字段，不用触发存盘。
    static func isPersistenceRelevant(_ action: Core.Action) -> Bool {
        switch action {
        case .assignRule, .addMatchRule, .removeMatchRule, .reorderMatchRules, .setMatchRuleEnabled,
             .importMatchRules, .removeMatchRules, .updateMatchRule,
             .directoryScanned, .addProxyServer, .updateProxyServer, .removeProxyServer,
             .setActiveProxyServer, .setProxyRoutingMode, .setUDPPolicy, .onboardingCompleted, .setIncognito, .clearHistory:
            return true
        default:
            return false
        }
    }

    /// 授权相位变化后，把真实透明代理会话同步到 capability gate。有效/宽限授权且已走完引导
    /// 才允许安装并启动；未激活、吊销、过期或停用成功都立即停止会话，保留设置/诊断恢复出口。
    static func shouldSynchronizeLicenseCapability(
        for action: Core.Action, isActive: Bool
    ) -> Bool {
        switch action {
        case .licenseActivateSucceeded, .licenseActivateFailed,
             .licenseValidateSucceeded, .licenseValidateFailed,
             .licenseDeactivateSucceeded, .licenseRestored,
             // 试用相位落定同样要同步能力:试用有效 → activate+start(升级替换请求也靠这条
             // 补偿路径兜底);试用过期 → stop。以前列表只有 license 类 action,试用用户升级
             // 后没有任何路径会再提交激活请求(悬挂根因之二)。
             .trialResolved:
            return true
        case .licenseClockTick:
            // 每小时 tick 只在它刚关闭 capability 时停会话；有效授权不重复 activate/start。
            return !isActive
        default:
            return false
        }
    }

    @MainActor
    func synchronizeLicenseCapability() {
        guard store.state.isLicenseActive, store.state.hasCompletedOnboarding else {
            TransparentProxyController.stop()
            return
        }
        SystemExtensionActivator.shared.checkStatus { state in
            guard store.state.isLicenseActive, store.state.hasCompletedOnboarding else {
                TransparentProxyController.stop()
                return
            }
            if case .disabled = state { return }
            SystemExtensionActivator.shared.activate()
            TransparentProxyController.start()
            // 相位（授权/试用）是异步从 Keychain 恢复后才落定的，落定前 isLicenseActive 为假、
            // 自愈判定一律 .none。这里在能力开放后再评估一次，避免「相位晚落定」把升级自愈吃掉。
            maybeHealStaleBinding()
        }
    }

    /// 从系统设置回来时重查一次:刚打开的开关马上反映出来,不用重启应用。只查询,不弹任何提示;
    /// 查到已启用时,`onStateChange` 会把会话起起来。
    @MainActor
    func recheckExtensionApproval() {
        switch store.state.extensionActivation {
        case .needsApproval, .disabled: SystemExtensionActivator.shared.checkStatus()
        case .inactive, .activating, .active, .activePendingReboot, .failed: break
        }
    }

    @MainActor
    func persistCurrentConfiguration() {
        // 配置 JSON **同步立即**落盘——改动一发生就在磁盘上,crash / 强杀不丢(退出钩子同一条路径)。
        FilePersistenceStore().saveSynchronously(PersistedConfiguration(from: store.state))
        // 密码进 Keychain:只有代理增改才变化,异步保存不拖住 JSON 的即时落地。
        let servers = Array(store.state.proxyServers.values)
        let credentialStore = credentialStore
        Task { await PersistedConfiguration.saveCredentials(from: servers, to: credentialStore) }
    }

    /// `Store` 的 effectHandler 本体。授权 effect 委托给注入了协议的 ``LicenseEffectHandler``
    /// （网络/Keychain/打开链接，与转发路径完全独立）；四类「纯下发信号」合并成一个分支经
    /// `signalMessages` 映射后下发（压 cyclomatic_complexity）。逻辑与拆分前逐一映射一致。
    static func handleEffect(
        _ effect: Core.Effect, transport: XPCAppSideTransport, connectionLogFileStore: ConnectionLogFileStore,
        processIdentityResolver: any LocalProcessIdentityResolving, licenseHandler: LicenseEffectHandler
    ) async -> Core.Action? {
        switch effect {
        case .activateLicense, .validateLicense, .deactivateLicense,
             .persistLicense, .clearPersistedLicense, .loadPersistedLicense, .openCheckout,
             .loadTrialAnchors, .persistTrialAnchors:
            // 授权与试用锚点 effect 一并委托给注入了协议的 handler（网络/Keychain/文件锚点，
            // 与转发路径完全独立）。
            return await licenseHandler.handle(effect)
        case .log:
            return nil
        case .scanDirectory:
            let entries = await FileSystemDirectoryScanner().scan()
            return .directoryScanned(entries)
        case .runDiagnostic(let processID, let kinds):
            await transport.send(ExtensionMessageHandling.diagnosticRequestMessage(processID: processID, kinds: kinds))
            return nil // 结果异步经 IPCReceiver -> diagnosticResultReceived 回灌
        case .applyProxyConfig(let servers, let activeID):
            await transport.send(ProxyConfigMapping.proxyConfigMessage(servers: servers, activeID: activeID))
            return await EnvironmentSignals.resolveProcessOriginExclusions(
                servers: servers, activeID: activeID, using: processIdentityResolver
            )
        case .applyRuleSet(let assignments, let matchRules):
            await transport.send(RuleSetMapping.ruleSetMessage(assignments: assignments, matchRules: matchRules))
            return nil // 纯下发，扩展据此更新每进程规则 + 细粒度规则表
        case .applyRoutingMode, .applyPacketCapture, .applyIncognito, .clearExtensionHistory, .applyUDPPolicy, .applyProcessOriginExclusions,
             .checkTarget:
            for message in Self.signalMessages(for: effect) { await transport.send(message) }
            return nil // 纯下发信号：路由模式 / 抓包 / UDP / 来源排除 / 试连（结果异步回灌）
        case .clearConnectionLogFile:
            await connectionLogFileStore.clear()
            return nil // 内存里的 connectionLog 已经在 reducer 里清空了,这里只清磁盘那份
        }
    }

    /// 把「纯下发信号」类 effect 映射成扩展消息（合并分支后复用，非本组 effect 返回空）。
    static func signalMessages(for effect: Core.Effect) -> [IPCContract.AppToExtensionMessage] {
        switch effect {
        case .applyRoutingMode(let mode):
            return [ProxyConfigMapping.routingModeMessage(mode)]
        case .applyPacketCapture(let enabled):
            return [ProxyConfigMapping.packetCaptureMessage(enabled)]
        case .applyIncognito(let isOn):
            return [ProxyConfigMapping.incognitoMessage(isOn)]
        case .clearExtensionHistory:
            return [.clearHistory]
        case .applyUDPPolicy(let policy):
            return [ProxyConfigMapping.udpPolicyMessage(policy)]
        case .applyProcessOriginExclusions(let found):
            let hostBundle = Bundle.main.bundleURL.resolvingSymlinksInPath().standardizedFileURL.path
            return [ProxyConfigMapping.processOriginExclusionsMessage(found, hostAppBundlePath: hostBundle)]
        case .checkTarget(let check):
            return [check.requestMessage]
        default:
            return []
        }
    }
}
