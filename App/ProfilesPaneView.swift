import SwiftUI
import UniformTypeIdentifiers
import Core
import AppFeature

/// The profiles sheet: the list, plus one page each for loading, renaming and deleting.
struct ProfilesPaneView: View {
    var model: ProfilesModel
    let onDone: () -> Void

    enum Page: Equatable { case list, load(String), rename(String), delete(String) }

    @State private var page = Page.list
    @State private var name = ""
    /// Which name the current setup is kept under before loading another profile.
    @State private var keepsCurrent = true

    init(model: ProfilesModel, page: Page = .list, onDone: @escaping () -> Void) {
        self.model = model
        self.onDone = onDone
        _page = State(initialValue: page)
    }

    var body: some View {
        VStack(spacing: 0) {
            switch page {
            case .list: list
            case .load(let name): load(name)
            case .rename(let name): rename(name)
            case .delete(let name): delete(name)
            }
        }
        .font(.system(size: 13))
        .foregroundStyle(.theme(Theme.ink))
        .frame(width: 560, height: 500)
        .background(.theme(Theme.drawer))
        .task { await model.inspect() }
    }

    // MARK: Pieces

    private func header(_ title: Text, @ViewBuilder trailing: () -> some View = { EmptyView() }) -> some View {
        HStack {
            title.font(.system(size: 14, weight: .semibold))
            Spacer()
            trailing()
        }
        .padding(.horizontal, 16).frame(height: 50)
        .overlay(alignment: .bottom) { separator }
    }

    private func footer(@ViewBuilder _ content: () -> some View) -> some View {
        HStack(spacing: 8, content: content)
            .padding(.horizontal, 16).frame(height: 52)
            .overlay(alignment: .top) { separator }
    }

    private var separator: some View { Rectangle().fill(.theme(Theme.line)).frame(height: 1) }

    private var back: some View {
        Button("取消") { show(.list) }.keyboardShortcut(.cancelAction).buttonStyle(SkyButtonStyle(height: 28))
    }

    private func show(_ next: Page) {
        model.failure = nil
        page = next
        if case .rename(let old) = next { name = old } else { name = "" }
        keepsCurrent = true
    }

    @ViewBuilder private var problem: some View {
        if let failure = model.failure {
            Text(failure == .notSaved ? "没能写进磁盘，档案没有改动。" : "这个文件不是 appidge 导出的档案。")
                .foregroundStyle(.theme(Theme.block))
        }
    }

    // MARK: List

