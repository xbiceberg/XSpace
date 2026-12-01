import AppKit
import UniformTypeIdentifiers

/// 一个 Mousecape 光标主题（.cape）
struct MousecapeTheme {
    let url: URL
    let name: String
    let author: String
    let identifier: String
    let preview: NSImage?
}

/// 光标主题相关工具：目录、解析、启动自动应用
enum MousecapeThemes {
    static var directory: URL {
        URL(fileURLWithPath: MousecapeBridge.capesDirectory(), isDirectory: true)
    }

    static func ensureDirectory() {
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        installBundledThemes()
    }

    /// 随应用附带的主题在首次打开光标设置页（或加载列表）时复制到用户目录，
    /// 之后与用户自己导入的 .cape 一样管理；同名文件不覆盖用户的修改。
    private static func installBundledThemes() {
        guard let bundled = Bundle.main.resourceURL?.appendingPathComponent("Capes", isDirectory: true),
              let files = try? FileManager.default.contentsOfDirectory(
                  at: bundled,
                  includingPropertiesForKeys: nil,
                  options: [.skipsHiddenFiles]
              ) else { return }
        for source in files where source.pathExtension.lowercased() == "cape" {
            let destination = directory.appendingPathComponent(source.lastPathComponent)
            guard !FileManager.default.fileExists(atPath: destination.path) else { continue }
            try? FileManager.default.copyItem(at: source, to: destination)
        }
    }

    static func loadAll() -> [MousecapeTheme] {
        ensureDirectory()
        let files = (try? FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        )) ?? []
        return files
            .filter { $0.pathExtension.lowercased() == "cape" }
            .compactMap { parse($0) }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    static func parse(_ url: URL) -> MousecapeTheme? {
        guard let dict = NSDictionary(contentsOf: url) else { return nil }
        let name = dict["CapeName"] as? String ?? url.deletingPathExtension().lastPathComponent
        let author = dict["Author"] as? String ?? L("未知作者")
        let identifier = dict["Identifier"] as? String ?? ""
        return MousecapeTheme(url: url, name: name, author: author,
                              identifier: identifier, preview: previewImage(from: dict))
    }

    /// 取 Arrow 光标的第一帧作为列表缩略图。
    /// 动画帧现在存在纵向 sprite sheet 里，直接缩放整张图会变成一条竖纹，必须先裁出顶部的单帧。
    private static func previewImage(from dict: NSDictionary) -> NSImage? {
        guard let cursors = dict["Cursors"] as? [String: Any] else { return nil }
        let arrow = cursors["com.apple.coregraphics.Arrow"] as? [String: Any]
            ?? cursors.values.compactMap { $0 as? [String: Any] }.first
        guard let representations = arrow?["Representations"] as? [Any],
              let data = representations.first as? Data,
              let image = NSImage(data: data),
              let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        let side = CGFloat(min(cg.width, cg.height))
        let crop = CGRect(x: 0, y: CGFloat(cg.height) - side, width: side, height: side)
        guard let topFrame = cg.cropping(to: crop) else { return nil }
        return NSImage(cgImage: topFrame, size: NSSize(width: 30, height: 30))
    }

    /// 从主题的 Cursors 字典里取某个光标的首帧，供「编辑光标状态」列表显示预览。
    /// 老主题没有记录源 ANI/CUR 文件，只能从 .cape 内嵌图片里取，否则那一列会是空白。
    static func cursorPreview(from cursors: [String: Any], identifier: String, size: CGFloat = 64) -> NSImage? {
        guard let cursor = cursors[identifier] as? [String: Any],
              let representations = cursor["Representations"] as? [Any],
              !representations.isEmpty else { return nil }
        let frameCount = (cursor["FrameCount"] as? NSNumber)?.intValue ?? 1
        // 取像素最多的那张（HiDPI 主题同时存 1x / 2x）
        var best: CGImage?
        for representation in representations {
            guard let cg = cgImage(fromRepresentation: representation) else { continue }
            if best == nil || cg.width * cg.height > best!.width * best!.height { best = cg }
        }
        guard var frame = best else { return nil }
        // 动画存成一张纵向 sprite sheet：先裁出最上面那一帧，否则缩放后是一条竖纹
        if frameCount > 1, representations.count < frameCount {
            let frameHeight = frame.height / frameCount
            if frameHeight > 0,
               let cropped = frame.cropping(to: CGRect(x: 0,
                                                       y: frame.height - frameHeight,
                                                       width: frame.width,
                                                       height: frameHeight)) {
                frame = cropped
            }
        }
        return NSImage(cgImage: frame, size: NSSize(width: size, height: size))
    }

