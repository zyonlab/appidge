import SwiftUI
import UniformTypeIdentifiers
import Core
import AppFeature

/// Rule import in two steps: paste rules converted to our format, then check what will happen before anything changes.
struct RuleImportSheet: View {
    let store: Store
    /// The ids that were added, so the rules page can offer an undo.
    let onImport: ([RuleID]) -> Void
    @Environment(\.dismiss) private var dismiss

    private enum Copied { case example, guide }

    @State private var text = ""
    @State private var result: RuleImport?
    @State private var failure: LocalizedStringKey?
    @State private var copied: Copied?
    @State private var isPickingFile = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("导入规则").font(.system(size: 16, weight: .semibold)).padding(.horizontal, 20).padding(.top, 18).padding(.bottom, 12)
            if let result { preview(result) } else { input }
        }
        .font(.system(size: 13))
        .foregroundStyle(.theme(Theme.ink))
        .frame(width: 740, height: 560)
        .background(.theme(Theme.drawer))
        .fileImporter(isPresented: $isPickingFile, allowedContentTypes: [.json, .plainText]) { picked in
            guard case .success(let url) = picked else { return }
            let isScoped = url.startAccessingSecurityScopedResource()
            defer { if isScoped { url.stopAccessingSecurityScopedResource() } }
            guard let content = try? String(contentsOf: url, encoding: .utf8) else {
                failure = "这个文件读不出来。"
                return
            }
            text = content
            check()
        }
    }

    // MARK: Step 1

    private var input: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text("格式示例").fontWeight(.semibold)
                Spacer()
                Button(copied == .example ? "已复制" : "复制示例") { copy(RuleImport.example, .example) }.buttonStyle(SkyButtonStyle())
                Button(copied == .guide ? "已复制" : "复制给 AI 的转换说明") { copy(Self.guide, .guide) }.buttonStyle(SkyButtonStyle())
                    .help("包含格式和转换要求，和你的规则一起发给 AI")
            }
            Text(verbatim: RuleImport.example)
                .font(.system(size: 11.5, design: .monospaced)).textSelection(.enabled)
                .padding(10).frame(maxWidth: .infinity, alignment: .leading)
                .background(.theme(Theme.stripe), in: RoundedRectangle(cornerRadius: 8))
            Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 5) {
                field("app", String(localized: "应用标识，例如 com.google.Chrome；* 表示任意应用"))
                field("host", String(localized: "域名或 IP；*.example.com 只含子域名，不含 example.com；* 表示所有目标"))
                field("port", String(localized: "可以不写；443 或 80-443"))
                field("action", String(localized: "proxy 走代理，direct 直连，block 拦截"))
            }
            Text("转换好的规则").fontWeight(.semibold).padding(.top, 4)
            TextEditor(text: $text)
                .font(.system(size: 12, design: .monospaced))
                .scrollContentBackground(.hidden)
                .padding(6)
                .background(.theme(Theme.field), in: RoundedRectangle(cornerRadius: 8))
                .accessibilityLabel("转换好的规则")
            Text(failure ?? "粘贴到上面，或选一个 .json 文件。").foregroundStyle(.theme(failure == nil ? Theme.muted : Theme.block))
            HStack {
                Button("选文件…") { isPickingFile = true }.buttonStyle(SkyButtonStyle(height: 28))
                Spacer()
                cancel
                Button("检查", action: check).keyboardShortcut(.defaultAction).buttonStyle(SkyButtonStyle(prominent: true, height: 28))
            }
        }
        .padding(.horizontal, 20).padding(.bottom, 18)
    }

    /// Verbatim: as a localized key the asterisks would be read as Markdown.
    private func field(_ name: String, _ meaning: String) -> some View {
        GridRow {
            Text(verbatim: name).font(.system(size: 12, design: .monospaced))
            Text(verbatim: meaning).foregroundStyle(.theme(Theme.muted))
        }
    }

    private var cancel: some View {
        Button("取消") { dismiss() }.keyboardShortcut(.cancelAction).buttonStyle(SkyButtonStyle(height: 28))
    }

    private func copy(_ string: String, _ what: Copied) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(string, forType: .string)
        copied = what
    }

    private func check() {
        failure = nil
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            failure = "先粘贴规则，或选一个文件。"
            return
        }
        do {
            result = try RuleImport(Data(text.utf8), existing: store.state.rules)
        } catch RuleImport.Failure.noRules {
            failure = "没有找到 rules 列表。"
        } catch {
            failure = "不是有效的 JSON，检查一下逗号、引号和括号。"
        }
    }

    // MARK: Step 2

    private func preview(_ result: RuleImport) -> some View {
        VStack(spacing: 0) {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    if result.rules.isEmpty {
                        Text("没有能导入的规则。").padding(.bottom, 10)
                    } else {
                        Text("会导入 \(result.rules.count) 条").fontWeight(.semibold).padding(.bottom, 4)
                        ForEach(result.rules) { rule in row(rule) }
                    }
                    if let position = result.catchAll {
                        Text("第 \(position) 条对所有应用和目标生效，排在它后面的规则都不会命中。")
                            .foregroundStyle(.theme(Theme.observe)).padding(.top, 10)
                    }
                    if !result.skipped.isEmpty {
                        Text("不导入 \(result.skipped.count) 条").fontWeight(.semibold).padding(.top, 16).padding(.bottom, 4)
                        ForEach(result.skipped) { rule in skipped(rule) }
                    }
                }
                .padding(.horizontal, 20).padding(.bottom, 12)
            }
            HStack(spacing: 10) {
                Button("返回修改") { self.result = nil }.buttonStyle(SkyButtonStyle(height: 28))
                Text("导入的规则排在最上面，次序不变。").foregroundStyle(.theme(Theme.muted))
                Spacer()
                cancel
                Button("导入 \(result.rules.count) 条") {
                    store.dispatch(.importMatchRules(result.rules))
                    onImport(result.rules.map(\.id))
                    dismiss()
                }
                .keyboardShortcut(.defaultAction).buttonStyle(SkyButtonStyle(prominent: true, height: 28)).disabled(result.rules.isEmpty)
            }
            .padding(.horizontal, 20).frame(height: 56)
            .overlay(alignment: .top) { Rectangle().fill(.theme(Theme.line)).frame(height: 1) }
        }
    }

    private func row(_ rule: ProxyMatchRule) -> some View {
        line {
            Text(verbatim: rule.appPattern == "*" ? String(localized: "任意应用") : KnownApp.find(rule.appPattern, store.state)?.name ?? rule.appPattern)
                .lineLimit(1).truncationMode(.middle).frame(width: 220, alignment: .leading)
            HStack(spacing: 10) {
                Text(verbatim: rule.hostPattern == "*" ? String(localized: "所有目标") : rule.hostPattern).lineLimit(1).truncationMode(.middle)
                if let ports = rule.portRange { Text("端口 \(PortText.format(ports))").foregroundStyle(.theme(Theme.muted)) }
            }
            Spacer(minLength: 8)
            RouteChip(rule: rule.action, isShort: true)
        }
    }

    private func skipped(_ rule: RuleImport.Skipped) -> some View {
        line {
            Text("第 \(rule.id) 条").foregroundStyle(.theme(Theme.muted)).frame(width: 64, alignment: .leading)
            Text(verbatim: "\(rule.app.isEmpty ? "?" : rule.app) → \(rule.host.isEmpty ? "?" : rule.host)").lineLimit(1).truncationMode(.middle)
            Spacer(minLength: 8)
            Text(Self.reason(rule.reason)).foregroundStyle(.theme(Theme.block))
        }
    }

    private func line(@ViewBuilder _ content: () -> some View) -> some View {
        HStack(spacing: 8, content: content)
            .frame(height: 32)
            .overlay(alignment: .bottom) { Rectangle().fill(.theme(Theme.line)).frame(height: 1) }
    }

    private static func reason(_ reason: RuleImport.Reason) -> LocalizedStringKey {
        switch reason {
        case .noApp: "缺少 app"
        case .noHost: "缺少 host"
        case .hostHasScheme: "host 只写域名，不要带 https://"
        case .addressRange: "不支持地址段"
        case .badHost: "host 只能写一个域名或 IP"
        case .badPort: "端口要写成 443 或 80-443"
        case .badAction: "action 只能是 proxy、direct 或 block"
        case .duplicate: "已经有这条了"
        }
    }

    /// Spells out the two easy mistakes: "allow" isn't "direct", and a domain needs two rules to include its subdomains.
    private static var guide: String {
        String(localized: "rule.import.guide").replacingOccurrences(of: "{example}", with: RuleImport.example)
    }
}
