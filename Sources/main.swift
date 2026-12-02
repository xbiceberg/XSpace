import Foundation
import AppKit
import ApplicationServices
import CoreGraphics
import UniformTypeIdentifiers
import Carbon.HIToolbox

/// 偏好设置里用于录制快捷键的控件：点击后按下组合键即可保存
final class ShortcutRecorder: NSView {
    enum Kind { case screenshot, undo, selectAll }

    private let label = NSTextField(labelWithString: "")
    private var readyToRecord = false
    var kind: Kind = .screenshot { didSet { updateDisplay() } }

    /// 当前控件对应的快捷键：截图 / 撤销 / 全选
    private var shortcut: KeyShortcut {
        get {
            switch kind {
            case .screenshot: return AppSettings.screenshotShortcut
            case .undo: return AppSettings.undoShortcut
            case .selectAll: return AppSettings.selectAllShortcut
            }
        }
        set {
            switch kind {
            case .screenshot: AppSettings.screenshotShortcut = newValue
            case .undo: AppSettings.undoShortcut = newValue
            case .selectAll: AppSettings.selectAllShortcut = newValue
            }
        }
    }

    override var acceptsFirstResponder: Bool { readyToRecord }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.cornerRadius = 6
        layer?.borderWidth = 1
        layer?.borderColor = NSColor.separatorColor.cgColor
        layer?.backgroundColor = NSColor.controlBackgroundColor.cgColor

        label.frame = NSRect(x: 10, y: 4, width: frameRect.width - 20, height: 18)
        label.font = NSFont.systemFont(ofSize: 12, weight: .medium)
        label.alignment = .center
        label.textColor = .labelColor
        label.isEditable = false
        label.isSelectable = false
        addSubview(label)
        updateDisplay()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func mouseDown(with event: NSEvent) {
        readyToRecord = true
        window?.makeFirstResponder(self)
        updateDisplay()
    }

    override func becomeFirstResponder() -> Bool {
        readyToRecord = true
        let ok = super.becomeFirstResponder()
        updateDisplay()
        return ok
    }

    override func resignFirstResponder() -> Bool {
        let ok = super.resignFirstResponder()
        readyToRecord = false
        updateDisplay()
        return ok
    }

    override func keyDown(with event: NSEvent) {
        // 录制快捷键时，按键同时会被全局热键通道看到；短暂屏蔽截图触发
        appDelegate.suppressScreenshotHotKey()
        if event.keyCode == 53 { // Esc 取消录制
            window?.makeFirstResponder(nil)
            return
        }
        let flags = event.modifierFlags.intersection([.command, .option, .shift, .control])
        guard !flags.isEmpty else { // 至少需要一个修饰键，避免影响正常输入
            NSSound.beep()
            return
        }
        let character = (event.charactersIgnoringModifiers?.uppercased().first).map(String.init)
            ?? Self.keyName(for: event.keyCode)
        let newShortcut = KeyShortcut(keyCode: event.keyCode, modifiers: flags.rawValue, keyTitle: character)
        // 三个可自定义快捷键之间统一做冲突检查
        let others: [(Kind, KeyShortcut)] = [
            (.screenshot, AppSettings.screenshotShortcut),
            (.undo, AppSettings.undoShortcut),
            (.selectAll, AppSettings.selectAllShortcut)
        ]
        if let conflict = others.first(where: { $0.0 != kind && newShortcut.conflicts(with: $0.1) }) {
            NSSound.beep()
            let owner: String
            switch conflict.0 {
            case .screenshot: owner = L("截图")
            case .undo: owner = L("撤销")
            case .selectAll: owner = L("全选")
            }
            Dialog.alert(title: L("快捷键冲突"), message: L("该组合键已分配给「\(owner)」，请换一个。"), window: window)
            return
        }
        shortcut = newShortcut
        window?.makeFirstResponder(nil)
        updateDisplay()
    }

    func refresh() { updateDisplay() }

    private func updateDisplay() {
        let active = window?.firstResponder === self
        label.stringValue = active ? L("按下快捷键…") : shortcut.displayString
        layer?.borderColor = active
            ? NSColor.controlAccentColor.cgColor
            : NSColor.separatorColor.cgColor
    }

    private static func keyName(for code: UInt16) -> String {
        let names: [UInt16: String] = [
            36: "↩", 48: "⇥", 49: L("空格"), 51: "⌫", 53: "Esc",
            123: "←", 124: "→", 125: "↓", 126: "↑", 144: "F2"
        ]
        return names[code] ?? L("键码\(code)")
    }
}

/// 偏好设置里录制「滚轮缩放修饰键」的控件：点击后按下 ⌃ / ⌥ / ⇧ / ⌘ 即设置为该键
final class ModifierRecorder: NSView {
    private let label = NSTextField(labelWithString: "")
    private var readyToRecord = false

    override var acceptsFirstResponder: Bool { readyToRecord }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.cornerRadius = 6
        layer?.borderWidth = 1
        layer?.borderColor = NSColor.separatorColor.cgColor
        layer?.backgroundColor = NSColor.controlBackgroundColor.cgColor

        label.frame = NSRect(x: 10, y: 4, width: frameRect.width - 20, height: 18)
        label.font = NSFont.systemFont(ofSize: 12, weight: .medium)
        label.alignment = .center
        label.textColor = .labelColor
        label.isEditable = false
        label.isSelectable = false
        addSubview(label)
        updateDisplay()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func mouseDown(with event: NSEvent) {
        readyToRecord = true
        window?.makeFirstResponder(self)
        updateDisplay()
    }

    override func becomeFirstResponder() -> Bool {
        readyToRecord = true
        let ok = super.becomeFirstResponder()
        updateDisplay()
        return ok
    }

    override func resignFirstResponder() -> Bool {
        let ok = super.resignFirstResponder()
        readyToRecord = false
        updateDisplay()
        return ok
    }

    /// 录制中按下修饰键立即生效（不松手也能识别）
    override func flagsChanged(with event: NSEvent) {
        guard readyToRecord else { return super.flagsChanged(with: event) }
        let flags = event.modifierFlags.intersection([.control, .option, .shift, .command, .function])
        guard let modifier = Self.modifier(for: flags) else { return }
        commit(modifier)
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { // Esc 取消
            window?.makeFirstResponder(nil)
            return
        }
        let flags = event.modifierFlags.intersection([.control, .option, .shift, .command, .function])
        guard let modifier = Self.modifier(for: flags) else {
            NSSound.beep()
            return
        }
        commit(modifier)
    }

    private func commit(_ modifier: IconResizeModifier) {
        AppSettings.iconResizeModifier = modifier
        window?.makeFirstResponder(nil)
        updateDisplay()
    }

    func refresh() { updateDisplay() }

    private func updateDisplay() {
        let active = window?.firstResponder === self
        label.stringValue = active ? L("按下修饰键…") : AppSettings.iconResizeModifier.title
        layer?.borderColor = active
            ? NSColor.controlAccentColor.cgColor
            : NSColor.separatorColor.cgColor
    }

    private static func modifier(for flags: NSEvent.ModifierFlags) -> IconResizeModifier? {
        if flags.contains(.control) { return .control }
        if flags.contains(.option) { return .option }
        if flags.contains(.shift) { return .shift }
        if flags.contains(.command) { return .command }
        if flags.contains(.function) { return .function }
        return nil
    }
}

/// 偏好设置中的“右键菜单”页面：左侧为已启用项（可拖拽排序），右侧为可用功能
final class ContextMenuSettingsView: NSView, NSTableViewDataSource, NSTableViewDelegate {
    private let leftTableView = NSTableView()
    private let rightTableView = NSTableView()
    private var enabled: [ContextMenuItemID]
    private var selectedLeft = 0
    private var selectedRight = 0

    /// 右侧始终显示全部可自定义功能，便于直观看到有哪些可用项
    private var allItems: [ContextMenuItemID] { ContextMenuItemID.allCases }

