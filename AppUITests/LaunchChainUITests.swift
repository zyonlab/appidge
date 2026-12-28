import AppKit
import Testing
import Core
import AppFeature
@testable import appidge

extension UITests {
    @MainActor @Suite("Who started it") struct LaunchChainUI {
        private static let python = "/opt/homebrew/bin/python3", iTerm = "/Applications/iTerm.app/Contents/MacOS/iTerm2"
        private static let claude = "/Users/me/.local/share/claude/versions/2.1.3"

        private func store(_ paths: [String]?) -> Store {
            let store = setup()
            var entry = connection("1", app: "python3", host: "pypi.org")
            entry.processPaths = paths
            store.dispatch(.connectionEventsReceived([entry]))
            return store
        }

        private func table(_ store: Store, filter: String = "") -> Screen {
            Screen(ConnectionsTable(store: store, filter: filter, showActiveOnly: false, covered: 0, selection: .constant([])) { _ in })
        }

        @Test("the activity list names the app, and searching for it finds the process") func list() async {
            let store = store([Self.python, "/bin/zsh", Self.claude, Self.iTerm])
            await table(store).wait(for: "iTerm › python3")
            await table(store, filter: "iterm").wait(for: "pypi.org")
            #expect(!table(store, filter: "safari").shows("pypi.org"))
        }

        @Test("the details show every step") func detail() async throws {
            let store = store([Self.python, "/bin/zsh", Self.claude, Self.iTerm])
            let entry = try #require(store.state.connectionLog.first)
            let agent = AgentCenter(
                store: store, socketPath: "/tmp/appidge-uitests-\(getpid()).sock",
                defaults: UserDefaults(suiteName: "appidge.uitests.agent") ?? .standard, isStopped: { false }
            )
            let screen = Screen(ConnectionDetail(store: store, agent: agent, entry: entry, onDraft: { _ in }, onManageProxies: {}), size: NSSize(width: 348, height: 640))
            await screen.wait(for: "iTerm › claude › python3")
        }

        @Test("a rule for everything the app starts is only drafted") func draft() async throws {
            let store = setup()
            var entry = connection("1", app: "python3", host: "pypi.org")
            entry.processPaths = [Self.python, "/bin/zsh", Self.iTerm]
            entry.launchers = ["com.apple.zsh", "com.googlecode.iterm2"]
            var draft: ProxyMatchRule?
            let agent = AgentCenter(
                store: store, socketPath: "/tmp/appidge-uitests-\(getpid()).sock",
                defaults: UserDefaults(suiteName: "appidge.uitests.agent") ?? .standard, isStopped: { false }
            )
            let screen = Screen(
                ConnectionDetail(store: store, agent: agent, entry: entry, onDraft: { draft = $0 }, onManageProxies: {}),
                size: NSSize(width: 348, height: 640)
            )
            await screen.wait(for: "为 iTerm 启动的所有程序建规则…")
            await screen.press("为 iTerm 启动的所有程序建规则…")
            #expect(store.state.rules == [rule("all")])
            #expect(draft?.appPattern == "com.googlecode.iterm2")
            #expect(draft?.includesLaunched == true)
            #expect(draft?.hostPattern == "*")

            let form = Screen(MatchRuleSheet(store: store, editing: nil, draft: draft), size: NSSize(width: 430, height: 400))
            await form.wait(for: "包括它启动的程序")
            await form.press("添加")
            #expect(store.state.rules.first?.includesLaunched == true)
            let table = Screen(RulesEditorPaneView(store: store))
            await table.wait(for: "com.googlecode.iterm2 和它启动的程序")
        }

        @Test("nothing is claimed when no other app started it") func unknown() async {
            for paths in [nil, [Self.python, "/usr/sbin/cron"], [Self.iTerm]] {
                let screen = table(store(paths))
                await screen.wait(for: "pypi.org")
                #expect(!screen.shows("›"))
            }
        }
    }
}