    private static func cgImage(fromRepresentation representation: Any) -> CGImage? {
        if let data = representation as? Data {
            return NSImage(data: data)?.cgImage(forProposedRect: nil, context: nil, hints: nil)
        }
        if let image = representation as? NSImage {
            return image.cgImage(forProposedRect: nil, context: nil, hints: nil)
        }
        return nil
    }

    /// 读出主题并补齐 macOS 26 需要的兼容标识（ArrowS / IBeamS 等）。
    /// macOS 26 起旧标识的注册会被系统“接受但忽略”，只有补齐后箭头、文本光标才会真正变化。
    static func completedCape(at url: URL) -> [String: Any]? {
        guard let raw = NSDictionary(contentsOf: url) as? [String: Any],
              let cursors = raw["Cursors"] as? [String: Any] else { return nil }
        var cape = raw
        cape["Cursors"] = WindowsCursorConverter.completedCursors(cursors)
        if AppSettings.mousecapeVNCStatic {
            cape = staticCape(from: cape)
        }
        return cape
    }

    /// 统一的应用入口。
    ///
    /// 应用前先把主题补齐（macOS 26 起系统真正读取的是 ArrowS / IBeamS 等新标识，
    /// 缺少这些别名的主题会出现“应用后箭头、文本光标没变”），
    /// VNC 兼容模式下再把 Normal 箭头压成首帧。
    static func apply(theme url: URL) -> Bool {
        guard let cape = completedCape(at: url) else { return false }
        // 先备份系统原始光标，再注册（本进程注册完系统就再也读不到原图了）
        backupSystemCursors()
        let dictionary = cape as [AnyHashable: Any]
        // 同一个标识在本次登录里只认第一次注册，之后同名注册会被系统静默忽略：
        // 换主题必须走“完整应用”（先 reset 注销旧注册再注册新主题），
        // 只有重新应用同一个主题才能用 reapply。
        let target = (cape["Identifier"] as? String) ?? ""
        let current = MousecapeBridge.appliedCapeIdentifier()
        let fresh = current.isEmpty || (!target.isEmpty && current != target)
        let ok: Bool
        if fresh {
            ok = MousecapeBridge.applyCapeDictionary(dictionary)
        } else {
            ok = MousecapeBridge.applyCapeDictionaryReapply(dictionary)
        }
        // 主光标（箭头 / 文本）在当前进程里改不动：macOS 26 只接受“普通应用进程”的注册，
        // 且同进程内只认第一次。交给独立助手进程再应用一次，点“应用”后立刻全部生效。
        if let temporary = writeTemporaryCape(cape) {
            var helperArguments = [temporary.path, groupSpec]
            if fresh { helperArguments.append("--fresh") }
            launchApplyHelper(arguments: helperArguments)
        }
        return ok
    }

    /// 标准状态分组序列化给助手进程："a,b;c,d;…"
    static var groupSpec: String {
        WindowsCursorConverter.standardGroups
            .map { $0.identifiers.joined(separator: ",") }
            .joined(separator: ";")
    }

    /// 把补齐后的主题写到临时文件，供助手进程读取
    private static func writeTemporaryCape(_ cape: [String: Any]) -> URL? {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("XSpaceApplied.cape")
        guard (cape as NSDictionary).write(to: url, atomically: true) else { return nil }
        return url
    }

    /// 备份“系统原始光标”。
    ///
    /// 必须在本次登录的第一次注册之前执行：系统光标图像一旦被全局注册覆盖，
    /// macOS 不再提供原始版本（NSCursor / CoreCursorCopyImages 读到的都是主题图），
    /// 只有这份备份能把光标恢复回去。已备份过的标识会被跳过，重复调用无副作用。
    static func backupSystemCursors() {
        MousecapeBridge.backupCursors(WindowsCursorConverter.allStandardIdentifiers)
    }