    private var list: some View {
        VStack(spacing: 0) {
            header(Text("配置档案")) { Button("完成", action: onDone).keyboardShortcut(.cancelAction).buttonStyle(SkyButtonStyle()) }
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    Text("把现在的代理、规则和出口存成档案，随时切换。").foregroundStyle(.theme(Theme.muted)).padding(.vertical, 12)
                    if let copy = model.damagedCopy { damaged(copy) }
                    problem.padding(.bottom, 8)
                    if model.collection.profiles.isEmpty {
                        Text("还没有档案。用下面的「存为新档案」把当前配置存一份。").foregroundStyle(.theme(Theme.muted))
                    }
                    ForEach(model.collection.profiles, content: row)
                }
                .padding(.horizontal, 16)
            }
            .frame(maxHeight: .infinity)
            footer {
                TextField("新档案名", text: $name).textFieldStyle(SheetFieldStyle()).frame(width: 200).onSubmit(save)
                Button("存为新档案", action: save).buttonStyle(SkyButtonStyle(height: 28)).disabled(trimmedName.isEmpty || isNameTaken())
                if isNameTaken() { Text("已有同名档案").foregroundStyle(.theme(Theme.block)) }
                Spacer(minLength: 0)
                Button("导入…", action: importFile).buttonStyle(SkyButtonStyle(height: 28)).help("加入别的 Mac 导出的档案，不会立刻载入")
            }
        }
    }

    private func damaged(_ copy: URL) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text("档案文件损坏，读不出来。原文件没有覆盖，另存成了 \(copy.lastPathComponent)。")
                .foregroundStyle(.theme(Theme.block)).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            Button("在访达中显示") { NSWorkspace.shared.activateFileViewerSelecting([copy]) }.buttonStyle(SkyButtonStyle())
        }
        .padding(.bottom, 10)
    }

    private func row(_ profile: NamedProfile) -> some View {
        let isActive = model.collection.activeName == profile.name
        return HStack(spacing: 10) {
            Image(systemName: isActive ? "checkmark.circle.fill" : "circle")
                .font(.system(size: 16)).foregroundStyle(.theme(isActive ? Theme.accent : Theme.muted))
                .accessibilityLabel(isActive ? "正在用" : "没在用")
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: profile.name).lineLimit(1)
                status(profile, isActive: isActive).font(.system(size: 12)).lineLimit(1)
            }
            Spacer(minLength: 8)
            if isActive {
                Button("更新存档") { Task { await model.saveCurrent(as: profile.name) } }
                    .buttonStyle(SkyButtonStyle()).disabled(model.pendingChange?.isEmpty ?? true)
                    .help("把现在的代理、规则和出口存进这个档案")
            } else {
                Button("载入…") { show(.load(profile.name)) }.buttonStyle(SkyButtonStyle())
            }
            Menu {
                Button("重命名…") { show(.rename(profile.name)) }
                Button("复制") { Task { await model.duplicate(profile.name) } }
                Button("导出…") { exportFile(profile.name) }
                Divider()
                Button("删除…", role: .destructive) { show(.delete(profile.name)) }
            } label: {
                Label("更多", systemImage: "ellipsis")
            }
            .menuStyle(.button).buttonStyle(SkyIconButtonStyle()).menuIndicator(.hidden).fixedSize()
        }
        .frame(height: 52)
        .overlay(alignment: .bottom) { separator }
    }

    private func status(_ profile: NamedProfile, isActive: Bool) -> Text {
        if isActive, let change = model.pendingChange, !change.isEmpty {
            return Text("有改动：\(ProfileText.describe(change))").foregroundStyle(.theme(Theme.observe))
        }
        let errors = (model.issues[profile.name] ?? []).count(where: \.isError)
        if errors > 0 { return Text("\(errors) 个问题").foregroundStyle(.theme(Theme.block)) }
        return Text("\(profile.configuration.matchRules.count) 条规则，\(profile.configuration.proxyServers.count) 台代理").foregroundStyle(.theme(Theme.muted))
    }

    private var trimmedName: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }
    private func isNameTaken(except own: String? = nil) -> Bool { trimmedName != own && model.profile(trimmedName) != nil }

    private func save() {
        guard !trimmedName.isEmpty, !isNameTaken() else { return }
        let new = trimmedName
        Task { if await model.saveCurrent(as: new) { name = "" } }
    }

}

// MARK: - Loading

