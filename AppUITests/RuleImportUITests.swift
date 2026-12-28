import AppKit
import Testing
import Core
import AppFeature
@testable import appidge

extension UITests {
    @MainActor @Suite("Rule import") struct RuleImportUI {
        private func sheet(_ store: Store, onImport: @escaping ([RuleID]) -> Void = { _ in }) -> Screen {
            Screen(RuleImportSheet(store: store, onImport: onImport), size: NSSize(width: 740, height: 560))
        }

        @Test("the shown example imports on top, and nothing changes before the last button") func roundTrip() async {
            let store = setup()
            var added: [RuleID] = []
            let screen = sheet(store) { added = $0 }
            await screen.wait(for: "格式示例")
            await screen.type(RuleImport.example)
            await screen.press("检查")
            await screen.wait(for: "会导入 4 条")
            #expect(store.state.rules == [rule("all")])
            await screen.press("导入 4 条")
            #expect(store.state.rules.map(\.action) == [.block, .proxied, .proxied, .direct, .proxied])
            #expect(added == store.state.rules.prefix(4).map(\.id))
        }

        @Test("mistakes are explained and the pasted text stays") func mistakes() async {
            let screen = sheet(setup())
            await screen.press("检查")
            #expect(screen.shows("先粘贴规则"))
            await screen.type("{ bad")
            await screen.press("检查")
            #expect(screen.shows("不是有效的 JSON"))
            #expect(screen.views(NSTextView.self).contains { $0.string == "{ bad" })
        }

        @Test("rules that can't be imported are listed with a reason; with none left there is nothing to import") func skipped() async {
            let screen = sheet(setup())
            await screen.type(#"[{"app":"a","host":"10.0.0.0/8","action":"block"},{"app":"a","host":"a.com","action":"allow"},{"app":"*","host":"*","action":"block"}]"#)
            await screen.press("检查")
            for text in ["没有能导入的规则", "不导入 3 条", "不支持地址段", "action 只能是", "已经有这条了"] { #expect(screen.shows(text), "\(text)") }
            #expect(!screen.isEnabled("导入 0 条"))
            await screen.press("返回修改")
            await screen.wait(for: "格式示例")
        }

        @Test("a rule for everything is pointed out") func catchAll() async {
            let screen = sheet(setup(rules: []))
            await screen.type(#"[{"app":"*","host":"*","action":"block"},{"app":"a","host":"a.com","action":"proxy"}]"#)
            await screen.press("检查")
            #expect(screen.shows("第 1 条对所有应用和目标生效"))
        }

        @Test("the rules page has the import button in its toolbar") func entry() async {
            let screen = Screen(RulesEditorPaneView(store: setup()))
            await screen.wait(for: "导入规则")
            #expect(screen.isEnabled("导入规则"))
            #expect(!screen.shows("撤销导入"))
        }

        @Test("the copied instructions contain the example") func guide() async {
            let screen = sheet(setup())
            let kept = NSPasteboard.general.string(forType: .string)
            await screen.press("复制给 AI 的转换说明")
            let copied = NSPasteboard.general.string(forType: .string) ?? ""
            NSPasteboard.general.clearContents()
            if let kept { NSPasteboard.general.setString(kept, forType: .string) }
            #expect(copied.contains(RuleImport.example))
            #expect(copied.contains("不要转成 direct"))
        }
    }
}
