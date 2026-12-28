import AppKit
import Testing
import Core
import AppFeature
@testable import appidge

extension UITests {
    @MainActor @Suite("Profiles") struct ProfilesUI {
        private func model(
            _ store: Store, files: any ProfileStoring = FlakyProfileStore(), up: [String: Bool] = ["home.example.com:1080": true]
        ) -> ProfilesModel {
            ProfilesModel(store: store, profileStore: files, credentialStore: InMemoryCredentialStore(), probe: MockProxyReachabilityProbe(results: up))
        }

        private func sheet(_ model: ProfilesModel, _ page: ProfilesPaneView.Page = .list) -> Screen {
            Screen(ProfilesPaneView(model: model, page: page) {}, size: NSSize(width: 560, height: 500))
        }

        @Test("save, change something, update") func saveAndUpdate() async {
            let store = setup(), model = model(store), screen = sheet(model)
            #expect(screen.shows("还没有档案"))
            #expect(!screen.isEnabled("存为新档案"))
            await screen.type("家里")
            await screen.press("存为新档案")
            await screen.wait("the profile") { model.collection.activeName == "家里" }
            await screen.wait(for: "1 条规则，1 台代理")
            #expect(!screen.isEnabled("更新存档"))
            store.dispatch(.addMatchRule(rule("new", app: "com.a", .block)))
            await screen.wait(for: "有改动：多 1 条规则")
            await screen.press("更新存档")
            await screen.wait(for: "2 条规则，1 台代理")
        }

        @Test("a taken name can't be saved over") func takenName() async {
            let model = model(setup())
            await model.saveCurrent(as: "家里")
            let screen = sheet(model)
            await screen.type("家里")
            await screen.wait(for: "已有同名档案")
            #expect(!screen.isEnabled("存为新档案"))
        }

        @Test("loading shows the difference and checks first, and keeps unsaved changes") func load() async {
            let store = setup(), model = model(store)
            await model.saveCurrent(as: "家里")
            store.dispatch(.addProxyServer(proxy("office", user: "me")))
            store.dispatch(.addMatchRule(rule("git", app: "git", via: "gone")))
            await model.saveCurrent(as: "公司")
            await model.load(name: "家里")
            store.dispatch(.addMatchRule(rule("late", app: "com.late", .direct)))
            let screen = sheet(model, .load("公司"))
            for text in ["会变成这样", "home.example.com:1080 能连上", "office.example.com:1080 连不上", "的密码不在这台 Mac 上",
                         "git 的规则指向已经删除的代理", "不会改成直连", "先把现在的改动存进「家里」"] { await screen.wait(for: text) }
            #expect(store.state.rules.first?.id == RuleID("late"), "looking changes nothing")
            await screen.press("载入")
            await screen.wait("the list") { model.collection.activeName == "公司" && screen.shows("配置档案") }
            #expect(store.state.rules.map(\.id.value) == ["git", "all"])
            #expect(store.state.hasCompletedOnboarding)
            #expect(model.profile("家里")?.configuration.matchRules.first?.id == RuleID("late"))
        }

        @Test("without an active profile the current setup is kept under its own name") func keepsUnsaved() async {
            let store = setup(), model = model(store)
            await model.saveCurrent(as: "家里")
            await model.delete(name: "家里")
            #expect(model.collection.activeName == nil)
            await model.importProfile(Data(#"{"name":"空","configuration":\#(String(decoding: (try? JSONEncoder().encode(PersistedConfiguration())) ?? Data(), as: UTF8.self))}"#.utf8))
            let screen = sheet(model, .load("空"))
            await screen.wait(for: "先把现在的配置存成「载入前的配置」")
            await screen.press("载入")
            await screen.wait("the load") { model.collection.activeName == "空" }
            #expect(model.profile("载入前的配置")?.configuration.matchRules == [rule("all")])
        }

        @Test("deleting the active profile asks, keeps the running setup and ticks nothing else") func delete() async {
            let store = setup(), model = model(store)
            await model.saveCurrent(as: "公司")
            await model.saveCurrent(as: "家里")
            let screen = sheet(model, .delete("家里"))
            #expect(screen.shows("现在用的代理和规则不变"))
            await screen.press("删除")
            await screen.wait(for: "公司")
            #expect(model.collection.activeName == nil)
            #expect(!screen.shows("正在用"))
            #expect(store.state.rules == [rule("all")])
        }

        @Test("rename refuses a taken name") func rename() async {
            let model = model(setup())
            await model.saveCurrent(as: "公司")
            await model.saveCurrent(as: "家里")
            let screen = sheet(model, .rename("家里"))
            await screen.type("公司")
            await screen.wait(for: "已有同名档案")
            #expect(!screen.isEnabled("重命名"))
            await screen.type("工作室")
            await screen.press("重命名")
            await screen.wait("the new name") { model.collection.activeName == "工作室" }
        }

        @Test("a failed write is said, and the list doesn't pretend; loading then leaves the running setup alone") func failedWrite() async {
            let store = setup(), files = FlakyProfileStore(), model = model(store, files: files)
            await model.saveCurrent(as: "家里")
            await model.saveCurrent(as: "公司")
            store.dispatch(.addMatchRule(rule("late", app: "x")))
            await files.setBroken(true)
            let screen = sheet(model)
            await screen.type("新的")
            await screen.press("存为新档案")
            await screen.wait(for: "没能写进磁盘")
            #expect(model.collection.profiles.count == 2)
            let load = sheet(model, .load("家里"))
            await load.press("载入")
            await load.wait(for: "没能写进磁盘")
            #expect(store.state.rules.first?.id == RuleID("late"))
        }

        @Test("a damaged file is explained") func damaged() async {
            let library = ProfileLibrary(damagedCopy: URL(fileURLWithPath: "/tmp/profiles-damaged-1.json"))
            let model = model(setup(), files: FlakyProfileStore(library))
            await model.loadLibrary()
            let screen = sheet(model)
            #expect(screen.shows("profiles-damaged-1.json"))
            #expect(screen.isEnabled("在访达中显示"))
        }

        @Test("export and import: no password, a free name, not loaded") func files() async throws {
            let model = model(setup(proxies: [proxy("home", user: "me")]))
            await model.saveCurrent(as: "家里")
            await model.importProfile(try model.exportedData("家里"))
            #expect(model.collection.profiles.map(\.name) == ["家里", "家里 2"])
            #expect(model.collection.activeName == "家里")
            await model.importProfile(Data("nope".utf8))
            #expect(sheet(model).shows("不是 appidge 导出的档案"))
        }
    }
}