extension ProfilesPaneView {
    private func load(_ name: String) -> some View {
        VStack(spacing: 0) {
            header(Text("载入「\(name)」"))
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    if let target = model.profile(name)?.configuration {
                        Text("会变成这样").fontWeight(.semibold).padding(.bottom, 4)
                        comparison(model.current, target)
                        Text("检查结果").fontWeight(.semibold).padding(.top, 16).padding(.bottom, 4)
                        checks(name, target)
                    }
                    problem.padding(.top, 10)
                }
                .padding(16)
            }
            .frame(maxHeight: .infinity)
            if let backup {
                Toggle(isOn: $keepsCurrent) {
                    Text(backup.isNew ? "先把现在的配置存成「\(backup.name)」" : "先把现在的改动存进「\(backup.name)」")
                }
                .toggleStyle(.checkbox).clickable().padding(.horizontal, 16).frame(maxWidth: .infinity, minHeight: 40, alignment: .leading)
            }
            footer {
                Button("重新检查") { Task { await model.check(name) } }.buttonStyle(SkyButtonStyle(height: 28))
                Spacer()
                back
                Button("载入") {
                    let backup = keepsCurrent ? backup?.name : nil
                    Task { if await model.load(name: name, keepingCurrentAs: backup) { show(.list) } }
                }
                .keyboardShortcut(.defaultAction).buttonStyle(SkyButtonStyle(prominent: true, height: 28))
            }
        }
        .task { await model.check(name) }
    }

    /// Loading throws the running setup away, so offer to keep whatever isn't saved yet.
    private var backup: (name: String, isNew: Bool)? {
        guard let active = model.collection.activeName, let change = model.pendingChange else {
            return (String(localized: "载入前的配置"), true)
        }
        return change.isEmpty ? nil : (active, false)
    }

    private func comparison(_ now: PersistedConfiguration, _ next: PersistedConfiguration) -> some View {
        Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 7) {
            compared("代理", ProfileText.proxies(now), ProfileText.proxies(next))
            compared("出口", ProfileText.exit(now), ProfileText.exit(next))
            compared("规则", String(localized: "\(now.matchRules.count) 条"), String(localized: "\(next.matchRules.count) 条"))
        }
    }

    private func compared(_ title: LocalizedStringKey, _ now: String, _ next: String) -> some View {
        GridRow(alignment: .firstTextBaseline) {
            Text(title).foregroundStyle(.theme(Theme.muted))
            Text(verbatim: now).frame(width: 190, alignment: .leading)
            Image(systemName: "arrow.right").foregroundStyle(.theme(Theme.muted))
            Text(verbatim: next).fontWeight(.semibold).frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    @ViewBuilder private func checks(_ name: String, _ config: PersistedConfiguration) -> some View {
        let issues = model.issues[name] ?? [], servers = ProfilesModel.probed(config)
        let isBroken = issues.contains(where: \.isError) || servers.contains { model.reach[$0.id] == .unreachable }
        ForEach(servers, id: \.id) { server in
            let address = ProfileText.address(server)
            switch model.reach[server.id] {
            case .reachable(let millis): check(.ok, "\(address) 能连上，\(millis) 毫秒")
            case .unreachable: check(.error, "\(address) 连不上")
            case .checking, nil: check(.pending, "正在连 \(address)")
            }
        }
        ForEach(issues.indices, id: \.self) { index in check(issues[index].isError ? .error : .notice, ProfileText.describe(issues[index])) }
        if issues.isEmpty, !config.matchRules.isEmpty { check(.ok, "\(config.matchRules.count) 条规则都有效") }
        if isBroken { Text("载入后，有问题的连接会断开，不会改成直连。").padding(.top, 10) }
    }

    private enum Verdict { case ok, notice, error, pending }

    private func check(_ verdict: Verdict, _ text: LocalizedStringKey) -> some View {
        let (word, color): (LocalizedStringKey, NSColor) = switch verdict {
        case .ok: ("正常", Theme.ok)
        case .notice: ("留意", Theme.observe)
        case .error: ("有问题", Theme.block)
        case .pending: ("检查中", Theme.muted)
        }
        return HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(word).foregroundStyle(.theme(color)).frame(width: 60, alignment: .leading)
            Text(text).fixedSize(horizontal: false, vertical: true)
        }
        .padding(.vertical, 4)
    }

}

// MARK: - Renaming, deleting, files

