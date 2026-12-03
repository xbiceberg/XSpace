import Foundation
import AppKit
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

/// 系统 UTI 对部分扩展名（典型如 .mkv）只给出动态 UTI，localizedDescription 为 nil；
/// 某些网络卷上的 .mp4 也会拿到这种无描述的 UTI。此时不能笼统显示“文件”，
/// 否则隐藏后缀名后类型列失去辨识度，退化为清一色“文件”。
enum FileKindResolver {
    private static let videoExtensions: Set<String> = [
        "3gp", "avi", "dat", "divx", "flv", "mkv", "mod", "mov",
        "mp4", "mpeg", "mpg", "rm", "rmvb", "swf", "ts", "vob", "wmv"
    ]
    private static let audioExtensions: Set<String> = [
        "aac", "ac3", "ape", "dts", "flac", "m3u", "m3u8", "m4a",
        "mp2", "mp3", "ogg", "wav", "wma"
    ]
    private static let subtitleExtensions: Set<String> = ["ass", "srt", "sub"]
    private static let imageExtensions: Set<String> = [
        "bmp", "gif", "heic", "heif", "ico", "jpeg", "jpg", "png", "tif", "tiff", "webp"
    ]
    private static let documentExtensions: Set<String> = [
        "doc", "docx", "pdf", "ppt", "pptx", "txt", "xls", "xlsx"
    ]

    /// 仅在系统 UTI 没有可读描述时调用：用原始扩展名给出具体类型，
    /// 这样即使界面隐藏了后缀，列表的“类型”列仍可区分 mp4 / mkv / zip 等。
    static func fallbackDescription(for rawExtension: String) -> String {
        let ext = rawExtension.lowercased()
        guard !ext.isEmpty else { return L("文件") }
        let upper = ext.uppercased()
        if videoExtensions.contains(ext) { return upper + " " + L("视频") }
        if audioExtensions.contains(ext) { return upper + " " + L("音频") }
        if subtitleExtensions.contains(ext) { return upper + " " + L("字幕") }
        if FileIconCatalog.archiveExtensions.contains(ext) { return upper + " " + L("压缩包") }
        if imageExtensions.contains(ext) { return upper + " " + L("图像") }
        if documentExtensions.contains(ext) {
            switch ext {
            case "pdf": return "PDF " + L("文档")
            case "doc", "docx": return "Word " + L("文档")
            case "xls", "xlsx": return "Excel " + L("表格")
            case "ppt", "pptx": return L("演示文稿")
            default: return upper + " " + L("文档")
            }
        }
        if ext == "dmg" { return "DMG " + L("磁盘映像") }
        return upper + " " + L("文件")
    }
}

struct FileItem: Identifiable, Hashable {
    let url: URL
    let name: String
    /// 界面显示名称：应用程序包隐藏 .app 扩展名，例如“抖音.app”显示为“抖音”
    let displayName: String
    let isDirectory: Bool
    let size: Int64
    let modified: Date?
    let kind: String
    let icon: NSImage
    /// 图片文件的真实缩略图（JPEG / PNG 等）；非图片文件为 nil。
    /// 只在命中缓存时给出，未命中的由界面按可见范围异步生成后回填，
    /// 避免进入大图目录时同步解码几百张图把整个列表卡住。
    var thumbnail: NSImage?
    /// 是否为可生成缩略图的图片文件
    let isImage: Bool

    var id: URL { url }

    static func == (lhs: FileItem, rhs: FileItem) -> Bool { lhs.url == rhs.url }
    func hash(into hasher: inout Hasher) { hasher.combine(url) }

    init(url: URL) {
        self.url = url
        self.name = url.lastPathComponent
        var isDir: ObjCBool = false
        FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir)
        // .app 虽然在系统里是目录（bundle），但在文件管理器中应作为“应用程序”而非文件夹处理
        let ext = url.pathExtension
        let isAppBundle = ext.lowercased() == "app"
        // 隐藏常用后缀名：只隐藏已设置图标的类型（内置图标库 / 用户自定义规则 / 系统图标够醒目）。
        // 没有图标的后缀仍显示，避免同名文件无法区分。
        let hidesExtension = isAppBundle
            || (AppSettings.hideKnownExtensions && !ext.isEmpty
                && (FileIconResolver.hasRule(for: ext) || FileIconCatalog.hidesExtension(ext)))
        self.displayName = hidesExtension ? (self.name as NSString).deletingPathExtension : self.name
        self.isDirectory = isDir.boolValue && !isAppBundle

