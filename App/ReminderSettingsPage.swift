import SwiftUI
import AppFeature

/// 「提醒」: what to remind about and how. Informs only; nothing here blocks or edits rules.
struct ReminderSettingsPage: View {
    var reminders: Reminders
    @State private var isOn: [ReminderKind: Bool] = Dictionary(uniqueKeysWithValues: ReminderKind.allCases.map { ($0, ReminderSettings.isOn($0)) })

    var body: some View {
        Form {
            Section("什么时候提醒") {
                ForEach(ReminderKind.allCases, id: \.self) { kind in
                    let text = Self.text(kind)
                    Toggle(isOn: Binding(get: { isOn[kind] ?? false }, set: {
                        isOn[kind] = $0
                        ReminderSettings.set(kind, $0)
                    })) { SettingLabel(text.title, text.detail) }
                }
            }
            Section {
                LabeledContent {
                    Text("始终").foregroundStyle(.theme(Theme.muted))
                } label: {
                    SettingLabel("事件日志", "所有事件都记在「活动」页底部，打开的会标成值得看。无痕时不记录。")
                }
                LabeledContent {
                    switch reminders.permission {
                    case .unknown: Button("允许…") { Task { await reminders.requestPermission() } }.clickable()
                    case .allowed: Button("发一条试试") { Task { await reminders.sendSample() } }.clickable()
                    case .denied: Button("打开系统设置") { Self.openSystemSettings() }.clickable()
                    }
                } label: {
                    SettingLabel("系统通知", reminders.permission == .denied
                        ? "系统设置里关掉了 appidge 的通知。" : "无痕时只提醒代理断开，不写应用和目标。")
                }
            } header: {
                Text("怎么提醒")
            } footer: {
                Text("只提醒，不会自动拦截，也不会改规则。").foregroundStyle(.theme(Theme.muted))
            }
        }
        .task { await reminders.refreshPermission() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            Task { await reminders.refreshPermission() }
        }
    }

    private static func text(_ kind: ReminderKind) -> (title: LocalizedStringKey, detail: LocalizedStringKey) {
        switch kind {
        case .proxyDown: ("代理连不上或没有回应", "断开一次只提醒一次。")
        case .aiNewTarget: ("AI 工具连了没见过的目标", "先认识 7 天；同一个工具一天合并成一条。")
        case .aiTelemetry: ("AI 工具在发遥测", "按公开的遥测地址表判断；每个工具每天最多一条。")
        case .unusualUpload: ("上传量不寻常", "达到这个应用平时一天的 3 倍；记录不满 7 天时，超过 50 MB 就提醒。")
        case .signer: ("应用签名变了，或没有开发者签名", "联网时才检查；同一个文件只提醒一次。")
        case .firstSeen: ("普通应用第一次联网", "只进通知中心，不弹横幅。")
        }
    }

    private static func openSystemSettings() {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension") else { return }
        NSWorkspace.shared.open(url)
    }
}
