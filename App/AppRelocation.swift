import AppKit
import AppFeature

/// 不在「应用程序」里打开时(最常见:直接在 DMG 里双击),系统拒绝安装网络扩展。
/// 这里把应用搬过去并从那边重新打开,不让用户去读系统的英文报错。
@MainActor
enum AppRelocation {
    private static let destination = URL(fileURLWithPath: InstallLocation.requiredFolder).appendingPathComponent("appidge.app")

    static var isNeeded: Bool {
        #if DEBUG
        false // 开发构建本来就在 DerivedData 里跑
        #else
        !InstallLocation.canInstallExtension(bundlePath: Bundle.main.bundleURL.resolvingSymlinksInPath().path)
        #endif
    }

    /// 启动最早期、界面出来之前问一次。
    static func offerAtLaunch() {
        guard isNeeded else { return }
        let alert = NSAlert()
        alert.messageText = String(localized: "把 Appidge 移到「应用程序」")
        alert.informativeText = String(localized: "系统只允许「应用程序」文件夹里的应用安装网络扩展。在这里打开，无法接管流量。")
        alert.addButton(withTitle: String(localized: "移动并重新打开"))
        alert.addButton(withTitle: String(localized: "暂不移动"))
        NSApp.activate()
        if alert.runModal() == .alertFirstButtonReturn { run() }
    }

    static func run() {
        do {
            if InstallLocation.shouldReplace(installedBuild: build(of: destination), runningBuild: build(of: Bundle.main.bundleURL)) {
                try install()
            }
        } catch {
            showFailure(error)
            return
        }
        Task {
            let wasRunning = await TransparentProxyController.isRunning()
            // 先停掉自己起的会话再交接:等新实例起来后再停,会把它刚起的会话一起停掉。
            TransparentProxyController.stopCachedSessionForTermination()
            LanguageBootstrap.openSuccessor(at: destination) { error in
                showFailure(error)
                if wasRunning { TransparentProxyController.start() }
            }
        }
    }

    /// 直接读文件,不用 `Bundle(url:)`:它会缓存,覆盖之后读到的还是旧版本。
    private static func build(of app: URL) -> String? {
        NSDictionary(contentsOf: app.appendingPathComponent("Contents/Info.plist"))?["CFBundleVersion"] as? String
    }

    /// 先完整拷到旁边再换名,中途失败不会弄坏已安装的那份;旧的进废纸篓。
    private static func install() throws {
        let files = FileManager.default
        let staged = destination.deletingLastPathComponent().appendingPathComponent(".appidge-\(UUID().uuidString).app")
        defer { try? files.removeItem(at: staged) }
        try files.copyItem(at: Bundle.main.bundleURL, to: staged)
        clearQuarantine(staged)
        if files.fileExists(atPath: destination.path) { try files.trashItem(at: destination, resultingItemURL: nil) }
        try files.moveItem(at: staged, to: destination)
    }

    /// 能运行到这里说明用户已经通过系统的首次打开检查。标记留着,系统会从随机只读路径启动新的这份,扩展照样装不上。
    private static func clearQuarantine(_ app: URL) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/xattr")
        process.arguments = ["-dr", "com.apple.quarantine", app.path]
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return }
        process.waitUntilExit()
    }

    private static func showFailure(_ error: (any Error)?) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = String(localized: "没能移到「应用程序」")
        alert.informativeText = [String(localized: "请退出 Appidge，在访达里把它拖进「应用程序」，再从那里打开。"), error?.localizedDescription]
            .compactMap { $0 }.joined(separator: "\n\n")
        NSApp.activate()
        alert.runModal()
    }
}
