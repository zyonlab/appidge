import SwiftUI
import AppKit

/// 应用真实图标的内存缓存:从可执行/bundle 路径用 `NSWorkspace` 取一次、缓存复用。
/// 只在主 actor 访问(表格行 body 都在主 actor),缓存是 `@MainActor` 隔离的普通字典——
/// 不共享跨线程可变状态,不触发 Swift 6 并发告警,也不必上 `NSCache`。
/// 应用数量有界(扫描到的已安装应用,几十到数百),字典不做淘汰。
@MainActor
enum AppIconCache {
    private static var cache: [String: NSImage] = [:]

    static func image(_ path: String) -> NSImage? {
        guard !path.isEmpty else { return nil }
        if let hit = cache[path] { return hit }
        guard FileManager.default.fileExists(atPath: path) else { return nil }
        let icon = thumbnail(NSWorkspace.shared.icon(forFile: path))
        cache[path] = icon
        return icon
    }

    /// 表格用:取不到真实图标时回落到通用占位符。
    static func iconOrPlaceholder(_ path: String?) -> NSImage? {
        path.flatMap(image) ?? SymbolCache.image("app.dashed")
    }

    /// 系统给的图标带着直到 1024px 的全部尺寸;界面最大只画 32pt,缓存一张小位图即可,
    /// 每个应用从数百 KB 降到 16 KB。
    private static func thumbnail(_ icon: NSImage) -> NSImage {
        let side = 64
        guard let bitmap = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: side, pixelsHigh: side, bitsPerSample: 8, samplesPerPixel: 4,
            hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        ) else { return icon }
        bitmap.size = NSSize(width: side / 2, height: side / 2)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
        icon.draw(in: NSRect(x: 0, y: 0, width: side / 2, height: side / 2))
        NSGraphicsContext.restoreGraphicsState()
        let small = NSImage(size: bitmap.size)
        small.addRepresentation(bitmap)
        return small
    }
}

/// SwiftUI 里的应用图标;取不到时回落到通用占位符。
struct AppIconView: View {
    let path: String?
    var side: CGFloat = 20

    var body: some View {
        if let path, let image = AppIconCache.image(path) {
            Image(nsImage: image).resizable().frame(width: side, height: side)
        } else {
            Image(systemName: "app.dashed").foregroundStyle(.theme(Theme.muted)).frame(width: side, height: side)
        }
    }
}