extension ProfilesPaneView {
    private func rename(_ old: String) -> some View {
        VStack(spacing: 0) {
            header(Text("重命名「\(old)」"))
            VStack(alignment: .leading, spacing: 8) {
                TextField("档案名", text: $name).textFieldStyle(SheetFieldStyle())
                if isNameTaken(except: old) { Text("已有同名档案").foregroundStyle(.theme(Theme.block)) }
                problem
                Spacer()
            }
            .padding(16)
            footer {
                Spacer()
                back
                Button("重命名") {
                    let new = trimmedName
                    Task {
                        await model.rename(old, to: new)
                        if model.failure == nil { show(.list) }
                    }
                }
                .keyboardShortcut(.defaultAction).buttonStyle(SkyButtonStyle(prominent: true, height: 28))
                .disabled(trimmedName.isEmpty || isNameTaken(except: old))
            }
        }
    }

    private func delete(_ name: String) -> some View {
        VStack(spacing: 0) {
            header(Text("删除「\(name)」？"))
            VStack(alignment: .leading, spacing: 8) {
                Text(model.collection.activeName == name ? "现在用的代理和规则不变，只是不再对应任何档案。" : "现在用的代理和规则不受影响。")
                problem
                Spacer()
            }
            .frame(maxWidth: .infinity, alignment: .leading).padding(16)
            footer {
                Spacer()
                back
                Button("删除", role: .destructive) {
                    Task {
                        await model.delete(name: name)
                        if model.failure == nil { show(.list) }
                    }
                }
                .buttonStyle(SkyButtonStyle(height: 28)).foregroundStyle(.theme(Theme.block))
            }
        }
    }

    private func exportFile(_ name: String) {
        guard let data = try? model.exportedData(name) else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = "\(name.replacingOccurrences(of: "/", with: "-")).json"
        panel.message = String(localized: "包含代理地址、用户名和规则，不含密码。")
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            do { try data.write(to: url, options: .atomic) } catch { NSAlert(error: error).runModal() }
        }
    }

    private func importFile() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            Task { await model.importProfile((try? Data(contentsOf: url)) ?? Data()) }
        }
    }
}

@MainActor
enum ProfileText {
    static func address(_ server: PersistedProxyServer) -> String { "\(server.host):\(server.port)" }

    static func proxies(_ config: PersistedConfiguration) -> String {
        config.proxyServers.isEmpty ? String(localized: "没有代理") : config.proxyServers.map(address).formatted(.list(type: .and, width: .narrow))
    }

    static func exit(_ config: PersistedConfiguration) -> String {
        let ids = config.exitServerIDs
        return switch config.proxyRoutingMode {
        case _ where ids.isEmpty: String(localized: "没有选代理")
        case .single: String(localized: "单台，\(config.proxyServers.first { $0.id == ids[0] }.map(address) ?? "")")
        case .chain: String(localized: "代理链，\(ids.count) 台")
        case .failover: String(localized: "故障转移，\(ids.count) 台")
        case .loadBalance: String(localized: "负载均衡，\(ids.count) 台")
        }
    }

    static func describe(_ change: ProfileChange) -> String {
        var parts: [String] = []
        if change.rules > 0 { parts.append(String(localized: "多 \(change.rules) 条规则")) }
        if change.rules < 0 { parts.append(String(localized: "少 \(-change.rules) 条规则")) }
        if change.rulesEdited { parts.append(String(localized: "规则改过")) }
        if change.proxies > 0 { parts.append(String(localized: "多 \(change.proxies) 台代理")) }
        if change.proxies < 0 { parts.append(String(localized: "少 \(-change.proxies) 台代理")) }
        if change.proxiesEdited { parts.append(String(localized: "代理改过")) }
        if change.exitChanged { parts.append(String(localized: "出口改过")) }
        return parts.formatted(.list(type: .and, width: .narrow))
    }

    static func describe(_ issue: ProfileIssue) -> LocalizedStringKey {
        switch issue {
        case .missingPassword(let server): "\(address(server)) 的密码不在这台 Mac 上"
        case .missingProxy(let rule): "\(rule.appPattern) 的规则指向已经删除的代理"
        case .noProxySelected: "有规则要走代理，但没有选代理"
        case .shadowedRules(let count): "\(count) 条规则被更靠前的挡住，不会生效"
        }
    }
}