    override init(frame frameRect: NSRect) {
        enabled = AppSettings.contextMenuItems
        super.init(frame: frameRect)
        buildUI()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func buildUI() {
        addSubview(SettingCardView(frame: NSRect(x: 8, y: 60, width: 528, height: 436)))
        let hint = NSTextField(labelWithString: L("将右侧功能添加到左侧即可出现在右键菜单中；拖动左侧列表可调整顺序，移除后右键菜单中不再显示。"))
        hint.frame = NSRect(x: 32, y: 478, width: 500, height: 32)
        hint.font = NSFont.systemFont(ofSize: 11)
        hint.textColor = .secondaryLabelColor
        hint.lineBreakMode = .byWordWrapping
        hint.maximumNumberOfLines = 2
        addSubview(hint)

        addSubview(makeSectionLabel(L("已启用的菜单项"), x: 32))
        addSubview(makeSectionLabel(L("可用功能"), x: 310))

        let leftScroll = makeScrollTableView(tableView: leftTableView, x: 32, tag: 1)
        let rightScroll = makeScrollTableView(tableView: rightTableView, x: 310, tag: 2)
        addSubview(leftScroll)
        addSubview(rightScroll)

        let add = makeButton(L("添加"), frame: NSRect(x: 256, y: 386, width: 54, height: 26), action: #selector(addItem))
        let remove = makeButton(L("移除"), frame: NSRect(x: 256, y: 346, width: 54, height: 26), action: #selector(removeItem))
        let up = makeButton(L("上移"), frame: NSRect(x: 256, y: 296, width: 54, height: 26), action: #selector(moveItemUp))
        let down = makeButton(L("下移"), frame: NSRect(x: 256, y: 256, width: 54, height: 26), action: #selector(moveItemDown))
        let reset = makeButton(L("恢复默认"), frame: NSRect(x: 32, y: 94, width: 100, height: 28), action: #selector(resetItems))
        [add, remove, up, down, reset].forEach { addSubview($0) }

        leftTableView.registerForDraggedTypes([.string])
        rightTableView.doubleAction = #selector(tableDoubleClicked(_:))
        rightTableView.target = self
        reload()
    }

    private func makeSectionLabel(_ title: String, x: CGFloat) -> NSTextField {
        let label = NSTextField(labelWithString: title)
        label.frame = NSRect(x: x, y: 450, width: 218, height: 20)
        label.font = NSFont.systemFont(ofSize: 12, weight: .semibold)
        return label
    }

    private func makeScrollTableView(tableView: NSTableView, x: CGFloat, tag: Int) -> NSScrollView {
        let scroll = NSScrollView(frame: NSRect(x: x, y: 130, width: 218, height: 310))
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.borderType = .lineBorder
        scroll.drawsBackground = false

        tableView.frame = scroll.contentView.bounds
        tableView.autoresizingMask = [.width, .height]
        tableView.dataSource = self
        tableView.delegate = self
        tableView.tag = tag
        tableView.rowHeight = 24
        tableView.headerView = nil
        tableView.selectionHighlightStyle = .regular
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("MenuItem"))
        column.width = scroll.contentSize.width
        tableView.addTableColumn(column)
        scroll.documentView = tableView
        return scroll
    }

    private func makeButton(_ title: String, frame: NSRect, action: Selector) -> NSButton {
        let button = NSButton(title: title, target: self, action: action)
        button.frame = frame
        button.bezelStyle = .rounded
        button.font = NSFont.systemFont(ofSize: 11)
        return button
    }

    private func reload() {
        leftTableView.reloadData()
        rightTableView.reloadData()
        if enabled.indices.contains(selectedLeft) {
            leftTableView.selectRowIndexes(IndexSet(integer: selectedLeft), byExtendingSelection: false)
        }
        if allItems.indices.contains(selectedRight) {
            rightTableView.selectRowIndexes(IndexSet(integer: selectedRight), byExtendingSelection: false)
        }
    }

    private func save() {
        AppSettings.contextMenuItems = enabled
        reload()
    }

    // MARK: - 表格数据

    func numberOfRows(in tableView: NSTableView) -> Int {
        tableView === leftTableView ? enabled.count : allItems.count
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let identifier = NSUserInterfaceItemIdentifier("MenuItemCell")
        let cell = tableView.makeView(withIdentifier: identifier, owner: self) as? NSTableCellView ?? {
            let newCell = NSTableCellView(frame: NSRect(x: 0, y: 0, width: 200, height: 24))
            newCell.identifier = identifier
            let text = NSTextField(labelWithString: "")
            text.frame = NSRect(x: 6, y: 3, width: 190, height: 18)
            text.font = NSFont.systemFont(ofSize: 12)
            text.lineBreakMode = .byTruncatingTail
            newCell.addSubview(text)
            newCell.textField = text
            return newCell
        }()
        let items = tableView === leftTableView ? enabled : allItems
        guard row < items.count else { return nil }
        let item = items[row]
        cell.textField?.stringValue = item.title
        // 右侧已加入左侧的项置灰，提示无需重复添加
        let dimmed = tableView !== leftTableView && enabled.contains(item)
        cell.textField?.textColor = dimmed || item.isSeparator ? .secondaryLabelColor : .labelColor
        return cell
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        guard let tableView = notification.object as? NSTableView else { return }
        if tableView === leftTableView {
            selectedLeft = tableView.selectedRow
        } else {
            selectedRight = tableView.selectedRow
        }
    }

    // MARK: - 拖拽排序（仅左侧列表）

    func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int) -> NSPasteboardWriting? {
        guard tableView === leftTableView, row < enabled.count else { return nil }
        return enabled[row].rawValue as NSString
    }

    func tableView(_ tableView: NSTableView, validateDrop info: NSDraggingInfo, proposedRow row: Int, proposedDropOperation operation: NSTableView.DropOperation) -> NSDragOperation {
        guard tableView === leftTableView, operation == .above else { return [] }
        return .move
    }

    func tableView(_ tableView: NSTableView, acceptDrop info: NSDraggingInfo, row: Int, dropOperation: NSTableView.DropOperation) -> Bool {
        guard tableView === leftTableView,
              let name = info.draggingPasteboard.string(forType: .string),
              let item = ContextMenuItemID(rawValue: name),
              let from = enabled.firstIndex(of: item) else { return false }
        enabled.remove(at: from)
        var target = row
        if from < row { target -= 1 }
        target = max(0, min(enabled.count, target))
        enabled.insert(item, at: target)
        selectedLeft = target
        save()
        return true
    }

    // MARK: - 按钮动作

    @objc private func addItem() {
        guard allItems.indices.contains(selectedRight) else { return }
        let item = allItems[selectedRight]
        // 已在左侧的项不重复添加
        guard !enabled.contains(item) else { return }
        enabled.append(item)
        selectedLeft = enabled.count - 1
        save()
    }

    @objc private func removeItem() {
        guard enabled.indices.contains(selectedLeft) else { return }
        enabled.remove(at: selectedLeft)
        selectedLeft = max(0, min(selectedLeft, enabled.count - 1))
        save()
    }

    @objc private func moveItemUp() {
        guard selectedLeft > 0, selectedLeft < enabled.count else { return }
        enabled.swapAt(selectedLeft, selectedLeft - 1)
        selectedLeft -= 1
        save()
    }

    @objc private func moveItemDown() {
        guard selectedLeft >= 0, selectedLeft < enabled.count - 1 else { return }
        enabled.swapAt(selectedLeft, selectedLeft + 1)
        selectedLeft += 1
        save()
    }

    @objc private func resetItems() {
        AppSettings.resetContextMenuItems()
        enabled = AppSettings.contextMenuItems
        selectedLeft = 0
        selectedRight = 0
        save()
    }

    @objc private func tableDoubleClicked(_ tableView: NSTableView) {
        if tableView === rightTableView { addItem() }
    }
}

/// 偏好设置「常规」里的快速访问列表：调整顺序、添加 / 移除目录
final class QuickAccessSettingsView: NSView, NSTableViewDataSource, NSTableViewDelegate {
    private let tableView = NSTableView()
    private let scrollView = NSScrollView()
    private var items: [QuickAccessItem] = []
    private let addButton = NSButton()
    private let removeButton = NSButton()
    private let upButton = NSButton()
    private let downButton = NSButton()
    private let resetButton = NSButton()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        build()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func build() {
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.borderType = .bezelBorder
        scrollView.drawsBackground = true

        let nameColumn = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("name"))
        nameColumn.title = L("名称")
        nameColumn.width = 150
        nameColumn.minWidth = 100
        let pathColumn = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("path"))
        pathColumn.title = L("路径")
        pathColumn.width = 300
        pathColumn.minWidth = 160
        tableView.addTableColumn(nameColumn)
        tableView.addTableColumn(pathColumn)
        tableView.rowHeight = 21
        tableView.intercellSpacing = NSSize(width: 0, height: 1)
        tableView.usesAlternatingRowBackgroundColors = true
        tableView.allowsMultipleSelection = false
        tableView.allowsEmptySelection = true
        tableView.dataSource = self
        tableView.delegate = self
        tableView.columnAutoresizingStyle = .noColumnAutoresizing
        scrollView.documentView = tableView
        addSubview(scrollView)

        let en = AppSettings.language == .english
        configure(addButton, title: L("添加目录…"), action: #selector(addFolder), width: en ? 128 : 100)
        configure(removeButton, title: L("移除"), action: #selector(removeSelected), width: en ? 76 : 56)
        configure(upButton, title: L("上移"), action: #selector(moveItemUp), width: en ? 74 : 56)
        configure(downButton, title: L("下移"), action: #selector(moveItemDown), width: en ? 74 : 56)
        configure(resetButton, title: L("恢复默认"), action: #selector(restoreDefaults), width: en ? 90 : 88)
        [addButton, removeButton, upButton, downButton, resetButton].forEach { addSubview($0) }

        reload(selecting: 0)
    }

    private func configure(_ button: NSButton, title: String, action: Selector, width: CGFloat) {
        button.title = title
        button.bezelStyle = .rounded
        button.target = self
        button.action = action
        button.frame = NSRect(x: 0, y: 0, width: width, height: 26)
    }

    override func layout() {
        super.layout()
        let buttonHeight: CGFloat = 26
        let gap: CGFloat = 6
        scrollView.frame = NSRect(x: 0, y: buttonHeight + gap, width: bounds.width,
                                  height: max(0, bounds.height - buttonHeight - gap))
        // 表格宽度跟随滚动区，路径列自动填满右侧空白
        let contentWidth = scrollView.contentSize.width
        if contentWidth > 0 {
            if tableView.frame.width != contentWidth {
                var frame = tableView.frame
                frame.size.width = contentWidth
                tableView.frame = frame
            }
            // 「路径」列吃掉右侧剩余空间，避免表格右边留白
            if let nameColumn = tableView.tableColumns.first, let pathColumn = tableView.tableColumns.last {
                let target = max(pathColumn.minWidth, contentWidth - nameColumn.width)
                if abs(pathColumn.width - target) > 0.5 { pathColumn.width = target }
            }
        }
        var x: CGFloat = 0
        for button in [addButton, removeButton, upButton, downButton, resetButton] {
            button.frame = NSRect(x: x, y: 0, width: button.frame.width, height: buttonHeight)
            x += button.frame.width + 8
        }
    }

    // MARK: - 数据

    private func reload(selecting index: Int?) {
        items = AppSettings.quickAccessItems
        tableView.reloadData()
        if let index, index >= 0, index < items.count {
            tableView.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
            tableView.scrollRowToVisible(index)
        } else {
            tableView.deselectAll(nil)
        }
        updateButtons()
    }

    /// 写回设置（会通知侧边栏刷新）
    private func persist(selecting index: Int?) {
        AppSettings.quickAccessItems = items
        reload(selecting: index)
    }

    private func updateButtons() {
        let row = tableView.selectedRow
        removeButton.isEnabled = row >= 0 && row < items.count
        upButton.isEnabled = row > 0
        downButton.isEnabled = row >= 0 && row < items.count - 1
    }

    // MARK: - 按钮

    @objc private func addFolder() {
        let panel = NSOpenPanel()
        panel.title = L("添加到快速访问")
        panel.message = L("选择要显示在侧边栏「快速访问」里的文件夹")
        panel.prompt = L("添加")
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        let finish: (NSApplication.ModalResponse) -> Void = { [weak self] response in
            guard let self, response == .OK else { return }
            var lastIndex: Int?
            for url in panel.urls {
                let path = url.standardizedFileURL.path
                guard !self.items.contains(where: { $0.path == path }) else { continue }
                let title = url.lastPathComponent.isEmpty ? path : url.lastPathComponent
                self.items.append(QuickAccessItem(title: title, path: path, icon: "folder"))
                lastIndex = self.items.count - 1
            }
            if lastIndex != nil { self.persist(selecting: lastIndex) }
        }
        if let window {
            panel.beginSheetModal(for: window, completionHandler: finish)
        } else {
            finish(panel.runModal())
        }
    }

    @objc private func removeSelected() {
        let row = tableView.selectedRow
        guard row >= 0, row < items.count else { return }
        items.remove(at: row)
        persist(selecting: min(row, items.count - 1))
    }

    @objc private func moveItemUp() {
        let row = tableView.selectedRow
        guard row > 0, row < items.count else { return }
        items.swapAt(row, row - 1)
        persist(selecting: row - 1)
    }

    @objc private func moveItemDown() {
        let row = tableView.selectedRow
        guard row >= 0, row < items.count - 1 else { return }
        items.swapAt(row, row + 1)
        persist(selecting: row + 1)
    }

    @objc private func restoreDefaults() {
        items = AppSettings.defaultQuickAccessItems
        persist(selecting: 0)
    }

    // MARK: - NSTableView

    func numberOfRows(in tableView: NSTableView) -> Int { items.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard row < items.count, let tableColumn else { return nil }
        let cell: NSTableCellView
        if let reused = tableView.makeView(withIdentifier: tableColumn.identifier, owner: self) as? NSTableCellView {
            cell = reused
        } else {
            cell = NSTableCellView()
            cell.identifier = tableColumn.identifier
            let field = NSTextField(labelWithString: "")
            field.font = NSFont.systemFont(ofSize: 12)
            field.lineBreakMode = .byTruncatingMiddle
            field.translatesAutoresizingMaskIntoConstraints = false
            cell.addSubview(field)
            cell.textField = field
            NSLayoutConstraint.activate([
                field.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 6),
                field.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -6),
                field.centerYAnchor.constraint(equalTo: cell.centerYAnchor)
            ])
        }
        let item = items[row]
        let isName = tableColumn.identifier.rawValue == "name"
        cell.textField?.stringValue = isName ? L(item.title) : item.path
        cell.textField?.textColor = isName ? .labelColor : .secondaryLabelColor
        return cell
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        updateButtons()
    }
}

/// 偏好设置里的分组卡片背景（圆角、细边框）
class SettingCardView: NSView {
    override func draw(_ dirtyRect: NSRect) {
        let rect = bounds.insetBy(dx: 0.5, dy: 0.5)
        let path = NSBezierPath(roundedRect: rect, xRadius: 10, yRadius: 10)
        NSColor.controlBackgroundColor.setFill()
        path.fill()
        NSColor.separatorColor.withAlphaComponent(0.7).setStroke()
        path.lineWidth = 1
        path.stroke()
    }
}

/// 偏好设置「外观」页滚动内容的容器：坐标原点在左上角，便于自上而下堆叠分组
final class FlippedDocumentView: NSView {
    override var isFlipped: Bool { true }
}

/// 卡片内部同样按左上角为原点排版
final class FlippedSettingCardView: SettingCardView {
    override var isFlipped: Bool { true }
}

/// 菜单打开时（齿轮菜单 / 右键菜单 / 主菜单），系统按键分发被菜单吞掉，Carbon 热键收不到。
/// 拦截 NSMenu 的键等效处理，在菜单自己处理按键前先检查截图快捷键。
/// 这样覆盖所有菜单，且不改动菜单外观或弹出逻辑。
extension NSMenu {
    private static let interceptOnce: Void = {
        let sel = NSSelectorFromString("performKeyEquivalent:")
        guard let original = class_getInstanceMethod(NSMenu.self, sel),
              let replacement = class_getInstanceMethod(NSMenu.self, #selector(NSMenu.xs_performKeyEquivalent(_:)))
        else { return }
        method_exchangeImplementations(original, replacement)
    }()

    static func installScreenshotKeyIntercept() {
        _ = interceptOnce
    }

    @objc fileprivate func xs_performKeyEquivalent(_ event: NSEvent) -> Bool {
        if let app = NSApp.delegate as? AppDelegate, app.handleMenuScreenshotKey(event, menu: self) {
            return true
        }
        // Exchange 后再调用自身即原实现
        return xs_performKeyEquivalent(event)
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate, NSWindowDelegate, NSMenuItemValidation {
    private var controllers: [NSWindow: MainViewController] = [:]
    /// 主窗口（「新窗口打开」弹出的独立单窗口不算）
    private weak var mainWindow: NSWindow?
    private var preferencesWindow: NSWindow?
    private weak var bookmarksMenuRef: NSMenu?
    private var lastHorizontalSwipe = Date.distantPast
    private var globalScreenshotMonitor: Any?
    private var screenshotHotKeyRef: EventHotKeyRef?
    private var screenshotHotKeyHandler: EventHandlerRef?
    /// HID 层全局键盘监听：Carbon 热键在视频播放器全屏（安全输入/独占键盘）时可能收不到，
    /// 用 listen-only 的 CGEventTap 作为第二通道，不吞事件、不影响其他 App。
    private var screenshotEventTap: CFMachPort?
    private var screenshotTapRunLoopSource: CFRunLoopSource?
    /// 录制快捷键时短暂屏蔽截图触发，避免刚设置完就误触发
    private var suppressScreenshotUntil = Date.distantPast
    private var statusItem: NSStatusItem?
    private var iconSliders: [NSSlider] = []
    private var textSliders: [NSSlider] = []
    private var iconValueLabels: [NSTextField] = []
    private var textValueLabels: [NSTextField] = []
    private var fileSpacingSlider: NSSlider?
    private var fileSpacingValueLabel: NSTextField?
    private var modifierRecorder: ModifierRecorder?
    private var screenshotRecorder: ShortcutRecorder?
    private var undoRecorder: ShortcutRecorder?
    private var selectAllRecorder: ShortcutRecorder?
    private var undoLimitSlider: NSSlider?
    private var undoLimitLabel: NSTextField?
    private weak var undoMenuItem: NSMenuItem?
    private weak var selectAllMenuItem: NSMenuItem?
    private var screenshotDirectoryLabel: NSTextField?
    private var accessibilityButton: NSButton?
    /// 「布局」页的单选按钮，切换时手动互斥
    private var layoutRadios: [NSButton] = []
    /// 偏好设置的标签容器，布局变化时用它重建「外观」页
    private weak var preferencesTabs: NSTabView?
    /// 「外观」页的滚动内容根视图：壁纸状态文字按 tag 从这里查找刷新
    private weak var preferencesDocumentView: NSView?
    /// 只有用户从“彻底退出”入口调用时才允许真正结束进程
    private var allowTermination = false
    /// 系统正在关机/重启：此时必须放行退出，否则 macOS 会判定本 App 阻止关机
    private var isSystemShuttingDown = false
    /// Finder 双击压缩包时，openFile / openFiles 可能都回调；用短时间窗去重，避免重复开窗。
    private var lastOpenedArchive: (path: String, at: Date)?

    func application(_ application: NSApplication, shouldRestoreApplicationState coder: NSCoder) -> Bool {
        false
    }

    // MARK: - Finder 双击压缩包：交给内置 7-Zip 浏览窗口

    func application(_ application: NSApplication, open urls: [URL]) {
        urls.forEach { openArchiveFromFinder($0) }
    }

    func application(_ application: NSApplication, openFile filename: String) -> Bool {
        openArchiveFromFinder(URL(fileURLWithPath: filename))
        return true
    }

    private func openArchiveFromFinder(_ url: URL) {
        guard SevenZip.isArchive(url) else { return }
        let now = Date()
        if let last = lastOpenedArchive, last.path == url.path,
           now.timeIntervalSince(last.at) < 3 { return }
        lastOpenedArchive = (url.path, now)

        let browser = ArchiveBrowserController(archive: url)
        browser.open { ok, message in
            guard !ok else { return }
            let alert = NSAlert()
            alert.messageText = L("无法打开压缩包")
            alert.informativeText = message.isEmpty ? L("7-Zip 无法读取该文件。") : message
            alert.alertStyle = .warning
            alert.icon = SevenZipIcon.archive
            alert.runModal()
        }
    }

    /// 用户从系统设置返回时，自动刷新权限状态并补装 HID 层监听（无需重启 App）
    func applicationDidBecomeActive(_ notification: Notification) {
        refreshAccessibilityButton()
        installScreenshotEventTap()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // 全局深色外观，参考 QSpace Pro 的深色主题（菜单/弹窗/列表统一适配）
        NSApp.appearance = NSAppearance(named: .darkAqua)
        // 触发一次右键菜单迁移，确保新版本新增的菜单项对老用户可见
        _ = AppSettings.contextMenuItems
        buildMainMenu()
        _ = createWindow()
        // 登录项自启：完全隐藏到后台（Dock 最小化区不留窗口缩略图），不抢前台焦点。
        // 手动打开则正常置前。
        // 光标主题：先于隐藏/置前执行——需要有效的 CGS/WindowServer 连接才能注册光标。
        // 若先 NSApp.hide(nil) 再应用，后台启动时光标注册可能落到尚不活跃的连接上而静默失败。
        MousecapeThemes.autoApplyIfNeeded()

        let launchedInBackground = CommandLine.arguments.contains("--launch-background")
        if launchedInBackground {
            hideToBackground()
        } else {
            NSApp.activate(ignoringOtherApps: true)
        }
        // 7-Zip 弹窗独立 Dock 图标：监听辅助进程的聚焦请求
        SevenZipDockIcon.install()
        // NAS：启动后每 5 秒静默重连已配置的挂载点（成功失败都不提示）
        NASManager.shared.startKeepAlive()

        // 系统关机/重启/注销时放行真正退出，避免「XSpace 阻止了关机」。
        // willPowerOffNotification 覆盖关机与重启；注销走 currentEvent 判断（见下）。
        NSWorkspace.shared.notificationCenter.addObserver(
            self,
            selector: #selector(systemWillPowerOff),
            name: NSWorkspace.willPowerOffNotification,
            object: nil
        )

        // 自动化/排查用：设置 XSPACE_OPEN_PREFS=1 可直接打开偏好设置，
        // 并用 XSPACE_PREFS_TAB=appearance|wallpaper|layout|general|contextMenu 定位到指定标签页。
        if ProcessInfo.processInfo.environment["XSPACE_OPEN_PREFS"] != nil {
            showPreferences()
        }
        // 自动化/排查用：XSPACE_OPEN_BULK_RENAME=1 启动即打开批量重命名窗口
        if ProcessInfo.processInfo.environment["XSPACE_OPEN_BULK_RENAME"] != nil {
            currentController().openBulkRename()
        }
        // 自动化/排查用：XSPACE_START_SCREENSHOT=1 启动即进入截图选区，便于验证整屏定格
        if ProcessInfo.processInfo.environment["XSPACE_START_SCREENSHOT"] != nil {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
                _ = ScreenshotEditorController.shared.start()
            }
        }
        NSEvent.addLocalMonitorForEvents(matching: [.otherMouseDown]) { [weak self] event in
            guard let self = self else { return event }
            // Windows 惯例：侧键 4（X1）后退，侧键 5（X2）前进
            if event.buttonNumber == 3 {
                self.currentController().goBack()
                return nil
            }
            if event.buttonNumber == 4 {
                self.currentController().goForward()
                return nil
            }
            return event
        }

        // 触控板双指横向滑动：与浏览器/资源管理器一致的历史导航
        NSEvent.addLocalMonitorForEvents(matching: [.scrollWheel]) { [weak self] event in
            guard let self = self else { return event }
            let dx = event.deltaX
            guard abs(dx) > 4, abs(dx) > abs(event.deltaY) * 2,
                  Date().timeIntervalSince(self.lastHorizontalSwipe) > 0.8,
                  !self.isEditingTextInput() else { return event }
            self.lastHorizontalSwipe = Date()
            let controller = self.currentController()
            if dx > 0 { controller.goBack() } else { controller.goForward() }
            return event
        }

        NSEvent.addLocalMonitorForEvents(matching: [.keyDown]) { [weak self] event in
            guard let self = self else { return event }
            let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)

            let controller = self.currentController()
            // 焦点是否落在「文件浏览器」区域（白名单）。所有会改写文件/导航的快捷键都要求它为真。
            // 任何输入框、字段编辑器、弹窗（批量重命名/偏好设置）聚焦时一律为 false，
            // 事件交还系统 → 输入框能正常用 ⌘C/⌘V 复制粘贴文字。
            let inFileBrowser = self.isFileBrowserFocused()

            // 文字编辑态（就地重命名 / 路径栏 / 批量重命名输入框等）：
            // ⌘/⌃ + C/X/V/A 主动派发给字段编辑器的同名 action。
            //
            // 背景：用 Windows 键盘并在系统「修饰键」里把 Command 与 Control 互换后，
            // 文件快捷键仍正常（本监听按 modifierFlags 判断），但 NSTextView 依赖 AppKit
            // 的键位绑定层把按键翻译成 copy:/paste:，这层在某些键盘映射组合下不会把它
            // 识别成系统复制/粘贴 —— 于是出现「右键菜单复制粘贴有效、快捷键无效」。
            // 这里直接调用 NSTextView 的 action（与右键菜单完全相同的路径），
            // 并同时接受 command / control 修饰键，任何键位映射下都能可靠编辑文字。
            if self.isEditingTextInput(), !flags.intersection([.command, .control]).isEmpty {
                let editor: NSTextView? = {
                    let responder = NSApp.keyWindow?.firstResponder
                    if let textView = responder as? NSTextView { return textView }
                    if let textField = responder as? NSTextField {
                        return textField.currentEditor() as? NSTextView
                    }
                    return nil
                }()
                if let editor {
                    switch event.charactersIgnoringModifiers ?? "" {
                    case "c": editor.copy(nil); return nil
                    case "x": editor.cut(nil); return nil
                    case "v": editor.paste(nil); return nil
                    case "a":
                        // ⌘A 全选；⌃A 在 NSTextView 里是「移到行首」，保留系统原行为
                        if flags.contains(.command) { editor.selectAll(nil); return nil }
                    default: break
                    }
                }
            }

            // 自定义撤销快捷键（默认 ⌘Z）。撤销对全 App 生效，但仍不能在文字编辑态抢事件。
            let undoShortcut = AppSettings.undoShortcut
            if event.keyCode == undoShortcut.keyCode,
               flags.intersection([.command, .option, .shift, .control]).rawValue == undoShortcut.modifiers,
               inFileBrowser {
                controller.undo()
                return nil
            }
            // 自定义「当前窗口全选」快捷键：默认 ⌘A，可在设置 → 快捷键中修改。
            // 只在文件浏览器区域生效；文字编辑态已在上面交还给系统（⌘A 全选输入框文字）。
            let selectAll = AppSettings.selectAllShortcut
            let shortcutMask: NSEvent.ModifierFlags = [.command, .option, .shift, .control]
            if inFileBrowser,
               event.keyCode == selectAll.keyCode,
               flags.intersection(shortcutMask).rawValue == selectAll.flags.intersection(shortcutMask).rawValue {
                controller.selectAll()
                return nil
            }

            if flags.contains(.command), inFileBrowser {
                switch event.charactersIgnoringModifiers {
                case "[": controller.goBack(); return nil
                case "]": controller.goForward(); return nil
                case "l": controller.goToPath(); return nil
                case "f": controller.focusSearch(); return nil
                // 文件操作快捷键集中在这里处理（已从菜单 keyEquivalent 移除）。
                // inFileBrowser 为 true 才走到这里：焦点确实在文件列表，⌘C/⌘V/⌘X 只作用于文件。
                // ⌘A 已改为可自定义，走上面的 selectAll 分支。
                case "c": controller.copySelected(); return nil
                case "x": controller.cutSelected(); return nil
                case "v": controller.pasteHere(); return nil
                default: break
                }
                if flags.contains(.shift), event.charactersIgnoringModifiers == "N" {
                    controller.newFolder()
                    return nil
                }
            }
            if event.keyCode == 144, inFileBrowser { // F2 重命名
                controller.renameSelected()
                return nil
            }
            if (event.keyCode == 51 || event.keyCode == 117), inFileBrowser { // Delete / Forward Delete 移到废纸篓
                controller.trashSelectedWithoutConfirm()
                return nil
            }
            return event
        }

        // 菜单打开时 Carbon 热键会被菜单吞掉，通过 method swizzling 拦截 NSMenu 的键等效处理
        NSMenu.installScreenshotKeyIntercept()
        installMenuTrackingObserver()

        // 注册截图热键：Carbon 全局热键（无需权限）+ HID 层事件监听（应对全屏播放器吞键）
        registerScreenshotHotKey()
        installScreenshotEventTap()
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(screenshotShortcutDidChange),
            name: .xspaceShortcutChanged,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(undoSettingsDidChange),
            name: .xspaceUndoSettingsChanged,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(selectAllShortcutDidChange),
            name: .xspaceSelectAllShortcutChanged,
            object: nil
        )

        // 常驻后台：菜单栏状态图标，关掉主窗口后仍可截图 / 重开窗口 / 设置 / 退出
        setupStatusItem()

    }

    // MARK: - 全局截图热键（Carbon RegisterEventHotKey）

    /// 当前按键是否应该完全交给界面自己处理（正在编辑文字、或有弹窗/面板开着）。
    ///
    /// 关键点：弹窗里的 NSTextField 获得焦点后，第一响应者是它的字段编辑器（NSTextView），
    /// 而不是 NSTextField 本身；另外 runModal 期间 keyWindow 可能不是主窗口。
    /// 只看 `firstResponder is NSTextField` 会漏判，导致 Delete 被「删除文件」的快捷键吞掉，
    /// 表现为重命名 / 新建文件夹时文字删不掉（文件反而进了废纸篓）。
    func isEditingTextInput() -> Bool {
        if NSApp.modalWindow != nil { return true }
        if NSApp.keyWindow?.attachedSheet != nil || NSApp.mainWindow?.attachedSheet != nil { return true }
        guard let responder = NSApp.keyWindow?.firstResponder else { return false }
        return responder is NSTextField || responder is NSTextView
    }

    /// 焦点是否确实落在「文件列表」上（列表视图 / 图标视图 / 侧边栏 / 窗格容器）。
    /// 文件操作快捷键（⌘C/⌘V/⌘X/⌘A）用白名单判断：只有焦点在文件浏览器区域时才拦截，
    /// 其余任何情况（重命名框、路径栏、弹窗输入框、字段编辑器等）一律交还给系统，
    /// 从根本上避免「在输入框里框选文字按 ⌘C，却复制了文件 / 粘贴出文件路径」。
    func isFileBrowserFocused() -> Bool {
        guard let window = NSApp.keyWindow else { return false }
        // 弹窗 / 偏好设置 / 批量重命名窗口都不是文件浏览器主窗口
        guard window.contentViewController is MainViewController else { return false }
        // 正在编辑文字（含字段编辑器 NSTextView）时，焦点不属于文件列表
        if isEditingTextInput() { return false }
        guard let responder = window.firstResponder else { return false }
        return responder is PaneTableView || responder is IconCollectionView
            || responder is PaneContainerView || responder is NSOutlineView
            || responder is NSScrollView
    }

    private func registerScreenshotHotKey() {
        if let ref = screenshotHotKeyRef {
            UnregisterEventHotKey(ref)
            screenshotHotKeyRef = nil
        }
        if let handler = screenshotHotKeyHandler {
            RemoveEventHandler(handler)
            screenshotHotKeyHandler = nil
        }

        var eventType = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let handler: EventHandlerUPP = { _, _, _ -> OSStatus in
            DispatchQueue.main.async { appDelegate.fireScreenshotHotKey() }
            return noErr
        }
        InstallEventHandler(GetApplicationEventTarget(), handler, 1, &eventType, nil, &screenshotHotKeyHandler)

        let shortcut = AppSettings.screenshotShortcut
        var carbonMods: UInt32 = 0
        let flags = NSEvent.ModifierFlags(rawValue: shortcut.modifiers)
        if flags.contains(.command) { carbonMods |= UInt32(cmdKey) }
        if flags.contains(.shift) { carbonMods |= UInt32(shiftKey) }
        if flags.contains(.option) { carbonMods |= UInt32(optionKey) }
        if flags.contains(.control) { carbonMods |= UInt32(controlKey) }
        let hotKeyID = EventHotKeyID(signature: OSType(0x58535043), id: UInt32(1)) // 'XSPC'
        RegisterEventHotKey(UInt32(shortcut.keyCode), carbonMods, hotKeyID,
                            GetApplicationEventTarget(), 0, &screenshotHotKeyRef)
    }

    @objc private func screenshotShortcutDidChange() {
        registerScreenshotHotKey()
        // CGEventTap 回调每次读取 AppSettings，无需重建；但权限可能刚被授予，重试安装
        installScreenshotEventTap()
    }

    // MARK: - HID 层截图热键（应对全屏播放器独占键盘）

    /// 在 .cghidEventTap 上以 listenOnly 监听 keyDown。Carbon 热键单独注册到应用事件目标，
    /// 当视频播放器进入全屏并独占键盘/启用安全输入时可能不再投递；HID 层能看到原始按键，
    /// 作为兜底通道。listenOnly 且原样返回事件，绝不吞掉其他 App 的按键。
    private func installScreenshotEventTap() {
        guard screenshotEventTap == nil else { return }
        // 不再预先用 AXIsProcessTrusted 拦住：直接尝试创建 tap。
        // 即使辅助功能未勾选，前台应用创建 listenOnly 的 HID tap 通常仍可用；
        // 创建失败时静默退回 Carbon 通道。菜单追踪期间 Carbon 收不到热键，
        // 这条 HID 通道是唯一能在菜单打开时捕获按键的路径。

        let callback: CGEventTapCallBack = { _, type, event, _ in
            guard type == .keyDown else { return Unmanaged.passUnretained(event) }
            let shortcut = AppSettings.screenshotShortcut
            let code = UInt16(event.getIntegerValueField(.keyboardEventKeycode))
            guard code == shortcut.keyCode else { return Unmanaged.passUnretained(event) }
            let cgFlags = event.flags
            var mods: UInt = 0
            if cgFlags.contains(.maskCommand) { mods |= NSEvent.ModifierFlags.command.rawValue }
            if cgFlags.contains(.maskShift) { mods |= NSEvent.ModifierFlags.shift.rawValue }
            if cgFlags.contains(.maskAlternate) { mods |= NSEvent.ModifierFlags.option.rawValue }
            if cgFlags.contains(.maskControl) { mods |= NSEvent.ModifierFlags.control.rawValue }
            guard mods == shortcut.modifiers else { return Unmanaged.passUnretained(event) }
            DispatchQueue.main.async { appDelegate.fireScreenshotHotKey() }
            return Unmanaged.passUnretained(event)
        }
        guard let tap = CGEvent.tapCreate(tap: .cghidEventTap, place: .headInsertEventTap,
                                          options: .listenOnly,
                                          eventsOfInterest: CGEventMask(1 << CGEventType.keyDown.rawValue),
                                          callback: callback, userInfo: nil)
        else { return }
        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        screenshotEventTap = tap
        screenshotTapRunLoopSource = source
    }

    /// 撤销快捷键或步数变化：菜单、录制控件与数值标签同步刷新
    @objc private func undoSettingsDidChange() {
        undoMenuItem?.keyEquivalent = AppSettings.undoShortcut.menuKey
        undoMenuItem?.keyEquivalentModifierMask = AppSettings.undoShortcut.flags
        undoRecorder?.refresh()
        screenshotRecorder?.refresh()
        undoLimitSlider?.intValue = Int32(AppSettings.undoLimit)
        undoLimitLabel?.stringValue = "\(AppSettings.undoLimit)"
    }

    /// 全选快捷键变化：菜单显示与设置页录制控件同步刷新
    @objc private func selectAllShortcutDidChange() {
        selectAllMenuItem?.title = L("全选    \(AppSettings.selectAllShortcut.displayString)")
        selectAllRecorder?.refresh()
        screenshotRecorder?.refresh()
        undoRecorder?.refresh()
    }

    /// 截图热键的统一入口，带去重：Carbon 与 CGEventTap 两条通道可能同时命中同一次按键，
    /// 0.35 秒内只触发一次，避免弹出两个截图浮层。
    private var lastScreenshotFire = Date.distantPast


    /// 供 NSMenu 键等效拦截调用：判断事件是否为截图快捷键；命中时先关掉该菜单再截图，
    /// 避免菜单出现在全屏定格画面里。
    @objc func handleMenuScreenshotKey(_ event: NSEvent, menu: NSMenu) -> Bool {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        guard matchesScreenshotShortcut(event, flags: flags) else { return false }
        menu.cancelTracking()
        fireScreenshotHotKey()
        return true
    }

    /// 判断按键是否等于用户设置的截图快捷键（只比较四个修饰键，忽略设备相关位）
    private func matchesScreenshotShortcut(_ event: NSEvent, flags: NSEvent.ModifierFlags) -> Bool {
        let shortcut = AppSettings.screenshotShortcut
        guard event.keyCode == shortcut.keyCode else { return false }
        let mask: NSEvent.ModifierFlags = [.command, .shift, .option, .control]
        return flags.intersection(mask) == shortcut.flags.intersection(mask)
    }

    /// 当前正在追踪的菜单（由 didBeginTracking / didEndTracking 通知维护）
    private weak var trackingMenu: NSMenu?
    private var menuTrackingObserverInstalled = false

    private func installMenuTrackingObserver() {
        guard !menuTrackingObserverInstalled else { return }
        menuTrackingObserverInstalled = true
        NotificationCenter.default.addObserver(
            self, selector: #selector(menuDidBegin(_:)),
            name: NSMenu.didBeginTrackingNotification, object: nil
        )
        NotificationCenter.default.addObserver(
            self, selector: #selector(menuDidEnd(_:)),
            name: NSMenu.didEndTrackingNotification, object: nil
        )
    }

    @objc private func menuDidBegin(_ note: Notification) {
        trackingMenu = note.object as? NSMenu
    }

    @objc private func menuDidEnd(_ note: Notification) {
        trackingMenu = nil
    }

    @objc func fireScreenshotHotKey() {
        // 录制快捷键期间屏蔽，避免按下组合键时被录制与截图同时响应
        guard Date() > suppressScreenshotUntil else { return }
        let now = Date()
        guard now.timeIntervalSince(lastScreenshotFire) > 0.35 else { return }
        lastScreenshotFire = now
        // 菜单打开时截图，先关掉菜单，避免菜单浮在定格画面上遮挡选区
        trackingMenu?.cancelTracking()
        trackingMenu = nil
        NSApp.mainMenu?.cancelTracking()
        for window in NSApp.windows { window.menu?.cancelTracking() }
        takeScreenshot()
    }

    /// Carbon 热键回调入口（保留给菜单/兼容调用）。两条通道最终都走 fireScreenshotHotKey。
    @objc func takeScreenshotFromHotKey() {
        fireScreenshotHotKey()
    }

    /// 录制快捷键期间短暂停用截图热键，避免按下组合键时被录制与截图同时响应
    func suppressScreenshotHotKey() {
        suppressScreenshotUntil = Date().addingTimeInterval(0.6)
    }

    // MARK: - 菜单栏常驻图标

    private func setupStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let button = item.button {
            let image = NSImage(systemSymbolName: "folder.badge.gearshape", accessibilityDescription: "XSpace")
                ?? NSImage(systemSymbolName: "folder", accessibilityDescription: "XSpace")
            button.image = image
            button.image?.isTemplate = true
            button.toolTip = "XSpace"
        }
        let menu = NSMenu()
        menu.addItem(withTitle: L("显示 XSpace"), action: #selector(showMainWindow), keyEquivalent: "").target = self
        menu.addItem(withTitle: L("隐藏到后台"), action: #selector(hideToBackground), keyEquivalent: "").target = self
        menu.addItem(.separator())
        menu.addItem(withTitle: L("截图"), action: #selector(takeScreenshot), keyEquivalent: "").target = self
        menu.addItem(withTitle: L("偏好设置…"), action: #selector(showPreferences), keyEquivalent: ",").target = self
        menu.addItem(.separator())
        menu.addItem(withTitle: L("彻底退出 XSpace"), action: #selector(reallyQuit), keyEquivalent: "").target = self
        item.menu = menu
        statusItem = item
    }

    @objc func showMainWindow() {
        // 自启后 App 处于隐藏状态，先 unhide 才能重新显示窗口
        NSApp.unhide(nil)
        if let window = mainWindow ?? controllers.keys.first {
            if window.isMiniaturized { window.deminiaturize(nil) }
            window.makeKeyAndOrderFront(nil)
        } else {
            _ = createWindow()
        }
        NSApp.activate(ignoringOtherApps: true)
    }

    private static func matchesScreenshotShortcut(_ event: NSEvent) -> Bool {
        let shortcut = AppSettings.screenshotShortcut
        let flags = event.modifierFlags.intersection([.command, .option, .shift, .control])
        return event.keyCode == shortcut.keyCode && flags.rawValue == shortcut.modifiers
    }

    @objc private func takeScreenshot() {
        if !ScreenshotEditorController.shared.start() {
            Dialog.alert(title: L("截图失败"), message: L("无法截取屏幕，请检查“屏幕录制”权限。"))
        }
    }

    /// 收到系统关机/重启通知：标记后放行真正退出，绝不阻止系统关机。
    @objc private func systemWillPowerOff() {
        isSystemShuttingDown = true
    }

    /// ⌘Q / Dock 退出 / 点红叉都改为隐藏到后台，保证全局截图热键常驻；
    /// 但系统关机/重启/注销必须放行，否则会出现「XSpace 阻止了关机」并卡住关机流程。
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        // 收到 willPowerOffNotification（关机/重启）或用户点了“彻底退出”：立即退出
        if allowTermination || isSystemShuttingDown { return .terminateNow }
        // 注销（logout）不会发 willPowerOffNotification，但此时没有键盘/鼠标事件触发退出，
        // 而用户主动 ⌘Q 会带 keyDown 事件。借此区分：无用户事件的退出请求视为系统发起，放行。
        if !allowTermination, sender.currentEvent == nil { return .terminateNow }
        hideToBackground()
        return .terminateCancel
    }

    /// 隐藏主窗口与偏好设置窗口，但不关闭截图浮层/图钉，进程继续运行
    @objc func hideToBackground() {
        for window in NSApp.windows {
            if window === preferencesWindow || window.contentViewController is MainViewController {
                window.orderOut(nil)
            }
        }
        NSApp.hide(nil)
    }

    @objc private func reallyQuit() {
        allowTermination = true
        NSApp.terminate(nil)
    }

    /// 常驻后台：关闭最后一个窗口不退出应用
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    /// 点击 Dock 图标时若没有可见窗口则重新显示主窗口
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag { showMainWindow() }
        return true
    }

    /// 主窗口红叉关闭时改为隐藏，保留状态并继续常驻后台；
    /// 「新窗口打开」的独立窗口则真正关闭并释放，不影响主程序。
    func windowShouldClose(_ sender: NSWindow) -> Bool {
        if sender.identifier?.rawValue == "XSpaceStandalone" {
            return true
        }
        sender.orderOut(nil)
        return false
    }

    func windowWillClose(_ notification: Notification) {
        guard let window = notification.object as? NSWindow,
              window.identifier?.rawValue == "XSpaceStandalone" else { return }
        NotificationCenter.default.removeObserver(self, name: NSWindow.didBecomeKeyNotification, object: window)
        controllers.removeValue(forKey: window)
    }

    // MARK: - 窗口

    /// 创建窗口。
    /// - Parameters:
    ///   - layout: 固定布局；nil 表示跟随全局设置，`.single` 用于「新窗口打开」的独立单窗口
    ///   - url: 首个窗格打开的目录
    @discardableResult
    private func createWindow(layout: PaneLayout? = nil, at url: URL? = nil) -> MainViewController {
        let isStandalone = (layout == .single)
        let controller = MainViewController(layout: layout, initialURL: url, standalone: isStandalone)
        let size = isStandalone ? NSSize(width: 1040, height: 700) : NSSize(width: 1280, height: 760)
        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = "XSpace"
        window.appearance = NSAppearance(named: .darkAqua)
        window.titlebarAppearsTransparent = false
        window.isRestorable = false
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.contentViewController = controller
        window.minSize = isStandalone ? NSSize(width: 620, height: 420) : NSSize(width: 900, height: 520)
        window.center()

        if isStandalone {
            window.identifier = NSUserInterfaceItemIdentifier("XSpaceStandalone")
            // 相对主窗口错开一点，避免完全重叠
            if let mainWindow {
                let base = mainWindow.frame
                window.setFrameOrigin(NSPoint(x: base.origin.x + 48, y: base.origin.y - 48))
            }
        } else {
            mainWindow = window
        }

        // 右键「新窗口打开」统一交给 AppDelegate 弹出独立单窗口
        controller.onOpenInNewWindow = { [weak self] target in
            self?.createWindow(layout: .single, at: target)
        }

        window.makeKeyAndOrderFront(nil)
        controllers[window] = controller
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(windowDidBecomeKey(_:)),
            name: NSWindow.didBecomeKeyNotification,
            object: window
        )
        return controller
    }

    @objc func windowDidBecomeKey(_ notification: Notification) {
        guard let window = notification.object as? NSWindow else { return }
        controllers[window]?.activePane.activate()
    }

    private func currentController() -> MainViewController {
        if let window = NSApp.keyWindow, let controller = controllers[window] { return controller }
        return controllers.values.first!
    }

    // MARK: - 菜单构建

    private func buildMainMenu() {
        let mainMenu = NSMenu()

        let appMenuItem = NSMenuItem()
        appMenuItem.submenu = appMenu()
        mainMenu.addItem(appMenuItem)
        for menu in [fileMenu(), editMenu(), viewMenu(), goMenu(), bookmarksMenu(), windowMenu(), helpMenu()] {
            let item = NSMenuItem()
            item.submenu = menu
            mainMenu.addItem(item)
        }
        NSApp.mainMenu = mainMenu
    }

    private func appMenu() -> NSMenu {
        let menu = NSMenu()
        menu.addItem(withTitle: L("关于 XSpace"), action: #selector(showAbout), keyEquivalent: "").target = self
        menu.addItem(.separator())
        menu.addItem(withTitle: L("偏好设置…"), action: #selector(showPreferences), keyEquivalent: ",").target = self
        menu.addItem(.separator())
        menu.addItem(withTitle: L("隐藏 XSpace"), action: #selector(NSApplication.hide(_:)), keyEquivalent: "h").target = NSApp
        menu.addItem(withTitle: L("隐藏其他"), action: #selector(NSApplication.hideOtherApplications(_:)), keyEquivalent: "h").target = NSApp
        menu.addItem(.separator())
        menu.addItem(withTitle: L("关闭到后台（截图仍可用）"), action: #selector(hideToBackground), keyEquivalent: "").target = self
        menu.addItem(withTitle: L("彻底退出 XSpace"), action: #selector(reallyQuit), keyEquivalent: "").target = self
        return menu
    }

    private func fileMenu() -> NSMenu {
        let menu = NSMenu(title: L("文件"))
        add(L("新建窗口"), #selector(newWindow), "n", to: menu)
        add(L("新建文件夹"), #selector(newFolder), "N", to: menu)
        menu.addItem(.separator())
        add(L("打开"), #selector(openSelected), "o", to: menu)
        add(L("在新窗格中打开"), #selector(openInOtherPane), "o", to: menu, modifiers: [.command, .option])
        menu.addItem(.separator())
        // 这四项不再注册为菜单 keyEquivalent：菜单快捷键是全局匹配的，
        // 弹窗/输入框获得焦点时按 ⌘V/⌘C 会抢先触发文件粘贴/复制，导致
        // 「重命名窗口粘贴成文件」「框选文字复制到文件路径」。
        // 改由 applicationDidFinishLaunching 里的全局 keyDown 监听按焦点分发。
        add(L("剪切    ⌘X"), #selector(cutSelected), "", to: menu)
        add(L("复制    ⌘C"), #selector(copySelected), "", to: menu)
        add(L("粘贴到此处    ⌘V"), #selector(pasteHere), "", to: menu)
        selectAllMenuItem = add(L("全选    \(AppSettings.selectAllShortcut.displayString)"),
                                #selector(selectAll), "", to: menu)
        menu.addItem(.separator())
        add(L("重命名"), #selector(renameSelected), "", to: menu)
        add(L("移到废纸篓"), #selector(trashSelected), "", to: menu)
        add(L("在终端打开"), #selector(openInTerminal), "", to: menu)
        menu.addItem(.separator())
        add(L("关闭窗口"), #selector(NSWindow.close), "w", to: menu, target: nil)
        return menu
    }

    private func editMenu() -> NSMenu {
        let menu = NSMenu(title: L("编辑"))
        undoMenuItem = add(L("撤销"), #selector(undo), AppSettings.undoShortcut.menuKey,
                           to: menu, modifiers: AppSettings.undoShortcut.flags)
        menu.addItem(.separator())
        add(L("返回"), #selector(goBack), "[", to: menu)
        add(L("前进"), #selector(goForward), "]", to: menu)
        add(L("上层文件夹"), #selector(goUp), "↑", to: menu)
        menu.addItem(.separator())
        add(L("查找"), #selector(focusSearch), "f", to: menu)
        add(L("反向选择"), #selector(invertSelection), "", to: menu)
        add(L("拷贝路径"), #selector(copyPath), "", to: menu)
        menu.addItem(.separator())
        add(L("批量重命名…"), #selector(bulkRename), "r", to: menu, modifiers: [.command, .option])
        return menu
    }

    private func viewMenu() -> NSMenu {
        let menu = NSMenu(title: L("显示"))
        add(L("刷新"), #selector(refresh), "r", to: menu)
        add(L("显示隐藏文件"), #selector(toggleHiddenFiles), ".", to: menu)
        menu.addItem(.separator())
        add(L("图标"), #selector(showIconView), "1", to: menu, modifiers: [.command])
        add(L("列表"), #selector(showListView), "2", to: menu, modifiers: [.command])
        menu.addItem(.separator())
        add(L("按名称排序"), #selector(sortByName), "", to: menu)
        add(L("按修改日期排序"), #selector(sortByModified), "", to: menu)
        add(L("按大小排序"), #selector(sortBySize), "", to: menu)
        add(L("按类型排序"), #selector(sortByKind), "", to: menu)
        add(L("递增排序"), #selector(sortAscendingOrder), "", to: menu)
        add(L("递减排序"), #selector(sortDescendingOrder), "", to: menu)
        menu.addItem(.separator())
        add(L("显示/隐藏侧边栏"), #selector(toggleSidebar), "s", to: menu, modifiers: [.command, .option])
        add(L("显示简介"), #selector(showInfo), "i", to: menu, modifiers: [.command])
        menu.addItem(.separator())
        add(L("重置为默认布局"), #selector(resetPanes), "", to: menu)
        return menu
    }

    private func goMenu() -> NSMenu {
        let menu = NSMenu(title: L("前往"))
        add(L("个人"), #selector(goHome), "", to: menu)
        add(L("桌面"), #selector(goDesktop), "", to: menu)
        add(L("文稿"), #selector(goDocuments), "", to: menu)
        add(L("下载"), #selector(goDownloads), "", to: menu)
        add(L("应用程序"), #selector(goApplications), "", to: menu)
        add(L("根目录"), #selector(goRoot), "", to: menu)
        menu.addItem(.separator())
        add(L("上层文件夹"), #selector(goUp), "↑", to: menu)
        add(L("前往路径…"), #selector(goToPath), "l", to: menu)
        return menu
    }

    private func bookmarksMenu() -> NSMenu {
        let menu = NSMenu(title: L("书签"))
        menu.delegate = self
        bookmarksMenuRef = menu
        add(L("添加当前文件夹为书签"), #selector(addBookmark), "", to: menu)
        menu.addItem(.separator())
        return menu
    }

    private func windowMenu() -> NSMenu {
        let menu = NSMenu(title: L("窗口"))
        add(L("最小化"), #selector(NSWindow.miniaturize(_:)), "m", to: menu, target: nil)
        add(L("缩放"), #selector(NSWindow.zoom(_:)), "", to: menu, target: nil)
        menu.addItem(.separator())
        add(L("前置全部窗口"), #selector(NSApplication.arrangeInFront(_:)), "", to: menu, target: NSApp)
        menu.addItem(.separator())
        for i in 0..<PaneLayout.maxPanes {
            let item = NSMenuItem(title: L("聚焦窗格 \(i + 1)"), action: #selector(focusPane(_:)), keyEquivalent: "\(i + 1)")
            item.target = self
            item.tag = i
            item.keyEquivalentModifierMask = [.command]
            menu.addItem(item)
        }
        return menu
    }

    private func helpMenu() -> NSMenu {
        let menu = NSMenu(title: L("帮助"))
        add(L("使用说明"), #selector(showHelp), "", to: menu)
        add(L("关于 XSpace"), #selector(showAbout), "", to: menu)
        return menu
    }

    @discardableResult
    private func add(_ title: String, _ action: Selector, _ key: String, to menu: NSMenu, modifiers: NSEvent.ModifierFlags = [.command], target: AnyObject? = nil) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.keyEquivalentModifierMask = modifiers
        item.target = target ?? self
        menu.addItem(item)
        return item
    }

    // MARK: - NSMenuDelegate（动态书签）

    func menuNeedsUpdate(_ menu: NSMenu) {
        if menu === bookmarksMenuRef {
            menu.items.filter { $0.tag == 700 }.forEach { menu.removeItem($0) }
            for (index, url) in AppSettings.bookmarks.enumerated() {
                let item = NSMenuItem(title: url.lastPathComponent, action: #selector(openBookmark(_:)), keyEquivalent: "")
                item.target = self
                item.representedObject = url
                item.tag = 700 + index
                menu.addItem(item)
            }
        }
    }

    // MARK: - 菜单项校验

    /// 这些是文件管理器主窗口专属操作。当批量重命名、偏好设置等窗口为 keyWindow 时
    /// 必须禁用它们，否则系统菜单的键位匹配（如 ⌘V「粘贴到此处」）会抢在输入框前面
    /// 触发文件粘贴，而不是让文字输入框正常粘贴文本。
    @objc func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        guard let sel = menuItem.action else { return true }
        let paneOnly: Set<Selector> = [
            #selector(undo), #selector(newFolder), #selector(openSelected),
            #selector(openInOtherPane), #selector(cutSelected), #selector(copySelected),
            #selector(pasteHere), #selector(selectAll), #selector(invertSelection),
            #selector(renameSelected), #selector(trashSelected), #selector(openInTerminal),
            #selector(copyPath), #selector(goBack), #selector(goForward), #selector(goUp),
            #selector(refresh), #selector(toggleHiddenFiles), #selector(focusSearch),
            #selector(toggleSidebar), #selector(sortByName), #selector(sortByModified),
            #selector(sortBySize), #selector(sortByKind),
            #selector(sortAscendingOrder), #selector(sortDescendingOrder), #selector(goToPath),
        ]
        if paneOnly.contains(sel) {
            // 文字输入态（内联重命名/路径编辑/弹窗，含主窗口内的输入框）时禁用，
            // 让 ⌘V/⌘C/⌘X/⌘A 等交给输入框处理，而不是触发文件操作。
            if isEditingTextInput() { return false }
            // 只有文件管理器主窗口处于活跃状态时才允许这些操作；
            // 批量重命名/偏好设置等窗口（contentViewController 不是 MainViewController）禁用。
            guard let key = NSApp.keyWindow, key.contentViewController is MainViewController else {
                return false
            }
            // 撤销项还要结合撤销栈是否为空
            if sel == #selector(undo) { return FileUndoStack.shared.canUndo }
        }
        return true
    }

    // MARK: - 菜单动作

    @objc func newWindow() { createWindow() }
    @objc func undo() { currentController().undo() }
    @objc func newFolder() { currentController().newFolder() }
    @objc func openSelected() { currentController().openSelected() }
    @objc func openInOtherPane() { currentController().activePane.openInOtherPane() }
    @objc func cutSelected() { currentController().cutSelected() }
    @objc func copySelected() { currentController().copySelected() }
    @objc func pasteHere() { currentController().pasteHere() }
    @objc func selectAll() { currentController().selectAll() }
    @objc func invertSelection() { currentController().invertSelection() }
    @objc func renameSelected() { currentController().renameSelected() }
    @objc func bulkRename() { currentController().openBulkRename() }
    @objc func trashSelected() { currentController().trashSelected() }
    @objc func openInTerminal() { currentController().activePane.openInTerminal() }
    @objc func copyPath() { currentController().activePane.copyPath() }
    @objc func showInfo() { currentController().activePane.showInfo() }
    @objc func goBack() { currentController().goBack() }
    @objc func goForward() { currentController().goForward() }
    @objc func goUp() { currentController().goUp() }
    @objc func refresh() { currentController().refresh() }
    @objc func toggleHiddenFiles() { currentController().toggleHiddenFiles() }
    @objc func focusSearch() { currentController().focusSearch() }
    @objc func toggleSidebar() { currentController().toggleSidebar() }
    @objc func sortByName() { currentController().sortByName() }
    @objc func sortByModified() { currentController().sortByModified() }
    @objc func sortBySize() { currentController().sortBySize() }
    @objc func sortByKind() { currentController().sortByKind() }
    @objc func sortAscendingOrder() { currentController().sortAscendingOrder() }
    @objc func sortDescendingOrder() { currentController().sortDescendingOrder() }
    @objc func goToPath() { currentController().goToPath() }
    @objc func goHome() { currentController().goHome() }
    @objc func goDesktop() { currentController().goDesktop() }
    @objc func goDocuments() { currentController().goDocuments() }
    @objc func goDownloads() { currentController().goDownloads() }
    @objc func goApplications() { currentController().goApplications() }
    @objc func goRoot() { currentController().goRoot() }
    @objc func addBookmark() { currentController().addBookmark() }
    @objc func resetPanes() { currentController().resetPanes() }
    @objc func focusPane(_ item: NSMenuItem) { currentController().focusPane(at: item.tag) }

    @objc func showIconView() { setActiveMode(.icon) }
    @objc func showListView() { setActiveMode(.list) }
    private func setActiveMode(_ mode: PaneViewMode) {
        let pane = currentController().activePane!
        if pane.paneViewMode != mode { pane.toggleViewMode() }
    }

    @objc func openBookmark(_ item: NSMenuItem) {
        guard let url = item.representedObject as? URL else { return }
        currentController().activePane.navigate(to: url)
    }

    /// 版本号（Info.plist 的 CFBundleShortVersionString）
    static var appVersion: String {
        let short = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0.0"
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "1"
        return "\(short)（Build \(build)）"
    }

    @objc func showAbout() {
        Dialog.alert(
            title: "XSpace",
            message: """
            一个 Mac 上轻量级别的多窗口文件管理器。
            集成了截图、7-ZIP 与光标主题功能。
            版本 \(Self.appVersion)

            使用的第三方项目代码 / 参考：
            · Mousecape — Alex Zielenski（BSD 风格许可，含个人非商业限制）
            · 7-Zip / LZMA SDK — Igor Pavlov（LGPL-2.1+）
            · Mousecape-swiftUI — sdmj76（仅界面形态参考，未复制源码）
            """
        )
    }

    @objc func showHelp() {
        Dialog.alert(
            title: L("使用说明"),
            message: L("布局：一个窗口内可显示 1~4 个窗格（偏好设置 → 布局 里切换），每个窗格独立目录与历史；「外观」里的分窗格设置会自动跟随窗格数量。\n\n导航：⌘[ 后退，⌘] 前进，⌘↑ 上层，⌘L 前往路径；鼠标侧键 X1/X2 对应后退/前进；触控板左右滑动同样有效。\n\n操作：双击打开，F2 重命名，Delete 直接移到废纸篓，⌘C/⌘X/⌘V 复制/剪切/粘贴；在窗格之间拖拽文件默认移动，按住 Option 拖拽则为复制。\n\n右键：打开、新窗口打开、新建文件夹、重命名、剪切、复制、粘贴、废纸篓、拷贝路径、显示简介。")
        )
    }

    @objc func showPreferences() {
        // 复用已经创建的偏好设置窗口（关闭后窗口对象仍然保留）
        if let preferencesWindow {
            // 期间布局可能变过，重新生成「外观」页保证窗格行数正确
            rebuildPaneDependentTabs()
            preferencesWindow.makeKeyAndOrderFront(nil)
            return
        }
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 560, height: 610),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        // 代码创建的窗口默认 isReleasedWhenClosed = true，关闭时会被释放，
        // 之后再访问 preferencesWindow 就会访问已释放对象导致崩溃，这里必须关掉。
        window.isReleasedWhenClosed = false
        window.title = L("偏好设置")
        window.center()

        let tabs = NSTabView(frame: NSRect(x: 0, y: 0, width: 560, height: 610))
        tabs.addTabViewItem(generalTabItem())
        tabs.addTabViewItem(shortcutsTabItem())
        tabs.addTabViewItem(layoutTabItem())
        tabs.addTabViewItem(appearanceTabItem())
        tabs.addTabViewItem(contextMenuTabItem())
        tabs.addTabViewItem(sevenZipTabItem())
        tabs.addTabViewItem(iconsTabItem())
        tabs.addTabViewItem(mousecapeTabItem())
        window.contentView = tabs

        preferencesTabs = tabs
        preferencesWindow = window
        if let tabID = ProcessInfo.processInfo.environment["XSPACE_PREFS_TAB"],
           let target = tabs.tabViewItems.first(where: { ($0.identifier as? String) == tabID }) {
            tabs.selectTabViewItem(target)
        }
        updatePreferenceLabels()
        window.makeKeyAndOrderFront(nil)
    }

    private func contextMenuTabItem() -> NSTabViewItem {
        let view = ContextMenuSettingsView(frame: NSRect(x: 0, y: 0, width: 560, height: 520))
        let item = NSTabViewItem(identifier: "contextMenu")
        item.label = L("右键菜单")
        item.view = view
        return item
    }

    private func iconsTabItem() -> NSTabViewItem {
        let view = IconSettingsView(frame: NSRect(x: 0, y: 0, width: 560, height: 520))
        let item = NSTabViewItem(identifier: "fileIcons")
        item.label = L("图标")
        item.view = view
        return item
    }

    private func mousecapeTabItem() -> NSTabViewItem {
        let view = MousecapeSettingsView(frame: NSRect(x: 0, y: 0, width: 560, height: 520))
        let item = NSTabViewItem(identifier: "mousecape")
        item.label = L("光标")
        item.view = view
        return item
    }

    // MARK: - 7-ZIP 设置页

    private func sevenZipTabItem() -> NSTabViewItem {
        let view = NSView(frame: NSRect(x: 0, y: 0, width: 560, height: 520))
        let titleFont = NSFont.systemFont(ofSize: 12, weight: .semibold)

        // 集成状态卡片
        view.addSubview(SettingCardView(frame: NSRect(x: 8, y: 386, width: 528, height: 114)))
        let statusTitle = makeLabel("7-ZIP", frame: NSRect(x: 34, y: 472, width: 76, height: 20), alignment: .right)
        statusTitle.font = titleFont
        view.addSubview(statusTitle)
        let versionText = makeLabel(L("已集成 7-Zip 25.01（arm64）"), frame: NSRect(x: 118, y: 472, width: 400, height: 20))
        versionText.font = NSFont.systemFont(ofSize: 12, weight: .medium)
        view.addSubview(versionText)
        let desc1 = makeLabel(L("支持创建 7z / ZIP / TAR；可解压 RAR / RAR5 / ISO / CAB 等常见格式。"),
                              frame: NSRect(x: 118, y: 448, width: 410, height: 20))
        desc1.font = NSFont.systemFont(ofSize: 11)
        desc1.textColor = .secondaryLabelColor
        view.addSubview(desc1)
        let desc2 = makeLabel(L("双击压缩包会用内置浏览窗口打开；右键菜单提供压缩与解压功能。"),
                              frame: NSRect(x: 118, y: 426, width: 410, height: 20))
        desc2.font = NSFont.systemFont(ofSize: 11)
        desc2.textColor = .secondaryLabelColor
        view.addSubview(desc2)
        let note = makeLabel(L("注：RAR 为专有格式，开源版仅支持解压，不支持创建。"),
                             frame: NSRect(x: 118, y: 402, width: 410, height: 20))
        note.font = NSFont.systemFont(ofSize: 10)
        note.textColor = .tertiaryLabelColor
        view.addSubview(note)

        // 默认压缩参数卡片
        view.addSubview(SettingCardView(frame: NSRect(x: 8, y: 246, width: 528, height: 124)))
        let defaultTitle = makeLabel(L("默认参数"), frame: NSRect(x: 34, y: 342, width: 76, height: 20), alignment: .right)
        defaultTitle.font = titleFont
        view.addSubview(defaultTitle)

        view.addSubview(makeLabel(L("压缩格式"), frame: NSRect(x: 118, y: 342, width: 70, height: 20)))
        let format = NSPopUpButton(frame: NSRect(x: 190, y: 339, width: 150, height: 24), pullsDown: false)
        format.addItems(withTitles: [L("7z（推荐）"), "ZIP", "TAR"])
        format.selectItem(at: ["7z", "zip", "tar"].firstIndex(of: AppSettings.sevenZipFormat) ?? 0)
        format.action = #selector(changeSevenZipFormat(_:))
        format.target = self
        view.addSubview(format)

        view.addSubview(makeLabel(L("压缩级别"), frame: NSRect(x: 118, y: 306, width: 70, height: 20)))
        let level = NSPopUpButton(frame: NSRect(x: 190, y: 303, width: 150, height: 24), pullsDown: false)
        level.addItems(withTitles: [L("0 - 存储"), L("1 - 最快"), L("3 - 快速"), L("5 - 标准"), L("7 - 最大"), L("9 - 极限")])
        level.selectItem(at: [0, 1, 3, 5, 7, 9].firstIndex(of: AppSettings.sevenZipLevel) ?? 3)
        level.action = #selector(changeSevenZipLevel(_:))
        level.target = self
        view.addSubview(level)
        let hint = makeLabel(L("用于「默认参数压缩」与压缩窗口的初始选择；RAR 需使用其他工具创建。"),
                             frame: NSRect(x: 34, y: 264, width: 490, height: 20))
        hint.font = NSFont.systemFont(ofSize: 10)
        hint.textColor = .tertiaryLabelColor
        view.addSubview(hint)

        // 文件关联卡片
        view.addSubview(SettingCardView(frame: NSRect(x: 8, y: 138, width: 528, height: 92)))
        let assocTitle = makeLabel(L("文件关联"), frame: NSRect(x: 34, y: 202, width: 76, height: 20), alignment: .right)
        assocTitle.font = titleFont
        view.addSubview(assocTitle)
        let assocDesc = makeLabel(L("将 XSpace 设为常见压缩格式的默认打开方式，双击即可浏览。"),
                                  frame: NSRect(x: 118, y: 202, width: 400, height: 20))
        assocDesc.font = NSFont.systemFont(ofSize: 11)
        assocDesc.textColor = .secondaryLabelColor
        view.addSubview(assocDesc)
        let setDefault = NSButton(title: L("设为默认压缩软件"), target: self, action: #selector(setAsDefaultArchiveApp))
        setDefault.frame = NSRect(x: 118, y: 166, width: 160, height: 28)
        setDefault.bezelStyle = .rounded
        view.addSubview(setDefault)

        let item = NSTabViewItem(identifier: "sevenZip")
        item.label = "7-ZIP"
        item.view = view
        return item
    }

    @objc private func changeSevenZipFormat(_ sender: NSPopUpButton) {
        let formats = ["7z", "zip", "tar"]
        AppSettings.sevenZipFormat = formats[min(max(sender.indexOfSelectedItem, 0), formats.count - 1)]
    }

    @objc private func changeSevenZipLevel(_ sender: NSPopUpButton) {
        let levels = [0, 1, 3, 5, 7, 9]
        AppSettings.sevenZipLevel = levels[min(max(sender.indexOfSelectedItem, 0), levels.count - 1)]
    }

    @objc private func setAsDefaultArchiveApp() {
        let appURL = Bundle.main.bundleURL
        let identifiers = [
            "org.7-zip.7-zip-archive", "public.zip-archive", "com.rarlab.rar-archive",
            "public.tar-archive", "org.gnu.gnu-zip-archive", "org.gnu.gnu-zip-tar-archive",
            "public.bzip2-archive", "public.tar-bzip2-archive", "org.tukaani.xz-archive",
            "org.tukaani.tar-xz-archive", "com.microsoft.cab", "public.z-archive",
            "public.cpio-archive"
        ]
        var success = 0
        for id in identifiers {
            guard let type = UTType(id) else { continue }
            NSWorkspace.shared.setDefaultApplication(at: appURL, toOpen: type)
            success += 1
        }
        let alert = NSAlert()
        alert.messageText = success > 0 ? L("已设置默认应用") : L("设置失败")
        alert.informativeText = success > 0
            ? L("已将 XSpace 设为 \(success) 种压缩格式的默认打开方式。")
            : L("系统拒绝了设置请求，你也可以在访达中右键压缩包 →「打开方式」手动选择 XSpace。")
        alert.alertStyle = success > 0 ? .informational : .warning
        alert.runModal()
    }

    // MARK: - 快捷键设置（所有可录制快捷键集中在此页）

    private func shortcutsTabItem() -> NSTabViewItem {
        let item = NSTabViewItem(identifier: "shortcuts")
        item.label = L("快捷键")
        item.view = makeShortcutsView()
        return item
    }

    private func makeShortcutsView() -> NSView {
        let view = NSView(frame: NSRect(x: 0, y: 0, width: 560, height: 520))
        let cardX: CGFloat = 8
        let cardW: CGFloat = 528
        let labelX: CGFloat = 34
        let labelW: CGFloat = 76
        let controlX: CGFloat = 116
        let titleFont = NSFont.systemFont(ofSize: 12, weight: .semibold)

        // 可录制快捷键（截图 / 撤销 / 当前窗口全选）
        view.addSubview(SettingCardView(frame: NSRect(x: cardX, y: 320, width: cardW, height: 164)))
        let title = makeLabel(L("快捷键"), frame: NSRect(x: labelX, y: 458, width: labelW, height: 20), alignment: .right)
        title.font = titleFont
        view.addSubview(title)
        let hint = makeLabel(L("点击方框后按下组合键即可更换；按 Esc 取消录制"), frame: NSRect(x: controlX, y: 458, width: 400, height: 20))
        hint.font = NSFont.systemFont(ofSize: 11)
        hint.textColor = .secondaryLabelColor
        view.addSubview(hint)

        view.addSubview(makeLabel(L("截图"), frame: NSRect(x: labelX, y: 426, width: labelW, height: 20), alignment: .right))
        let screenshotRecorder = ShortcutRecorder(frame: NSRect(x: controlX, y: 422, width: 180, height: 26))
        screenshotRecorder.kind = .screenshot
        view.addSubview(screenshotRecorder)
        self.screenshotRecorder = screenshotRecorder
        let screenshotNote = makeLabel(L("全局生效，全屏播放器内也可触发"), frame: NSRect(x: 310, y: 426, width: 220, height: 20))
        screenshotNote.font = NSFont.systemFont(ofSize: 11)
        screenshotNote.textColor = .tertiaryLabelColor
        view.addSubview(screenshotNote)

        view.addSubview(makeLabel(L("撤销"), frame: NSRect(x: labelX, y: 392, width: labelW, height: 20), alignment: .right))
        let undoRecorder = ShortcutRecorder(frame: NSRect(x: controlX, y: 388, width: 180, height: 26))
        undoRecorder.kind = .undo
        view.addSubview(undoRecorder)
        self.undoRecorder = undoRecorder
        let undoNote = makeLabel(L("撤销最近一次文件操作，默认 ⌘Z"), frame: NSRect(x: 310, y: 392, width: 220, height: 20))
        undoNote.font = NSFont.systemFont(ofSize: 11)
        undoNote.textColor = .tertiaryLabelColor
        view.addSubview(undoNote)

        view.addSubview(makeLabel(L("当前窗口全选"), frame: NSRect(x: labelX - 8, y: 358, width: labelW + 8, height: 20), alignment: .right))
        let selectAllRecorder = ShortcutRecorder(frame: NSRect(x: controlX, y: 354, width: 180, height: 26))
        selectAllRecorder.kind = .selectAll
        view.addSubview(selectAllRecorder)
        self.selectAllRecorder = selectAllRecorder
        let selectAllNote = makeLabel(L("选中当前窗格全部文件，默认 ⌘A"), frame: NSRect(x: 310, y: 358, width: 220, height: 20))
        selectAllNote.font = NSFont.systemFont(ofSize: 11)
        selectAllNote.textColor = .tertiaryLabelColor
        view.addSubview(selectAllNote)

        let accessButton = NSButton(title: "", target: self, action: #selector(requestAccessibility))
        accessButton.frame = NSRect(x: controlX, y: 324, width: 310, height: 24)
        accessButton.bezelStyle = .rounded
        accessButton.font = NSFont.systemFont(ofSize: 11)
        view.addSubview(accessButton)
        self.accessibilityButton = accessButton
        refreshAccessibilityButton()

        // 撤销步数
        view.addSubview(SettingCardView(frame: NSRect(x: cardX, y: 204, width: cardW, height: 108)))
        let undoTitle = makeLabel(L("撤销历史"), frame: NSRect(x: labelX, y: 282, width: labelW, height: 20), alignment: .right)
        undoTitle.font = titleFont
        view.addSubview(undoTitle)
        view.addSubview(makeLabel(L("最多步数"), frame: NSRect(x: labelX, y: 248, width: labelW, height: 20), alignment: .right))
        let slider = makeSlider(min: 1, max: 20, value: Double(AppSettings.undoLimit),
                                frame: NSRect(x: controlX, y: 246, width: 260, height: 20),
                                action: #selector(undoLimitChanged(_:)), tag: 0)
        slider.isContinuous = true
        view.addSubview(slider)
        undoLimitSlider = slider
        let value = makeValueLabel(frame: NSRect(x: 392, y: 248, width: 44, height: 20))
        value.stringValue = "\(AppSettings.undoLimit)"
        view.addSubview(value)
        undoLimitLabel = value
        let limitHint = makeLabel(L("默认 5 步，最多 20 步；修改后立即生效"), frame: NSRect(x: controlX, y: 222, width: 400, height: 20))
        limitHint.font = NSFont.systemFont(ofSize: 11)
        limitHint.textColor = .secondaryLabelColor
        view.addSubview(limitHint)

        // 图标缩放修饰键
        view.addSubview(SettingCardView(frame: NSRect(x: cardX, y: 52, width: cardW, height: 138)))
        let zoomTitle = makeLabel(L("图标缩放"), frame: NSRect(x: labelX, y: 160, width: labelW, height: 20), alignment: .right)
        zoomTitle.font = titleFont
        view.addSubview(zoomTitle)
        view.addSubview(makeLabel(L("滚轮修饰键"), frame: NSRect(x: labelX, y: 128, width: labelW, height: 20), alignment: .right))
        let modifier = ModifierRecorder(frame: NSRect(x: controlX, y: 124, width: 180, height: 26))
        view.addSubview(modifier)
        modifierRecorder = modifier
        let modifierHint = makeLabel(L("点击方框后按下 ⌃ / ⌥ / ⇧ / ⌘ 即可更换；在窗格内按住它滚动滚轮可缩放图标"),
                                     frame: NSRect(x: controlX, y: 100, width: 400, height: 20))
        modifierHint.font = NSFont.systemFont(ofSize: 11)
        modifierHint.textColor = .secondaryLabelColor
        view.addSubview(modifierHint)

        let reset = NSButton(title: L("恢复默认快捷键"), target: self, action: #selector(resetShortcutDefaults))
        reset.frame = NSRect(x: controlX, y: 64, width: 130, height: 26)
        reset.bezelStyle = .rounded
        view.addSubview(reset)
        return view
    }

    private func refreshAccessibilityButton() {
        let granted = AXIsProcessTrusted()
        accessibilityButton?.title = granted
            ? L("✓ 全屏触发已启用（辅助功能权限）")
            : L("开启全屏播放器内触发（辅助功能权限）")
        accessibilityButton?.isEnabled = !granted
    }

    @objc private func requestAccessibility() {
        // 触发系统授权弹窗；授权后安装 HID 层监听，Carbon 热键始终保留
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        let granted = AXIsProcessTrustedWithOptions(options)
        refreshAccessibilityButton()
        if granted {
            installScreenshotEventTap()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
                self?.refreshAccessibilityButton()
            }
        }
    }

    @objc private func undoLimitChanged(_ sender: NSSlider) {
        AppSettings.undoLimit = Int(sender.intValue)
        undoLimitLabel?.stringValue = "\(AppSettings.undoLimit)"
    }

    @objc private func resetShortcutDefaults() {
        AppSettings.screenshotShortcut = .defaultScreenshot
        AppSettings.undoShortcut = .defaultUndo
        AppSettings.selectAllShortcut = .defaultSelectAll
        AppSettings.iconResizeModifier = .control
        AppSettings.undoLimit = 5
        screenshotRecorder?.refresh()
        undoRecorder?.refresh()
        selectAllRecorder?.refresh()
        modifierRecorder?.refresh()
        undoLimitSlider?.intValue = 5
        undoLimitLabel?.stringValue = "5"
    }

    // MARK: - 布局设置

    private func layoutTabItem() -> NSTabViewItem {
        let view = NSView(frame: NSRect(x: 0, y: 0, width: 560, height: 570))
        layoutRadios.removeAll()

        let titleFont = NSFont.systemFont(ofSize: 12, weight: .semibold)

        // 卡片一：窗口布局（6 个单选项，紧凑排布）
        view.addSubview(SettingCardView(frame: NSRect(x: 8, y: 398, width: 528, height: 158)))
        let title = makeLabel(L("窗口布局"), frame: NSRect(x: 34, y: 532, width: 76, height: 20), alignment: .right)
        title.font = titleFont
        view.addSubview(title)
        let hint = makeLabel(L("选择主窗口的窗格数量与排列方式，切换后立即应用"),
                             frame: NSRect(x: 116, y: 532, width: 400, height: 20))
        hint.font = NSFont.systemFont(ofSize: 11)
        hint.textColor = .secondaryLabelColor
        view.addSubview(hint)

        for (index, layout) in PaneLayout.allCases.enumerated() {
            let y = 508 - CGFloat(index) * 22
            let radio = NSButton(radioButtonWithTitle: layout.title,
                                 target: self, action: #selector(layoutRadioChanged(_:)))
            radio.frame = NSRect(x: 116, y: y, width: 340, height: 22)
            radio.tag = index
            radio.state = AppSettings.paneLayout == layout ? .on : .off
            view.addSubview(radio)
            layoutRadios.append(radio)
        }

        // 卡片二：新窗口
        view.addSubview(SettingCardView(frame: NSRect(x: 8, y: 278, width: 528, height: 100)))
        let newWindowTitle = makeLabel(L("新窗口"), frame: NSRect(x: 34, y: 350, width: 76, height: 20), alignment: .right)
        newWindowTitle.font = titleFont
        view.addSubview(newWindowTitle)
        let newWindowHint = makeLabel(L("在文件夹上右键选择「新窗口打开」，会以单窗口形式弹出独立窗口，关闭它不影响主程序。"),
                                      frame: NSRect(x: 116, y: 300, width: 400, height: 36))
        newWindowHint.font = NSFont.systemFont(ofSize: 11)
        newWindowHint.textColor = .secondaryLabelColor
        newWindowHint.lineBreakMode = .byWordWrapping
        newWindowHint.maximumNumberOfLines = 2
        view.addSubview(newWindowHint)

        // 卡片三：网络 NAS（原独立 NAS 页并入此处）
        view.addSubview(SettingCardView(frame: NSRect(x: 8, y: 8, width: 528, height: 252)))
        let nasTitle = makeLabel(L("网络 NAS"), frame: NSRect(x: 34, y: 228, width: 76, height: 20), alignment: .right)
        nasTitle.font = titleFont
        view.addSubview(nasTitle)
        let nasHint = makeLabel(L("添加后可在侧边栏「位置」访问，每 5 秒静默重连"),
                                frame: NSRect(x: 116, y: 228, width: 400, height: 20))
        nasHint.font = NSFont.systemFont(ofSize: 11)
        nasHint.textColor = .secondaryLabelColor
        view.addSubview(nasHint)
        let nasView = NASSettingsView(frame: NSRect(x: 28, y: 28, width: 488, height: 190))
        view.addSubview(nasView)

        let item = NSTabViewItem(identifier: "layout")
        item.label = L("布局")
        item.view = view
        return item
    }

    @objc private func languageChanged(_ sender: NSPopUpButton) {
        AppSettings.language = sender.indexOfSelectedItem == 1 ? .english : .chinese
        let alert = NSAlert()
        alert.messageText = L("语言已切换")
        alert.informativeText = L("重新启动 XSpace 后，界面语言才会完全生效。")
        alert.addButton(withTitle: L("立即重启"))
        alert.addButton(withTitle: L("稍后"))
        if alert.runModal() == .alertFirstButtonReturn {
            let appPath = Bundle.main.bundlePath
            DispatchQueue.main.async {
                Process.launchedProcess(launchPath: "/usr/bin/open", arguments: ["-n", appPath])
                NSApp.terminate(nil)
            }
        }
    }

    @objc private func layoutRadioChanged(_ sender: NSButton) {
        let layout = PaneLayout.at(sender.tag)
        AppSettings.paneLayout = layout
        for radio in layoutRadios {
            radio.state = (radio === sender) ? .on : .off
        }
        NotificationCenter.default.post(name: .xspaceLayoutChanged, object: nil)
        rebuildPaneDependentTabs()
    }

    /// 布局切换后重建「外观」页，让窗格行数跟随当前布局
    private func rebuildPaneDependentTabs() {
        guard let tabs = preferencesTabs else { return }
        for item in tabs.tabViewItems where (item.identifier as? String) == "appearance" {
            item.view = makeAppearancePage()
        }
        if let selected = tabs.selectedTabViewItem {
            tabs.selectTabViewItem(selected)
        }
        updatePreferenceLabels()
    }

    private func generalTabItem() -> NSTabViewItem {
        // 内容比视口高一点，给合并卡片（磁盘容量 / Language / 截图）留完整空间
        let view = NSView(frame: NSRect(x: 0, y: 0, width: 560, height: 570))
        let titleFont = NSFont.systemFont(ofSize: 12, weight: .semibold)
        let rowFont = NSFont.systemFont(ofSize: 13)

        // 统一网格：卡片左右各留 20pt，标签列右对齐到 x=148，控件列从 x=160 起，右边界 x=516
        let cardX: CGFloat = 8
        let cardW: CGFloat = 528
        let labelX: CGFloat = 28          // 标签列左边
        let labelW: CGFloat = 120         // 标签列宽度（右对齐后右边缘 = 148）
        let controlX: CGFloat = 160       // 控件列左边
        let rightEdge: CGFloat = 516      // 控件列右边界
        let rowH: CGFloat = 26            // 主控件行高
        let labelInset: CGFloat = 3       // 20pt 标签在 26pt 行内垂直居中

        // 卡片一：磁盘容量 / Language / 截图保存目录（y 406...564，高 158）
        view.addSubview(SettingCardView(frame: NSRect(x: cardX, y: 406, width: cardW, height: 158)))

        // 磁盘容量
        let capacityRowY: CGFloat = 526
        let capacityTitle = makeLabel(L("磁盘容量"), frame: NSRect(x: labelX, y: capacityRowY + labelInset, width: labelW, height: 20), alignment: .right)
        capacityTitle.font = rowFont
        view.addSubview(capacityTitle)
        let capacityPopup = NSPopUpButton(frame: NSRect(x: controlX, y: capacityRowY, width: 170, height: rowH), pullsDown: false)
        capacityPopup.addItems(withTitles: [L("可用容量"), L("已使用容量")])
        capacityPopup.selectItem(at: AppSettings.sidebarCapacityMode == .used ? 1 : 0)
        capacityPopup.target = self
        capacityPopup.action = #selector(changeSidebarCapacityMode(_:))
        view.addSubview(capacityPopup)
        let capacityHint = makeLabel(L("侧边栏磁盘名称右侧显示可用或已使用容量"),
                                     frame: NSRect(x: controlX, y: capacityRowY - 18, width: rightEdge - controlX, height: 15))
        capacityHint.font = NSFont.systemFont(ofSize: 11)
        capacityHint.textColor = .tertiaryLabelColor
        view.addSubview(capacityHint)

        // Language
        let languageRowY: CGFloat = 472
        let languageTitle = makeLabel("Language", frame: NSRect(x: labelX, y: languageRowY + labelInset, width: labelW, height: 20), alignment: .right)
        languageTitle.font = rowFont
        view.addSubview(languageTitle)
        let languagePopup = NSPopUpButton(frame: NSRect(x: controlX, y: languageRowY, width: 170, height: rowH), pullsDown: false)
        languagePopup.addItems(withTitles: ["中文", "English"])
        languagePopup.selectItem(at: AppSettings.language == .english ? 1 : 0)
        languagePopup.target = self
        languagePopup.action = #selector(languageChanged(_:))
        view.addSubview(languagePopup)
        let languageHint = makeLabel(L("切换语言后需要重新启动 XSpace 才会完全生效"),
                                     frame: NSRect(x: controlX, y: languageRowY - 18, width: rightEdge - controlX, height: 15))
        languageHint.font = NSFont.systemFont(ofSize: 11)
        languageHint.textColor = .tertiaryLabelColor
        view.addSubview(languageHint)

        // 截图保存目录（快捷键在「快捷键」页）
        let shotRowY: CGFloat = 418
        view.addSubview(makeLabel(L("截图保存目录"), frame: NSRect(x: labelX, y: shotRowY + labelInset, width: labelW, height: 20), alignment: .right))
        let chooseDirectory = NSButton(title: L("选择…"), target: self, action: #selector(chooseScreenshotDirectory))
        chooseDirectory.frame = NSRect(x: controlX, y: shotRowY, width: 80, height: rowH)
        chooseDirectory.bezelStyle = .rounded
        view.addSubview(chooseDirectory)
        let defaultDirectory = NSButton(title: L("默认"), target: self, action: #selector(resetScreenshotDirectory))
        defaultDirectory.frame = NSRect(x: controlX + 88, y: shotRowY, width: 64, height: rowH)
        defaultDirectory.bezelStyle = .rounded
        view.addSubview(defaultDirectory)
        let directoryLabel = makeLabel(AppSettings.screenshotDirectory.path,
                                       frame: NSRect(x: controlX + 160, y: shotRowY + 3,
                                                     width: rightEdge - (controlX + 160), height: 20),
                                       alignment: .right)
        directoryLabel.font = NSFont.systemFont(ofSize: 11)
        directoryLabel.textColor = .secondaryLabelColor
        directoryLabel.lineBreakMode = .byTruncatingMiddle
        directoryLabel.toolTip = AppSettings.screenshotDirectory.path
        view.addSubview(directoryLabel)
        screenshotDirectoryLabel = directoryLabel

        // 卡片二：文件操作（y 316...390，高 74）—— 标题与两行复选框同栏
        view.addSubview(SettingCardView(frame: NSRect(x: cardX, y: 316, width: cardW, height: 74)))
        let fileTitle = makeLabel(L("文件操作"), frame: NSRect(x: labelX, y: 356, width: labelW, height: 20), alignment: .right)
        fileTitle.font = rowFont
        view.addSubview(fileTitle)
        let colGap: CGFloat = 8
        let checkW = (rightEdge - controlX - colGap) / 2
        let hidden = NSButton(checkboxWithTitle: L("显示隐藏文件"), target: self, action: #selector(toggleHiddenCheckbox(_:)))
        hidden.frame = NSRect(x: controlX, y: 356, width: checkW, height: 22)
        hidden.state = AppSettings.showHiddenFiles ? .on : .off
        let confirm = NSButton(checkboxWithTitle: L("移到废纸篓前确认"), target: self, action: #selector(toggleConfirmCheckbox(_:)))
        confirm.frame = NSRect(x: controlX, y: 328, width: checkW, height: 22)
        confirm.state = AppSettings.confirmBeforeTrash ? .on : .off
        let confirmDelete = NSButton(checkboxWithTitle: L("直接删除前确认"), target: self, action: #selector(toggleConfirmDeleteCheckbox(_:)))
        confirmDelete.frame = NSRect(x: controlX + checkW + colGap, y: 356, width: checkW, height: 22)
        confirmDelete.state = AppSettings.confirmBeforeDelete ? .on : .off
        let sidebar = NSButton(checkboxWithTitle: L("启动时显示侧边栏"), target: self, action: #selector(toggleSidebarCheckbox(_:)))
        sidebar.frame = NSRect(x: controlX + checkW + colGap, y: 328, width: checkW, height: 22)
        sidebar.state = AppSettings.sidebarVisible ? .on : .off
        [hidden, confirm, confirmDelete, sidebar].forEach { view.addSubview($0) }

        // 卡片三：快速访问（y 16...300，高 284）
        view.addSubview(SettingCardView(frame: NSRect(x: cardX, y: 16, width: cardW, height: 284)))
        let quickTitle = makeLabel(L("快速访问"), frame: NSRect(x: labelX, y: 268, width: 100, height: 20))
        quickTitle.font = titleFont
        view.addSubview(quickTitle)
        let quickHint = makeLabel(L("选中后可用「上移 / 下移」调整侧边栏顺序"),
                                  frame: NSRect(x: 180, y: 268, width: rightEdge - 180, height: 20),
                                  alignment: .right)
        quickHint.font = NSFont.systemFont(ofSize: 11)
        quickHint.textColor = .tertiaryLabelColor
        view.addSubview(quickHint)

        let quickView = QuickAccessSettingsView(frame: NSRect(x: labelX, y: 66, width: rightEdge - labelX, height: 192))
        view.addSubview(quickView)

        let reset = NSButton(title: L("恢复默认目录"), target: self, action: #selector(resetFromPreferences))
        reset.frame = NSRect(x: labelX, y: 26, width: 160, height: 26)
        reset.bezelStyle = .rounded
        view.addSubview(reset)

        let version = makeLabel("XSpace \(Self.appVersion)", frame: NSRect(x: 340, y: 31, width: rightEdge - 340, height: 16),
                                alignment: .right)
        version.font = NSFont.systemFont(ofSize: 10)
        version.textColor = .tertiaryLabelColor
        view.addSubview(version)

        let item = NSTabViewItem(identifier: "general")
        item.label = L("常规")
        item.view = view
        return item
    }

    private func makeSeparator(y: CGFloat) -> NSBox {
        let box = NSBox(frame: NSRect(x: 32, y: y, width: 496, height: 1))
        box.boxType = .separator
        return box
    }

    private func appearanceTabItem() -> NSTabViewItem {
        let item = NSTabViewItem(identifier: "appearance")
        item.label = L("外观")
        item.view = makeAppearancePage()
        return item
    }

    /// 「外观」页：全局壁纸 + 每个窗格的图标 / 文字 / 壁纸合并在一页，内容超出高度时可滚动。
    /// 整页按当前布局的窗格数量生成，切换布局后重建。
    private func makeAppearancePage() -> NSScrollView {
        iconSliders.removeAll()
        textSliders.removeAll()
        iconValueLabels.removeAll()
        textValueLabels.removeAll()

        let content = makeAppearanceContent()

        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 560, height: 520))
        scroll.autoresizingMask = [.width, .height]
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        scroll.documentView = content
        preferencesDocumentView = content
        // 内容比视口高，默认会停在中间；强制回到顶部
        scroll.contentView.scroll(to: .zero)
        scroll.reflectScrolledClipView(scroll.contentView)
        DispatchQueue.main.async {
            scroll.contentView.scroll(to: .zero)
            scroll.reflectScrolledClipView(scroll.contentView)
        }
        return scroll
    }

    /// 每个窗格一组的四行高度（图标 / 文字 / 自定义壁纸 / 模糊+填充）
    private static let paneBlockHeight: CGFloat = 104
    /// 窗格分组之间的间隔
    private static let paneBlockGap: CGFloat = 14

    /// 整页内容：全局壁纸卡片 → 窗格细项卡片（每个窗格一组）→ 文件间距卡片
    private func makeAppearanceContent() -> NSView {
        let paneCount = AppSettings.paneLayout.paneCount
        let globalCardH: CGFloat = 120
        let spacingCardH: CGFloat = 80
        let paneCardH = 38 + CGFloat(paneCount) * Self.paneBlockHeight
            + CGFloat(paneCount - 1) * Self.paneBlockGap + 12
        let totalH = 16 + globalCardH + 12 + paneCardH + 12 + spacingCardH + 16

        let content = FlippedDocumentView(frame: NSRect(x: 0, y: 0, width: 560, height: totalH))

        var top: CGFloat = 16
        content.addSubview(makeGlobalWallpaperCard(top: top, height: globalCardH))
        top += globalCardH + 12
        content.addSubview(makePaneCard(top: top, height: paneCardH, paneCount: paneCount))
        top += paneCardH + 12
        content.addSubview(makeSpacingCard(top: top, height: spacingCardH))

        refreshAppearanceValues()
        return content
    }

    /// 全局壁纸卡片：作为未单独设置壁纸的窗格的兜底
    private func makeGlobalWallpaperCard(top: CGFloat, height: CGFloat) -> NSView {
        let card = FlippedSettingCardView(frame: NSRect(x: 16, y: top, width: 512, height: height))

        let title = makeLabel(L("全局壁纸"), frame: NSRect(x: 18, y: 12, width: 90, height: 20))
        title.font = NSFont.systemFont(ofSize: 12, weight: .semibold)
        card.addSubview(title)

        card.addSubview(makeButton(L("选择图片…"), frame: NSRect(x: 100, y: 9, width: 104, height: 26),
                                   action: #selector(chooseWallpaper(_:)), tag: -1))
        card.addSubview(makeButton(L("清除"), frame: NSRect(x: 212, y: 9, width: 64, height: 26),
                                   action: #selector(clearWallpaper(_:)), tag: -1))
        let path = makeLabel("", frame: NSRect(x: 286, y: 12, width: 208, height: 20),
                             tag: 300, alignment: .right)
        path.font = NSFont.systemFont(ofSize: 11)
        path.textColor = .secondaryLabelColor
        card.addSubview(path)

        card.addSubview(makeLabel(L("高斯模糊"), frame: NSRect(x: 18, y: 48, width: 76, height: 20)))
        card.addSubview(makeSlider(min: 1, max: 100, value: Double(AppSettings.globalWallpaperBlur),
                                   frame: NSRect(x: 100, y: 50, width: 200, height: 20),
                                   action: #selector(globalBlurChanged(_:)), tag: -1))
        card.addSubview(makeLabel("", frame: NSRect(x: 306, y: 48, width: 40, height: 20), tag: 400))

        card.addSubview(makeLabel(L("填充方式"), frame: NSRect(x: 18, y: 82, width: 76, height: 20)))
        card.addSubview(makePopup(frame: NSRect(x: 100, y: 79, width: 110, height: 26),
                                  selected: AppSettings.globalWallpaperMode.index,
                                  action: #selector(globalWallpaperModeChanged(_:)), tag: 1000))
        return card
    }

    /// 窗格细项卡片：每个窗格一组，图标大小 / 文字大小 / 自定义壁纸（含模糊、填充）相邻呈现
    private func makePaneCard(top: CGFloat, height: CGFloat, paneCount: Int) -> NSView {
        let card = FlippedSettingCardView(frame: NSRect(x: 16, y: top, width: 512, height: height))

        let title = makeLabel(L("窗格细项"), frame: NSRect(x: 18, y: 12, width: 90, height: 20))
        title.font = NSFont.systemFont(ofSize: 12, weight: .semibold)
        card.addSubview(title)
        let hint = makeLabel(L("\(paneCount) 个窗格 · 未设置自定义壁纸时使用全局壁纸"),
                             frame: NSRect(x: 200, y: 13, width: 294, height: 18), alignment: .right)
        hint.font = NSFont.systemFont(ofSize: 11)
        hint.textColor = .tertiaryLabelColor
        card.addSubview(hint)

        var blockTop: CGFloat = 38
        for index in 0..<paneCount {
            if index > 0 {
                let line = NSBox(frame: NSRect(x: 18, y: blockTop - Self.paneBlockGap / 2,
                                               width: 476, height: 1))
                line.boxType = .separator
                card.addSubview(line)
            }
            addPaneBlock(to: card, index: index, top: blockTop)
            blockTop += Self.paneBlockHeight + Self.paneBlockGap
        }
        return card
    }

    /// 单个窗格的四行：图标大小、文字大小、自定义壁纸、模糊 + 填充
    private func addPaneBlock(to card: NSView, index: Int, top: CGFloat) {
        let stride: CGFloat = 26
        let labelWidth: CGFloat = 150
        let controlX: CGFloat = 174

        // 图标大小
        card.addSubview(makeLabel(L("窗格 \(index + 1) 图标大小"),
                                  frame: NSRect(x: 18, y: top, width: labelWidth, height: 20)))
        let iconSlider = makeSlider(min: 40, max: 256, value: Double(AppSettings.iconSize(for: index)),
                                    frame: NSRect(x: controlX, y: top + 1, width: 250, height: 20),
                                    action: #selector(iconSizeChanged(_:)), tag: index)
        let iconValue = makeValueLabel(frame: NSRect(x: 432, y: top, width: 56, height: 20))
        card.addSubview(iconSlider)
        card.addSubview(iconValue)
        iconSliders.append(iconSlider)
        iconValueLabels.append(iconValue)

        // 文字大小
        let textY = top + stride
        card.addSubview(makeLabel(L("窗格 \(index + 1) 文字大小"),
                                  frame: NSRect(x: 18, y: textY, width: labelWidth, height: 20)))
        let textSlider = makeSlider(min: 10, max: 20, value: Double(AppSettings.textSize(for: index)),
                                    frame: NSRect(x: controlX, y: textY + 1, width: 250, height: 20),
                                    action: #selector(textSizeChanged(_:)), tag: index)
        let textValue = makeValueLabel(frame: NSRect(x: 432, y: textY, width: 56, height: 20))
        card.addSubview(textSlider)
        card.addSubview(textValue)
        textSliders.append(textSlider)
        textValueLabels.append(textValue)

        // 自定义壁纸
        let wallY = top + stride * 2
        card.addSubview(makeLabel(L("窗格 \(index + 1) 自定义壁纸"),
                                  frame: NSRect(x: 18, y: wallY, width: labelWidth, height: 20)))
        card.addSubview(makeButton(L("选择图片…"), frame: NSRect(x: controlX, y: wallY - 1, width: 84, height: 24),
                                   action: #selector(chooseWallpaper(_:)), tag: index))
        card.addSubview(makeButton(L("清除"), frame: NSRect(x: controlX + 90, y: wallY - 1, width: 46, height: 24),
                                   action: #selector(clearWallpaper(_:)), tag: index))
        let path = makeLabel("", frame: NSRect(x: controlX + 142, y: wallY, width: 176, height: 20),
                             tag: 500 + index, alignment: .right)
        path.font = NSFont.systemFont(ofSize: 11)
        path.textColor = .secondaryLabelColor
        card.addSubview(path)

        // 模糊 + 填充
        let blurY = top + stride * 3
        card.addSubview(makeLabel(L("高斯模糊"), frame: NSRect(x: 18, y: blurY, width: 90, height: 20)))
        card.addSubview(makeSlider(min: 1, max: 100, value: Double(AppSettings.paneWallpaperBlur(for: index)),
                                   frame: NSRect(x: controlX, y: blurY + 1, width: 180, height: 20),
                                   action: #selector(paneBlurChanged(_:)), tag: index))
        card.addSubview(makeLabel("", frame: NSRect(x: controlX + 186, y: blurY, width: 36, height: 20),
                                  tag: 600 + index))
        card.addSubview(makeLabel(L("填充"), frame: NSRect(x: 394, y: blurY, width: 30, height: 20),
                                  alignment: .right))
        card.addSubview(makePopup(frame: NSRect(x: 428, y: blurY - 2, width: 66, height: 24),
                                  selected: AppSettings.paneWallpaperMode(for: index).index,
                                  action: #selector(paneWallpaperModeChanged(_:)), tag: 1100 + index))
    }

    /// 文件间距 + 恢复默认
    private func makeSpacingCard(top: CGFloat, height: CGFloat) -> NSView {
        let card = FlippedSettingCardView(frame: NSRect(x: 16, y: top, width: 512, height: height))

        card.addSubview(makeLabel(L("文件间距"), frame: NSRect(x: 18, y: 12, width: 76, height: 20)))
        let slider = makeSlider(min: 0, max: 60, value: Double(AppSettings.fileSpacing),
                                frame: NSRect(x: 100, y: 14, width: 240, height: 20),
                                action: #selector(fileSpacingChanged(_:)), tag: -1)
        let value = makeValueLabel(frame: NSRect(x: 348, y: 12, width: 56, height: 20))
        card.addSubview(slider)
        card.addSubview(value)
        fileSpacingSlider = slider
        fileSpacingValueLabel = value

        let reset = NSButton(title: L("恢复默认"), target: self, action: #selector(resetAppearanceDefaults))
        reset.frame = NSRect(x: 18, y: 42, width: 100, height: 26)
        reset.bezelStyle = .rounded
        card.addSubview(reset)
        let hint = makeLabel(L("仅重置图标 / 文字大小与文件间距；滚轮缩放修饰键在「快捷键」页"),
                             frame: NSRect(x: 126, y: 46, width: 368, height: 18))
        hint.font = NSFont.systemFont(ofSize: 11)
        hint.textColor = .tertiaryLabelColor
        card.addSubview(hint)
        return card
    }

    /// 滑块右侧的数值（等宽数字，右对齐）
    private func makeValueLabel(frame: NSRect) -> NSTextField {
        let label = NSTextField(labelWithString: "")
        label.frame = frame
        label.font = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        label.textColor = .secondaryLabelColor
        label.alignment = .right
        label.isEditable = false
        label.isSelectable = false
        return label
    }

    /// 从设置读回各窗格的图标 / 文字大小，刷新滑块与数值
    private func refreshAppearanceValues() {
        let count = max(iconSliders.count, textSliders.count)
        for index in 0..<count {
            guard index < iconSliders.count, index < textSliders.count,
                  index < iconValueLabels.count, index < textValueLabels.count else { continue }
            let icon = AppSettings.iconSize(for: index)
            let text = AppSettings.textSize(for: index)
            iconSliders[index].doubleValue = Double(icon)
            textSliders[index].doubleValue = Double(text)
            iconValueLabels[index].stringValue = "\(Int(icon))"
            textValueLabels[index].stringValue = "\(Int(text))"
        }
        let spacing = AppSettings.fileSpacing
        fileSpacingSlider?.doubleValue = Double(spacing)
        fileSpacingValueLabel?.stringValue = String(format: "%g", Double(spacing))
    }

    @objc private func resetAppearanceDefaults() {
        // 一次重置所有可能用到的窗格，避免切换布局后又出现旧值
        for index in 0..<PaneLayout.maxPanes {
            AppSettings.setIconSize(AppSettings.defaultIconSize, for: index)
            AppSettings.setTextSize(12, for: index)
        }
        AppSettings.fileSpacing = 1.5
        refreshAppearanceValues()
        notifyAppearanceChanged()
    }

    private func makeLabel(_ title: String, frame: NSRect, tag: Int = 0,
                           alignment: NSTextAlignment = .left) -> NSTextField {
        let label = NSTextField(labelWithString: title)
        label.frame = frame
        label.tag = tag
        label.font = NSFont.systemFont(ofSize: 12)
        label.textColor = .labelColor
        label.alignment = alignment
        label.lineBreakMode = .byTruncatingMiddle
        return label
    }

    private func makeSlider(min: Double, max: Double, value: Double, frame: NSRect, action: Selector, tag: Int) -> NSSlider {
        let slider = NSSlider(frame: frame)
        slider.minValue = min
        slider.maxValue = max
        slider.doubleValue = value
        slider.target = self
        slider.action = action
        slider.tag = tag
        return slider
    }

    private func makeButton(_ title: String, frame: NSRect, action: Selector, tag: Int) -> NSButton {
        let button = NSButton(title: title, target: self, action: action)
        button.frame = frame
        button.bezelStyle = .rounded
        button.tag = tag
        return button
    }

    private func makePopup(frame: NSRect, selected: Int, action: Selector, tag: Int) -> NSPopUpButton {
        let popup = NSPopUpButton(frame: frame, pullsDown: false)
        popup.addItems(withTitles: WallpaperFillMode.allCases.map(\.title))
        popup.selectItem(at: min(max(0, selected), WallpaperFillMode.allCases.count - 1))
        popup.target = self
        popup.action = action
        popup.tag = tag
        return popup
    }

    private func notifyAppearanceChanged() {
        NotificationCenter.default.post(name: .xspaceAppearanceChanged, object: nil)
    }

    /// 壁纸在设置里的显示名：内置图给出中文名，其它显示文件名
    private func wallpaperDisplayName(_ path: String?) -> String {
        guard let path else { return L("未设置") }
        if path == AppSettings.bundledWallpaperPath { return L("内置星空（默认）") }
        return URL(fileURLWithPath: path).lastPathComponent
    }

    private func updatePreferenceLabels() {
        guard preferencesDocumentView != nil else { return }
        // 窗格数量随布局变化，按最大数量刷新；不存在的控件自然被忽略
        for index in 0..<PaneLayout.maxPanes {
            (taggedView(500 + index) as? NSTextField)?.stringValue = wallpaperDisplayName(AppSettings.paneWallpaperPath(for: index))
            (taggedView(600 + index) as? NSTextField)?.stringValue = "\(AppSettings.paneWallpaperBlur(for: index))"
        }
        (taggedView(300) as? NSTextField)?.stringValue = wallpaperDisplayName(AppSettings.globalWallpaperPath)
        (taggedView(400) as? NSTextField)?.stringValue = "\(AppSettings.globalWallpaperBlur)"
    }

    /// 「外观」页的控件在滚动视图里，按 tag 递归查找
    private func taggedView(_ tag: Int) -> NSView? {
        guard let root = preferencesDocumentView else { return nil }
        return Self.findTaggedView(tag, in: root)
    }

    private static func findTaggedView(_ tag: Int, in view: NSView) -> NSView? {
        if view.tag == tag { return view }
        for subview in view.subviews {
            if let found = findTaggedView(tag, in: subview) { return found }
        }
        return nil
    }

    @objc private func iconSizeChanged(_ sender: NSSlider) {
        AppSettings.setIconSize(CGFloat(sender.doubleValue), for: sender.tag)
        if sender.tag < iconValueLabels.count {
            iconValueLabels[sender.tag].stringValue = "\(Int(sender.doubleValue))"
        }
        notifyAppearanceChanged()
    }

    @objc private func textSizeChanged(_ sender: NSSlider) {
        AppSettings.setTextSize(CGFloat(sender.doubleValue), for: sender.tag)
        if sender.tag < textValueLabels.count {
            textValueLabels[sender.tag].stringValue = "\(Int(sender.doubleValue))"
        }
        notifyAppearanceChanged()
    }

    @objc private func fileSpacingChanged(_ sender: NSSlider) {
        AppSettings.fileSpacing = CGFloat(sender.doubleValue)
        fileSpacingValueLabel?.stringValue = String(format: "%g", sender.doubleValue)
        notifyAppearanceChanged()
    }

    @objc private func globalBlurChanged(_ sender: NSSlider) {
        AppSettings.globalWallpaperBlur = Int(sender.integerValue)
        updatePreferenceLabels()
        notifyAppearanceChanged()
    }

    @objc private func paneBlurChanged(_ sender: NSSlider) {
        AppSettings.setPaneWallpaperBlur(Int(sender.integerValue), for: sender.tag)
        updatePreferenceLabels()
        notifyAppearanceChanged()
    }

    @objc private func globalWallpaperModeChanged(_ sender: NSPopUpButton) {
        AppSettings.globalWallpaperMode = WallpaperFillMode.mode(at: sender.indexOfSelectedItem)
        notifyAppearanceChanged()
    }

    @objc private func paneWallpaperModeChanged(_ sender: NSPopUpButton) {
        AppSettings.setPaneWallpaperMode(WallpaperFillMode.mode(at: sender.indexOfSelectedItem), for: sender.tag - 1100)
        notifyAppearanceChanged()
    }

    @objc private func chooseWallpaper(_ sender: NSButton) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.title = L("选择壁纸图片")
        if #available(macOS 11.0, *) {
            panel.allowedContentTypes = [.image]
        } else {
            panel.allowedFileTypes = ["jpg", "jpeg", "png", "gif", "tiff", "heic"]
        }
        guard panel.runModal() == .OK, let url = panel.url else { return }
        if sender.tag < 0 {
            AppSettings.globalWallpaperPath = url.path
        } else {
            AppSettings.setPaneWallpaperPath(url.path, for: sender.tag)
        }
        updatePreferenceLabels()
        notifyAppearanceChanged()
    }

    @objc private func clearWallpaper(_ sender: NSButton) {
        if sender.tag < 0 {
            AppSettings.globalWallpaperPath = nil
        } else {
            AppSettings.setPaneWallpaperPath(nil, for: sender.tag)
        }
        updatePreferenceLabels()
        notifyAppearanceChanged()
    }

    @objc private func toggleHiddenCheckbox(_ sender: NSButton) {
        AppSettings.showHiddenFiles = sender.state == .on
        for controller in controllers.values { controller.refresh() }
    }

    @objc private func toggleConfirmCheckbox(_ sender: NSButton) {
        AppSettings.confirmBeforeTrash = sender.state == .on
    }

    @objc private func toggleConfirmDeleteCheckbox(_ sender: NSButton) {
        AppSettings.confirmBeforeDelete = sender.state == .on
    }

    @objc private func toggleSidebarCheckbox(_ sender: NSButton) {
        AppSettings.sidebarVisible = sender.state == .on
    }

    @objc private func changeSidebarCapacityMode(_ sender: NSPopUpButton) {
        AppSettings.sidebarCapacityMode = sender.indexOfSelectedItem == 1 ? .used : .available
    }

    @objc private func chooseScreenshotDirectory() {
        let panel = NSOpenPanel()
        panel.title = L("选择截图保存目录")
        panel.message = L("截图会保存到这里")
        panel.prompt = L("选择")
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.directoryURL = AppSettings.screenshotDirectory
        let finish: (NSApplication.ModalResponse) -> Void = { [weak self] response in
            guard response == .OK, let url = panel.url else { return }
            AppSettings.screenshotDirectory = url
            self?.refreshScreenshotDirectoryLabel()
        }
        if let preferencesWindow {
            panel.beginSheetModal(for: preferencesWindow, completionHandler: finish)
        } else {
            finish(panel.runModal())
        }
    }

    @objc private func resetScreenshotDirectory() {
        AppSettings.screenshotDirectory = AppSettings.defaultScreenshotDirectory
        refreshScreenshotDirectoryLabel()
    }

    private func refreshScreenshotDirectoryLabel() {
        let path = AppSettings.screenshotDirectory.path
        screenshotDirectoryLabel?.stringValue = path
        screenshotDirectoryLabel?.toolTip = path
    }

    @objc private func resetFromPreferences() {
        for controller in controllers.values { controller.resetPanes() }
    }
}

// 显式启动 AppKit 主循环，避免依赖 @main 合成入口
let appDelegate = AppDelegate()
let application = NSApplication.shared
application.delegate = appDelegate
application.setActivationPolicy(.regular)
application.run()