    /// 恢复系统默认光标。
    ///
    /// 按“标准状态”恢复而不是逐个标识：macOS 26 真正使用的是 ArrowS / IBeamS 这类
    /// 别名，它们既不在系统光标清单里、也没有各自独立的备份，
    /// 必须用同组的备份把它们一起覆盖回去，否则箭头依旧是主题图案。
    /// 当前进程不是“普通应用进程”，真正的注册交给助手完成。
    static func restoreSystemCursors() {
        MousecapeBridge.stopSessionMonitor()
        launchApplyHelper(arguments: ["--reset", groupSpec])
    }

    /// 启动光标助手（普通应用进程）重新注册所有光标
    static func launchApplyHelper(arguments: [String]) {
        guard let helper = Bundle.main.resourceURL?.appendingPathComponent("CursorApply.app"),
              FileManager.default.fileExists(atPath: helper.path) else { return }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.arguments = arguments
        configuration.activates = false
        NSWorkspace.shared.openApplication(at: helper, configuration: configuration, completionHandler: nil)
    }

    /// Normal（默认箭头）在 macOS 上的标识及其等效别名。VNC 下只有它会被整张 sprite sheet 画出来。
    private static let normalCursorIdentifiers: Set<String> = [
        "com.apple.coregraphics.Arrow",
        "com.apple.coregraphics.ArrowCtx",
        "com.apple.coregraphics.ArrowS",
        "com.apple.cursor.24"
    ]

    /// 只把 Normal 箭头裁成第一帧；其它动画光标原样保留。
    private static func staticCape(from cape: [String: Any]) -> [String: Any] {
        guard let cursors = cape["Cursors"] as? [String: Any] else { return cape }
        var staticCursors: [String: Any] = [:]
        for (identifier, value) in cursors {
            guard normalCursorIdentifiers.contains(identifier),
                  var cursor = value as? [String: Any] else {
                staticCursors[identifier] = value
                continue
            }
            let frameCount = (cursor["FrameCount"] as? NSNumber)?.intValue ?? 1
            guard frameCount > 1, let reps = cursor["Representations"] as? [Any], !reps.isEmpty else {
                staticCursors[identifier] = value
                continue
            }
            // 旧格式：每帧一个 representation，直接取第一个；新格式：一张纵向 sprite sheet，裁顶部首帧。
            let first: Any? = reps.count >= frameCount
                ? reps.first
                : reps.first.flatMap { firstFramePNG(from: $0, frameCount: frameCount) }
            guard let first else {
                staticCursors[identifier] = value
                continue
            }
            cursor["FrameCount"] = 1
            cursor["Representations"] = [first]
            staticCursors[identifier] = cursor
        }
        var result = cape
        result["Cursors"] = staticCursors
        return result
    }