        var sizeValue: Int64 = 0
        var modifiedDate: Date?
        if isAppBundle {
            // .app 按单个文件处理：用持久缓存里的 bundle 内容总大小（首次递归统计后不再实时读取）
            sizeValue = DirectorySizeCache.cached(for: url) ?? 0
            modifiedDate = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
        } else {
            if let values = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey]) {
                sizeValue = Int64(values.fileSize ?? 0)
                modifiedDate = values.contentModificationDate
            }
        }
        self.size = sizeValue
        self.modified = modifiedDate

        if isAppBundle {
            // 应用程序包在系统里是目录，但在文件管理器中应显示为“应用程序”
            self.kind = L("应用程序")
        } else if isDir.boolValue {
            self.kind = L("文件夹")
        } else {
            var typeIdentifier: String?
            if let values = try? url.resourceValues(forKeys: [.typeIdentifierKey]) {
                typeIdentifier = values.typeIdentifier
            }
            let type = UTType(typeIdentifier ?? "") ?? UTType(filenameExtension: url.pathExtension)
            if let description = type?.localizedDescription, !description.isEmpty {
                self.kind = description
            } else {
                // 动态 UTI 没有描述时按原始后缀给出具体类型（mkv / 网络卷上的 mp4 等）
                self.kind = FileKindResolver.fallbackDescription(for: url.pathExtension)
            }
        }
        self.icon = IconCache.icon(for: url, isDirectory: self.isDirectory)
        // 命中缓存才给缩略图，未命中留空由界面异步补齐
        self.isImage = IconCache.isImageFile(url)
        self.thumbnail = self.isImage ? IconCache.cachedThumbnail(for: url, modified: modifiedDate) : nil
    }
}

enum IconCache {
    private static var folderIcon: NSImage = NSWorkspace.shared.icon(for: .folder)
    private static var genericIcon: NSImage = NSWorkspace.shared.icon(for: .data)
    // 三个窗格会在后台队列并发创建 FileItem；NSCache 本身线程安全，
    // 普通 Swift Dictionary 并发写会导致 _NativeDictionary.setValue 崩溃。
    private static let extensionIcons = NSCache<NSString, NSImage>()
    private static let appIcons = NSCache<NSString, NSImage>()
    /// 每个 .ico 文件的内容不同，按文件路径缓存其真实图标
    private static let fileIconCache = NSCache<NSString, NSImage>()
    private static let thumbnailCache: NSCache<NSString, NSImage> = {
        let cache = NSCache<NSString, NSImage>()
        // 320pt 缩略图按 2x 绘制约 1.6MB/张，限制总量避免几百张大图目录吃光内存
        cache.totalCostLimit = 128 * 1024 * 1024
        cache.countLimit = 400
        return cache
    }()
    // NSWorkspace / ImageIO 的图标查找并非线程安全，串行化缓存未命中的创建过程
    private static let iconLock = NSLock()
    private static let iconsChangedObserver: NSObjectProtocol = NotificationCenter.default.addObserver(
        forName: .xspaceFileIconsChanged, object: nil, queue: .main
    ) { _ in
        IconCache.clearExtensionIcons()
    }
    private static let imageExtensions: Set<String> = [
        "jpg", "jpeg", "png", "gif", "heic", "heif", "tiff", "tif", "bmp", "webp"
    ]

    // 解码放大图是纯 CPU 活，多线程并行让一屏缩略图更快铺满
    private static let thumbnailQueue = DispatchQueue(label: "xspace.thumbnail",
                                                      qos: .userInitiated,
                                                      attributes: .concurrent)
    private static let thumbnailWorkers = DispatchSemaphore(value: 3)

    /// 缩略图尺寸（点）与绘制倍率：2x 让 Retina 屏上不糊
    static let thumbnailPointSize: CGFloat = 320
    private static let thumbnailScale: CGFloat = 2

    static func isImageFile(_ url: URL) -> Bool {
        imageExtensions.contains(url.pathExtension.lowercased())
    }

    private static func thumbnailKey(_ url: URL, modified: Date?) -> NSString {
        "\(url.path)|\(Int((modified ?? .distantPast).timeIntervalSince1970))|fit" as NSString
    }

    /// 只查缓存，不触发解码（构造 FileItem 时用，必须足够快）
    static func cachedThumbnail(for url: URL, modified: Date?) -> NSImage? {
        thumbnailCache.object(forKey: thumbnailKey(url, modified: modified))
    }

    /// 异步生成缩略图：只做解码和绘制，不碰 AppKit 绘图上下文，可在任意线程调用
    static func requestThumbnail(for url: URL, modified: Date?, completion: @escaping (NSImage?) -> Void) {
        let key = thumbnailKey(url, modified: modified)
        if let cached = thumbnailCache.object(forKey: key) {
            completion(cached)
            return
        }
        thumbnailQueue.async {
            thumbnailWorkers.wait()
            defer { thumbnailWorkers.signal() }
            if let cached = thumbnailCache.object(forKey: key) {
                DispatchQueue.main.async { completion(cached) }
                return
            }
            let image = makeThumbnail(url: url)
            if let image {
                let pixels = Int(thumbnailPointSize * thumbnailScale)
                thumbnailCache.setObject(image, forKey: key, cost: pixels * pixels * 4)
            }
            DispatchQueue.main.async { completion(image) }
        }
    }

