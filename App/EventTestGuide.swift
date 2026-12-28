import SwiftUI
import Core
import AppFeature

/// Shows how to make one real event happen. The target is an address reserved for documentation (RFC 5737), so the
/// rule can't affect anything, and because nothing has to resolve a name, the rule always matches.
struct EventTestGuide: View {
    static let host = "192.0.2.1"
    /// Without `--noproxy`, a shell with proxy variables would only ever talk to that proxy.
    static let command = "curl -m 5 --noproxy '*' http://\(host)"
    static let rule = ProxyMatchRule(id: RuleID("test:event"), appPattern: "*", hostPattern: host, portRange: nil, action: .block)

    var store: Store
    @State private var hasCopied = false

    var body: some View {
        let rules = store.state.rules.filter { $0.hasSameScope(as: Self.rule) && $0.action == .block && $0.isEnabled }
        let isRecorded = store.journal.events.contains {
            $0.kind == .blocked && $0.host == Self.host && Calendar.current.isDateInToday($0.date)
        }
        VStack(alignment: .leading, spacing: 12) {
            Text("试一条事件").font(.system(size: 14, weight: .semibold))
            if store.state.isIncognito {
                step(isDone: false, "先关闭无痕。开着时不记录事件。") {
                    Button("关闭无痕") { IncognitoMode.binding(store).wrappedValue = false }
                }
            }
            step(isDone: !rules.isEmpty, "加一条规则，拦截测试专用地址 \(Self.host)。它不对应任何网站。") {
                if rules.isEmpty { Button("加上规则") { store.dispatch(.addMatchRule(Self.rule)) } }
            }
            step(isDone: isRecorded, "在终端运行这条命令：") {
                Button(hasCopied ? "已拷贝" : "拷贝") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(Self.command, forType: .string)
                    hasCopied = true
                }
            }
            Text(verbatim: Self.command)
                .font(.system(size: 12, design: .monospaced)).textSelection(.enabled)
                .padding(.horizontal, 10).padding(.vertical, 7)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(.theme(Theme.field), in: RoundedRectangle(cornerRadius: 8))
                .padding(.leading, 24)
            step(isDone: isRecorded, isRecorded ? "日志里已经有这条了。" : "日志里会多一条“连接 \(Self.host) 被拦截”。") {
                if !rules.isEmpty { Button("删掉测试规则") { store.dispatch(.removeMatchRules(rules.map(\.id))) } }
            }
        }
        .font(.system(size: 13))
        .foregroundStyle(.theme(Theme.ink))
        .buttonStyle(SkyButtonStyle(height: 26))
        .padding(16)
        .frame(width: 440)
    }

    private func step(isDone: Bool, _ text: LocalizedStringKey, @ViewBuilder button: () -> some View) -> some View {
        HStack(spacing: 8) {
            Image(systemName: isDone ? "checkmark.circle.fill" : "circle")
                .foregroundStyle(.theme(isDone ? Theme.ok : Theme.muted))
                .contentTransition(.symbolEffect(.replace))
                .frame(width: 16)
            Text(text).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            button()
        }
        .frame(minHeight: 26)
        .animation(Motion.pop, value: isDone)
    }
}
