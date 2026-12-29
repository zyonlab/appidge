import Foundation

/// 「设置类」action 的 reduce,从 Reducer.swift 拆出(压 file_length,同 ReducerMatchRules 先例)。
/// 跨文件访问,故为 internal(非 private)。
extension Reducer {
    static func reduceSettings(_ state: AppState, _ action: Action) -> (AppState, [Effect])? {
        switch action {
        case .loopWarningRaised(let signature):
            return loopWarningRaised(signature, state)
        case .dismissLoopWarning:
            return dismissLoopWarning(state)
        case .dismissTunnelConflictWarning:
            // 只记「当前正在警示」的接口(而非全部 routed)——语义即 UI 所见:忽略我看到的这条。
            var state = state
            state.dismissedTunnelInterfaces.formUnion(state.tunnelConflictInterfaces)
            return (state, [])
        case .resetState:
            // 切档案清运行时/会话状态，但**授权与网络接管解耦**：license 是账号级、非档案级，
            // profile 切换不该把付费状态清掉（Keychain 里那份也还在）。故 license 相位/记录原样带过。
            var fresh = AppState()
            fresh.licensePhase = state.licensePhase
            fresh.license = state.license
            // 试用同样是账号/安装级、非档案级：切档案不重置试用进度与配置。
            fresh.trialConfig = state.trialConfig
            fresh.trial = state.trial
            // 落定标记跟随相位带过——切档案不该让授权门在会话中途再闪一次。
            fresh.isLicensePhaseResolved = state.isLicensePhaseResolved
            fresh.incognitoSince = state.incognitoSince
            // UDP 选项是整个应用的设置,不属于档案:切档案不能悄悄改回「拦截」。
            fresh.udpPolicy = state.udpPolicy
            return (fresh, [])
        case .setPacketCaptureEnabled(let enabled):
            var state = state
            state.isPacketCaptureEnabled = enabled
            return (state, [.applyPacketCapture(state.capturesPackets)])
        case .setUDPPolicy(let policy):
            var state = state
            state.udpPolicy = policy
            return (state, [.applyUDPPolicy(policy)])
        case .extensionActivationChanged(let activation):
            return extensionActivationChanged(activation, state)
        case .proxyProcessIdentitiesResolved(let discovery):
            return proxyProcessIdentitiesResolved(discovery, state)
        default:
            return nil
        }
    }

    /// 运行时信号(代理环境探测 / 扩展版本握手)——纯状态回灌,无副作用。拆成独立一组,
    /// 让 `reduceSettings` 的分支数保持在 cyclomatic_complexity 阈值内。
    static func reduceRuntimeSignals(_ state: AppState, _ action: Action) -> (AppState, [Effect])? {
        switch action {
        case .proxyEnvironmentDetected(let environment):
            guard state.proxyEnvironment != environment else { return (state, []) }
            var state = state
            state.proxyEnvironment = environment
            return (state, [])
        case .extensionVersionReported(let version):
            guard state.runningExtensionVersion != version else { return (state, []) }
            var state = state
            state.runningExtensionVersion = version
            return (state, [])
        case .bundledExtensionVersionSet(let version):
            guard state.bundledExtensionVersion != version else { return (state, []) }
            var state = state
            state.bundledExtensionVersion = version
            return (state, [])
        case .xpcChannelReachabilityChanged(let reachable):
            guard state.isXPCChannelReachable != reachable else { return (state, []) }
            var state = state
            state.isXPCChannelReachable = reachable
            return (state, [])
        default:
            return nil
        }
    }

    /// 配置同步(恢复门 + 指纹对账)一组——独立分组保持各组 cyclomatic_complexity 在阈值内。
    static func reduceConfigSync(_ state: AppState, _ action: Action) -> (AppState, [Effect])? {
        switch action {
        case .configurationReplayCompleted:
            guard !state.isConfigurationReplayComplete else { return (state, []) }
            var state = state
            state.isConfigurationReplayComplete = true
            return (state, [])
        case .configFingerprintReported(let reported, let expected):
            return configFingerprintReported(reported: reported, expected: expected, state)
        default:
            return nil
        }
    }

    /// 配置对账(第 2 层闭环):`reported` 是扩展上报的已落地配置指纹,`expected` 由接线层用
    /// 当前 state 注入(恢复门没开为 nil → 不对账)。一致即清连击;失配 = 分叉实锤(推送静默
    /// 丢失/双实例覆盖),连击 +1 并立刻全量 resync 自愈——上报节奏(防抖/心跳)天然限速,
    /// reducer 不再叠加自己的限速。resync 幂等,偶发的 in-flight 假失配多推一轮无害。
    private static func configFingerprintReported(
        reported: String, expected: String?, _ state: AppState
    ) -> (AppState, [Effect]) {
        guard let expected else { return (state, []) }
        var state = state
        if reported == expected {
            guard state.configFingerprintMismatchStreak != 0 else { return (state, []) }
            state.configFingerprintMismatchStreak = 0
            return (state, [])
        }
        state.configFingerprintMismatchStreak += 1
        let (_, resyncEffects) = resyncExtension(state)
        return (state, resyncEffects + [.log(
            "config fingerprint mismatch #\(state.configFingerprintMismatchStreak): "
            + "extension=\(reported) expected=\(expected); resyncing"
        )])
    }

    /// 扩展(重新)跑起来 = 新的引擎会话:之前标记的不健康态就此翻篇,并把
    /// 规则集重推给新会话。只在「不健康 → active」转变沿推一次。
    static func extensionActivationChanged(_ activation: ExtensionActivation, _ state: AppState) -> (AppState, [Effect]) {
        var state = state
        state.extensionActivation = activation
        if case .active = activation, !state.isEngineHealthy {
            state.isEngineHealthy = true
            return (state, [ruleSetPush(state)])
        }
        return (state, [])
    }

    /// 端口发现结果整体替换旧的;未变化就不推。
    ///
    /// 同一个本机端口上暂时没人监听时保留旧结果:代理多半正在重启,扩展要靠它认出「可能是刚重启的代理」,
    /// 在重新识别之前先扣住,免得把代理自己的连接送回代理。
    static func proxyProcessIdentitiesResolved(
        _ discovery: OriginExclusionDiscovery, _ state: AppState
    ) -> (AppState, [Effect]) {
        let known = state.dynamicOriginExclusion
        guard known != discovery else { return (state, []) }
        if discovery.processes.isEmpty, let port = state.activeLocalProxyPort, known.processes.contains(where: { $0.port == port }) {
            return (state, [])
        }
        var state = state
        state.dynamicOriginExclusion = discovery
        return (state, [state.originExclusionsPush])
    }

    /// 用户忽略过的不再弹(扩展每次发现都会投递)。
    static func loopWarningRaised(_ signature: String, _ state: AppState) -> (AppState, [Effect]) {
        guard !state.dismissedLoopSignatures.contains(signature) else { return (state, []) }
        var state = state
        state.loopWarning = signature
        return (state, [])
    }

    static func dismissLoopWarning(_ state: AppState) -> (AppState, [Effect]) {
        var state = state
        if let signature = state.loopWarning {
            state.dismissedLoopSignatures.insert(signature)
        }
        state.loopWarning = nil
        return (state, [])
    }
}