    /// 为图片文件生成圆角缩略图：正方形画布内等比缩放显示完整图片，不裁剪
    private static func makeThumbnail(url: URL) -> NSImage? {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: Int(thumbnailPointSize * thumbnailScale),
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true
        ]
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            return nil
        }

        let pixels = Int(thumbnailPointSize * thumbnailScale)
        guard let context = CGContext(data: nil, width: pixels, height: pixels,
                                      bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            return nil
        }
        context.interpolationQuality = .high
        // 与原先 lockFocus 的坐标一致：按点计算，绘制时整体放大 scale 倍
        context.scaleBy(x: thumbnailScale, y: thumbnailScale)

        let canvas = thumbnailPointSize
        let padding: CGFloat = 24
        let visible = CGRect(x: padding, y: padding,
                             width: canvas - padding * 2,
                             height: canvas - padding * 2)
        // aspect fit：整张图等比缩放到画布内，不裁掉任何内容
        let scale = min(visible.width / CGFloat(cgImage.width),
                        visible.height / CGFloat(cgImage.height))
        let drawWidth = CGFloat(cgImage.width) * scale
        let drawHeight = CGFloat(cgImage.height) * scale
        let target = CGRect(x: visible.midX - drawWidth / 2,
                            y: visible.midY - drawHeight / 2,
                            width: drawWidth,
                            height: drawHeight)
        let radius = min(14, min(target.width, target.height) / 8)

        let clip = CGPath(roundedRect: target, cornerWidth: radius, cornerHeight: radius, transform: nil)
        context.addPath(clip)
        context.clip()
        context.draw(cgImage, in: target)

        context.addPath(CGPath(roundedRect: target.insetBy(dx: 0.5, dy: 0.5),
                               cornerWidth: max(0, radius - 0.5),
                               cornerHeight: max(0, radius - 0.5),
                               transform: nil))
        context.setStrokeColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.22))
        context.setLineWidth(1)
        context.strokePath()

        guard let rendered = context.makeImage() else { return nil }
        return NSImage(cgImage: rendered, size: NSSize(width: canvas, height: canvas))
    }

    static func clearExtensionIcons() {
        iconLock.lock()
        extensionIcons.removeAllObjects()
        iconLock.unlock()
    }

    static func icon(for url: URL, isDirectory: Bool) -> NSImage {
        iconLock.lock()
        defer { iconLock.unlock() }
        let ext = url.pathExtension.lowercased()
        // .app 是应用程序包，即使底层是目录也要显示真实应用图标
        if ext == "app" {
            let key = url.path as NSString
            if let cached = appIcons.object(forKey: key) { return cached }
            let image = NSWorkspace.shared.icon(forFile: url.path)
            appIcons.setObject(image, forKey: key)
            return image
        }
        if isDirectory { return folderIcon }
        if ext.isEmpty { return genericIcon }
        // .ico 文件直接显示文件自身包含的图标（列表与图标视图均可见）
        if ext == "ico" {
            let modified = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?
                .contentModificationDate?.timeIntervalSince1970 ?? 0
            let fileKey = "\(url.path)|\(Int(modified))" as NSString
            if let cached = fileIconCache.object(forKey: fileKey) { return cached }
            if let image = NSImage(contentsOf: url) {
                fileIconCache.setObject(image, forKey: fileKey)
                return image
            }
        }
        // Windows 光标文件显示其第一帧，而不是系统通用文件图标
        if ext == "ani" || ext == "cur" {
            let modified = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?
                .contentModificationDate?.timeIntervalSince1970 ?? 0
            let fileKey = "cursor|\(url.path)|\(Int(modified))" as NSString
            if let cached = fileIconCache.object(forKey: fileKey) { return cached }
            if let image = WindowsCursorConverter.previewImage(for: url) {
                fileIconCache.setObject(image, forKey: fileKey)
                return image
            }
        }
        let key = ext as NSString
        if let cached = extensionIcons.object(forKey: key) { return cached }
        let image = FileIconResolver.image(for: ext)
            ?? UTType(filenameExtension: ext).map { NSWorkspace.shared.icon(for: $0) }
            ?? genericIcon
        extensionIcons.setObject(image, forKey: key)
        return image
    }
}

enum FileSizeFormatter {
    static func string(_ bytes: Int64) -> String {
        if bytes < 1024 { return bytes == 0 ? "--" : L("\(bytes) 字节") }
        let units = ["KB", "MB", "GB", "TB"]
        var value = Double(bytes) / 1024
        var index = 0
        while value >= 1024 && index < units.count - 1 {
            value /= 1024
            index += 1
        }
        return String(format: value >= 100 ? "%.0f" : "%.1f", value) + " " + units[index]
    }
}

enum DateFormatterStore {
    /// 文件列表/文件信息统一显示：2026/09/03 18:03
    static let medium: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy/MM/dd HH:mm"
        return f
    }()
}

final class FileClipboard {
    static let shared = FileClipboard()
    var urls: [URL] = []
    var operation: FileClipboardOperation = .copy
}

enum FileClipboardOperation {
    case copy
    case move
}

enum PaneViewMode: String {
    case icon
    case list
}

enum PaneSortKey: String {
    case name
    case modified
    case size
    case kind
}