    private static func firstFramePNG(from representation: Any, frameCount: Int) -> Data? {
        let cg: CGImage?
        if let data = representation as? Data {
            cg = NSImage(data: data)?.cgImage(forProposedRect: nil, context: nil, hints: nil)
        } else if let image = representation as? NSImage {
            cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil)
        } else {
            cg = nil
        }
        guard let cg, frameCount > 0 else { return nil }
        let frameHeight = cg.height / frameCount
        guard frameHeight > 0 else { return nil }
        // CGImage 原点在左下，sprite sheet 的第 0 帧在最上方。
        let rect = CGRect(x: 0, y: cg.height - frameHeight, width: cg.width, height: frameHeight)
        guard let cropped = cg.cropping(to: rect) else { return nil }
        return NSBitmapImageRep(cgImage: cropped).representation(using: .png, properties: [:])
    }

    /// 内置默认主题（随包附带，首次启动自动采用）
    private static let bundledDefaultIdentifier = "Blau"
    private static let bundledDefaultFileName = "Blau.cape"

    /// 首次启动默认采用内置的 Blau 主题。
    ///
    /// 判定顺序：
    /// 1. 已经套用过（`mousecapeDefaultAdopted`）→ 什么都不做；
    /// 2. 用户自己选过主题、或主动恢复过系统默认 → 只补标记，尊重用户选择；
    /// 3. 否则视为首启：把随包 Blau 复制进用户主题目录并记为当前主题，
    ///    由随后的正常应用流程真正注册光标。
    ///
    /// 标记只在成功后写入；万一资源暂时不可用，下次启动还会再试一次。
    static func adoptBundledDefaultIfNeeded() {
        guard !AppSettings.mousecapeDefaultAdopted else { return }
        guard !AppSettings.mousecapeThemeChosen, AppSettings.mousecapeThemePath == nil else {
            AppSettings.mousecapeDefaultAdopted = true
            return
        }
        guard let theme = bundledDefaultTheme() else { return }
        AppSettings.mousecapeThemePath = theme.url.path
        AppSettings.mousecapeDefaultAdopted = true
    }

    /// 在用户主题目录里找内置 Blau：文件名可能被用户改过，所以再按标识 / 名称兜一层
    private static func bundledDefaultTheme() -> MousecapeTheme? {
        let exact = directory.appendingPathComponent(bundledDefaultFileName)
        if FileManager.default.fileExists(atPath: exact.path), let theme = parse(exact) {
            return theme
        }
        return loadAll().first {
            $0.identifier == bundledDefaultIdentifier || $0.name == bundledDefaultIdentifier
        }
    }

    /// 登录/重启后按用户设置恢复上次应用的主题。
    ///
    /// 只靠 App 启动后固定延迟应用是不可靠的：LaunchAgent 在登录早期启动，
    /// 后台 App 从未被激活时 CGSMainConnectionID() 可能还没关联到图形会话，
    /// 光标注册“静默失败”——表现出来就是必须手动点开 App 才生效。
    ///
    /// 参考 Mousecape 的做法，改为安装系统级会话监听（SessionMonitor）：
    /// 在控制台用户切换（登录/注销/快速切换）、显示器重配置等系统重置光标的
    /// 时机重新应用主题，并在启动时立即应用一次。监听内部会调用
    /// NSApplicationLoad() 确保 CGS 连接就绪，因此后台启动也能生效。
    static func autoApplyIfNeeded() {
        // 启动时就把随包主题放进用户目录，设置页打开前也能被自动应用选中
        ensureDirectory()
        // 首次启动：默认采用内置 Blau；之后只按用户自己的选择
        adoptBundledDefaultIfNeeded()
        guard AppSettings.mousecapeAutoApply,
              let path = AppSettings.mousecapeThemePath,
              FileManager.default.fileExists(atPath: path) else { return }
        let url = URL(fileURLWithPath: path)
        // 登录后第一次注册前先把系统原始光标存下来，否则之后再也读不到（恢复默认要用）
        backupSystemCursors()
        // 传补齐后的字典：会话监听在登录 / 唤醒 / 换屏时会重新应用，
        // 直接读文件会再次丢掉 ArrowS / IBeamS 等兼容别名。
        let cape = completedCape(at: url)
        MousecapeBridge.startSessionMonitor(withCape: cape as? [AnyHashable: Any] ?? [:],
                                           path: path)
        // 登录 / 重启后箭头同样改不动（主进程不是普通应用进程），
        // 启动时也让助手进程补一次，避免开机后必须手动点“应用”。
        if let cape, let temporary = writeTemporaryCape(cape) {
            launchApplyHelper(arguments: [temporary.path])
        }
    }
}

