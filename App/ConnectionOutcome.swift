import AppKit
import Core

/// 一条连接现在怎么样:表格和详情共用同一套文案、图标和颜色。
struct ConnectionOutcome {
    let title: String
    let symbol: String
    let color: NSColor
    /// 一句话说清楚,用于提示和详情。
    let explanation: String?

    init(_ entry: ConnectionLogEntry) {
        if entry.rule == .observe {
            self.init(String(localized: "已放行"), "eye", Theme.observe, String(localized: "只记录它连了哪里，不经手数据，所以没有时长和流量。"))
        } else if entry.rule == .block {
            self.init(String(localized: "已拦截"), "nosign", Theme.block)
        } else if let failure = entry.insight?.failure {
            self.init(FailureText.title(failure), "xmark.octagon", Theme.block, FailureText.explanation(failure))
        } else if let proxy = entry.insight?.detour {
            self.init(RouteText.bypassed(entry.rule), "exclamationmark.triangle", Theme.block,
                      String(localized: "实际经过了 \(proxy)，不是 appidge 安排的路线。通常是系统设置里的代理。"))
        } else if let status = entry.insight?.httpStatus, status >= 400 {
            self.init(String(localized: "对方回了 \(status)"), "exclamationmark.circle", Theme.observe,
                      String(localized: "连接是通的，但对方没有给出内容（HTTP \(status)）。"))
        } else if entry.endedWithoutReply {
            self.init(String(localized: "无响应"), "exclamationmark.circle", Theme.observe,
                      String(localized: "数据已经交给代理，但到断开都没收到回复。代理可能连不到这个目标。"))
        } else {
            self.init(entry.phase)
        }
    }

    private init(_ phase: ConnectionPhase) {
        switch phase {
        case .connecting: self.init(String(localized: "连接中"), "hourglass", Theme.observe, String(localized: "已超过 1 秒还没连上。"))
        case .opened: self.init(String(localized: "活跃"), "circle.fill", Theme.ok)
        case .closed: self.init(String(localized: "已关闭"), "checkmark.circle", Theme.muted)
        case .failed: self.init(String(localized: "失败"), "xmark.octagon", Theme.block)
        }
    }

    private init(_ title: String, _ symbol: String, _ color: NSColor, _ explanation: String? = nil) {
        self.title = title
        self.symbol = symbol
        self.color = color
        self.explanation = explanation
    }
}

enum FailureText {
    /// 表格里的短说法:断在哪一步。
    static func title(_ failure: ConnectionFailure) -> String {
        if failure.cause == .noProxy { return String(localized: "没有可用代理") }
        return switch failure.step {
        case .proxyConnect: String(localized: "连不上代理")
        case .proxyHandshake: String(localized: "代理没接受")
        case .proxyTarget: String(localized: "代理连不到")
        case .directConnect: String(localized: "连不上目标")
        case .transfer: String(localized: "中途断开")
        }
    }

    /// 哪一台、哪一步、为什么。
    static func explanation(_ failure: ConnectionFailure) -> String {
        if failure.cause == .noProxy { return String(localized: "规则要走代理，但还没有可用的代理。连接已断开，没有改成直连。") }
        let proxy = failure.at ?? "?"
        let reason = [cause(failure), failure.detail].compactMap(\.self).joined(separator: " · ")
        return switch failure.step {
        case .proxyConnect: String(localized: "连不上代理 \(proxy)：\(reason)")
        case .proxyHandshake: String(localized: "代理 \(proxy) 没接受连接：\(reason)")
        case .proxyTarget: String(localized: "代理 \(proxy) 正常，但它连不到目标：\(reason)")
        case .directConnect: String(localized: "直连目标失败：\(reason)")
        case .transfer: String(localized: "传输中途断开：\(reason)")
        }
    }

    private static func refusal(_ step: ConnectionFailure.Step) -> String {
        guard step == .proxyConnect else { return String(localized: "对方拒绝连接") }
        return String(localized: "对方拒绝，代理可能没启动或端口不对")
    }

    private static func cause(_ failure: ConnectionFailure) -> String? {
        switch failure.cause {
        case .refused: refusal(failure.step)
        case .timeout: String(localized: "等待超时")
        case .unreachable: String(localized: "网络不可达")
        case .dns: String(localized: "域名解析失败")
        case .authentication: String(localized: "用户名或密码不对，或缺少认证")
        case .rejected: String(localized: "请求被拒")
        case .protocolMismatch: String(localized: "应答看不懂，代理类型可能选错了")
        case .reset: String(localized: "对方强行断开")
        case .closedEarly: String(localized: "对方提前关闭")
        case .noProxy, .other: failure.detail == nil ? String(localized: "未知原因") : nil
        }
    }
}
