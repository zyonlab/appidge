import SwiftUI
import Core
import IPCContract
import AppFeature
import NetworkExtension
import Sparkle
import UserNotifications

struct AppidgeApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State var store: Store
    @State private var ipcReceiver: IPCReceiver
    @State private var agent: AgentCenter
    @State private var profilesModel: ProfilesModel
    /// 主窗口分段选中态,菜单栏「打开入口」与主窗口 Picker 共享同一份(见 MainTabSelection)。
    @State private var tabSelection = MainTabSelection()
    /// 升级后陈旧绑定自愈的一次性记忆(强制重启/重绑各最多一次)。判定逻辑是 Core 里的纯函数
    /// ``Core/AppState/staleBindingHealDecision(memo:)``,本层只负责在若干时机重新评估并执行副作用。
    @State var staleBindingHealMemo = StaleBindingHealMemo.initial
    /// 未购买（试用中/已到期）时的启动弹窗是否正在展示（Proxifier 式每次启动提示）。
    @State var showTrialPrompt = false
    /// 本次启动是否已评估过启动弹窗（一次为限：相位一旦落到试用/到期就弹一次，不反复打扰）。
    @State var trialPromptEvaluated = false
    // 界面语言不在这里做 locale 环境覆盖了——改由 `LanguageBootstrap` 在启动早期对齐 AppleLanguages
    // + 切换时重启生效(见 AppDelegate.applicationWillFinishLaunching / SettingsView 的语言 Picker)。
    @Environment(\.scenePhase) private var scenePhase

    // Sparkle 自动升级:startingUpdater=true 一构造即启动后台自动检查;菜单栏「检查更新…」用其
    // `updater` 手动触发。feed URL / EdDSA 公钥读自 App/Info.plist(SUFeedURL / SUPublicEDKey)。
    // Developer ID 非沙盒 app 用标准配置即可,无需 XPC 服务分离。
    // updaterDelegate 负责在安装/重启前停掉接管会话，释放旧扩展占用，让系统扩展替换能当场完成
    // 而不是落进「重启电脑后生效」（见 UpdaterSessionRelease）。
    private static let updaterSessionRelease = UpdaterSessionRelease()
    private let updaterController = AppidgeApp.startUpdater()

    /// 每次打开都查一次新版。Sparkle 要求紧跟在启动更新器之后调用,晚了会打乱它的定时;用户关了自动检查就不查。
    private static func startUpdater() -> SPUStandardUpdaterController {
        let controller = SPUStandardUpdaterController(
            startingUpdater: true, updaterDelegate: updaterSessionRelease, userDriverDelegate: nil
        )
        if controller.updater.automaticallyChecksForUpdates { controller.updater.checkForUpdatesInBackground() }
        return controller
    }

    // 代理密码存 Keychain，不落 JSON（见 PersistedProxyServer 结构上无 password 字段）。
    let credentialStore: any CredentialStore = KeychainCredentialStore()
    // 连接日志落盘：每条连接事件顺带写 rolling JSONL，启动时 loadRecent 回灌（重启不丢历史）。
    let connectionLogFileStore: ConnectionLogFileStore

    init() {
        // XPC 连接候选:内嵌扩展 plist 里的版本化 mach service 名优先(升级黑洞名字占用的
        // 根治——新旧扩展各用各的名字),legacy 名兜底(升级窗口里系统可能还在跑旧扩展)。
        let transport = XPCAppSideTransport(
            serviceNameCandidates: XPCTransportConfig.connectionCandidates(
                preferred: Self.bundledExtensionMachServiceName()
            )
        )
        // 退出第一步的「停笔」钩子(见 applicationWillTerminate):同步静默 XPC,濒死实例不再
        // 向扩展推送任何配置——双实例窗口(语言交接/快速重开)「前任迟到覆盖继任」的分叉防线。
        AppTermination.quiesceTransport = { transport.quiesceForTermination() }
        let connectionLogFileStore = ConnectionLogFileStore()
        self.connectionLogFileStore = connectionLogFileStore
        // 本地代理进程(如 xray/myproxy)签名标识查询：libproc 查监听端口 + SecCode 取签名标识，
        // 用于转发环硬化的「来源进程自动排除」第二正交维度（见 LocalProxyOriginDiscovery）。
        let processIdentityResolver: any LocalProcessIdentityResolving = LibprocSecCodeProcessIdentityResolver()
        // 授权 effect 处理器：注入真实 API 客户端 / Keychain / 时钟（协议边界，测试用 mock）。
        // 与转发/路由完全独立——授权 effect 只经这里，绝不触碰网络接管路径。openCheckout 打开
        // 稳定购买入口（Release 默认官网定价页，由官网再跳真实支付商结账页）。
        let licenseHandler = LicenseEffectHandler.makeProduction(openCheckout: { url in
            guard let checkoutURL = URL(string: url) else { return }
            Task { @MainActor in NSWorkspace.shared.open(checkoutURL) }
        })
        // 试用时长由构建期注入（Info.plist `TrialDurationDays`，staging 可调小便于调试；缺失回落 7）。
        let store = Store(
            initialState: Core.AppState(
                trialConfig: TrialConfig(durationDays: AppLinks.trialDurationDays)
            ),
            journal: TrafficJournal.load() ?? TrafficJournal(),
            effectHandler: { effect in
                await Self.handleEffect(
                    effect, transport: transport, connectionLogFileStore: connectionLogFileStore,
                    processIdentityResolver: processIdentityResolver, licenseHandler: licenseHandler
                )
            }
        )
        // XPC(重)连上扩展时全量重推当前配置。扩展升级/重启/掉线重连后是空规则起步的,不补推
        // 就一直空转(每条 flow 回落默认直连、什么都不接管)。[weak store] 断开 store→transport→
        // store 的保留环;dispatch 必须回到主 actor。
        transport.setOnConnect { [weak store] in
            Task { @MainActor in
                // 留痕 resync 触发源(考古用):onConnect 的 resync 在恢复门开前是纯 no-op。
                NSLog("appidge: XPC connected — dispatching resyncExtension (gated on replay-complete)")
                store?.dispatch(.resyncExtension)
            }
        }
        NotificationCenter.default.addObserver(forName: .NEVPNStatusDidChange, object: nil, queue: nil) { note in
            guard (note.object as? NEVPNConnection)?.status == .connected else { return }
            transport.reconnectNow()
        }
        // XPC 通道可达性翻转沿回灌 store(连续掉线过阈值 → 不可达;收到扩展消息 → 恢复)。
        // 不可达 = 扩展监听器很可能注册失败(升级换血竞态,bootstrap "No such process")——
        // UI 据此显式警告(活动页/设置),自愈在 onAction 里有界重启接管一次(见 maybeHealStaleBinding)。
        transport.setOnReachabilityChange { [weak store] reachable in
            Task { @MainActor in store?.dispatch(.xpcChannelReachabilityChanged(reachable)) }
        }
        _store = State(initialValue: store)
        let agent = AgentCenter(store: store) { TakeoverStatus.shared.isStopped }
        agent.onProposal = { NSApp.requestUserAttention(.informationalRequest) }
        _agent = State(initialValue: agent)
        _ipcReceiver = State(initialValue: IPCReceiver(
            store: store, transport: transport, connectionLogFileStore: connectionLogFileStore,
            // 期望指纹必须与 effectHandler 下发排除名单时的 hostAppBundlePath **同一表达式**
            // (见 signalMessage 的 applyProcessOriginExclusions 分支),否则对账恒失配。
            hostAppBundlePath: Bundle.main.bundleURL.resolvingSymlinksInPath().standardizedFileURL.path
        ))
        _profilesModel = State(initialValue: ProfilesModel(
            store: store, profileStore: ProfileStore(), credentialStore: KeychainCredentialStore()
        ))
    }

    var body: some Scene {
        // 单个窗口,不是 `WindowGroup`:后者每次 `openWindow` 都会新开一个。
        Window("Appidge", id: AppWindowID.main) {
            RootContentView(store: store, agent: agent, profiles: profilesModel, tabSelection: tabSelection)
            .task {
                // 退出强制存盘钩子:捕获 store,同步落地最新配置(见 AppTermination / applicationWillTerminate)。
                AppTermination.persist = { [store, agent] in
                    agent.stop()
                    FilePersistenceStore().saveSynchronously(PersistedConfiguration(from: store.state))
                    store.journal.save()
                }
                // 扩展激活状态经 activator 的 delegate 回调回灌 store（状态栏据此如实显示）。
                SystemExtensionActivator.shared.onStateChange = { activation in
                    store.dispatch(.extensionActivationChanged(activation))
                    // 扩展获批(.active)后,必须由 app 侧启动透明代理会话,系统才会把流量交给 provider。
                    // 起会话绑到当前 active 的 provider;升级窗口里若绑到旧的,靠版本握手在新 provider
                    // 确认接管后重绑一次(见 maybeHealStaleBinding)。
                    if case .active = activation,
                       store.state.isLicenseActive,
                       store.state.hasCompletedOnboarding {
                        TransparentProxyController.start()
                    }
                }
                SystemExtensionActivator.shared.diagnose() // 启动即打印 app 看到的扩展目录(排查 not-found)
                // 读包内嵌扩展的期望版本,供"会话是否绑在旧 provider 上"的版本握手比对(见下面
                // extensionVersionReported 的处理)。启用即触发一次自愈判定。
                if let bundled = Self.bundledExtensionVersion() {
                    store.dispatch(.bundledExtensionVersionSet(bundled))
                }
                IncognitoMode.restore(in: store)
                await ipcReceiver.start()
                await restorePersistedConfiguration()
                await restoreRecentConnectionLog()
                await profilesModel.loadLibrary()
                // 进入即探测代理环境(系统代理 + 环境变量 + 额外 TUN),UI 据此解释能管哪一层。
                await EnvironmentSignals.refresh(store: store)
                // 接线放在两次 restore 之后：restore 本身就是靠重放 processDiscovered/assignRule/
                // addMatchRule 等"值得存盘"的 action 来灌回状态的,提前接线只会导致启动时又把刚读出来
                // 的东西原样存回去一次——浪费一次磁盘 I/O,不是错误,但没必要。
                var journalSavedAt = Date()
                store.onReminder = { [weak store] event in
                    guard let store else { return }
                    Task { await Reminders.shared.deliver(event, in: store.state) }
                }
                store.onAction = { action in
                    ProxyWatcher.shared.note(action)
                    if case .proxyProcessIdentitiesResolved = action { LocalProxyFollower.shared.update(store) }
                    ActivityNotes.record(action, in: store)
                    if case .connectionEventsReceived(let entries) = action { SignerInspector.shared.note(entries, in: store) }
                    // 总流量平时只在切走 / 退出时存;隔 5 分钟也存一次,强杀最多丢这一段。
                    if case .connectionEventsReceived = action, Date().timeIntervalSince(journalSavedAt) > 300 {
                        journalSavedAt = Date()
                        Task.detached(priority: .utility) { [journal = store.journal] in journal.save() }
                    }
                    // 扩展 XPC 连上回报版本时,若与包内版本不一致 = 会话绑在旧 provider 上(反复热
                    // 升级的僵尸态)→ 自动重启会话重绑最新扩展,一次为限(见 maybeHealStaleBinding)。
                    if case .extensionVersionReported = action { maybeHealStaleBinding() }
                    // XPC 通道被判不可达(扩展监听器注册失败的竞态)时同样补一次自愈评估——
                    // 注册失败时版本握手根本到不了,只有这个信号能触发恢复(有界重启接管一次)。
                    if case .xpcChannelReachabilityChanged(false) = action { maybeHealStaleBinding() }
                    // 授权记录从 Keychain 恢复落地后：若已到每日校验间隔，联网做一次新鲜度校验
                    // （离线只会进宽限，不锁）。授权与持久化无关，故放在下面的 guard 之前。
                    if case .licenseRestored = action {
                        let now = Date()
                        if store.state.isValidateDue(now: now) {
                            store.dispatch(.licenseValidateRequested(now: now))
                        }
                    }
                    if Self.shouldSynchronizeLicenseCapability(
                        for: action, isActive: store.state.isLicenseActive
                    ) {
                        synchronizeLicenseCapability()
                    }
                    switch action {
                    case .setIncognito, .clearHistory:
                        store.journal.save()
                        agent.forgetRecords()
                    case .clearConnectionLog: agent.forgetRecords()
                    default: break
                    }
                    guard Self.isPersistenceRelevant(action) else { return }
                    // 立即同步落盘(去掉 400ms 防抖):每次改动一发生就在磁盘上,crash / 强杀也不丢。
                    // 规则调序是离散按钮点击(非连续拖拽流),JSON 又小,每次同步原子写代价可忽略。
                    persistCurrentConfiguration()
                }
                // 补一次自愈评估：扩展的版本回报（XPC 一连上就发）很可能早于上面 onAction 的接线，
                // 那次回报不会触发任何观察者，而 action 去重又让它不会再报一次——只有在这里读
                // 当前 state 主动评估，「升级后那一次启动」才不会被永久错过。判定幂等。
                maybeHealStaleBinding()
                store.dispatch(.appLaunched)
                // 启动恢复完成:先开「恢复门」再全量重推。onConnect 的 resync 可能发生在恢复
                // 之前——门关着时它是纯 no-op(不再把空 state 当期望态推给扩展,分叉毒药已拔);
                // 这里开门后的这次 resync 才是第一笔全量,内容必然是恢复后的完整配置。
                store.dispatch(.configurationReplayCompleted)
                store.dispatch(.resyncExtension)
                agent.restore()
                // 授权：从 Keychain 恢复上次的授权记录（onAction 里据此决定是否需要联网校验）。
                // 授权服务不可用绝不影响上面的网络接管——两条路径完全独立。
                store.dispatch(.licenseLoadRequested)
                // 试用：读本地双锚点（Keychain + Application Support 文件）。reducer 仅在 license==nil
                // 且相位 .unlicensed 时才据此进入 .trial/.trialExpired，故排在授权恢复之后。
                store.dispatch(.trialLoadRequested)
                // 会话监督：确认接管会话真的连上了，没有就拉起来。**不假设交接一定成功**——
                // 语言切换时前任可能刚好把接班者起的会话停掉（NE 配置按 app 全局一份），
                // 交接标记只是让这件事不再发生，这里才是兜底。判定是 Core 纯函数、可反复评估。
                superviseSession()
                // 周期性时钟推进：本地判定宽限耗尽/订阅到期（防时钟回拨），到期则每日联网
                // 校验一次。幂等闸防窗口重开叠加,见 LicenseClock。
                LicenseClock.startHourlyTicks(store: store)
                ProxyWatcher.shared.start(store)
                // 环境信号周期对账(30s):代理环境 + 本地代理身份重发现——追「7890 背后监听者
                // 易主」的唯一路径,动机与实现见 EnvironmentSignals。
                EnvironmentSignals.startPeriodicRefresh(store: store)
                // **先查真实状态,再决定要不要激活/起会话**(propertiesRequest 只查询、零 UI):
                // 扩展被用户在系统设置里**停用**时,activate() 只会打扰、startVPNTunnel 必然失败,
                // XPC 也无人监听——这种状态下什么都不做,状态栏如实显示「已停用」,把人指向系统
                // 设置(真机实锤:0.2.20 前 app 曾在此状态下因 XPC 重连风暴空转 100%+ CPU)。
                // **activate 与授权相位解耦**(2026-07-27 真机实锤的升级悬挂):替换请求只认
                // 「已引导 + 未停用」。试用相位要等 trialResolved **异步**落定才 isLicenseActive,
                // 此回调到达时相位常还是 unlicensed——旧写法把 activate 也门在授权上,试用用户
                // 升级后激活请求永远不提交,系统永不替换旧扩展,而新 app 只连**新版本号**的
                // mach 名 → 通道永久中断。activate 幂等且不看授权;会话 start 才看授权。
                SystemExtensionActivator.shared.checkStatus { state in
                    if case .disabled = state { return }
                    guard store.state.hasCompletedOnboarding else { return }
                    SystemExtensionActivator.shared.activate()
                    if store.state.isLicenseActive {
                        TransparentProxyController.start()
                    }
                }
                // 相位若在装配时已落到试用/到期（快速恢复），此处评估一次；否则靠下面的 onChange。
                maybePresentTrialPrompt(TrialState.from(store.state.licensePhase))
            }
            // 未购买（试用中/已到期）时的每次启动弹窗。相位由 Core 在授权恢复后异步落定，故用
            // onChange 捕获；已授权/吊销则收起。授权 UI 故障绝不阻塞主窗口——弹窗可继续或输入凭证。
            .sheet(isPresented: $showTrialPrompt) {
                TrialPromptView(
                    store: store,
                    trial: TrialState.from(store.state.licensePhase),
                    onContinue: { showTrialPrompt = false }
                )
            }
            .onChange(of: TrialState.from(store.state.licensePhase)) { _, newValue in
                maybePresentTrialPrompt(newValue)
            }
        }
        .defaultSize(width: 1100, height: 680)
        .onChange(of: scenePhase) { _, newPhase in
            store.traffic.isForeground = newPhase == .active
            if newPhase == .active {
                // 回到前台重探一次代理环境:用户可能刚在系统设置里改了系统代理 / 开关了 myproxy。
                // 本地代理身份也顺带重发现——切走去换代理软件再切回来是最常见的易主时机。
                Task { await EnvironmentSignals.refresh(store: store) }
                recheckExtensionApproval()
            } else {
                // 简单的持久化触发点：场景失焦/进后台时落盘一次（覆盖"规则/目录被改过、
                // app 被关闭或切到后台"的常见路径）。
                persistCurrentConfiguration()
                store.journal.save()
            }
        }
        .commands {
            // App 菜单：关于 / 管理许可证（主动授权入口）+ 帮助菜单法务链接（见 AppMenuCommands）。
            AppMenuCommands(store: store, tabSelection: tabSelection)
        }

        // 「关于 Appidge」窗口：版本 + 构建号 + 检查更新 + 四条法务链接 + 购买。
        Window("关于 Appidge", id: AppWindowID.about) {
            AboutView(store: store, updater: updaterController.updater)
        }
        .windowResizability(.contentSize)

        // 「管理许可证」窗口：用户主动打开的授权入口（试用态展示 + 凭证激活 + 购买，复用设置面板逻辑）。
        Window("管理许可证", id: AppWindowID.manageLicense) {
            ManageLicenseView(store: store)
        }
        .windowResizability(.contentSize)

        Settings {
            SettingsView(store: store, agent: agent, updater: updaterController.updater)
        }

        MenuBarExtra {
            MenuBarView(store: store, tabSelection: tabSelection, updater: updaterController.updater, agent: agent)
        } label: {
            MenuBarIcon(store: store, tabSelection: tabSelection)
        }
        // .window 而非默认 .menu：内容是「仪表盘」(状态行 + Top-5 列表 + 开关),
        // 需要完整 SwiftUI 排版(语义色 / caption / 对齐),菜单渲染器会把这些收着。
        .menuBarExtraStyle(.window)
    }
}