/// 全局设置 →「光标」页：管理 .cape 主题、应用/恢复系统光标
final class MousecapeSettingsView: NSView, NSTableViewDataSource, NSTableViewDelegate {
    private var themes: [MousecapeTheme] = []
    private var selectedRow = -1
    private var applyButton: NSButton!
    private var deleteButton: NSButton!
    private var statusLabel: NSTextField!
    private var remapWindow: CursorRemapWindowController?
    private let tableView = NSTableView(frame: .zero)

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        buildUI()
        reload()
    }

    required init?(coder: NSCoder) { super.init(coder: coder) }

    // MARK: - 界面

    private func buildUI() {
        let titleFont = NSFont.systemFont(ofSize: 12, weight: .semibold)

        // 状态卡片
        addSubview(SettingCardView(frame: NSRect(x: 16, y: 388, width: 528, height: 116)))
        addSubview(label(L("鼠标光标"), frame: NSRect(x: 34, y: 478, width: 76, height: 20),
                        alignment: .right, font: titleFont))
        statusLabel = label("", frame: NSRect(x: 118, y: 478, width: 400, height: 20),
                            font: NSFont.systemFont(ofSize: 12, weight: .medium))
        addSubview(statusLabel)
        // 提示在英文下较长，留出两行高度并允许换行，避免被截断成 “it tak...ar correctly”。
        let waitNote = note(L("应用新光标主题之后，需要等一两分钟光标才会正常，这是系统加载需要。"),
                            frame: NSRect(x: 118, y: 440, width: 410, height: 30))
        waitNote.lineBreakMode = .byWordWrapping
        waitNote.maximumNumberOfLines = 2
        waitNote.preferredMaxLayoutWidth = 410
        addSubview(waitNote)
        let reset = NSButton(title: L("恢复系统默认"), target: self, action: #selector(resetCursors))
        reset.frame = NSRect(x: 118, y: 410, width: 130, height: 28)
        reset.bezelStyle = .rounded
        addSubview(reset)
        let openDir = NSButton(title: L("打开主题目录"), target: self, action: #selector(openThemeDirectory))
        openDir.frame = NSRect(x: 256, y: 410, width: 130, height: 28)
        openDir.bezelStyle = .rounded
        addSubview(openDir)

        // 主题列表卡片
        addSubview(SettingCardView(frame: NSRect(x: 16, y: 172, width: 528, height: 200)))
        let scroll = NSScrollView(frame: NSRect(x: 28, y: 188, width: 504, height: 168))
        scroll.documentView = tableView
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        scroll.autohidesScrollers = true
        addSubview(scroll)

        tableView.frame = NSRect(x: 0, y: 0, width: 504, height: 168)
        tableView.rowHeight = 42
        tableView.headerView = NSTableHeaderView(frame: NSRect(x: 0, y: 0, width: 504, height: 22))
        tableView.dataSource = self
        tableView.delegate = self
        tableView.target = self
        tableView.doubleAction = #selector(openCursorEditor)
        tableView.style = .inset
        for (index, title) in ["", L("名称"), L("作者")].enumerated() {
            let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("col\(index)"))
            column.title = title
            column.width = [44, 270, 170][index]
            tableView.addTableColumn(column)
        }

        // 操作按钮：一行排开，INF 转换紧挨「导入 .cape」
        applyButton = makeButton(L("应用所选主题"), NSRect(x: 28, y: 136, width: 104, height: 28),
                                 #selector(applySelectedTheme))
        addSubview(applyButton)
        let importButton = makeButton(L("导入 .cape"), NSRect(x: 140, y: 136, width: 100, height: 28),
                                      #selector(importTheme))
        addSubview(importButton)
        let infButton = makeButton("INF → .cape", NSRect(x: 248, y: 136, width: 110, height: 28),
                                   #selector(importINFTheme))
        addSubview(infButton)
        deleteButton = makeButton(L("移除"), NSRect(x: 366, y: 136, width: 72, height: 28),
                                  #selector(deleteTheme))
        addSubview(deleteButton)
        let refresh = makeButton(L("刷新"), NSRect(x: 446, y: 136, width: 72, height: 28),
                                 #selector(reload))
        addSubview(refresh)

        // 选项卡片
        addSubview(SettingCardView(frame: NSRect(x: 16, y: 16, width: 528, height: 112)))
        let autoApply = NSButton(checkboxWithTitle: L("启动时自动应用上次主题"), target: self, action: #selector(toggleAutoApply(_:)))
        autoApply.frame = NSRect(x: 32, y: 94, width: 250, height: 20)
        autoApply.state = AppSettings.mousecapeAutoApply ? .on : .off
        autoApply.action = #selector(toggleAutoApply(_:))
        autoApply.target = self
        addSubview(autoApply)
        let leftHanded = NSButton(checkboxWithTitle: L("左手模式（镜像光标）"), target: self, action: #selector(toggleLeftHanded(_:)))
        leftHanded.frame = NSRect(x: 300, y: 94, width: 220, height: 20)
        leftHanded.state = MousecapeBridge.isLeftHanded() ? .on : .off
        leftHanded.action = #selector(toggleLeftHanded(_:))
        leftHanded.target = self
        addSubview(leftHanded)
        let vncStatic = NSButton(checkboxWithTitle: L("VNC 兼容：Normal 箭头静态（仅首帧）"), target: self, action: #selector(toggleVNCStatic(_:)))
        vncStatic.frame = NSRect(x: 32, y: 70, width: 330, height: 20)
        vncStatic.state = AppSettings.mousecapeVNCStatic ? .on : .off
        vncStatic.toolTip = L("开启后只有 Normal 默认箭头取第一帧，其它光标仍保留动画。")
        addSubview(vncStatic)
        let launchAtLogin = NSButton(checkboxWithTitle: L("开机自启动 XSpace"), target: self, action: #selector(toggleLaunchAtLogin(_:)))
        launchAtLogin.frame = NSRect(x: 372, y: 70, width: 166, height: 20)
        launchAtLogin.state = LaunchAtLogin.isEnabled ? .on : .off
        launchAtLogin.toolTip = L("登录后自动运行 XSpace；配合「启动时自动应用上次主题」即可自动换图标。")
        addSubview(launchAtLogin)
        addSubview(note(L("双击主题可逐个更换光标状态的 ANI；「INF → .cape」按右键安装.inf 批量转换并映射光标类型。"),
                        frame: NSRect(x: 32, y: 48, width: 496, height: 16)))
        addSubview(note(L("自启动 + 自动应用 = 登录后自动换图标；VNC 勾选后仅 Normal 箭头取首帧，其余保留动画。"),
                        frame: NSRect(x: 32, y: 34, width: 496, height: 16)))
        addSubview(note(L("核心代码：Alex Zielenski / Mousecape（个人非商业用途）；转换与界面为 XSpace 自研。"),
                        frame: NSRect(x: 32, y: 20, width: 496, height: 16)))
    }

    private func label(_ text: String, frame: NSRect, alignment: NSTextAlignment = .left,
                       font: NSFont = NSFont.systemFont(ofSize: 12)) -> NSTextField {
        let field = NSTextField(labelWithString: text)
        field.frame = frame
        field.font = font
        field.alignment = alignment
        field.lineBreakMode = .byTruncatingMiddle
        return field
    }

    private func note(_ text: String, frame: NSRect) -> NSTextField {
        let field = label(text, frame: frame, font: NSFont.systemFont(ofSize: 10))
        field.textColor = .tertiaryLabelColor
        return field
    }

    private func makeButton(_ title: String, _ frame: NSRect, _ action: Selector) -> NSButton {
        let button = NSButton(title: title, target: self, action: action)
        button.frame = frame
        button.bezelStyle = .rounded
        return button
    }

    // MARK: - 数据

    @objc func reload() {
        themes = MousecapeThemes.loadAll()
        selectedRow = tableView.selectedRow
        tableView.reloadData()
        updateControls()
    }

    private func updateControls() {
        let hasSelection = tableView.selectedRow >= 0 && tableView.selectedRow < themes.count
        applyButton.isEnabled = hasSelection
        deleteButton.isEnabled = hasSelection
        let applied = MousecapeBridge.appliedCapeIdentifier()
        if applied.isEmpty {
            statusLabel.stringValue = L("当前：系统默认光标")
        } else if let theme = themes.first(where: { $0.identifier == applied }) {
            statusLabel.stringValue = L("当前：\(theme.name)")
        } else {
            statusLabel.stringValue = L("当前：\(applied)（外部应用）")
        }
    }

    func numberOfRows(in tableView: NSTableView) -> Int { themes.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard let identifier = tableColumn?.identifier.rawValue, themes.indices.contains(row) else { return nil }
        let theme = themes[row]
        let cell = NSTableCellView()
        switch identifier {
        case "col0":
            let imageView = NSImageView(frame: NSRect(x: 4, y: 5, width: 30, height: 30))
            imageView.image = theme.preview
            imageView.imageScaling = .scaleProportionallyUpOrDown
            cell.addSubview(imageView)
            cell.imageView = imageView
        case "col1":
            let field = NSTextField(labelWithString: theme.name)
            field.frame = NSRect(x: 2, y: 11, width: 260, height: 18)
            field.font = NSFont.systemFont(ofSize: 12, weight: .medium)
            field.lineBreakMode = .byTruncatingMiddle
            cell.addSubview(field)
            cell.textField = field
        default:
            let field = NSTextField(labelWithString: theme.author)
            field.frame = NSRect(x: 2, y: 11, width: 160, height: 18)
            field.font = NSFont.systemFont(ofSize: 11)
            field.textColor = .secondaryLabelColor
            field.lineBreakMode = .byTruncatingMiddle
            cell.addSubview(field)
            cell.textField = field
        }
        return cell
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        updateControls()
    }

    // MARK: - 操作

    @objc private func openCursorEditor() {
        let row = tableView.selectedRow
        guard themes.indices.contains(row) else { return }
        let theme = themes[row]
        remapWindow = CursorRemapWindowController(
            theme: theme,
            onSaved: { [weak self] in self?.reload() },
            onClosed: { [weak self] in self?.remapWindow = nil }
        )
        remapWindow?.showWindow(nil)
        remapWindow?.window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    @objc private func applySelectedTheme() {
        let row = tableView.selectedRow
        guard themes.indices.contains(row) else { return }
        let theme = themes[row]
        if MousecapeThemes.apply(theme: theme.url) {
            AppSettings.mousecapeThemePath = theme.url.path
            // 用户自己选过主题后，首启默认主题不再回退
            AppSettings.mousecapeThemeChosen = true
            // 应用主题即视为希望长期固定：同时打开启动自动应用，避免重启后丢失。
            AppSettings.mousecapeAutoApply = true
            // 刷新监听记录的主题：监听已安装时只更新主题、不再排队重应用，
            // 避免切换后一两分钟内光标被反复重注册（短暂变默认 / 动画断续）。
            MousecapeBridge.startSessionMonitor(withCape: MousecapeThemes.completedCape(at: theme.url) as? [AnyHashable: Any] ?? [:],
                                                path: theme.url.path)
            updateControls()
        } else {
            Dialog.alert(title: L("应用失败"), message: L("无法应用“\(theme.name)”，请确认该文件是有效的 .cape 主题。"))
        }
    }

    @objc private func resetCursors() {
        // 先停监听再恢复：否则下一次重应用会立刻把主题改回来。
        // 真正的注册（含 ArrowS 等别名）由助手进程按状态分组完成。
        MousecapeThemes.restoreSystemCursors()
        AppSettings.mousecapeThemePath = nil
        // 主动恢复系统默认也是一种明确选择，首启默认主题不应再把它改回 Blau
        AppSettings.mousecapeThemeChosen = true
        updateControls()
        // 真正的注销在助手进程里完成，状态栏要等它写完才能读到“系统默认光标”
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.6) { [weak self] in
            self?.updateControls()
        }
    }

    @objc private func importTheme() {
        let panel = NSOpenPanel()
        panel.title = L("导入光标主题")
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.allowedContentTypes = [UTType(filenameExtension: "cape")].compactMap { $0 }
        guard panel.runModal() == .OK else { return }
        MousecapeThemes.ensureDirectory()
        var imported = 0
        for url in panel.urls {
            let destination = MousecapeThemes.directory.appendingPathComponent(url.lastPathComponent)
            if destination.resolvesSymlink() == url.resolvesSymlink() { continue }
            do {
                if FileManager.default.fileExists(atPath: destination.path) {
                    try FileManager.default.removeItem(at: destination)
                }
                try FileManager.default.copyItem(at: url, to: destination)
                imported += 1
            } catch {
                Dialog.alert(title: L("导入失败"), message: "\(url.lastPathComponent)：\(error.localizedDescription)")
            }
        }
        reload()
        if imported > 0 {
            let first = panel.urls[0].lastPathComponent
            if let index = themes.firstIndex(where: { $0.url.lastPathComponent == first }) {
                tableView.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
            }
        }
    }

    @objc private func importINFTheme() {
        let panel = NSOpenPanel()
        panel.title = L("按 INF 批量转换光标")
        panel.message = L("选择光标包里的右键安装.inf（如“~右键安装.inf”）。")
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.allowedContentTypes = [UTType(filenameExtension: "inf")].compactMap { $0 }
        guard panel.runModal() == .OK, let url = panel.urls.first else { return }
        convertINF(url)
    }

    private func convertINF(_ url: URL) {
        do {
            finishConversion(try WindowsCursorConverter.convert(inf: url))
        } catch {
            Dialog.alert(title: L("INF 转换失败"), message: error.localizedDescription)
        }
    }

    private func finishConversion(_ result: WindowsCursorConverter.ConversionResult) {
        reload()
        if let index = themes.firstIndex(where: { $0.url.path == result.url.path }) {
            tableView.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
        }
        let skippedText = result.skipped > 0 ? L("（跳过 \(result.skipped) 个缺失文件）") : ""
        Dialog.alert(title: L("转换完成"),
                     message: L("已生成主题“\(result.themeName)”：\(result.cursorCount) 种光标、\(result.frameCount) 帧动画，写入 \(result.identifierCount) 个 macOS 光标标识\(skippedText)。可在列表中选中并应用。"))
    }

    @objc private func deleteTheme() {
        guard themes.indices.contains(tableView.selectedRow) else { return }
        let theme = themes[tableView.selectedRow]
        let alert = NSAlert()
        alert.messageText = L("移除主题")
        alert.informativeText = L("确定要把“\(theme.name)”移到废纸篓吗？")
        alert.addButton(withTitle: L("移除"))
        alert.addButton(withTitle: L("取消"))
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        do {
            try FileManager.default.trashItem(at: theme.url, resultingItemURL: nil)
            if AppSettings.mousecapeThemePath == theme.url.path {
                AppSettings.mousecapeThemePath = nil
                AppSettings.mousecapeThemeChosen = true
            }
            reload()
        } catch {
            Dialog.alert(title: L("移除失败"), message: error.localizedDescription)
        }
    }

    @objc private func openThemeDirectory() {
        MousecapeThemes.ensureDirectory()
        NSWorkspace.shared.open(MousecapeThemes.directory)
    }

    @objc private func toggleAutoApply(_ sender: NSButton) {
        AppSettings.mousecapeAutoApply = sender.state == .on
    }

    @objc private func toggleLeftHanded(_ sender: NSButton) {
        MousecapeBridge.setLeftHanded(sender.state == .on)
        reapplyCurrentTheme()
    }

    @objc private func toggleVNCStatic(_ sender: NSButton) {
        AppSettings.mousecapeVNCStatic = sender.state == .on
        reapplyCurrentTheme()
    }

    @objc private func toggleLaunchAtLogin(_ sender: NSButton) {
        let enabled = sender.state == .on
        if !LaunchAtLogin.setEnabled(enabled) {
            sender.state = .off
            Dialog.alert(title: L("设置失败"),
                         message: L("无法写入登录项。请确认 XSpace 已安装到 /Applications，或手动到「系统设置 → 通用 → 登录项与扩展」中添加。"))
        }
    }

    private func reapplyCurrentTheme() {
        // 镜像热点 / 静态首帧切换都需要重新应用当前主题才能生效
        guard let path = AppSettings.mousecapeThemePath,
              !path.isEmpty, FileManager.default.fileExists(atPath: path) else { return }
        let url = URL(fileURLWithPath: path)
        DispatchQueue.global(qos: .utility).async {
            _ = MousecapeThemes.apply(theme: url)
        }
    }
}

private extension URL {
    /// 用于比较两个 URL 是否指向同一文件（导入源与目标相同则跳过）
    func resolvesSymlink() -> URL {
        resolvingSymlinksInPath()
    }
}
