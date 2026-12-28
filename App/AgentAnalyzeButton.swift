import AppKit
import SwiftUI
import AppFeature

/// 「MCP 分析」:复制一段发给 AI 就能用的提示词。没开 MCP 时变淡,悬停说明怎么开,点了直接带过去。
struct AgentAnalyzeButton: View {
    let agent: AgentCenter
    let help: LocalizedStringKey
    let prompt: () -> String
    @Environment(\.openSettings) private var openSettings
    @State private var copies = 0
    @State private var isCopied = false

    var body: some View {
        Button(action: press) {
            // 两种文字叠着占位,换字时按钮不变宽。
            ZStack {
                Text("MCP 分析").opacity(isCopied ? 0 : 1)
                Text("已复制").opacity(isCopied ? 1 : 0)
            }
            .fixedSize()
        }
        .buttonStyle(SkyButtonStyle(height: 28))
        .opacity(agent.isEnabled ? 1 : 0.5)
        .help(agent.isEnabled ? Text(help) : Text("MCP 还没开。点一下打开「设置 → MCP」，再打开「让 AI 通过 MCP 排查网络问题」"))
        .accessibilityLabel(isCopied ? Text("已复制") : Text("MCP 分析"))
        .task(id: copies) {
            guard isCopied, (try? await Task.sleep(for: .seconds(2))) != nil else { return }
            isCopied = false
        }
    }

    private func press() {
        guard agent.isEnabled else {
            SettingsPage.agent.select()
            return openSettings()
        }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(prompt(), forType: .string)
        isCopied = true
        copies += 1
    }
}
