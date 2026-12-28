/// 系统只允许「应用程序」文件夹里的应用安装系统扩展;在 DMG 或「下载」里直接打开时装不上。
public enum InstallLocation {
    public static let requiredFolder = "/Applications"

    public static func canInstallExtension(bundlePath: String) -> Bool {
        bundlePath.hasPrefix(requiredFolder + "/")
    }

    /// 要不要用正在运行的这份覆盖已安装的那份。已安装的一样新或更新时不覆盖,避免旧安装包把应用降级。
    public static func shouldReplace(installedBuild: String?, runningBuild: String?) -> Bool {
        guard let installed = installedBuild.flatMap(Int.init), let running = runningBuild.flatMap(Int.init) else { return true }
        return running > installed
    }
}
