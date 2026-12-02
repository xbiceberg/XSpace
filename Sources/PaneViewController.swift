import Foundation
import AppKit
import UniformTypeIdentifiers

protocol PaneDelegate: AnyObject {
    func paneDidBecomeActive(_ pane: PaneViewController)
    func paneDidChangeState(_ pane: PaneViewController)
    func pane(_ pane: PaneViewController, openInOtherPane url: URL)
    /// 用独立的单窗口打开某个目录（关掉该窗口不影响主程序）
    func pane(_ pane: PaneViewController, openInNewWindow url: URL)
}

extension FileClipboard {
    static let markerType = NSPasteboard.PasteboardType(rawValue: "com.qspacelite.fileoperation")
}

/// 「从后台窗口按住文件拖出去」这次点击的收尾：
/// 系统在松手时会把延迟置顶的窗口抬上来，但如果这次是拖拽（把文件送到别的程序），
/// 就不该再抢回前台——否则刚拖过去的目标窗口会被自己盖住。
private func finishDelayedWindowOrdering(of view: NSView, delayed: Bool, dragDidStart: Bool) {
    guard delayed, !dragDidStart else { return }
    guard let window = view.window, !window.isKeyWindow else { return }
    window.makeKeyAndOrderFront(nil)
    NSApp.activate(ignoringOtherApps: true)
}


/// 捕获「设置的修饰键 + 滚轮」，用于调整所在窗格的图标大小；普通滚轮交给 NSScrollView 正常滚动。
final class PaneScrollView: NSScrollView {
    weak var pane: PaneViewController?

    /// 后台应用里第一次点击窗格区域就把事件送进来（同时激活窗口），
    /// 避免“第一次点击只激活、第二次点击才选中文件”。
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func scrollWheel(with event: NSEvent) {
        if event.modifierFlags.contains(AppSettings.iconResizeModifier.flags) {
            pane?.activate()
            pane?.adjustIconSize(by: event.scrollingDeltaY)
        } else {
            super.scrollWheel(with: event)
        }
    }
}

final class PaneContainerView: NSView {
    weak var pane: PaneViewController?

    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    /// 让整个窗格（含工具栏与空白区）都能接收 fileURL 拖放，避免只能拖到表格行上才生效
    func enableFileDrop() {
        registerForDraggedTypes([.fileURL])
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        // 目标高亮交给窗格的轮询：拖拽过程中各视图的 entered/exited 并不可靠
        // （同一个视图自己拖自己时 AppKit 既不发落点回调，也会发假的 draggingExited）
        pane?.beginDropTracking()
        return pane?.validateExternalDrop(sender) ?? []
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        return pane?.validateExternalDrop(sender) ?? []
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        guard let pane else { return false }
        pane.clearDropTarget()
        // 落在文件夹上就放进该文件夹，否则落到当前目录
        let destination = pane.dropDestination(atWindowPoint: sender.draggingLocation)
        return pane.handleExternalDrop(sender, into: destination ?? pane.currentURL)
    }

    override func mouseDown(with event: NSEvent) {
        pane?.activate()
        super.mouseDown(with: event)
    }

    override func rightMouseDown(with event: NSEvent) {
        pane?.activate()
        super.rightMouseDown(with: event)
    }

}

final class IconCollectionView: NSCollectionView {
    var onDoubleClickItem: ((IndexPath) -> Void)?
    var onActivate: (() -> Void)?
    /// 单击：索引、点击前是否已选中、点击位置（用于“再点一次文件名即重命名”）
    var onSingleClickItem: ((IndexPath, Bool, NSPoint) -> Void)?
    var onContextMenu: ((NSEvent) -> Void)?
    /// 选择可能在一次鼠标/键盘事件里变化（单击、Shift、右键、框选），事件结束后统一刷新状态栏
    var onSelectionChanged: (() -> Void)?
    weak var pane: PaneViewController?
    /// 本次按下鼠标是否真的开始了拖拽（由拖拽数据源回调置位）
    var dragDidStart = false
    /// 系统是否因「按在文件上」而延迟了本窗口置顶（由 shouldDelayWindowOrdering 判定）
    private var orderingDelayed = false
    /// Windows 风格 Shift 连续多选的锚点（上一次普通点击的 item）
    private var shiftAnchorItem: Int?

    /// 第一次点击就选中文件：后台窗口收到鼠标按下时直接处理，不再被 AppKit 当作“仅激活窗口”吞掉
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    /// Windows 资源管理器的拖放手感：本窗口不在最前时，按在文件图标上先不把自己抬到最前，
    /// 让被其他程序窗口（如 WorkBuddy）遮住的目标区域一直可见，可以按住左键直接拖出去；
    /// 松手时系统仍会正常置顶，点到空白处则立即置顶。
    override func shouldDelayWindowOrdering(for event: NSEvent) -> Bool {
        guard window?.isKeyWindow == false else { return false }
        orderingDelayed = indexPathForItem(at: convert(event.locationInWindow, from: nil)) != nil
        return orderingDelayed
    }

    /// 拖到本应用之外时同时允许复制与移动；播放器通常只接受 .copy
    override func draggingSession(_ session: NSDraggingSession,
                                  sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        return [.copy, .move]
    }

    /// 目录/排序变化时重置 Shift 锚点
    func resetShiftAnchor() { shiftAnchorItem = nil }

    /// 作为拖放目标：整个窗格都接受 fileURL。
    /// 注意：从本视图自己拖出的拖拽，松手时不会走到 performDragOperation（只会收到 draggingExited），
    /// 同窗格内拖进文件夹由 PaneViewController 在拖动结束时补做，见 draggingSession(_:endedAt:)。
    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        pane?.beginDropTracking()
        return pane?.validateExternalDrop(sender) ?? []
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        return pane?.validateExternalDrop(sender) ?? []
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        guard let pane else { return false }
        pane.clearDropTarget()
        let point = convert(sender.draggingLocation, from: nil)
        if let indexPath = indexPathForItem(at: point),
           let url = pane.urlForDisplayedItem(at: indexPath.item),
           (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true {
            return pane.handleExternalDrop(sender, into: url)
        }
        return pane.handleExternalDrop(sender)
    }

    override func mouseDown(with event: NSEvent) {
        onActivate?()
        let point = convert(event.locationInWindow, from: nil)
        let indexPath = indexPathForItem(at: point)
        let wasSelected = indexPath.map { selectionIndexes.contains($0.item) } ?? false
        let shiftHeld = event.modifierFlags.contains(.shift)
        let commandHeld = event.modifierFlags.contains(.command)
        // 按下时窗口不在最前：本次点击可能是「从后台窗口拖文件出去」，先不置顶
        let delayedOrdering = orderingDelayed
        orderingDelayed = false
        dragDidStart = false
        defer {
            finishDelayedWindowOrdering(of: self, delayed: delayedOrdering, dragDidStart: dragDidStart)
            onSelectionChanged?()
        }

        // Windows 风格：按住 Shift 点击时，选中锚点到当前 item 的连续区间
        if shiftHeld, let indexPath, let anchor = shiftAnchorItem {
            let low = min(anchor, indexPath.item)
            let high = max(anchor, indexPath.item)
            let paths = Set((low...high).map { IndexPath(item: $0, section: 0) })
            selectItems(at: paths, scrollPosition: [])
        } else {
            super.mouseDown(with: event)
            if let indexPath, !shiftHeld, !commandHeld {
                shiftAnchorItem = indexPath.item
            }
            if let indexPath, !shiftHeld, !commandHeld, !selectionIndexes.contains(indexPath.item) {
                selectItems(at: [indexPath], scrollPosition: [])
            }
        }

        guard let indexPath else { return }
        if event.clickCount == 2 {
            onDoubleClickItem?(indexPath)
        } else if event.clickCount == 1, !shiftHeld {
            onSingleClickItem?(indexPath, wasSelected, point)
        }
    }

    override func rightMouseDown(with event: NSEvent) {
        onActivate?()
        defer { onSelectionChanged?() }
        if let onContextMenu {
            onContextMenu(event)
        } else {
            super.rightMouseDown(with: event)
        }
    }

    override func keyDown(with event: NSEvent) {
        defer { onSelectionChanged?() }
        super.keyDown(with: event)
    }
}

final class PaneToolbarButton: TooltipButton {
    var onPress: (() -> Void)?

    override func mouseDown(with event: NSEvent) {
        onPress?()
        super.mouseDown(with: event)
    }
}

/// 列标题：单击升序、双击降序；保留系统默认的列宽拖动行为
final class SortAwareTableHeaderView: NSTableHeaderView {
    var onHeaderClick: ((Int, Int) -> Void)?

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        let column = self.column(at: point)
        if column >= 0 { onHeaderClick?(column, event.clickCount) }
        super.mouseDown(with: event)
    }
}

final class PaneTableView: NSTableView {
    var onActivate: (() -> Void)?
    var onDoubleClickRow: ((Int) -> Void)?
    /// 单击：行号、点击前该行是否已选中、点击位置（用于“再点一次文件名即重命名”）
    var onSingleClickRow: ((Int, Bool, NSPoint) -> Void)?
    var onContextMenu: ((NSEvent) -> Void)?
    /// 本次按下鼠标是否真的开始了拖拽（由拖拽数据源回调置位）
    var dragDidStart = false
    /// 系统是否因「按在文件上」而延迟了本窗口置顶（由 shouldDelayWindowOrdering 判定）
    private var orderingDelayed = false
    /// Windows 风格 Shift 连续多选的锚点（上一次普通点击的行）
    private var shiftAnchorRow: Int?

    weak var pane: PaneViewController?

    /// 第一次点击就选中行：后台窗口收到鼠标按下时直接处理，不再被 AppKit 当作“仅激活窗口”吞掉
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    /// Windows 资源管理器的拖放手感：本窗口不在最前时，按在文件行上先不把自己抬到最前，
    /// 目标程序窗口一直保持可见，可以按住左键直接拖出去；松手时系统仍会正常置顶。
    override func shouldDelayWindowOrdering(for event: NSEvent) -> Bool {
        guard window?.isKeyWindow == false else { return false }
        orderingDelayed = row(at: convert(event.locationInWindow, from: nil)) >= 0
        return orderingDelayed
    }

    /// 拖到本应用之外时同时允许复制与移动；播放器通常只接受 .copy
    override func draggingSession(_ session: NSDraggingSession,
                                  sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        return [.copy, .move]
    }

    /// 目录/排序变化时重置 Shift 锚点
    func resetShiftAnchor() { shiftAnchorRow = nil }

    /// 拖到文件夹行上时点亮整行，并让状态栏提示去向；离开 / 松手后复原
    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        pane?.beginDropTracking()
        return super.draggingEntered(sender)
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        return super.draggingUpdated(sender)
    }

    override func mouseDown(with event: NSEvent) {
        onActivate?()
        let point = convert(event.locationInWindow, from: nil)
        let clickedRow = row(at: point)
        let wasSelected = clickedRow >= 0 && selectedRowIndexes.contains(clickedRow)
        let shiftHeld = event.modifierFlags.contains(.shift)
        // 按下时窗口不在最前：本次点击可能是「从后台窗口拖文件出去」，先不置顶
        let delayedOrdering = orderingDelayed
        orderingDelayed = false
        dragDidStart = false
        defer { finishDelayedWindowOrdering(of: self, delayed: delayedOrdering, dragDidStart: dragDidStart) }

        // Windows 风格：按住 Shift 点击时，选中锚点到当前行的连续区间。
        // 自己实现而不依赖 AppKit 原生行为，避免自定义 mouseDown 干扰导致失效。
        if shiftHeld, clickedRow >= 0, let anchor = shiftAnchorRow {
            let low = min(anchor, clickedRow)
            let high = max(anchor, clickedRow)
            selectRowIndexes(IndexSet(low...high), byExtendingSelection: false)
            // Shift 点击不触发重命名
        } else {
            super.mouseDown(with: event)
            if clickedRow >= 0 && !shiftHeld {
                shiftAnchorRow = clickedRow
            }
        }

        guard clickedRow >= 0 else { return }
        if event.clickCount == 2 {
            onDoubleClickRow?(clickedRow)
        } else if event.clickCount == 1, !shiftHeld {
            onSingleClickRow?(clickedRow, wasSelected, point)
        }
    }

    override func rightMouseDown(with event: NSEvent) {
        onActivate?()
        if let onContextMenu {
            onContextMenu(event)
        } else {
            super.rightMouseDown(with: event)
        }
    }

    override func otherMouseDown(with event: NSEvent) {
        onActivate?()
        super.otherMouseDown(with: event)
    }
}

/// 不拦截鼠标的图标/文字子视图：让拖拽事件穿透到 NSCollectionView，
/// 否则 NSImageView / NSTextField 会吞掉 mouseDown/dragging 导致无法拖放。
private final class IconPassthroughImageView: NSImageView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}
private final class IconPassthroughTextField: NSTextField {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}
/// 选中态灰底等纯装饰视图：让点击穿透到 IconTileView，
/// 否则它会成为 hit-test 目标并吞掉未激活窗口的第一次点击。
private final class IconPassthroughView: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// 图标格子的底层视图：鼠标第一次落在未激活窗口里也直接接收事件，
/// 让“点击文件”在激活窗口的同时完成选中，而不是只激活窗口。
private final class IconTileView: NSView {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    /// 按在文件图标上时先不把本窗口抬到其他程序前面（Windows 的拖放手感），
    /// 松手由系统正常置顶；开始拖拽则保持目标窗口在前。
    override func shouldDelayWindowOrdering(for event: NSEvent) -> Bool {
        window?.isKeyWindow == false
    }
}

/// 列表单元格同理：点击时直接把事件交给 NSTableView 选中行。
private final class FileTableCellView: NSTableCellView {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func shouldDelayWindowOrdering(for event: NSEvent) -> Bool {
        window?.isKeyWindow == false
    }
}

/// 图标格子宽度：只比图标本身宽一点，避免放大图标后图标之间出现大片空白。
/// 文件名区域靠折行（1~4 行）容纳长名字，而不是把格子拉宽。
private func iconCellWidth(iconSize: CGFloat) -> CGFloat { iconSize + 20 }

/// 文件格子之间的横向 / 纵向间距。统一从这里取值，保证列数计算与
/// 网格布局的实际排布始终一致，缩放图标时不会错位。
/// 横向间距就是「文件间距」本身：格子左右各留 1pt 给选中灰底，
/// 所以相邻两个文件夹的灰底之间正好是 2pt + 文件间距。
private func fileSpacing() -> CGFloat { AppSettings.fileSpacing }
private func fileLineSpacing() -> CGFloat { AppSettings.fileSpacing / 3 }

/// 一行能放几列，以及「铺满一行」后实际使用的格子宽度与列间距。
/// 规则：先按文件间距算出最多能放几列；若差一点点就能多放一列（格子只需收窄 ≤4pt），
/// 就收窄格子多放一列，免得窄窗格右边空出一大截；最后把剩余宽度均分到列与列之间，
/// 让整行正好铺满窗格，同时保证列间距不小于设定的文件间距。
private struct IconGridMetrics {
    var columnCount: Int
    var cellWidth: CGFloat
    var columnGap: CGFloat
}

private func iconGridMetrics(width: CGFloat, cellWidth: CGFloat, spacing: CGFloat) -> IconGridMetrics {
    let inset: CGFloat = 8
    let available = max(0, width - inset * 2)
    let spacing = max(0, spacing)
    guard available > cellWidth else {
        return IconGridMetrics(columnCount: 1, cellWidth: max(1, min(cellWidth, available)), columnGap: 0)
    }
    var columns = max(1, Int(floor((available + spacing) / (cellWidth + spacing))))
    var effectiveWidth = cellWidth
    // 差一点点就能多一列：格子最多收窄 4pt 去凑，避免右侧留下大片空白
    let squeezedWidth = (available - spacing * CGFloat(columns)) / CGFloat(columns + 1)
    if squeezedWidth >= cellWidth - 4 {
        columns += 1
        effectiveWidth = squeezedWidth
    }
    let gap = columns > 1
        ? max(spacing, (available - effectiveWidth * CGFloat(columns)) / CGFloat(columns - 1))
        : 0
    return IconGridMetrics(columnCount: columns, cellWidth: effectiveWidth, columnGap: gap)
}

/// 图标网格布局：固定列宽的左对齐网格，整行铺满窗格宽度。
/// 不用 NSCollectionViewFlowLayout，是因为它会把这个行内剩余宽度摊到格子之间：
/// 「文件间距」设成 0 时格子之间仍留着十几点的空隙，而且末行格子会和上方的列错位。
final class IconGridLayout: NSCollectionViewLayout {
    /// 格子的标称宽度（收窄列宽时以此为上限）
    var itemWidth: CGFloat = 84
    /// 相邻格子之间的最小横向间距
    var horizontalSpacing: CGFloat = 0
    /// 行与行之间的纵向间距
    var verticalSpacing: CGFloat = 0
    var sectionInset = NSEdgeInsets(top: 6, left: 8, bottom: 8, right: 8)
    /// 每个格子的高度（同一行按最长文件名统一，由窗格按行计算）
    var itemHeightProvider: ((Int, CGFloat) -> CGFloat)?

    private var frames: [NSRect] = []
    private var size: NSSize = .zero
    /// 当前宽度下每行的列数，供行高计算复用
    private(set) var columnCount: Int = 1
    /// 当前宽度下格子的实际宽度（可能与标称宽度相差几 pt）
    private(set) var effectiveItemWidth: CGFloat = 84

    override func prepare() {
        super.prepare()
        guard let collectionView else {
            frames = []
            size = .zero
            return
        }
        let width = collectionView.bounds.width
        let count = collectionView.numberOfItems(inSection: 0)
        let metrics = iconGridMetrics(width: width, cellWidth: itemWidth, spacing: horizontalSpacing)
        columnCount = metrics.columnCount
        effectiveItemWidth = metrics.cellWidth
        let pitch = metrics.cellWidth + metrics.columnGap

        var heights = [CGFloat](repeating: 0, count: count)
        for item in 0..<count {
            heights[item] = max(1, itemHeightProvider?(item, metrics.cellWidth) ?? 0)
        }

        // NSCollectionView 是翻转坐标：y 从顶部往下累加
        var frames: [NSRect] = []
        frames.reserveCapacity(count)
        var y = sectionInset.top
        var index = 0
        while index < count {
            let rowEnd = min(index + columnCount, count)
            var rowHeight: CGFloat = 1
            for item in index..<rowEnd { rowHeight = max(rowHeight, heights[item]) }
            for item in index..<rowEnd {
                let column = CGFloat(item - index)
                frames.append(NSRect(x: sectionInset.left + column * pitch, y: y,
                                     width: metrics.cellWidth, height: heights[item]))
            }
            y += rowHeight + verticalSpacing
            index = rowEnd
        }
        self.frames = frames

        let contentHeight = count == 0 ? 0 : y - verticalSpacing + sectionInset.bottom
        // 内容不足一屏时按一屏高度给出，图标区下方的空白也能接收点击（取消选中）
        let visibleHeight = collectionView.enclosingScrollView?.contentView.bounds.height
            ?? collectionView.bounds.height
        size = NSSize(width: width, height: max(contentHeight, visibleHeight))
    }

    override var collectionViewContentSize: NSSize { size }

    override func layoutAttributesForElements(in rect: NSRect) -> [NSCollectionViewLayoutAttributes] {
        var result: [NSCollectionViewLayoutAttributes] = []
        for (item, frame) in frames.enumerated() where frame.intersects(rect) {
            let attributes = NSCollectionViewLayoutAttributes(forItemWith: IndexPath(item: item, section: 0))
            attributes.frame = frame
            result.append(attributes)
        }
        return result
    }

    override func layoutAttributesForItem(at indexPath: IndexPath) -> NSCollectionViewLayoutAttributes? {
        guard indexPath.item < frames.count else { return nil }
        let attributes = NSCollectionViewLayoutAttributes(forItemWith: indexPath)
        attributes.frame = frames[indexPath.item]
        return attributes
    }

    /// 宽度变化要重排列数；高度变化（进出全屏）要重算内容高度。
    /// 只看 origin 的纵向滚动不重排。
    override func shouldInvalidateLayout(forBoundsChange newBounds: NSRect) -> Bool {
        guard let collectionView else { return false }
        return abs(newBounds.width - collectionView.bounds.width) > 0.5
            || abs(newBounds.height - collectionView.bounds.height) > 0.5
    }
}

/// 复用同一个 cell 做文字测量：NSTextFieldCell 的排版结果与真正绘制时的折行完全一致，
/// 而 boundingRect 不会扣掉 cell 自己左右各 2pt 的绘制内边距，
/// 按 bounds 宽度量出来的行数会比实际少一行，最后一行就被裁掉。
private let iconNameMeasureCell: NSTextFieldCell = {
    let cell = NSTextFieldCell()
    cell.wraps = true
    cell.isScrollable = false
    cell.lineBreakMode = .byWordWrapping
    return cell
}()

/// 文件名在图标视图里单行占的高度（由 cell 实测，12pt 系统字体是 15pt）
private var iconMeasureLineHeights: [CGFloat: CGFloat] = [:]

/// NSTextField 画多行文字时上下各留 2pt：按行高算出的高度要再加 4pt，
/// 否则最后一行会被裁掉（45pt 高的框只画得出两行 15pt 的字）。
private let iconNameVerticalPadding: CGFloat = 4

private func iconNameLineHeight(_ font: NSFont) -> CGFloat {
    if let cached = iconMeasureLineHeights[font.pointSize] { return cached }
    iconNameMeasureCell.font = font
    iconNameMeasureCell.stringValue = "A"
    let height = iconNameMeasureCell
        .cellSize(forBounds: NSRect(x: 0, y: 0, width: 1000, height: 1000)).height
    let value = max(1, ceil(height))
    iconMeasureLineHeights[font.pointSize] = value
    return value
}

/// 计算文件名在给定宽度下需要几行：短名字只占一行，长名字最多四行。
/// labelWidth 传标签的实际宽度（格子宽度减去左右内边距），
/// 内部再扣掉 cell 的绘制内边距后测量，保证与绘制时的折行点一模一样。
private func iconNameLineCount(_ name: String, labelWidth: CGFloat, font: NSFont) -> Int {
    iconNameMeasureCell.font = font
    iconNameMeasureCell.stringValue = name
    let textWidth = max(8, labelWidth - 4)
    let height = iconNameMeasureCell
        .cellSize(forBounds: NSRect(x: 0, y: 0, width: textWidth, height: 10000)).height
    let lines = Int((height / iconNameLineHeight(font)).rounded())
    return min(4, max(1, lines))
}

/// 格子宽度 → 文件名标签宽度：标签左右各留 labelSideInset，避免文字贴到相邻格子
private func iconLabelWidth(cellWidth: CGFloat) -> CGFloat {
    max(20, cellWidth - IconCollectionViewItem.labelSideInset * 2)
}

/// 重命名框的高度：用 TextKit 按编辑框真实可用宽度排版，算出文字需要多高。
/// 编辑时文字在 NSTextView 里（左右各 5pt lineFragmentPadding），单元格上下再各留 2pt；
/// 用 boundingRect 手算在中英混排、长数字串里会少算一行，最后一行会被裁掉。
private func renameTextHeight(_ name: String, width: CGFloat, font: NSFont) -> CGFloat {
    let cellWidth = max(1, width - 4)          // 单元格左右内边距
    let storage = NSTextStorage(string: name, attributes: [.font: font])
    let container = NSTextContainer(size: NSSize(width: cellWidth, height: .greatestFiniteMagnitude))
    container.lineFragmentPadding = 5
    container.widthTracksTextView = false
    let manager = NSLayoutManager()
    manager.addTextContainer(container)
    storage.addLayoutManager(manager)
    manager.ensureLayout(for: container)
    let needed = manager.usedRect(for: container).height
    let lineHeight = ceil(font.pointSize * 1.32)
    return max(lineHeight, ceil(needed) + 2)
}

/// 输入框四边留出的最小内边距（只包住文字，不再撑出空白）
private let renameFieldPadding: CGFloat = 6

final class IconCollectionViewItem: NSCollectionViewItem {
    /// 图标 / 文件名在格子里的固定内边距，重命名框按同一套数值推算位置
    static let iconTopInset: CGFloat = 6
    static let iconLabelGap: CGFloat = 4
    static let labelSideInset: CGFloat = 2

    private let tileView = IconTileView()
    /// 选中态灰色背景：底边贴着文件名标签，不与整行格子等高
    private let selectionBackgroundView = IconPassthroughView()
    private let iconImageView = IconPassthroughImageView()
    private let nameLabel = IconPassthroughTextField(labelWithString: "")
    private var paneIndex: Int = 0
    /// 当前文件名 / 图标大小 / 字号：布局时据此重新计算行数与各子视图坐标
    private var currentName: String = ""
    private var currentIconSize: CGFloat = 64
    private var currentFontSize: CGFloat = 12

    override func loadView() {
        view = tileView

        selectionBackgroundView.wantsLayer = true
        selectionBackgroundView.layer?.cornerRadius = 6

        iconImageView.imageScaling = .scaleProportionallyUpOrDown
        nameLabel.font = NSFont.systemFont(ofSize: AppSettings.iconTextSize(for: paneIndex))
        nameLabel.alignment = .center
        // 短名字只占一行，长名字最多四行，按字符折行
        nameLabel.lineBreakMode = .byWordWrapping
        nameLabel.maximumNumberOfLines = 4
        nameLabel.cell?.wraps = true
        nameLabel.cell?.isScrollable = false
        // Finder 风格：选中态用带圆角的图层背景，而不是 NSTextField 的直角绘制背景
        nameLabel.wantsLayer = true
        nameLabel.layer?.cornerRadius = 4
        nameLabel.layer?.masksToBounds = true
        nameLabel.drawsBackground = false

        // 子视图一律手摆坐标：文件名标签的宽度必须和测量折行时用的宽度完全一致，
        // 交给 Auto Layout 时标签实际宽度会比约束值宽出几 pt，量出来的行数就少一行。
        for subview in [selectionBackgroundView, iconImageView, nameLabel] as [NSView] {
            subview.translatesAutoresizingMaskIntoConstraints = true
            tileView.addSubview(subview)
        }
    }

    override func viewDidLayout() {
        super.viewDidLayout()
        layoutTileSubviews()
    }

    /// 按格子当前尺寸摆放图标、文件名与选中灰底。
    /// 行数在这里重新计算：格子宽度一变（缩放图标、拖窄窗格、列数变化），
    /// 同一个名字需要的行数就跟着变，沿用旧行数会少画一行。
    private func layoutTileSubviews() {
        let bounds = view.bounds
        guard bounds.width > 0, bounds.height > 0 else { return }
        let font = NSFont.systemFont(ofSize: currentFontSize)
        let lineHeight = iconNameLineHeight(font)
        let icon = currentIconSize
        let labelWidth = max(20, bounds.width - Self.labelSideInset * 2)
        let labelTop = Self.iconTopInset + icon + Self.iconLabelGap
        let availableHeight = bounds.height - labelTop - 1
        // 行数以格子高度能装下的为上限，宁可末尾省略也不要压到下一行图标上
        let needed = iconNameLineCount(currentName, labelWidth: labelWidth, font: font)
        let capacity = max(1, Int(((availableHeight - iconNameVerticalPadding) / lineHeight).rounded(.down)))
        let lines = min(needed, capacity)
        applyLineSettings(lines: lines)

        let labelHeight = lineHeight * CGFloat(lines) + iconNameVerticalPadding
        let iconFrame = NSRect(x: (bounds.width - icon) / 2,
                               y: bounds.height - Self.iconTopInset - icon,
                               width: icon, height: icon)
        // 格子是非翻转坐标：文件名在图标下方
        let labelFrame = NSRect(x: (bounds.width - labelWidth) / 2,
                                y: iconFrame.minY - Self.iconLabelGap - labelHeight,
                                width: labelWidth, height: labelHeight)
        if iconImageView.frame != iconFrame { iconImageView.frame = iconFrame }
        if nameLabel.frame != labelFrame { nameLabel.frame = labelFrame }
        // 灰底只包住图标与文件名，左右各留 1pt：相邻格子的间距 + 2pt 就是两个灰底之间的距离
        let backgroundFrame = NSRect(x: 1, y: labelFrame.minY - 2,
                                     width: max(0, bounds.width - 2),
                                     height: bounds.height - 2 - (labelFrame.minY - 2))
        if selectionBackgroundView.frame != backgroundFrame { selectionBackgroundView.frame = backgroundFrame }
    }

    private func applyLineSettings(lines: Int) {
        if nameLabel.maximumNumberOfLines != lines {
            nameLabel.maximumNumberOfLines = lines
        }
        // 单行时用裁剪而不是折行：名字只超出零点几点时不能折成两行；
        // 四行仍放不下时按末尾省略显示，至少让用户看出还有内容。
        let mode: NSLineBreakMode = lines >= 4 ? .byTruncatingTail : (lines == 1 ? .byClipping : .byWordWrapping)
        if nameLabel.lineBreakMode != mode { nameLabel.lineBreakMode = mode }
        let wraps = lines > 1
        if nameLabel.cell?.wraps != wraps { nameLabel.cell?.wraps = wraps }
    }

    override var isSelected: Bool {
        didSet { updateHighlight() }
    }

    /// 拖拽悬停在本格（文件夹）上：按「被选中」的样子亮起来，松手后恢复
    var isDropTarget = false {
        didSet { if isDropTarget != oldValue { updateHighlight() } }
    }

    func configure(with item: FileItem, paneIndex: Int, cellWidth: CGFloat, iconSize: CGFloat) {
        self.paneIndex = paneIndex
        let textSize = AppSettings.iconTextSize(for: paneIndex)
        let font = NSFont.systemFont(ofSize: textSize)
        nameLabel.font = font
        iconImageView.image = item.thumbnail ?? item.icon
        nameLabel.stringValue = item.displayName
        // 行数不在这里定：格子宽度可能还会变（列数重排），统一在布局时按实际宽度重算
        currentName = item.displayName
        currentIconSize = iconSize
        currentFontSize = textSize
        view.needsLayout = true
        updateHighlight()
    }

    /// 缩略图异步生成完成后只替换这一格图片，不整体 reload，避免闪动与丢失滚动位置
    func applyThumbnail(_ image: NSImage) {
        guard isViewLoaded else { return }
        iconImageView.image = image
    }

    /// 文件名区域（转换到指定视图坐标），用于判断是否点在名字上 / 定位重命名输入框
    func nameLabelFrame(in ancestor: NSView) -> NSRect {
        guard isViewLoaded else { return .zero }
        return nameLabel.convert(nameLabel.bounds, to: ancestor)
    }

    private func updateHighlight() {
        guard isViewLoaded else { return }
        if isSelected || isDropTarget {
            // 参考 Finder：图标块用中性灰圆角高亮，底边与蓝色文件名标签对齐
            selectionBackgroundView.layer?.backgroundColor = NSColor.white.withAlphaComponent(0.10).cgColor
            // 文件名使用蓝色圆角标签 + 白字
            nameLabel.layer?.backgroundColor = NSColor.controlAccentColor.cgColor
            nameLabel.textColor = .white
        } else {
            selectionBackgroundView.layer?.backgroundColor = NSColor.clear.cgColor
            nameLabel.layer?.backgroundColor = NSColor.clear.cgColor
            nameLabel.textColor = .labelColor
        }
    }
}

/// 列表行：拖拽悬停在本行（文件夹）上时整行按「被选中」的样子亮起来，松手后恢复。
/// 直接用主题强调色铺底 + 白字，和系统选中态一致；不改选中集合，拖动不会打乱用户的选择。
private final class FileRowView: NSTableRowView {
    var isDropTarget = false {
        didSet { if isDropTarget != oldValue { applyDropAppearance() } }
    }

    override func drawBackground(in dirtyRect: NSRect) {
        super.drawBackground(in: dirtyRect)
        guard isDropTarget else { return }
        NSColor.controlAccentColor.setFill()
        bounds.fill()
    }

    /// 行视图被复用时要先复原文字颜色，否则下一行的文字会一直是白的
    override func prepareForReuse() {
        super.prepareForReuse()
        isDropTarget = false
        applyDropAppearance()
    }

    private func applyDropAppearance() {
        let color: NSColor = isDropTarget ? .white : .labelColor
        for field in textFields(in: self) { field.textColor = color }
        needsDisplay = true
    }

    private func textFields(in view: NSView) -> [NSTextField] {
        var result: [NSTextField] = []
        for subview in view.subviews {
            if let field = subview as? NSTextField { result.append(field) }
            result.append(contentsOf: textFields(in: subview))
        }
        return result
    }
}

final class PaneViewController: NSViewController, NSTableViewDataSource, NSTableViewDelegate, NSCollectionViewDataSource, NSCollectionViewDelegate, NSCollectionViewDelegateFlowLayout, NSTextFieldDelegate {
    weak var delegate: PaneDelegate?
    let index: Int

    private(set) var currentURL: URL
    private var viewMode: PaneViewMode
    private var sortKey: PaneSortKey
    private var sortAscending = true
    private var forcedSortKey: PaneSortKey?
    private var forcedAscending: Bool?
    private var isApplyingSortDescriptors = false
    private var items: [FileItem] = []
    private var displayedItems: [FileItem] = []
    private var loadGeneration = 0
    private var historyStack: [URL]
    private var historyIndex = 0
    private var searchText = ""
    /// 上次构造 FileItem 时的后缀名可见性，用于偏好翻转时重建显示名
    private var lastHideKnownExtensions = AppSettings.hideKnownExtensions

    private let containerView = PaneContainerView()
    private let headerView = NSView()
    let toolbarView = NSView()
    private let navGroupView = NSView()
    private var backButton = NSButton()
    private var forwardButton = NSButton()
    private let titleLabel = NSTextField(labelWithString: "")
    private let pathCopyButton = TooltipButton(frame: .zero)
    private let searchField = NSSearchField()
    private let actionGroupView = NSView()
    private var actionButtons: [NSButton] = []
    private var iconModeButton = NSButton()
    private var listModeButton = NSButton()
    private var upButton = NSButton()
    private var sortButton = NSButton()
    private var newFolderButton = NSButton()
    private var trashButton = NSButton()
    private var terminalButton = NSButton()
    private var searchButton = NSButton()
    private var hiddenButton = NSButton()
    private var moreButton = NSButton()
    private var defaultPathButton = NSButton()
    private let pathBarView = PathBarView()
    private let pathControl = PanePathControl()
    private var pathMenuButton = NSButton()
    private let pathEditField = PathBashField()
    private var isPathBarEditing = false
    private var inlineRenameField: InlineRenameField?
    private var inlineRenameURL: URL?
    /// 列表视图编辑时暂时隐藏的原始文件名标签，避免与输入框文字重影
    private var inlineRenameOriginalLabel: NSTextField?
    /// 滚动时重定位重命名框
    private var renameBoundsObserver: NSObjectProtocol?
    /// 重命名框固定顶边与宽度；输入文字变化时只调整高度，保持与原文件名重叠
    private var inlineRenameTop: CGFloat = 0
    private var inlineRenameLeft: CGFloat = 0
    private var inlineRenameWidth: CGFloat = 0
    private var inlineRenameFont: NSFont = NSFont.systemFont(ofSize: 13)
    /// 上次点击文件的时间，用于识别“隔一小会儿再点一次文件名”的重命名手势
    private var lastClickMoment = Date.distantPast
    private let backgroundImageView = NSImageView()
    private let scrollView = PaneScrollView()
    private let tableView = PaneTableView()
    private let collectionView = IconCollectionView(frame: .zero)
    private let statusLabel = NSTextField(labelWithString: "")
    /// 状态栏右侧：选中单个文件时显示该文件大小，否则显示当前目录内所有非文件夹文件的总大小
    private let sizeStatusLabel = NSTextField(labelWithString: "")
    private var isActivePane = false
    private var lastWallpaperSize: NSSize = .zero
    private var lastGridWidth: CGFloat = 0
    /// 列表窗格宽度，变化时重算列宽（名称列吃掉剩余宽度）
    private var lastListPaneWidth: CGFloat = 0
    private var isApplyingColumnLayout = false
    /// 后台自动刷新：每 2 秒检查当前目录的修改时间，变化了才重新加载
    private var autoRefreshTimer: Timer?
    private var lastDirectoryStamp: Date?
    /// 整窗壁纸是否生效（生效时窗格背景透明，直接透出底层壁纸）
    private var workspaceWallpaperActive = false

    private let itemIdentifier = NSUserInterfaceItemIdentifier("IconItem")

    init(index: Int, url: URL) {
        self.index = index
        self.currentURL = url
        self.viewMode = AppSettings.viewModes()[index]
        self.sortKey = AppSettings.sortKeys()[index]
        self.historyStack = [url]
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func loadView() {
        containerView.frame = NSRect(x: 0, y: 0, width: 1280, height: 760)
        view = containerView
        containerView.pane = self
        containerView.enableFileDrop()
    }

    override func viewDidLoad() {

        super.viewDidLoad()
        buildUI()
        applyViewMode()
        applyAppearanceSettings()
        navigate(to: currentURL, addToHistory: false)
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(applyAppearanceSettings),
            name: .xspaceAppearanceChanged,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(screenshotSaved(_:)),
            name: .xspaceScreenshotSaved,
            object: nil
        )
        startAutoRefresh()
    }

    // MARK: - 后台自动刷新

    private func startAutoRefresh() {
        autoRefreshTimer?.invalidate()
        let timer = Timer(timeInterval: 2, repeats: true) { [weak self] _ in
            self?.autoRefreshIfNeeded()
        }
        // 窗口菜单/弹出面板等 run loop 模式下也照常刷新
        RunLoop.main.add(timer, forMode: .common)
        autoRefreshTimer = timer
    }

    private func directoryStamp(_ url: URL) -> Date? {
        (try? FileManager.default.attributesOfItem(atPath: url.path)[.modificationDate]) as? Date
    }

    private func autoRefreshIfNeeded() {
        // 正在输入/编辑时不打断用户；窗口隐藏时也无需刷新
        guard view.window?.isVisible == true,
              inlineRenameField == nil,
              !isPathBarEditing else { return }
        let stamp = directoryStamp(currentURL)
        guard stamp != lastDirectoryStamp else { return }
        lastDirectoryStamp = stamp
        refresh()
    }

    @objc private func screenshotSaved(_ notification: Notification) {
        guard let url = notification.object as? URL else { return }
        statusLabel.stringValue = L("截图已保存：\(url.lastPathComponent)")
    }

    deinit {
        autoRefreshTimer?.invalidate()
        autoRefreshTimer = nil
        if let renameBoundsObserver { NotificationCenter.default.removeObserver(renameBoundsObserver) }
        NotificationCenter.default.removeObserver(self)
    }

    // MARK: - 界面搭建

    private func buildUI() {
        containerView.wantsLayer = true
        containerView.layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor

        // 窗格内只保留路径栏；功能工具栏统一放在全局工具栏中，由 MainViewController 托管
        headerView.frame = NSRect(x: 0, y: 0, width: view.bounds.width, height: 38)
        headerView.autoresizingMask = []
        headerView.wantsLayer = true
        headerView.layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor
        containerView.addSubview(headerView)

        // 全局工具栏：左侧前进/后退 + 标题，右侧功能按钮组
        toolbarView.wantsLayer = true
        toolbarView.layer?.cornerRadius = 8
        toolbarView.layer?.borderWidth = 1
        toolbarView.layer?.borderColor = NSColor.clear.cgColor

        navGroupView.wantsLayer = true
        navGroupView.layer?.backgroundColor = NSColor.quaternaryLabelColor.withAlphaComponent(0.20).cgColor
        navGroupView.layer?.cornerRadius = 7
        toolbarView.addSubview(navGroupView)

        backButton = makeToolbarButton(symbol: "chevron.left", toolTip: L("返回历史"), action: #selector(goBack))
        forwardButton = makeToolbarButton(symbol: "chevron.right", toolTip: L("前进历史"), action: #selector(goForward))
        navGroupView.addSubview(backButton)
        navGroupView.addSubview(forwardButton)

        titleLabel.font = NSFont.systemFont(ofSize: 13, weight: .semibold)
        titleLabel.textColor = .labelColor
        titleLabel.isBezeled = false
        titleLabel.drawsBackground = false
        titleLabel.lineBreakMode = .byTruncatingMiddle
        toolbarView.addSubview(titleLabel)

        searchField.placeholderString = L("搜索当前文件夹")
        searchField.font = NSFont.systemFont(ofSize: 12)
        searchField.target = self
        searchField.action = #selector(searchChanged(_:))
        searchField.isHidden = true
        toolbarView.addSubview(searchField)

        actionGroupView.wantsLayer = true
        actionGroupView.layer?.backgroundColor = NSColor.quaternaryLabelColor.withAlphaComponent(0.20).cgColor
        actionGroupView.layer?.cornerRadius = 7
        toolbarView.addSubview(actionGroupView)

        iconModeButton = makeToolbarButton(symbol: "square.grid.2x2", toolTip: L("图标视图"), action: #selector(switchToIconMode))
        listModeButton = makeToolbarButton(symbol: "list.bullet", toolTip: L("列表视图"), action: #selector(switchToListMode))
        upButton = makeToolbarButton(symbol: "arrow.up", toolTip: L("上层目录"), action: #selector(goUp))
        sortButton = makeToolbarButton(symbol: "arrow.up.arrow.down", toolTip: L("排序方式"), action: #selector(showSortMenu(_:)))
        newFolderButton = makeToolbarButton(symbol: "folder.badge.plus", toolTip: L("新建文件夹"), action: #selector(newFolder))
        trashButton = makeToolbarButton(symbol: "trash", toolTip: L("移到废纸篓"), action: #selector(trashSelected))
        terminalButton = makeToolbarButton(symbol: "terminal", toolTip: L("在终端打开"), action: #selector(openInTerminal))
        searchButton = makeToolbarButton(symbol: "magnifyingglass", toolTip: L("搜索"), action: #selector(toggleSearch))
        hiddenButton = makeToolbarButton(symbol: "eye.slash", toolTip: L("显示/隐藏隐藏文件"), action: #selector(toggleHiddenFiles))
        moreButton = makeToolbarButton(symbol: "ellipsis.circle", toolTip: L("更多操作"), action: #selector(showMoreMenu(_:)))
        defaultPathButton = makeToolbarButton(symbol: "pin", toolTip: L("设为默认路径"), action: #selector(setAsDefaultPath))

        // 显示顺序：功能按钮 → 隐藏 → 搜索 → 更多操作（最右）。
        // 窄窗格时优先隐藏中间的功能按钮，末尾三个（隐藏/搜索/更多）始终保留。
        actionButtons = [iconModeButton, listModeButton, sortButton, defaultPathButton,
                         upButton, newFolderButton, trashButton, terminalButton,
                         hiddenButton, searchButton, moreButton]
        actionButtons.forEach { actionGroupView.addSubview($0) }

        // 标题显示当前目录绝对路径；透明按钮覆盖在标题上，点击即复制该路径
        pathCopyButton.bezelStyle = .inline
        pathCopyButton.isBordered = false
        pathCopyButton.title = ""
        pathCopyButton.target = self
        pathCopyButton.action = #selector(copyPathFromTitle)
        pathCopyButton.tooltipText = L("点击复制当前目录绝对路径")
        toolbarView.addSubview(pathCopyButton)

        // 第二行：当前窗格路径面包屑
        pathBarView.wantsLayer = true
        pathBarView.layer?.cornerRadius = 7
        pathBarView.layer?.borderWidth = 1
        pathBarView.layer?.borderColor = NSColor.separatorColor.cgColor
        pathBarView.layer?.backgroundColor = NSColor.controlBackgroundColor.withAlphaComponent(0.45).cgColor
        headerView.addSubview(pathBarView)

        pathControl.font = NSFont.systemFont(ofSize: 12)
        pathControl.target = self
        pathControl.action = #selector(pathControlClicked(_:))
        pathBarView.addSubview(pathControl)
        pathBarView.toolTip = L("点击路径栏空白处：切换成 bash 格式路径，可框选或 ⌘C 复制")
        pathBarView.onEmptyAreaClick = { [weak self] in self?.showBashPath() }

        // 面包屑不显示时，这一行变成等宽 monospace 的 bash 路径，可直接框选 / ⌘C
        pathEditField.font = NSFont.monospacedSystemFont(ofSize: 11.5, weight: .regular)
        pathEditField.isEditable = true
        pathEditField.isSelectable = true
        pathEditField.isBezeled = false
        pathEditField.drawsBackground = true
        pathEditField.backgroundColor = NSColor.textBackgroundColor
        pathEditField.textColor = .labelColor
        pathEditField.focusRingType = .none
        pathEditField.wantsLayer = true
        pathEditField.layer?.cornerRadius = 5
        pathEditField.layer?.borderWidth = 1
        pathEditField.layer?.borderColor = NSColor.controlAccentColor.withAlphaComponent(0.75).cgColor
        pathEditField.target = self
        pathEditField.action = #selector(pathEditFieldCommitted(_:))
        pathEditField.onEscape = { [weak self] in self?.pathEditFieldCancelled() }
        pathEditField.isHidden = true
        pathBarView.addSubview(pathEditField)

        pathMenuButton = makeToolbarButton(symbol: "ellipsis", toolTip: L("路径操作"), action: #selector(showPathMenu(_:)))
        pathBarView.addSubview(pathMenuButton)

        backgroundImageView.frame = view.bounds
        backgroundImageView.imageScaling = .scaleAxesIndependently
        backgroundImageView.isHidden = true
        containerView.addSubview(backgroundImageView)

        scrollView.frame = NSRect(x: 0, y: 18, width: view.bounds.width, height: max(0, view.bounds.height - 90))
        scrollView.pane = self
        scrollView.autoresizingMask = []
        scrollView.hasVerticalScroller = true
        // 列表列宽 / 图标网格都按可见区宽度自适应，内容永远不会横向溢出；
        // 开启横向滚动条只会在状态栏上方凭空冒出一条滚动条（鼠标靠近时显示、点击后变粗）。
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.borderType = .noBorder
        scrollView.drawsBackground = false
        scrollView.backgroundColor = .clear
        containerView.addSubview(scrollView)
        // 滚动时重命名框要跟着原文件走，否则会停在旧位置
        scrollView.contentView.postsBoundsChangedNotifications = true
        renameBoundsObserver = NotificationCenter.default.addObserver(
            forName: NSView.boundsDidChangeNotification,
            object: scrollView.contentView,
            queue: .main
        ) { [weak self] _ in
            self?.refreshInlineRenameFrame()
        }

        statusLabel.font = NSFont.systemFont(ofSize: 10)
        statusLabel.textColor = .secondaryLabelColor
        statusLabel.autoresizingMask = []
        containerView.addSubview(statusLabel)

        sizeStatusLabel.font = NSFont.systemFont(ofSize: 10)
        sizeStatusLabel.textColor = .secondaryLabelColor
        sizeStatusLabel.alignment = .right
        sizeStatusLabel.autoresizingMask = []
        containerView.addSubview(sizeStatusLabel)

        configureTableView()
        configureCollectionView()
        applyViewMode()

        // 保证工具栏和状态栏始终盖在滚动区域之上
        containerView.addSubview(headerView)
        containerView.addSubview(statusLabel)
        containerView.addSubview(sizeStatusLabel)
        headerView.translatesAutoresizingMaskIntoConstraints = true
        toolbarView.translatesAutoresizingMaskIntoConstraints = true
        pathBarView.translatesAutoresizingMaskIntoConstraints = true
        scrollView.translatesAutoresizingMaskIntoConstraints = true
        statusLabel.translatesAutoresizingMaskIntoConstraints = true
        sizeStatusLabel.translatesAutoresizingMaskIntoConstraints = true
    }

    private func makeToolbarButton(symbol: String, toolTip: String, action: Selector) -> NSButton {
        let button = PaneToolbarButton(frame: NSRect(x: 0, y: 0, width: 26, height: 26))
        button.bezelStyle = .regularSquare
        button.isBordered = false
        button.image = Symbol.image(symbol, fallback: "NSActionTemplate")
        button.imagePosition = .imageOnly
        button.contentTintColor = .labelColor
        button.target = self
        button.action = action
        button.tooltipText = toolTip
        button.wantsLayer = true
        button.layer?.cornerRadius = 5
        button.onPress = { [weak self] in self?.activate() }
        return button
    }

    private func setActionButton(_ button: NSButton, highlighted: Bool) {
        button.layer?.backgroundColor = highlighted
            ? NSColor.controlAccentColor.withAlphaComponent(0.34).cgColor
            : NSColor.clear.cgColor
        button.contentTintColor = highlighted ? .controlAccentColor : .labelColor
    }

    /// contentView.bounds 的 origin 是当前滚动位置，不能直接拿来当 documentView 的 frame：
    /// 窗口尺寸变化（尤其是进出全屏）时若带着非零滚动偏移写回 frame，随后滚动位置被夹回 0，
    /// 文档视图就会停在 y=偏移处——顶部出现一条空白，且那一块点不到任何文件。
    /// documentView 的 frame origin 必须始终是 (0, 0)，滚动只由 clipView 的 bounds 负责。
    private func fitDocumentView(_ document: NSView, minimumHeight: CGFloat = 0) {
        let visible = scrollView.contentView.bounds
        let frame = NSRect(x: 0, y: 0,
                           width: visible.width,
                           height: max(visible.height, minimumHeight))
        if document.frame != frame { document.frame = frame }
    }

    private func configureTableView() {
        fitDocumentView(tableView)
        tableView.onActivate = { [weak self] in self?.activate() }
        tableView.onDoubleClickRow = { [weak self] row in self?.openItem(at: row) }
        tableView.onSingleClickRow = { [weak self] row, wasSelected, _ in
            self?.handleRowRepeatClick(row: row, wasSelected: wasSelected)
        }
        tableView.onContextMenu = { [weak self] event in
            guard let self else { return }
            let point = self.tableView.convert(event.locationInWindow, from: nil)
            let row = self.tableView.row(at: point)
            let onBlank = row < 0
            if row >= 0, !self.tableView.selectedRowIndexes.contains(row) {
                self.tableView.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
            } else if row < 0 {
                self.tableView.deselectAll(nil)
            }
            let screenPoint = self.view.window?.convertPoint(toScreen: event.locationInWindow) ?? event.locationInWindow
            self.popUpContextMenu(self.contextMenu(onBlank: onBlank), at: screenPoint)
        }
        tableView.style = .plain
        tableView.rowHeight = max(24, AppSettings.textSize(for: index) + 12)
        tableView.usesAlternatingRowBackgroundColors = false
        tableView.backgroundColor = .clear
        tableView.allowsMultipleSelection = true
        tableView.dataSource = self
        tableView.delegate = self
        tableView.target = self
        // 列被拖动换位置或拖动列边界改宽度后，AppKit 不会重新布局单元格内的子视图。
        // 收到通知后立刻校正可见单元格，避免文件名与修改日期等文字跨列重叠。
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(tableViewColumnsDidChange(_:)),
            name: NSTableView.columnDidMoveNotification,
            object: tableView
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(tableViewColumnsDidChange(_:)),
            name: NSTableView.columnDidResizeNotification,
            object: tableView
        )
        tableView.registerForDraggedTypes([.fileURL])
        tableView.pane = self
        tableView.setDraggingSourceOperationMask([.move, .copy], forLocal: true)
        tableView.setDraggingSourceOperationMask(.copy, forLocal: false)

        let sortHeader = SortAwareTableHeaderView(frame: NSRect(x: 0, y: 0, width: 0, height: 24))
        sortHeader.onHeaderClick = { [weak self] columnIndex, _ in
            guard let self,
                  columnIndex < self.tableView.tableColumns.count,
                  let key = PaneSortKey(rawValue: self.tableView.tableColumns[columnIndex].identifier.rawValue) else { return }
            self.forcedSortKey = key
            // 单击表头：同一列在递增/递减间交替；切换到别的列时从递增开始。
            self.forcedAscending = self.sortKey == key ? !self.sortAscending : true
        }
        tableView.headerView = sortHeader

        let definitions: [(String, String, CGFloat)] = [
            ("name", L("名称"), 460), ("modified", L("修改日期"), 127), ("kind", L("类型"), 100), ("size", L("大小"), 85)
        ]
        for (key, title, width) in definitions {
            let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(key))
            column.title = title
            column.width = width
            column.minWidth = key == "name" ? 300 : (key == "modified" ? 30 : 60)
            column.sortDescriptorPrototype = NSSortDescriptor(key: key, ascending: true)
            tableView.addTableColumn(column)
        }
        // 列宽由 updateListColumnWidthsIfNeeded 按窗格宽度统一计算，禁用 AppKit 自动分配
        tableView.columnAutoresizingStyle = .noColumnAutoresizing
        tableView.sortDescriptors = [NSSortDescriptor(key: sortKey.rawValue, ascending: true)]
    }

    /// 列表列宽随窗格宽度自适应：
    /// - 窄窗格只显示「名称 + 修改日期」，名称列占满剩余宽度（默认窗口大小）；
    /// - 中等宽度追加「类型」；宽窗格显示全部四列（窗口最大化）。
    /// 除名称外的列保持固定宽度，名称列吃掉所有剩余空间，避免默认大小下名称列过宽、其他列被挤出可视区。
    private func updateListColumnWidthsIfNeeded(force: Bool = false) {
        guard viewMode == .list else { return }
        let width = tableView.bounds.width
        guard width > 100 else { return }
        if !force, abs(width - lastListPaneWidth) <= 1 { return }
        lastListPaneWidth = width

        let columns = tableView.tableColumns
        guard let name = columns.first(where: { $0.identifier.rawValue == "name" }),
              let modified = columns.first(where: { $0.identifier.rawValue == "modified" }),
              let kind = columns.first(where: { $0.identifier.rawValue == "kind" }),
              let size = columns.first(where: { $0.identifier.rawValue == "size" }) else { return }

        // 阈值按逻辑点估算：454pt 左右的双列窗格、693pt 左右的四列窗格
        let showKind = width >= 560
        let showSize = width >= 640

        isApplyingColumnLayout = true
        kind.isHidden = !showKind
        size.isHidden = !showSize
        modified.width = 127
        kind.width = 100
        size.width = 85
        let fixed = modified.width + (showKind ? kind.width : 0) + (showSize ? size.width : 0)
        // 预留垂直滚动条宽度，避免最大化后最右侧的“大小”列被裁掉；
        // 最大化（四列）布局下再把“名称”列累计收窄 37pt（5 + 7 + 10 + 15）。
        // 所有布局统一再收窄 15pt，让名称列右端与后面的列留出一点间距。
        let maximizedNameReduction: CGFloat = showSize ? 37 : 0
        name.width = max(220, width - fixed - 16 - 15 - maximizedNameReduction)
        isApplyingColumnLayout = false

        tableView.enumerateAvailableRowViews { rowView, _ in
            for columnIndex in tableView.tableColumns.indices {
                guard let cell = rowView.view(atColumn: columnIndex) as? NSTableCellView else { continue }
                layoutFileCellText(cell)
            }
        }
        tableView.needsDisplay = true
    }

    /// 列顺序 / 列宽变化后，按单元格当前实际宽度重排文本，立即消除跨列重叠。
    @objc private func tableViewColumnsDidChange(_ notification: Notification) {
        guard viewMode == .list, !isApplyingColumnLayout else { return }
        tableView.enumerateAvailableRowViews { rowView, _ in
            for columnIndex in tableView.tableColumns.indices {
                guard let cell = rowView.view(atColumn: columnIndex) as? NSTableCellView else { continue }
                layoutFileCellText(cell)
            }
        }
        tableView.needsDisplay = true
    }

    /// 文本域随单元格一起伸缩；左边距由是否显示图标决定，宽度按当前单元格实际宽度计算。
    private func layoutFileCellText(_ cell: NSTableCellView) {
        let left: CGFloat = cell.imageView?.image == nil ? 6 : 26
        let width = max(20, cell.bounds.width - left - 4)
        cell.textField?.frame = NSRect(x: left, y: 3, width: width, height: max(18, cell.bounds.height - 6))
    }

    /// 当前窗格实际使用的图标大小（取设置里的值）
    private var currentIconSize: CGFloat { AppSettings.iconSize(for: index) }

    /// 图标格子：宽度固定为「图标 + 少量文字边距」，剩余宽度按列间距均分铺满一行。
    /// 高度 = 图标 + 图标与文字间距 + 文件名行数（1~4）行高 + 上下留白。
    /// 同一行所有格子用行内最长文件名所需的高度；行与行之间再留固定间距，
    /// 所以名字短的那几行图标会更紧凑。
    private func iconCellSize(lines: Int = 1) -> NSSize {
        let iconSize = currentIconSize
        let lineHeight = iconNameLineHeight(NSFont.systemFont(ofSize: AppSettings.iconTextSize(for: index)))
        let cellHeight = 4 + iconSize + 4 + (lineHeight * CGFloat(lines) + iconNameVerticalPadding) + 6
        return NSSize(width: iconCellWidth(iconSize: iconSize), height: cellHeight)
    }

    /// 当前窗格宽度下每行能排几个图标；与 IconGridLayout 用同一套算法，
    /// 保证按行统计行高与实际排布完全一致。
    private func iconGridColumnCount() -> Int {
        let cellWidth = iconCellWidth(iconSize: currentIconSize)
        return iconGridMetrics(width: max(0, collectionView.bounds.width),
                               cellWidth: cellWidth, spacing: fileSpacing()).columnCount
    }

    /// 取某一行中最长文件名所需的行数（1~4），整行共用该高度。
    /// 每行高度只由本行内容决定，下一行与本行之间再留固定的 fileLineSpacing，
    /// 所以文件名短的行会更紧凑，不会因为别处有四五行的名字而被整体撑开。
    /// cellWidth 传布局实际使用的格子宽度（铺满一行时可能比标称宽度窄几 pt）。
    private func iconRowLineCount(forItemAt item: Int, cellWidth: CGFloat) -> Int {
        // 必须用「布局实际排出来的列数」分行：按标称列宽重算可能少一列，
        // 于是同一行的文件被算成两行、行高只留一行，第二行文件名就被裁掉。
        let columns = (collectionView.collectionViewLayout as? IconGridLayout)?.columnCount
            ?? iconGridColumnCount()
        let rowStart = item - item % columns
        let rowEnd = min(rowStart + columns, displayedItems.count)
        let font = NSFont.systemFont(ofSize: AppSettings.iconTextSize(for: index))
        let labelWidth = iconLabelWidth(cellWidth: cellWidth)
        var lines = 1
        for i in rowStart..<rowEnd {
            lines = max(lines, iconNameLineCount(displayedItems[i].displayName, labelWidth: labelWidth, font: font))
        }
        return lines
    }

    /// 把当前图标大小 / 文件间距同步到网格布局
    private func updateGridLayout(_ layout: IconGridLayout) {
        layout.itemWidth = iconCellWidth(iconSize: currentIconSize)
        layout.horizontalSpacing = max(0, fileSpacing())
        layout.verticalSpacing = max(0, fileLineSpacing())
        layout.sectionInset = NSEdgeInsets(top: 6, left: 8, bottom: 8, right: 8)
    }

    /// 布局当前实际使用的格子宽度：图标与文件名按这个宽度折行，避免与格子对不上
    private var effectiveIconCellWidth: CGFloat {
        let nominal = iconCellWidth(iconSize: currentIconSize)
        guard let layout = collectionView.collectionViewLayout as? IconGridLayout,
              layout.effectiveItemWidth > 0 else { return nominal }
        return layout.effectiveItemWidth
    }

    private func configureCollectionView() {
        let layout = IconGridLayout()
        layout.itemHeightProvider = { [weak self] item, cellWidth in
            guard let self, item < self.displayedItems.count else { return 0 }
            return self.iconCellSize(lines: self.iconRowLineCount(forItemAt: item, cellWidth: cellWidth)).height
        }
        updateGridLayout(layout)
        collectionView.collectionViewLayout = layout
        collectionView.dataSource = self
        collectionView.delegate = self
        collectionView.pane = self
        collectionView.isSelectable = true
        collectionView.allowsMultipleSelection = true
        collectionView.allowsEmptySelection = true
        collectionView.backgroundColors = [.clear]
        collectionView.register(IconCollectionViewItem.self, forItemWithIdentifier: itemIdentifier)
        // 既要当拖动源也要当落点：落点走集合视图自己的 validateDrop / acceptDrop，
        // 自己拖自己的情况由 draggingSession(_:endedAt:) 兜底（见 completeDropInsidePane）。
        collectionView.registerForDraggedTypes([.fileURL])
        collectionView.setDraggingSourceOperationMask([.move, .copy], forLocal: true)
        collectionView.setDraggingSourceOperationMask(.copy, forLocal: false)
        collectionView.onDoubleClickItem = { [weak self] indexPath in self?.openItem(at: indexPath.item) }
        collectionView.onSingleClickItem = { [weak self] indexPath, wasSelected, point in
            self?.handleItemRepeatClick(indexPath: indexPath, wasSelected: wasSelected, point: point)
        }
        collectionView.onActivate = { [weak self] in self?.activate() }
        collectionView.onSelectionChanged = { [weak self] in self?.refreshStatus() }
        collectionView.onContextMenu = { [weak self] event in
            guard let self else { return }
            let point = self.collectionView.convert(event.locationInWindow, from: nil)
            let indexPath = self.collectionView.indexPathForItem(at: point)
            let onBlank = indexPath == nil
            if let indexPath {
                if !self.collectionView.selectionIndexes.contains(indexPath.item) {
                    self.collectionView.selectItems(at: [indexPath], scrollPosition: [])
                }
            } else {
                self.collectionView.deselectAll(nil)
            }
            let screenPoint = self.view.window?.convertPoint(toScreen: event.locationInWindow) ?? event.locationInWindow
            self.popUpContextMenu(self.contextMenu(onBlank: onBlank), at: screenPoint)
        }
    }

    private func applyViewMode() {
        let isList = viewMode == .list
        if isList {
            collectionView.removeFromSuperview()
            scrollView.documentView = tableView
            fitDocumentView(tableView)
            lastListPaneWidth = 0
            updateListColumnWidthsIfNeeded(force: true)
            tableView.reloadData()
        } else {
            tableView.removeFromSuperview()
            scrollView.documentView = collectionView
            fitDocumentView(collectionView,
                            minimumHeight: collectionView.collectionViewLayout?.collectionViewContentSize.height ?? 0)
            collectionView.reloadData()
        }
        sizeStatusLabel.isHidden = isList
        setActionButton(iconModeButton, highlighted: !isList)
        setActionButton(listModeButton, highlighted: isList)
        setActionButton(hiddenButton, highlighted: AppSettings.showHiddenFiles)
        refreshStatus()
    }

    /// 设置的修饰键 + 滚轮调整当前窗格图标大小（40-256），实时生效并持久化
    func adjustIconSize(by delta: CGFloat) {
        let current = AppSettings.iconSize(for: index)
        let step: CGFloat = delta >= 0 ? 6 : -6
        let next = min(256, max(40, current + step))
        guard next != current else { return }
        AppSettings.setIconSize(next, for: index)
        NotificationCenter.default.post(name: .xspaceAppearanceChanged, object: nil)
    }

    @objc func applyAppearanceSettings() {
        if let layout = collectionView.collectionViewLayout as? IconGridLayout {
            updateGridLayout(layout)
            layout.invalidateLayout()
        }
        tableView.rowHeight = max(24, AppSettings.textSize(for: index) + 12)
        // 显示名（后缀名可见性）随偏好变化，需重建 FileItem 才能生效；
        // 仅在偏好真的翻转时重建，避免每次外观调整（字号 / 壁纸）都重复构造。
        if lastHideKnownExtensions != AppSettings.hideKnownExtensions {
            lastHideKnownExtensions = AppSettings.hideKnownExtensions
            items = items.map { FileItem(url: $0.url) }
            applyFilterAndSort()
        } else {
            collectionView.reloadData()
            tableView.reloadData()
        }
        DispatchQueue.main.async { [weak self] in self?.refreshInlineRenameFrame() }
        updateWallpaper()
    }

    /// 单窗格壁纸由窗格自己渲染；整窗共享壁纸由 MainViewController 铺在窗口底层，
    /// 此时窗格背景透明，直接透出同一张图，不再做局部裁切。
    private func updateWallpaper() {
        if let panePath = AppSettings.paneWallpaperPath(for: index), !panePath.isEmpty {
            let blur = AppSettings.paneWallpaperBlur(for: index)
            let mode = AppSettings.paneWallpaperMode(for: index)
            backgroundImageView.image = WallpaperRenderer.image(
                path: panePath, blur: blur, mode: mode,
                size: NSRect(x: 0, y: 0, width: max(1, view.bounds.width), height: max(1, view.bounds.height)).size
            )
            backgroundImageView.isHidden = backgroundImageView.image == nil
        } else {
            backgroundImageView.image = nil
            backgroundImageView.isHidden = true
        }
        lastWallpaperSize = view.bounds.size
        updatePaneBackground()
    }

    /// 由整窗壁纸状态决定窗格是否透明：透明后窗格的图标/文件列表区域直接显示底层壁纸
    func setWorkspaceWallpaperActive(_ active: Bool) {
        guard workspaceWallpaperActive != active else { return }
        workspaceWallpaperActive = active
        updatePaneBackground()
    }

    /// 窗格有独立壁纸时保持不透明；否则在整窗壁纸生效时变透明
    private func updatePaneBackground() {
        let hasOwnWallpaper = !(AppSettings.paneWallpaperPath(for: index) ?? "").isEmpty
        let transparent = workspaceWallpaperActive && !hasOwnWallpaper
        containerView.layer?.backgroundColor = (transparent ? NSColor.clear : NSColor.windowBackgroundColor).cgColor
    }

    override func viewDidLayout() {
        super.viewDidLayout()
        let w = view.bounds.width
        let h = view.bounds.height

        backgroundImageView.frame = NSRect(x: 0, y: 0, width: w, height: h)
        if abs(w - lastWallpaperSize.width) > 1 || abs(h - lastWallpaperSize.height) > 1 {
            updateWallpaper()
        }
        headerView.frame = NSRect(x: 0, y: h - 38, width: w, height: 38)
        pathBarView.frame = NSRect(x: 8, y: 5, width: max(0, w - 16), height: 26)

        pathMenuButton.frame = NSRect(x: max(0, pathBarView.bounds.width - 28), y: 0, width: 24, height: 26)
        pathControl.frame = NSRect(x: 6, y: 0,
                                   width: max(60, pathBarView.bounds.width - 40), height: 26)
        if isPathBarEditing {
            pathEditField.frame = pathControl.frame.insetBy(dx: 0, dy: 2)
        }

        layoutToolbarContent()

        statusLabel.frame = NSRect(x: 10, y: 2, width: max(0, w - 20), height: 14)
        sizeStatusLabel.frame = statusLabel.frame
        scrollView.frame = NSRect(x: 0, y: 18, width: w, height: max(0, h - 56))

        if viewMode == .list {
            // 文档视图宽度必须取「滚动视图可见区（clip view）」，用 scrollView.bounds
            // 会把传统滚动条那 15pt 也算进去，内容比可见区宽，右侧一列会被裁掉。
            fitDocumentView(tableView)
            updateListColumnWidthsIfNeeded()
        } else {
            fitDocumentView(collectionView,
                            minimumHeight: collectionView.collectionViewLayout?.collectionViewContentSize.height ?? 0)
            // 窗格宽度变化后重新计算列数，让每一行尽量排满
            let gridWidth = collectionView.bounds.width
            if abs(gridWidth - lastGridWidth) > 1 {
                lastGridWidth = gridWidth
                // 列宽与图标大小都随窗格宽度变化，先同步布局参数再重排
                if let layout = collectionView.collectionViewLayout as? IconGridLayout {
                    updateGridLayout(layout)
                    layout.invalidateLayout()
                    // 格子宽度变了：已显示的格子要按新宽度重新算折行，
                    // 否则会沿用旧的 1/2 行，与新排出来的格子对不上。
                    collectionView.layoutSubtreeIfNeeded()
                    collectionView.reloadItems(at: Set(collectionView.indexPathsForVisibleItems()))
                }
            }
        }
        refreshInlineRenameFrame()
    }

    /// 由全局工具栏的可用宽度驱动，三个窗格各自的工具栏内容按同一宽度排布
    func layoutToolbarContent() {
        let w = toolbarView.bounds.width
        guard w > 0 else { return }

        navGroupView.frame = NSRect(x: 8, y: 4, width: 56, height: 26)
        backButton.frame = NSRect(x: 2, y: 0, width: 26, height: 26)
        forwardButton.frame = NSRect(x: 28, y: 0, width: 26, height: 26)

        // 右侧功能键按工具栏宽度自适应，窄窗口时保留最常用的几个
        let buttonW: CGFloat = 26
        let searchW: CGFloat = searchField.isHidden ? 0 : min(140, max(90, w * 0.22))
        let available = w - 64 - 16 - 50 - searchW - 16
        let visibleCount = min(actionButtons.count, max(4, Int(floor(available / (buttonW + 2)))))
        // 末尾三个（隐藏 / 搜索 / 更多操作）始终显示，空间不足时从中间开始收起
        let tailCount = 3
        let headCount = max(0, visibleCount - tailCount)
        var shownButtons: [NSButton] = []
        for (index, button) in actionButtons.enumerated() {
            let keep = index < headCount || index >= actionButtons.count - tailCount
            button.isHidden = !keep
            if keep { shownButtons.append(button) }
        }
        for (index, button) in shownButtons.enumerated() {
            button.frame = NSRect(x: 4 + CGFloat(index) * buttonW, y: 0, width: buttonW, height: 26)
        }
        let groupW = CGFloat(shownButtons.count) * buttonW + 8
        actionGroupView.frame = NSRect(x: w - groupW - 8, y: 4, width: groupW, height: 26)

        if !searchField.isHidden {
            searchField.frame = NSRect(x: actionGroupView.frame.minX - searchW - 6, y: 4,
                                       width: searchW, height: 26)
        }
        let titleLeft = navGroupView.frame.maxX + 8
        let titleRight = actionGroupView.frame.minX - 8 - (searchField.isHidden ? 0 : searchField.frame.width + 6)
        titleLabel.frame = NSRect(x: titleLeft, y: 4,
                                  width: max(40, titleRight - titleLeft), height: 26)
        pathCopyButton.frame = titleLabel.frame
    }

    // MARK: - 数据加载与排序

    private func loadItems() {
        let token = loadGeneration
        let directory = currentURL
        let showHidden = AppSettings.showHiddenFiles
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self = self else { return }
            let urls = (try? FileManager.default.contentsOfDirectory(
                at: directory,
                includingPropertiesForKeys: [.isDirectoryKey, .fileSizeKey, .contentModificationDateKey, .typeIdentifierKey],
                options: showHidden ? [] : [.skipsHiddenFiles]
            )) ?? []
            let loaded = urls.map { FileItem(url: $0) }
            DispatchQueue.main.async {
                guard token == self.loadGeneration else { return }
                self.items = loaded
                // 与本次加载结果对应的目录时间戳，供 2 秒自动刷新比对
                self.lastDirectoryStamp = self.directoryStamp(directory)
                self.applyFilterAndSort()
            }
            // 首次进入含 .app 的目录：后台批量计算并缓存 bundle 大小，完成后静默刷新该批行。
            // 已有缓存的 app 直接命中，不再实时遍历。
            let uncachedApps = loaded.filter { $0.kind == "应用程序" && DirectorySizeCache.cached(for: $0.url) == nil }
            if !uncachedApps.isEmpty {
                DispatchQueue.global(qos: .utility).async {
                    var changed = false
                    for item in uncachedApps {
                        guard token == self.loadGeneration else { return }
                        _ = DirectorySizeCache.sizeSync(for: item.url)
                        changed = true
                    }
                    guard changed, token == self.loadGeneration else { return }
                    DispatchQueue.main.async {
                        guard token == self.loadGeneration else { return }
                        let refreshed = self.items.map { FileItem(url: $0.url) }
                        self.items = refreshed
                        self.applyFilterAndSort()
                    }
                }
            }
        }
    }

    private func applyFilterAndSort() {
        var result = items
        if !searchText.isEmpty {
            result = result.filter { $0.name.localizedCaseInsensitiveContains(searchText) }
        }
        result.sort { lhs, rhs in
            if lhs.isDirectory != rhs.isDirectory { return lhs.isDirectory }
            switch sortKey {
            case .name:
                return sortAscending ? NameSort.less(lhs.name, rhs.name) : NameSort.less(rhs.name, lhs.name)
            case .modified:
                let left = lhs.modified ?? .distantPast
                let right = rhs.modified ?? .distantPast
                return sortAscending ? left < right : left > right
            case .size:
                return sortAscending ? lhs.size < rhs.size : lhs.size > rhs.size
            case .kind:
                let order = lhs.kind.localizedStandardCompare(rhs.kind)
                return sortAscending ? order == .orderedAscending : order == .orderedDescending
            }
        }
        displayedItems = result
        // 列表内容变化后旧的 Shift 锚点已失效，重置避免跨目录误选
        tableView.resetShiftAnchor()
        collectionView.resetShiftAnchor()
        if viewMode == .list { tableView.reloadData() } else { collectionView.reloadData() }
        // 重载后行高 / 列位置可能变化，重命名框跟着重新贴合
        DispatchQueue.main.async { [weak self] in self?.refreshInlineRenameFrame() }
        refreshStatus()
    }

    private var transientStatus: String?
    private var transientStatusUntil: Date?

    /// 在状态栏短暂显示一条提示（例如操作撤销结果），刷新列表后仍会保留到超时
    func showTransientStatus(_ text: String) {
        transientStatus = text
        transientStatusUntil = Date().addingTimeInterval(2.5)
        statusLabel.stringValue = text
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.6) { [weak self] in
            guard let self, self.transientStatus == text else { return }
            self.transientStatus = nil
            self.transientStatusUntil = nil
            self.refreshStatus()
        }
    }

    private func statusText() -> String {
        if let text = transientStatus, let until = transientStatusUntil, Date() < until { return text }
        let selected = selectedURLs().count
        var base = L("\(displayedItems.count) 个项目")
        // 列表模式本来就有「大小」列，沿用原来把目录汇总放在左侧的写法；
        // 图标模式的总大小移到右侧 sizeStatusLabel。
        if viewMode == .list {
            let bytes = displayedItems.reduce(Int64(0)) { $0 + ($1.isDirectory ? 0 : $1.size) }
            if bytes > 0 { base += L(" · 文件 \(FileSizeFormatter.string(bytes))") }
        }
        return selected > 0 ? L("\(base) · 已选择 \(selected) 项") : base
    }

    /// 状态栏右侧的大小：选中单个文件时显示该文件大小，
    /// 未选中（含刚进入目录）时显示当前目录内「文件夹以外」所有文件的总大小。
    /// .app 视为单个文件，普通文件夹不计入。
    private func statusSizeText() -> String {
        let selected = selectedURLs()
        if selected.count == 1, let url = selected.first,
           let item = displayedItems.first(where: { $0.url == url }), !item.isDirectory {
            return FileSizeFormatter.string(item.size)
        }
        let sources = selected.isEmpty ? displayedItems : displayedItems.filter { selected.contains($0.url) }
        let bytes = sources.reduce(Int64(0)) { $0 + ($1.isDirectory ? 0 : $1.size) }
        return bytes > 0 ? L("文件 \(FileSizeFormatter.string(bytes))") : ""
    }

    /// 状态栏左侧计数 + 右侧大小一起刷新，避免只更新一边出现旧数据
    private func refreshStatus() {
        statusLabel.stringValue = statusText()
        sizeStatusLabel.stringValue = statusSizeText()
    }

    @objc func refresh() {
        generationTick()
        loadItems()
    }

    private func generationTick() { loadGeneration += 1 }

    // MARK: - 导航

    func navigate(to url: URL, addToHistory: Bool = true) {
        endPathBarEditing()
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory), isDirectory.boolValue else {
            NSWorkspace.shared.open(url)
            return
        }
        if addToHistory, historyStack[historyIndex] != url {
            if historyIndex < historyStack.count - 1 {
                historyStack.removeSubrange((historyIndex + 1)...)
            }
            historyStack.append(url)
            historyIndex = historyStack.count - 1
        }
        currentURL = url
        pathControl.url = url
        titleLabel.stringValue = url.path
        searchText = ""
        searchField.stringValue = ""
        generationTick()
        loadItems()
        updateNavigationButtons()
        delegate?.paneDidChangeState(self)
    }

    @objc func goBack() {
        guard historyIndex > 0 else { return }
        historyIndex -= 1
        navigate(to: historyStack[historyIndex], addToHistory: false)
    }

    @objc func goForward() {
        guard historyIndex < historyStack.count - 1 else { return }
        historyIndex += 1
        navigate(to: historyStack[historyIndex], addToHistory: false)
    }

    @objc func goUp() {
        let parent = currentURL.deletingLastPathComponent()
        guard parent.path != currentURL.path else { return }
        navigate(to: parent)
    }

    func canGoBack() -> Bool { historyIndex > 0 }
    func canGoForward() -> Bool { historyIndex < historyStack.count - 1 }

    private func updateNavigationButtons() {
        backButton.isEnabled = canGoBack()
        forwardButton.isEnabled = canGoForward()
        upButton.isEnabled = currentURL.deletingLastPathComponent().path != currentURL.path
    }

    @objc private func pathControlClicked(_ sender: NSPathControl) {
        activate()
        guard let url = sender.clickedPathItem?.url else { return }
        navigate(to: url)
    }

    @objc private func searchChanged(_ sender: NSSearchField) {
        activate()
        searchText = sender.stringValue
        applyFilterAndSort()
    }

    @objc private func switchToIconMode() { setViewMode(.icon) }
    @objc private func switchToListMode() { setViewMode(.list) }

    private func setViewMode(_ mode: PaneViewMode) {
        guard viewMode != mode else { return }
        viewMode = mode
        applyViewMode()
        delegate?.paneDidChangeState(self)
    }

    @objc func toggleViewMode() {
        setViewMode(viewMode == .list ? .icon : .list)
    }

    @objc private func toggleSearch() {
        if searchField.isHidden {
            searchField.isHidden = false
            view.window?.makeFirstResponder(searchField)
        } else if searchField.stringValue.isEmpty {
            searchField.isHidden = true
            searchText = ""
            applyFilterAndSort()
        } else {
            view.window?.makeFirstResponder(searchField)
        }
        view.needsLayout = true
    }

    @objc private func showSortMenu(_ sender: NSButton) {
        let menu = makeSortMenu()
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: sender.bounds.height + 4), in: sender)
    }

    /// 工具栏排序按钮与空白处右键的「排序」子菜单共用同一份内容
    private func makeSortMenu() -> NSMenu {
        let menu = NSMenu()
        let options: [(String, PaneSortKey, Selector)] = [
            (L("按名称"), .name, #selector(sortByName)),
            (L("按修改日期"), .modified, #selector(sortByModified)),
            (L("按大小"), .size, #selector(sortBySize)),
            (L("按类型"), .kind, #selector(sortByKind))
        ]
        for (title, key, action) in options {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
            item.target = self
            item.state = sortKey == key ? .on : .off
            menu.addItem(item)
        }
        menu.addItem(.separator())
        let ascendingItem = NSMenuItem(title: L("递增"), action: #selector(sortAscendingOrder), keyEquivalent: "")
        ascendingItem.target = self
        ascendingItem.state = sortAscending ? .on : .off
        menu.addItem(ascendingItem)
        let descendingItem = NSMenuItem(title: L("递减"), action: #selector(sortDescendingOrder), keyEquivalent: "")
        descendingItem.target = self
        descendingItem.state = sortAscending ? .off : .on
        menu.addItem(descendingItem)
        return menu
    }

    /// 空白处右键菜单里的「排序」子菜单
    private func sortSubMenuItem() -> NSMenuItem {
        let item = NSMenuItem(title: L("排序方式"), action: nil, keyEquivalent: "")
        item.submenu = makeSortMenu()
        return item
    }

    @objc private func showMoreMenu(_ sender: NSButton) {
        let menu = NSMenu()
        let hasSelection = !selectedURLs().isEmpty
        menu.addItem(title: L("在新窗格中打开"), action: #selector(openInOtherPane), target: self, keyEquivalent: "").isEnabled = hasSelection
        menu.addItem(title: L("在终端打开"), action: #selector(openInTerminal), target: self, keyEquivalent: "")
        menu.addItem(title: L("在访达中显示"), action: #selector(revealInFinder), target: self, keyEquivalent: "")
        menu.addItem(title: L("拷贝路径"), action: #selector(copyCurrentPath), target: self, keyEquivalent: "")
        menu.addItem(.separator())
        menu.addItem(title: L("全选"), action: #selector(selectAllItems), target: self, keyEquivalent: "a")
        menu.addItem(title: L("反选"), action: #selector(invertSelection), target: self, keyEquivalent: "")
        menu.addItem(.separator())
        menu.addItem(title: AppSettings.showHiddenFiles ? L("隐藏隐藏文件") : L("显示隐藏文件"),
                     action: #selector(toggleHiddenFiles), target: self, keyEquivalent: "")
        menu.addItem(title: L("设置默认路径"), action: #selector(setAsDefaultPath), target: self, keyEquivalent: "")
        menu.addItem(title: L("刷新"), action: #selector(refresh), target: self, keyEquivalent: "r")
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: sender.bounds.height + 4), in: sender)
    }

    @objc private func showPathMenu(_ sender: NSButton) {
        let menu = NSMenu()
        menu.addItem(title: L("拷贝当前路径"), action: #selector(copyCurrentPath), target: self, keyEquivalent: "")
        menu.addItem(title: L("在终端打开"), action: #selector(openInTerminal), target: self, keyEquivalent: "")
        menu.addItem(title: L("在访达中显示"), action: #selector(revealInFinder), target: self, keyEquivalent: "")
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: sender.bounds.height + 4), in: sender)
    }

    @objc func copyCurrentPath() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(currentURL.path, forType: .string)
    }

    /// 点击工具栏标题：复制当前窗格的绝对路径，并给出短暂反馈
    @objc private func copyPathFromTitle() {
        copyCurrentPath()
        TooltipOverlay.shared.show(L("已复制当前目录绝对路径"), for: pathCopyButton)
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.1) {
            TooltipOverlay.shared.hide()
        }
    }

    // MARK: - 地址栏 bash 路径

    /// 点击路径栏空白处：面包屑就地切换成 bash 格式的路径文本，
    /// 用户可自行框选或用 ⌘C 复制；回车 / Esc / 点击别处恢复面包屑。
    @objc func showBashPath() {
        delegate?.paneDidBecomeActive(self)
        isPathBarEditing = true
        pathEditField.stringValue = ShellPath.bashQuoted(currentURL.path)
        pathControl.isHidden = true
        pathEditField.isHidden = false
        pathEditField.frame = pathControl.frame.insetBy(dx: 0, dy: 2)
        guard let window = view.window else { return }
        window.makeFirstResponder(pathEditField)
        // 默认全选，方便直接 ⌘C；想复制局部就自己拖选
        pathEditField.currentEditor()?.selectedRange = NSRange(location: 0, length: (pathEditField.stringValue as NSString).length)
        statusLabel.stringValue = L("bash 路径 · 可框选或 ⌘C 复制，回车/Esc 返回")
    }

    /// 恢复面包屑显示
    func endPathBarEditing() {
        guard isPathBarEditing else { return }
        isPathBarEditing = false
        pathEditField.isHidden = true
        pathControl.isHidden = false
    }

    @objc private func pathEditFieldCommitted(_ sender: NSTextField) {
        let typed = ShellPath.unescape(sender.stringValue)
        endPathBarEditing()
        var isDirectory: ObjCBool = false
        if !typed.isEmpty,
           FileManager.default.fileExists(atPath: typed, isDirectory: &isDirectory),
           isDirectory.boolValue {
            navigate(to: URL(fileURLWithPath: typed))
        } else {
            statusLabel.stringValue = L("路径已恢复显示")
        }
    }

    @objc private func pathEditFieldCancelled() {
        endPathBarEditing()
        refreshStatus()
    }

    @objc func setAsDefaultPath() {
        AppSettings.setDefaultPath(currentURL, for: index)
        statusLabel.stringValue = L("已将当前目录设为默认路径")
        delegate?.paneDidChangeState(self)
    }

    func setActive(_ active: Bool) {
        guard isActivePane != active else { return }
        isActivePane = active
        toolbarView.layer?.borderColor = active
            ? NSColor.controlAccentColor.withAlphaComponent(0.55).cgColor
            : NSColor.clear.cgColor
        pathBarView.layer?.borderColor = active
            ? NSColor.controlAccentColor.withAlphaComponent(0.85).cgColor
            : NSColor.separatorColor.cgColor
        pathBarView.layer?.backgroundColor = active
            ? NSColor.controlBackgroundColor.withAlphaComponent(0.70).cgColor
            : NSColor.controlBackgroundColor.withAlphaComponent(0.45).cgColor
        titleLabel.textColor = active ? .labelColor : .secondaryLabelColor
    }

    @objc func sortByName() { setSortKey(.name) }
    @objc func sortByModified() { setSortKey(.modified) }
    @objc func sortBySize() { setSortKey(.size) }
    @objc func sortByKind() { setSortKey(.kind) }
    @objc func sortAscendingOrder() { setSortDirection(true) }
    @objc func sortDescendingOrder() { setSortDirection(false) }

    private func setSortKey(_ key: PaneSortKey) {
        sortKey = key
        // 换排序列时与 Windows 一致，默认从递增开始
        sortAscending = true
        forcedSortKey = nil
        forcedAscending = nil
        applyFilterAndSort()
        isApplyingSortDescriptors = true
        tableView.sortDescriptors = [NSSortDescriptor(key: key.rawValue, ascending: true)]
        isApplyingSortDescriptors = false
        delegate?.paneDidChangeState(self)
    }

    /// 只切换排序方向，不改变当前排序键
    private func setSortDirection(_ ascending: Bool) {
        guard sortAscending != ascending else { return }
        sortAscending = ascending
        forcedSortKey = nil
        forcedAscending = nil
        applyFilterAndSort()
        isApplyingSortDescriptors = true
        tableView.sortDescriptors = [NSSortDescriptor(key: sortKey.rawValue, ascending: ascending)]
        isApplyingSortDescriptors = false
        delegate?.paneDidChangeState(self)
    }

    // MARK: - 选择

    func selectedURLs() -> [URL] {
        if viewMode == .list {
            return tableView.selectedRowIndexes.compactMap { row in
                row < displayedItems.count ? displayedItems[row].url : nil
            }
        }
        return collectionView.selectionIndexes.compactMap { index in
            index < displayedItems.count ? displayedItems[index].url : nil
        }
    }

    /// 当前目录下所有可见项目（未选中任何项目时给批量重命名用）
    func allVisibleURLs() -> [URL] {
        displayedItems.map(\.url)
    }

    func focusSearchField() {
        activate()
        view.window?.makeFirstResponder(searchField)
    }

    func activate() {
        delegate?.paneDidBecomeActive(self)
        endPathBarEditing()
        commitInlineRename()
        let responder: NSResponder = viewMode == .list ? tableView : collectionView
        view.window?.makeFirstResponder(responder)
    }

    func select(url: URL) {
        guard let index = displayedItems.firstIndex(where: { $0.url == url }) else { return }
        if viewMode == .list {
            tableView.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
            tableView.scrollRowToVisible(index)
        } else {
            collectionView.selectItems(at: [IndexPath(item: index, section: 0)], scrollPosition: .centeredVertically)
        }
        refreshStatus()
    }

    @objc func selectAllItems() {
        if viewMode == .list { tableView.selectAll(nil) } else { collectionView.selectAll(nil) }
        refreshStatus()
    }

    @objc func invertSelection() {
        if viewMode == .list {
            var inverted = IndexSet()
            for i in 0..<displayedItems.count where !tableView.selectedRowIndexes.contains(i) { inverted.insert(i) }
            tableView.selectRowIndexes(inverted, byExtendingSelection: false)
        } else {
            var indexPaths: Set<IndexPath> = []
            for i in 0..<displayedItems.count where !collectionView.selectionIndexes.contains(i) {
                indexPaths.insert(IndexPath(item: i, section: 0))
            }
            collectionView.deselectAll(nil)
            collectionView.selectItems(at: indexPaths, scrollPosition: [])
        }
        refreshStatus()
    }

    // MARK: - 文件操作

    @objc func openSelected() {
        let urls = selectedURLs()
        guard !urls.isEmpty else { return }
        urls.forEach { open(url: $0) }
    }

    /// 双击时直接按点击位置打开，避免依赖异步selection状态
    private func openItem(at index: Int) {
        guard index >= 0, index < displayedItems.count else { return }
        open(url: displayedItems[index].url)
    }

    private func open(url: URL) {
        var isDirectory: ObjCBool = false
        let exists = FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory)
        let isAppBundle = url.pathExtension.lowercased() == "app"

        if exists, isDirectory.boolValue, !isAppBundle {
            navigate(to: url)
            return
        }

        // 显式用 completion 拿到系统打开失败的原因，避免“双击没反应”
        let configuration = NSWorkspace.OpenConfiguration()
        NSWorkspace.shared.open(url, configuration: configuration) { [weak self] _, error in
            guard let error else { return }
            DispatchQueue.main.async {
                Dialog.alert(title: L("无法打开"), message: "\(url.lastPathComponent)：\(error.localizedDescription)", window: self?.view.window)
            }
        }
    }

    @objc func openInOtherPane() {
        guard let url = selectedURLs().first else { return }
        delegate?.pane(self, openInOtherPane: url)
    }

    /// 右键「新窗口打开」：仅对文件夹生效，弹出独立的单窗口
    @objc func openInNewWindow() {
        guard let url = selectedURLs().first else { return }
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory), isDirectory.boolValue else { return }
        delegate?.pane(self, openInNewWindow: url)
    }

    @objc func newFolder() {
        let name = Dialog.textInput(title: L("新建文件夹"), message: L("请输入文件夹名称："), defaultValue: L("新建文件夹"), confirmTitle: L("创建"), window: view.window) ?? ""
        guard !name.isEmpty else { return }
        if let url = FileOperations.createFolder(in: currentURL, named: name) {
            refresh()
            select(url: url)
        }
    }

    // MARK: - 就地重命名（Windows 资源管理器风格）

    /// F2 / 右键“重命名” / 隔一小会儿再点一次文件名，都在原位改，不弹对话框
    @objc func renameSelected() {
        guard let url = selectedURLs().first else { return }
        beginInlineRename(for: url)
    }

    /// 在文件名上盖一个输入框开始编辑，默认只选中主文件名（不含扩展名）
    func beginInlineRename(for url: URL) {
        // 先把上一个未提交的编辑收尾，再按最新数据定位
        commitInlineRename()
        endPathBarEditing()
        guard let itemIndex = displayedItems.firstIndex(where: { $0.url == url }) else { return }
        delegate?.paneDidBecomeActive(self)
        select(url: url)

        let isApp = url.pathExtension.lowercased() == "app"
        let fullName = url.lastPathComponent
        let baseName = isApp ? fullName : (fullName as NSString).deletingPathExtension

        guard let anchor = renameAnchor(forItemAt: itemIndex) else { return }
        inlineRenameTop = anchor.frame.maxY
        inlineRenameLeft = anchor.frame.minX
        inlineRenameWidth = anchor.frame.width
        inlineRenameFont = anchor.font
        // 列表视图只盖住原文件名：隐藏标签，编辑结束后恢复
        inlineRenameOriginalLabel = anchor.label
        anchor.label?.isHidden = true

        let field = InlineRenameField(frame: anchor.frame)
        field.stringValue = fullName
        field.font = anchor.font
        field.alignment = anchor.alignment
        field.isEditable = true
        field.isSelectable = true
        field.delegate = self
        field.preferredTextHeight = anchor.textHeight
        field.isBordered = false
        field.isBezeled = true
        field.bezelStyle = .squareBezel
        field.drawsBackground = true
        field.backgroundColor = NSColor.textBackgroundColor
        field.textColor = .labelColor
        field.focusRingType = .none
        if viewMode == .list {
            field.cell?.usesSingleLineMode = true
            field.cell?.wraps = false
            field.cell?.isScrollable = true
            // 带边框的 NSTextFieldCell 会把文字区域缩小 2~5pt，列表单行文字会被裁掉；
            // 列表视图改用无边框单元格（边框由 layer 画），文字位置与原文件名完全一致。
            field.isBezeled = false
        } else {
            // 图标模式：多行显示完整名字（可覆盖下方图标），不再单行横向滚动
            field.cell?.usesSingleLineMode = false
            field.cell?.wraps = true
            field.cell?.isScrollable = false
            field.cell?.lineBreakMode = .byWordWrapping
        }
        field.target = self
        field.action = #selector(inlineRenameCommitted(_:))
        field.onCancel = { [weak self] in self?.cancelInlineRename() }
        field.wantsLayer = true
        field.layer?.cornerRadius = 3
        field.layer?.borderWidth = 1.5
        field.layer?.borderColor = NSColor.controlAccentColor.cgColor
        anchor.container.addSubview(field)
        inlineRenameField = field
        inlineRenameURL = url

        view.window?.makeFirstResponder(field)
        if let editor = field.currentEditor() {
            // 只选中主文件名；.app 等整体选中
            let length = isApp ? (fullName as NSString).length : (baseName as NSString).length
            editor.selectedRange = NSRange(location: 0, length: length)
        }
        statusLabel.stringValue = L("重命名：回车确认 · Esc 取消")
    }

    /// 找到“文件名”在哪个视图里、放在什么位置。
    /// text 非空时按该文本计算高度（图标模式随输入实时伸缩），否则用当前文件名。
    private func renameAnchor(forItemAt itemIndex: Int, text: String? = nil)
        -> (container: NSView, frame: NSRect, font: NSFont, alignment: NSTextAlignment, textHeight: CGFloat, label: NSTextField?)? {
        guard displayedItems.indices.contains(itemIndex) else { return nil }
        if viewMode == .list {
            // 列可能被用户拖动重排，按标识找“名称”列，别假定它始终是第 0 列
            let nameColumn = tableView.tableColumns.firstIndex { $0.identifier.rawValue == "name" } ?? 0
            guard let cell = tableView.view(atColumn: nameColumn, row: itemIndex, makeIfNecessary: true) as? NSTableCellView,
                  let text = cell.textField else { return nil }
            let font = text.font ?? NSFont.systemFont(ofSize: 13)
            // 输入框收紧到文字宽度（与资源管理器一致），超长名称再靠横向滚动。
            // 高度和纵向位置直接沿用原文件名标签，保证文字不裁切、不上下错位。
            let name = displayedItems[itemIndex].displayName
            let textWidth = (name as NSString).size(withAttributes: [.font: font]).width
            let width = min(text.frame.width, max(90, textWidth + 16))
            let frame = NSRect(x: text.frame.minX - 2,
                               y: text.frame.minY,
                               width: width,
                               height: text.frame.height)
            // textHeight = 0 表示列表单行模式：使用 NSTextFieldCell 默认文字区域
            return (cell, frame, font, .left, 0, text)
        }
        // 位置按「布局属性 + 固定内边距」算，不再问单元格视图要坐标：
        // 刚缩放图标、刚刷新目录或格子正在复用时，视图自身的 frame 还是旧的，
        // 用它定位会把重命名框整体顶到上一行 / 压到图标上。
        collectionView.layoutSubtreeIfNeeded()
        guard let layout = collectionView.collectionViewLayout,
              let attributes = layout.layoutAttributesForItem(at: IndexPath(item: itemIndex, section: 0)) else {
            return nil
        }
        let cell = attributes.frame
        let font = NSFont.systemFont(ofSize: AppSettings.iconTextSize(for: index))
        let name = text ?? displayedItems[itemIndex].displayName
        // NSCollectionView 使用翻转坐标：格子顶部 + 图标上内边距 + 图标高度 + 图标与名字间距
        let labelTop = cell.minY + IconCollectionViewItem.iconTopInset + currentIconSize
            + IconCollectionViewItem.iconLabelGap
        // 输入框与文件名标签同宽，顶部与原文件名顶部重合；多出的高度向下延伸压住下一行图标。
        let width = max(20, cell.width)
        let textHeight = renameTextHeight(name, width: width, font: font)
        let fieldHeight = textHeight + renameFieldPadding
        let fieldFrameInGrid = NSRect(x: cell.minX, y: labelTop, width: width, height: fieldHeight)
        // 挂到窗格根视图而不是 collectionView：格子重载不会把输入框盖住，
        // 也能让多出的部分越过滚动视图边界压住下一行图标。
        let fieldFrame = collectionView.convert(fieldFrameInGrid, to: view)
        return (view, fieldFrame, font, .center, textHeight, nil)
    }

    @objc private func inlineRenameCommitted(_ sender: NSTextField) {
        commitInlineRename(sender.stringValue)
    }

    /// 图标模式下随输入内容实时调整重命名框高度：顶边不动，底部随文字行数伸缩
    func controlTextDidChange(_ obj: Notification) {
        guard viewMode == .icon,
              let field = obj.object as? InlineRenameField,
              field === inlineRenameField else { return }
        refreshInlineRenameFrame()
        field.needsDisplay = true
    }

    /// 按当前数据重新把重命名框贴到文件名上。
    /// 滚动、缩放图标、刷新目录、窗格尺寸变化后都要调用，否则框会停在旧位置。
    private func refreshInlineRenameFrame() {
        guard let field = inlineRenameField, let url = inlineRenameURL,
              let itemIndex = displayedItems.firstIndex(where: { $0.url == url }),
              let anchor = renameAnchor(forItemAt: itemIndex, text: field.stringValue) else { return }
        inlineRenameTop = anchor.frame.maxY
        inlineRenameLeft = anchor.frame.minX
        inlineRenameWidth = anchor.frame.width
        inlineRenameFont = anchor.font
        if field.frame != anchor.frame { field.frame = anchor.frame }
        field.preferredTextHeight = anchor.textHeight
        syncRenameEditorFrame(field)
    }

    /// 让正在编辑的文本视图同步到框体的文字区域。
    /// 编辑器实际挂在 _NSKeyboardFocusClipView 上，必须转换到它的直接父视图坐标，
    /// 转换到 field.superview（窗格根视图）会把编辑器挪到框体下方。
    private func syncRenameEditorFrame(_ field: NSTextField) {
        guard let editor = field.currentEditor(), let editorSuperview = editor.superview else { return }
        let textRect = field.cell?.titleRect(forBounds: field.bounds) ?? field.bounds
        editor.frame = field.convert(textRect, to: editorSuperview)
    }

    /// 提交（无参数版本供点击别处 / 导航时调用）
    func commitInlineRename() {
        guard let field = inlineRenameField else { return }
        commitInlineRename(field.stringValue)
    }

    private func commitInlineRename(_ newName: String) {
        guard let field = inlineRenameField, let url = inlineRenameURL else { return }
        let hadFocus = (view.window?.firstResponder as? NSTextView)?.delegate as? NSTextField === field
        inlineRenameField = nil
        inlineRenameURL = nil
        inlineRenameOriginalLabel?.isHidden = false
        inlineRenameOriginalLabel = nil
        field.removeFromSuperview()
        if hadFocus {
            let responder: NSResponder = viewMode == .list ? tableView : collectionView
            view.window?.makeFirstResponder(responder)
        }
        performRename(url, to: newName)
    }

    func cancelInlineRename() {
        guard let field = inlineRenameField else { return }
        let hadFocus = (view.window?.firstResponder as? NSTextView)?.delegate as? NSTextField === field
        inlineRenameField = nil
        inlineRenameURL = nil
        inlineRenameOriginalLabel?.isHidden = false
        inlineRenameOriginalLabel = nil
        field.removeFromSuperview()
        if hadFocus {
            let responder: NSResponder = viewMode == .list ? tableView : collectionView
            view.window?.makeFirstResponder(responder)
        }
        refreshStatus()
    }

    private func performRename(_ url: URL, to newName: String) {
        var name = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { refreshStatus(); return }
        // 扩展名在界面上被隐藏时，输入框里只有主干名字，提交时要把原后缀补回来，
        // 否则「IA-STP」会被保存成没有后缀的文件（.app 与 .mmap 都属于这种情况）
        let originalExtension = url.pathExtension
        let isApp = originalExtension.lowercased() == "app"
        let hidesExtension = isApp
            || (!originalExtension.isEmpty && AppSettings.hideKnownExtensions
                && (FileIconResolver.hasRule(for: originalExtension)
                    || FileIconCatalog.hidesExtension(originalExtension)))
        if isApp {
            if (name as NSString).pathExtension.lowercased() != "app" { name += ".app" }
        } else if hidesExtension, !originalExtension.isEmpty,
                  (name as NSString).pathExtension.isEmpty {
            name += "." + originalExtension
        }
        guard name != url.lastPathComponent else { refreshStatus(); return }
        let destination = url.deletingLastPathComponent().appendingPathComponent(name)
        guard !FileManager.default.fileExists(atPath: destination.path) else {
            Dialog.alert(title: L("重命名失败"), message: L("已存在同名项目。"), window: view.window)
            return
        }
        do {
            try FileManager.default.moveItem(at: url, to: destination)
            FileUndoStack.shared.record(L("重命名 \(url.lastPathComponent)")) {
                _ = UndoIO.move(destination, to: url)
            }
            // 就地替换数据，避免异步刷新之前选中态丢失
            let replacement = FileItem(url: destination)
            if let i = items.firstIndex(where: { $0.url == url }) { items[i] = replacement }
            if let i = displayedItems.firstIndex(where: { $0.url == url }) { displayedItems[i] = replacement }
            applyFilterAndSort()
            select(url: destination)
        } catch {
            Dialog.alert(title: L("重命名失败"), message: error.localizedDescription, window: view.window)
        }
    }

    /// 慢速双击重命名（Windows 里叫 "slow double-click" / 单击已选中项重命名）。
    ///
    /// Windows 判定参数：注册表 `HKCU\Control Panel\Mouse\DoubleClickSpeed`，默认 500ms，
    /// 表示「两次点击间隔小于它 = 双击（打开）；大于它 = 两次独立单击」。
    /// 慢速双击重命名正是利用后者：第一次单击选中，间隔超过双击阈值后再单击一次 → 重命名。
    /// macOS 里对应的系统参数是 `NSEvent.doubleClickInterval`（随用户在系统设置里的双击速度变化）。
    ///
    /// 关键修正：下限必须 >= 系统双击间隔。否则间隔落在「本代码下限 ~ 系统双击间隔」之间时，
    /// AppKit 会把第二次点击当成双击（clickCount==2）直接打开，永远走不到重命名分支。
    private func isRepeatClick(wasSelected: Bool) -> Bool {
        let now = Date()
        let delta = now.timeIntervalSince(lastClickMoment)
        lastClickMoment = now
        // 系统双击间隔 + 少量余量，确保第二次点击不会被 AppKit 判为双击
        let lowerBound = max(0.5, NSEvent.doubleClickInterval + 0.1)
        // 上限放宽到 5 秒：给「点一下 → 想一下 → 再点文件名」留足时间
        let upperBound: TimeInterval = 5.0
        return wasSelected && delta >= lowerBound && delta <= upperBound
    }

    /// 列表里再点一次同一行：进入就地重命名
    private func handleRowRepeatClick(row: Int, wasSelected: Bool) {
        guard row >= 0, row < displayedItems.count else { return }
        guard isRepeatClick(wasSelected: wasSelected) else { return }
        beginInlineRename(for: displayedItems[row].url)
    }

    /// 图标视图里再点一次文件名：进入就地重命名
    private func handleItemRepeatClick(indexPath: IndexPath, wasSelected: Bool, point: NSPoint) {
        guard indexPath.item < displayedItems.count else { return }
        guard isRepeatClick(wasSelected: wasSelected) else { return }
        guard let iconItem = collectionView.item(at: indexPath) as? IconCollectionViewItem,
              iconItem.nameLabelFrame(in: collectionView).contains(point) else { return }
        beginInlineRename(for: displayedItems[indexPath.item].url)
    }

    @objc func copySelected() { putSelectionOnPasteboard(move: false) }

    @objc func cutSelected() { putSelectionOnPasteboard(move: true) }

    private func putSelectionOnPasteboard(move: Bool) {
        let urls = selectedURLs()
        guard !urls.isEmpty else { return }
        FileClipboard.shared.urls = urls
        FileClipboard.shared.operation = move ? .move : .copy
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.writeObjects(urls.map { $0 as NSURL })
        pasteboard.setString(move ? "move" : "copy", forType: FileClipboard.markerType)
        statusLabel.stringValue = L("已\(move ? "剪切" : "复制") \(urls.count) 个项目")
    }

    @objc func pasteHere() {
        let pasteboard = NSPasteboard.general
        var urls: [URL] = []
        var move = false
        if let marker = pasteboard.string(forType: FileClipboard.markerType),
           (marker == "copy" || marker == "move") {
            urls = FileClipboard.shared.urls
            move = marker == "move"
        } else {
            urls = (pasteboard.readObjects(forClasses: [NSURL.self], options: nil) as? [URL]) ?? []
        }
        guard !urls.isEmpty else {
            Dialog.alert(title: L("无法粘贴"), message: L("剪贴板中没有文件。"), window: view.window)
            return
        }
        let result = FileOperations.copyItems(urls, into: currentURL, move: move)
        if move {
            pasteboard.clearContents()
            FileClipboard.shared.urls = []
        }
        refresh()
        result.first.map { select(url: $0) }
    }

    @objc func trashSelected() {
        trashSelectedItems(confirm: true)
    }

    func trashSelectedItems(confirm: Bool) {
        let urls = selectedURLs()
        guard !urls.isEmpty else { return }
        // 无废纸篓的卷（NAS / U 盘等）：所有入口（右键、Delete、工具栏）都不再尝试移到废纸篓，
        // 避免系统弹出「宗卷没有废纸篓」的错误框；用户可用「直接删除」。
        guard urls.allSatisfy({ FileOperations.supportsTrash(at: $0) }) else {
            statusLabel.stringValue = L("当前位置没有废纸篓，请使用「直接删除」")
            return
        }
        if confirm, AppSettings.confirmBeforeTrash {
            let message = urls.count == 1
                ? L("确定要将“\(urls[0].lastPathComponent)”移到废纸篓吗？")
                : L("确定要将选中的 \(urls.count) 个项目移到废纸篓吗？")
            guard Dialog.confirm(title: L("移到废纸篓"), message: message, confirmTitle: L("移到废纸篓"), window: view.window) else { return }
        }
        FileOperations.trashItems(urls)
        refresh()
    }

    @objc func deleteSelectedPermanently() {
        let urls = selectedURLs()
        guard !urls.isEmpty else { return }
        if AppSettings.confirmBeforeDelete {
            let message = urls.count == 1
                ? L("确定要永久删除“\(urls[0].lastPathComponent)”吗？此操作不可恢复。")
                : L("确定要永久删除选中的 \(urls.count) 个项目吗？此操作不可恢复。")
            guard Dialog.confirm(title: L("直接删除"), message: message, confirmTitle: L("删除"), window: view.window) else { return }
        }
        var failures: [String] = []
        var removed = 0
        for url in urls {
            do {
                try FileManager.default.removeItem(at: url)
                removed += 1
            } catch {
                failures.append("\(url.lastPathComponent)：\(error.localizedDescription)")
            }
        }
        if !failures.isEmpty {
            Dialog.alert(title: L("删除失败"), message: failures.joined(separator: "\n"), window: view.window)
        }
        // 永久删除无法撤销，清掉历史避免撤销到已经不存在的中间状态
        if removed > 0 { FileUndoStack.shared.clear() }
        refresh()
    }

    @objc func openAlwaysWith(_ sender: NSMenuItem) {
        guard let url = selectedURLs().first,
              let appURL = sender.representedObject as? URL else { return }
        let contentType = (try? url.resourceValues(forKeys: [.contentTypeKey]).contentType)
            ?? UTType(filenameExtension: url.pathExtension)
            ?? .data
        NSWorkspace.shared.setDefaultApplication(at: appURL, toOpen: contentType)
        NSWorkspace.shared.open([url], withApplicationAt: appURL,
                                configuration: NSWorkspace.OpenConfiguration(),
                                completionHandler: nil)
        let appName = (Bundle(url: appURL)?.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String)
            ?? FileManager.default.displayName(atPath: appURL.path)
        statusLabel.stringValue = L("已设为“\(appName)”打开")
    }

    @objc func computeHash(_ sender: NSMenuItem) {
        guard let url = selectedURLs().first,
              let raw = sender.representedObject as? String,
              let kind = HashKind(rawValue: raw) else { return }
        do {
            let value = try HashComputer.hash(url, kind: kind)
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(value, forType: .string)
            Dialog.alert(title: L("\(kind.rawValue) 哈希值"),
                         message: L("\(value)\n\n已复制到剪贴板。"),
                         window: view.window)
        } catch {
            Dialog.alert(title: L("计算哈希失败"), message: error.localizedDescription, window: view.window)
        }
    }

    private func isDirectory(_ url: URL) -> Bool {
        (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
    }

    @objc func copyPath() {
        let urls = selectedURLs()
        guard !urlFirst(urls) else { return }
        let paths = urls.map(\.path).joined(separator: "\n")
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(paths, forType: .string)
    }

    private func urlFirst(_ urls: [URL]) -> Bool { urls.isEmpty }

    @objc func openInTerminal() {
        guard let url = selectedURLs().first ?? Optional(currentURL) else { return }
        FileOperations.openInTerminal(url)
    }

    @objc func revealInFinder() {
        let urls = selectedURLs()
        NSWorkspace.shared.activateFileViewerSelecting(urls.isEmpty ? [currentURL] : urls)
    }

    @objc func showInfo() {
        guard let url = selectedURLs().first else { return }
        FileInfoWindowController.show(for: url)
    }

    @objc func toggleHiddenFiles() {
        AppSettings.showHiddenFiles.toggle()
        setActionButton(hiddenButton, highlighted: AppSettings.showHiddenFiles)
        refresh()
    }

    /// “始终以此方式打开”子菜单：列出系统认可的应用，并把选中的应用设为该文件类型的默认打开方式
    private func alwaysOpenMenuItem(for urls: [URL]) -> NSMenuItem {
        let item = NSMenuItem(title: L("始终以此方式打开"), action: nil, keyEquivalent: "")
        let appMenu = NSMenu()
        if let url = urls.first {
            let apps = NSWorkspace.shared.urlsForApplications(toOpen: url)
            let currentApp = NSWorkspace.shared.urlForApplication(toOpen: url)
            for appURL in apps {
                let bundle = Bundle(url: appURL)
                let appName = (bundle?.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String)
                    ?? (bundle?.object(forInfoDictionaryKey: "CFBundleName") as? String)
                    ?? FileManager.default.displayName(atPath: appURL.path)
                let appItem = NSMenuItem(title: appName,
                                         action: #selector(openAlwaysWith(_:)), keyEquivalent: "")
                appItem.target = self
                appItem.representedObject = appURL
                appItem.image = NSWorkspace.shared.icon(forFile: appURL.path)
                if currentApp?.standardizedFileURL == appURL.standardizedFileURL { appItem.state = .on }
                appMenu.addItem(appItem)
            }
            if apps.isEmpty {
                let emptyItem = NSMenuItem(title: L("（没有可用应用）"), action: nil, keyEquivalent: "")
                emptyItem.isEnabled = false
                appMenu.addItem(emptyItem)
            }
        }
        item.submenu = appMenu
        item.isEnabled = !urls.isEmpty && !(appMenu.items.first?.isEnabled == false)
        return item
    }

    private func hashMenuItem() -> NSMenuItem {
        let item = NSMenuItem(title: L("计算哈希值"), action: nil, keyEquivalent: "")
        let menu = NSMenu()
        for kind in HashKind.allCases {
            let hashItem = NSMenuItem(title: kind.rawValue, action: #selector(computeHash(_:)), keyEquivalent: "")
            hashItem.target = self
            hashItem.representedObject = kind.rawValue
            menu.addItem(hashItem)
        }
        item.submenu = menu
        return item
    }

    /// 剪贴板中是否有可粘贴的文件（XSpace 内部复制/剪切，或系统文件 URL）
    private func clipboardHasFiles() -> Bool {
        let pasteboard = NSPasteboard.general
        if let marker = pasteboard.string(forType: FileClipboard.markerType),
           (marker == "copy" || marker == "move") {
            return !FileClipboard.shared.urls.isEmpty
        }
        let urls = (pasteboard.readObjects(forClasses: [NSURL.self], options: nil) as? [URL]) ?? []
        return !urls.isEmpty
    }

    /// 清理菜单首尾及连续的分隔符，避免出现多余横线
    private func sanitizeSeparators(in menu: NSMenu) {
        var kept: [NSMenuItem] = []
        for item in menu.items {
            if item.isSeparatorItem, kept.isEmpty || kept.last?.isSeparatorItem == true { continue }
            kept.append(item)
        }
        while kept.last?.isSeparatorItem == true { kept.removeLast() }
        menu.removeAllItems()
        kept.forEach { menu.addItem($0) }
    }

    /// 在屏幕坐标处弹出右键菜单；若菜单向下会超出屏幕底部，则整体向上移动以完整显示。
    private func popUpContextMenu(_ menu: NSMenu, at screenPoint: NSPoint) {
        menu.update()
        var point = screenPoint
        let screen = view.window?.screen ?? NSScreen.main
        if let visible = screen?.visibleFrame {
            let size = (menu.value(forKey: "size") as? NSSize) ?? NSSize(width: 260, height: 360)
            let margin: CGFloat = 4
            // 菜单自 point 向下展开；若底部越过可见区下沿，上移到菜单底部贴住下沿
            let bottom = point.y - size.height
            if bottom < visible.minY + margin {
                point.y = min(visible.minY + margin + size.height, visible.maxY - margin)
            }
            // 水平方向同样保证完整露出
            point.x = min(max(point.x, visible.minX + margin), visible.maxX - size.width - margin)
        }
        menu.popUp(positioning: nil, at: point, in: nil)
    }

    /// - Parameter onBlank: 是否在空白处右键。空白处只显示「新建文件夹 / 粘贴 / 刷新 / 排序」，
    ///   文件上右键则显示文件操作项且不含这几项；「粘贴」在剪贴板无文件时完全隐藏。
    private func contextMenu(onBlank: Bool = false) -> NSMenu {
        let menu = NSMenu()
        let urls = selectedURLs()
        let hasSelection = !urls.isEmpty
        let singleFile = urls.count == 1 && !isDirectory(urls[0])
        let canPaste = clipboardHasFiles()

        // 只在空白处右键显示的项
        let blankOnly: Set<ContextMenuItemID> = [.newFolder, .paste, .refresh, .sort]

        func add(_ title: String, _ action: Selector, _ key: String = "", enabled: Bool = true) {
            let item = menu.addItem(title: title, action: action, target: self, keyEquivalent: key)
            item.isEnabled = enabled
        }

        for id in AppSettings.contextMenuItems {
            if blankOnly.contains(id) {
                guard onBlank else { continue }              // 文件上右键不显示这三项
                if id == .paste && !canPaste { continue }    // 剪贴板无文件则完全隐藏「粘贴」
            } else if onBlank {
                continue                                     // 空白处右键只保留上面的三项
            }

            switch id {
            case .open:
                add(L("打开"), #selector(openSelected), "\r", enabled: hasSelection)
            case .openAlways:
                menu.addItem(alwaysOpenMenuItem(for: urls))
            case .openInOtherPane:
                add(L("在新窗格中打开"), #selector(openInOtherPane), enabled: hasSelection)
            case .openInNewWindow:
                add(L("新窗口打开"), #selector(openInNewWindow), enabled: hasSelection && isDirectory(urls[0]))
            case .openInTerminal:
                add(L("在终端打开"), #selector(openInTerminal))
            case .separatorAfterOpen, .separatorAfterHash, .separatorAfterRename,
                 .separatorAfterPaste, .separatorBeforeRefresh:
                menu.addItem(.separator())
            case .newFolder:
                add(L("新建文件夹"), #selector(newFolder))
            case .deletePermanently:
                // 按用户要求不再标红，与其它菜单项保持一致
                add(L("直接删除"), #selector(deleteSelectedPermanently), enabled: hasSelection)
            case .computeHash:
                let item = hashMenuItem()
                item.isEnabled = singleFile
                menu.addItem(item)
            case .rename:
                add(L("重命名"), #selector(renameSelected), enabled: hasSelection)
            case .cut:
                add(L("剪切"), #selector(cutSelected), "x", enabled: hasSelection)
            case .copy:
                add(L("复制"), #selector(copySelected), "c", enabled: hasSelection)
            case .paste:
                add(L("粘贴到此处"), #selector(pasteHere), "v")
            case .trash:
                // 无废纸篓的卷（NAS / U 盘等）不显示「移到废纸篓」，避免出现无法完成的菜单项
                guard hasSelection, urls.allSatisfy({ FileOperations.supportsTrash(at: $0) }) else { break }
                add(L("移到废纸篓"), #selector(trashSelected), enabled: true)
            case .copyPath:
                add(L("拷贝路径"), #selector(copyPath), enabled: hasSelection)
            case .revealInFinder:
                add(L("在访达中显示"), #selector(revealInFinder))
            case .showInfo:
                add(L("显示简介"), #selector(showInfo), enabled: hasSelection)
            case .refresh:
                add(L("刷新"), #selector(refresh), "r")
            case .sort:
                menu.addItem(sortSubMenuItem())
            case .sevenZip:
                // 压缩包右键显示解压组，其余显示压缩组；位置由偏好设置中的顺序决定
                guard hasSelection else { break }
                menu.addItem(.separator())
                menu.addItem(sevenZipMenuItem(for: urls))
            }
        }

        sanitizeSeparators(in: menu)
        return menu
    }

    // MARK: - 7-Zip 右键菜单

    private func sevenZipMenuItem(for urls: [URL]) -> NSMenuItem {
        let item = NSMenuItem(title: "7-Zip", action: nil, keyEquivalent: "")
        item.image = SevenZipIcon.archive
        let sub = NSMenu()
        let archives = urls.filter { SevenZip.isArchive($0) }

        func addSub(_ title: String, _ action: Selector, _ payload: [URL], icon: NSImage? = nil) {
            let subItem = NSMenuItem(title: title, action: action, keyEquivalent: "")
            subItem.target = self
            subItem.representedObject = payload
            if let icon { subItem.image = icon }
            sub.addItem(subItem)
        }

        if !archives.isEmpty {
            // 右键对象包含压缩包：解压相关操作
            addSub(L("用 7-Zip 打开"), #selector(zipOpenArchive(_:)), archives, icon: SevenZipIcon.view)
            addSub(L("解压文件…"), #selector(zipExtractFiles(_:)), archives, icon: SevenZipIcon.extract)
            addSub(L("解压到 \"\(archives[0].deletingPathExtension().lastPathComponent)\""),
                   #selector(zipExtractToFolder(_:)), archives, icon: SevenZipIcon.extractTo)
            addSub(L("解压到当前文件夹"), #selector(zipExtractHere(_:)), archives, icon: SevenZipIcon.extract)
        } else {
            // 普通文件/文件夹：压缩相关操作
            addSub(L("添加到压缩文件…"), #selector(zipAddToArchive(_:)), urls, icon: SevenZipIcon.add)
            addSub(L("添加到 \"\(currentURL.lastPathComponent)\""),
                   #selector(zipQuickAdd(_:)), urls, icon: SevenZipIcon.add)
        }
        item.submenu = sub
        return item
    }

    private func zipURLs(from sender: Any?) -> [URL] {
        (sender as? NSMenuItem)?.representedObject as? [URL] ?? []
    }

    @objc private func zipAddToArchive(_ sender: NSMenuItem) {
        let urls = zipURLs(from: sender)
        guard !urls.isEmpty else { return }
        let panel = SevenZipCompressPanel(directory: currentURL, defaultBaseName: currentURL.lastPathComponent)
        panel.onConfirm = { [weak self] archive, options in
            guard let self else { return }
            let result = SevenZip.compress(urls, to: archive, options: options)
            if result.ok {
                self.statusLabel.stringValue = L("已创建压缩包：\(archive.lastPathComponent)")
                self.refresh()
            } else {
                Dialog.alert(title: L("压缩失败"), message: result.stderr, window: self.view.window)
            }
        }
        panel.run()
    }

    @objc private func zipQuickAdd(_ sender: NSMenuItem) {
        let urls = zipURLs(from: sender)
        guard !urls.isEmpty else { return }
        var options = SevenZip.CompressOptions()
        options.format = AppSettings.sevenZipFormat
        options.level = AppSettings.sevenZipLevel
        let archive = SevenZip.defaultArchiveURL(in: currentURL, ext: options.fileExtension)
        let result = SevenZip.compress(urls, to: archive, options: options)
        if result.ok {
            statusLabel.stringValue = L("已创建压缩包：\(archive.lastPathComponent)")
            refresh()
        } else {
            Dialog.alert(title: L("压缩失败"), message: result.stderr, window: view.window)
        }
    }

    @objc private func zipOpenArchive(_ sender: NSMenuItem) {
        guard let archive = zipURLs(from: sender).first else { return }
        let browser = ArchiveBrowserController(archive: archive)
        browser.showWindow(nil)
        browser.open { ok, message in
            if !ok {
                Dialog.alert(title: L("打开压缩包失败"), message: message)
            }
        }
    }

    @objc private func zipExtractFiles(_ sender: NSMenuItem) {
        guard let archive = zipURLs(from: sender).first else { return }
        let base = archive.deletingPathExtension().lastPathComponent
        let panel = SevenZipExtractPanel(initialPath: archive.deletingLastPathComponent()
            .appendingPathComponent(base).path)
        panel.onConfirm = { [weak self] destination, password in
            guard let self else { return }
            try? FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
            let result = SevenZip.extract(archive, to: destination, password: password)
            if result.ok {
                self.statusLabel.stringValue = L("已解压到：\(destination.lastPathComponent)")
                self.refresh()
            } else {
                Dialog.alert(title: L("解压失败"), message: result.stderr, window: self.view.window)
            }
        }
        panel.run()
    }

    @objc private func zipExtractToFolder(_ sender: NSMenuItem) {
        guard let archive = zipURLs(from: sender).first else { return }
        let base = archive.deletingPathExtension().lastPathComponent
        let destination = archive.deletingLastPathComponent().appendingPathComponent(base)
        let result = SevenZip.extract(archive, to: destination)
        if result.ok {
            statusLabel.stringValue = L("已解压到：\(base)")
            refresh()
        } else {
            Dialog.alert(title: L("解压失败"), message: result.stderr, window: view.window)
        }
    }

    @objc private func zipExtractHere(_ sender: NSMenuItem) {
        guard let archive = zipURLs(from: sender).first else { return }
        let destination = archive.deletingLastPathComponent()
        let result = SevenZip.extract(archive, to: destination)
        if result.ok {
            statusLabel.stringValue = L("已解压到当前文件夹")
            refresh()
        } else {
            Dialog.alert(title: L("解压失败"), message: result.stderr, window: view.window)
        }
    }

    // MARK: - NSTableView 数据源 / 代理

    func numberOfRows(in tableView: NSTableView) -> Int { displayedItems.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard row < displayedItems.count, let column = tableColumn else { return nil }
        let item = displayedItems[row]
        // 每一列使用独立复用标识：列被拖动重排后不会拿另一列的单元格来用，
        // 避免图标/文字宽度沿用旧列的数据。
        let cellID = column.identifier
        let cell = tableView.makeView(withIdentifier: cellID, owner: self) as? NSTableCellView ?? {
            let newCell = FileTableCellView(frame: NSRect(x: 0, y: 0, width: 200, height: 24))
            newCell.identifier = cellID
            let imageView = IconPassthroughImageView(frame: NSRect(x: 4, y: 2, width: 18, height: 18))
            imageView.imageScaling = .scaleProportionallyUpOrDown
            newCell.addSubview(imageView)
            newCell.imageView = imageView
            let text = IconPassthroughTextField(labelWithString: "")
            text.frame = NSRect(x: 26, y: 3, width: 170, height: 18)
            text.lineBreakMode = .byTruncatingMiddle
            text.autoresizingMask = [.width]   // 列宽变化时文字域跟着单元格伸缩
            newCell.addSubview(text)
            newCell.textField = text
            return newCell
        }()
        switch column.identifier.rawValue {
        case "name":
            cell.imageView?.image = item.icon
            cell.textField?.stringValue = item.displayName
        case "modified":
            cell.imageView?.image = nil
            cell.textField?.stringValue = item.modified.map { DateFormatterStore.medium.string(from: $0) } ?? "--"
        case "size":
            cell.imageView?.image = nil
            cell.textField?.stringValue = item.isDirectory ? "--" : FileSizeFormatter.string(item.size)
        default:
            cell.imageView?.image = nil
            cell.textField?.stringValue = item.kind
        }
        layoutFileCellText(cell)
        // 单元格可能被复用：默认恢复标签显示，正在编辑的那一行仍保持隐藏
        cell.textField?.isHidden = (cell.textField === inlineRenameOriginalLabel)
        return cell
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        refreshStatus()
    }

    func tableView(_ tableView: NSTableView, sortDescriptorsDidChange oldDescriptors: [NSSortDescriptor]) {
        guard !isApplyingSortDescriptors else { return }
        let key = forcedSortKey?.rawValue ?? tableView.sortDescriptors.first?.key
        let ascending = forcedAscending ?? tableView.sortDescriptors.first?.ascending ?? true
        forcedSortKey = nil
        forcedAscending = nil
        guard let key, let sort = PaneSortKey(rawValue: key) else { return }
        sortKey = sort
        sortAscending = ascending
        isApplyingSortDescriptors = true
        tableView.sortDescriptors = [NSSortDescriptor(key: key, ascending: ascending)]
        isApplyingSortDescriptors = false
        applyFilterAndSort()
        delegate?.paneDidChangeState(self)
    }

    func tableView(_ tableView: NSTableView, menuForEvent event: NSEvent) -> NSMenu? {
        let point = tableView.convert(event.locationInWindow, from: nil)
        let row = tableView.row(at: point)
        let onBlank = row < 0
        if row >= 0, !tableView.selectedRowIndexes.contains(row) {
            tableView.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        } else if row < 0 {
            tableView.deselectAll(nil)
        }
        return contextMenu(onBlank: onBlank)
    }

    func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int) -> NSPasteboardWriting? {
        guard row < displayedItems.count else { return nil }
        (tableView as? PaneTableView)?.dragDidStart = true
        return displayedItems[row].url.dragPasteboardItem
    }

    /// 拖放操作类型：压缩包来源、按住 Option、或源文件位于只读卷时按复制处理。
    private func dragOperation(for info: NSDraggingInfo) -> NSDragOperation {
        let pasteboard = info.draggingPasteboard
        if pasteboard.string(forType: SevenZip.archiveDragMarker) == "1" { return .copy }
        if NSEvent.modifierFlags.contains(.option) { return .copy }
        let urls = (pasteboard.readObjects(forClasses: [NSURL.self], options: nil) as? [URL]) ?? []
        if urls.contains(where: { FileOperations.isOnReadOnlyVolume($0) }) { return .copy }
        return .move
    }

    func tableView(_ tableView: NSTableView, validateDrop info: NSDraggingInfo, proposedRow row: Int, proposedDropOperation operation: NSTableView.DropOperation) -> NSDragOperation {
        return dragOperation(for: info)
    }

    func tableView(_ tableView: NSTableView, acceptDrop info: NSDraggingInfo, row: Int, dropOperation: NSTableView.DropOperation) -> Bool {
        endDropTracking()
        return performDrop(info: info, row: row)
    }

    /// 列表行用自定义行视图：拖到文件夹行上时整行按选中样式亮起来
    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        FileRowView()
    }

    /// 整个窗格级别的拖放校验（用于容器视图接收非表格区域的拖放）
    func validateExternalDrop(_ info: NSDraggingInfo) -> NSDragOperation {
        return dragOperation(for: info)
    }

    /// 供图标视图判断是否落在文件夹 item 上
    func urlForDisplayedItem(at index: Int) -> URL? {
        guard index >= 0, index < displayedItems.count else { return nil }
        return displayedItems[index].url
    }

    /// 整个窗格级别的拖放处理：落到当前目录
    func handleExternalDrop(_ info: NSDraggingInfo) -> Bool {
        handleExternalDrop(info, into: currentURL)
    }

    /// 拖放时鼠标所在位置对应的目标文件夹：落在文件夹图格（图标视图）或文件夹行（列表视图）上就返回它。
    /// 图标视图的落点由 PaneContainerView 统一处理，这条路径是它的核心判断。
    func dropDestination(atWindowPoint point: NSPoint) -> URL? {
        guard let index = dropTargetIndex(atWindowPoint: point) else { return nil }
        return displayedItems[index].url
    }

    /// 拖动位置对应的文件夹图格 / 行号；不是文件夹时返回 nil
    private func dropTargetIndex(atWindowPoint point: NSPoint) -> Int? {
        switch viewMode {
        case .icon:
            let local = collectionView.convert(point, from: nil)
            guard let indexPath = collectionView.indexPathForItem(at: local),
                  indexPath.item < displayedItems.count,
                  displayedItems[indexPath.item].isDirectory else { return nil }
            return indexPath.item
        case .list:
            let local = tableView.convert(point, from: nil)
            let row = tableView.row(at: local)
            guard row >= 0, row < displayedItems.count, displayedItems[row].isDirectory else { return nil }
            return row
        }
    }

    /// 拖动经过时点亮目标文件夹（与「被选中」同样的蓝色），并更新状态栏提示；
    /// 传 nil 表示离开 / 松手，全部恢复
    func updateDropTarget(atWindowPoint point: NSPoint?) {
        let index = point.flatMap { dropTargetIndex(atWindowPoint: $0) }
        setDropTarget(index: index)
        updateDropHint(index.map { displayedItems[$0].url })
    }

    /// 拖动开始时启动轮询：各视图的 draggingEntered/Exited 在自拖场景不可靠，
    /// 直接按鼠标位置算目标更准（停留不动时高亮也不会丢，离开窗格立即熄灭）
    func beginDropTracking() {
        guard dropTrackingTimer == nil else { return }
        let timer = Timer(timeInterval: 0.1, repeats: true) { [weak self] _ in
            self?.refreshDropTargetFromMouse()
        }
        // 拖动时 RunLoop 处于 eventTracking 模式，必须用 common 模式才跑得起来
        RunLoop.main.add(timer, forMode: .common)
        dropTrackingTimer = timer
        refreshDropTargetFromMouse()
    }

    /// 松手、取消或离开窗格后收尾
    func endDropTracking() {
        dropTrackingTimer?.invalidate()
        dropTrackingTimer = nil
        clearDropTarget()
    }

    private func refreshDropTargetFromMouse() {
        // 鼠标键松开就说明拖拽结束了（在别的地方松手也一样）
        guard NSEvent.pressedMouseButtons != 0 else { endDropTracking(); return }
        guard let window = view.window, window.isVisible else { clearDropTarget(); return }
        let inWindow = window.convertPoint(fromScreen: NSEvent.mouseLocation)
        guard view.bounds.contains(view.convert(inWindow, from: nil)) else {
            // 拖到别的窗格 / 别的程序上：本窗格不再显示高亮
            clearDropTarget()
            return
        }
        updateDropTarget(atWindowPoint: inWindow)
    }

    /// 结束或离开拖放：取消目标文件夹的点亮
    func clearDropTarget() {
        setDropTarget(index: nil)
        updateDropHint(nil)
    }

    /// 把目标文件夹的图格 / 行画成选中样式；先前那个同时复原
    private func setDropTarget(index: Int?) {
        guard index != highlightedDropIndex else { return }
        let previous = highlightedDropIndex
        highlightedDropIndex = index
        // 目标行可能已经滚出可视区，取不到视图时下次滚动会重建，这里忽略即可
        switch viewMode {
        case .icon:
            for candidate in [previous, index] {
                guard let candidate, candidate < displayedItems.count,
                      let item = collectionView.item(at: IndexPath(item: candidate, section: 0)) as? IconCollectionViewItem
                else { continue }
                item.isDropTarget = (candidate == index)
            }
        case .list:
            for candidate in [previous, index] {
                guard let candidate else { continue }
                let view = tableView.rowView(atRow: candidate, makeIfNecessary: false)
                (view as? FileRowView)?.isDropTarget = (candidate == index)
            }
        }
    }

    /// 拖到文件夹上时在状态栏提示松手去向，其余位置恢复默认状态文字
    private var dropHintURL: URL?
    /// 当前被点亮的拖放目标（图标视图的图格索引 / 列表视图的行号）
    private var highlightedDropIndex: Int?
    /// 拖动过程中按 0.1s 轮询鼠标位置，用于点亮目标文件夹
    private var dropTrackingTimer: Timer?
    func updateDropHint(_ url: URL?) {
        guard dropHintURL != url else { return }
        dropHintURL = url
        if let url {
            statusLabel.stringValue = L("松开即移入") + "「\(url.lastPathComponent)」"
        } else {
            refreshStatus()
        }
    }

    /// 整个窗格级别的拖放处理：落到指定目录（图标视图落在文件夹上时传入该文件夹）
    func handleExternalDrop(_ info: NSDraggingInfo, into destination: URL) -> Bool {
        let pasteboard = info.draggingPasteboard
        let urls = (pasteboard.readObjects(forClasses: [NSURL.self], options: nil) as? [URL]) ?? []
        guard !urls.isEmpty else { return false }
        let fromArchive = pasteboard.string(forType: SevenZip.archiveDragMarker) == "1"
        let results = FileOperations.copyItems(urls, into: destination,
                                               move: !fromArchive && !NSEvent.modifierFlags.contains(.option))
        refresh()
        results.first.map { select(url: $0) }
        return !results.isEmpty
    }

    private func performDrop(info: NSDraggingInfo, row: Int) -> Bool {
        let pasteboard = info.draggingPasteboard
        let urls = (pasteboard.readObjects(forClasses: [NSURL.self], options: nil) as? [URL]) ?? []
        guard !urls.isEmpty else { return false }
        var destination = currentURL
        if row >= 0, row < displayedItems.count, displayedItems[row].isDirectory {
            destination = displayedItems[row].url
        }
        // 从压缩包浏览窗口拖出的条目来自临时目录：一律复制，不能“移动”掉，否则无法继续拖放。
        let fromArchive = pasteboard.string(forType: SevenZip.archiveDragMarker) == "1"
        let moving = !fromArchive && !NSEvent.modifierFlags.contains(.option)
        let results = FileOperations.copyItems(urls, into: destination, move: moving)
        refresh()
        results.first.map { select(url: $0) }
        return !results.isEmpty
    }

    // MARK: - NSCollectionView 数据源 / 代理

    func numberOfSections(in collectionView: NSCollectionView) -> Int { 1 }

    func collectionView(_ collectionView: NSCollectionView, numberOfItemsInSection section: Int) -> Int { displayedItems.count }

    func collectionView(_ collectionView: NSCollectionView, itemForRepresentedObjectAt indexPath: IndexPath) -> NSCollectionViewItem {
        let item = collectionView.makeItem(withIdentifier: itemIdentifier, for: indexPath)
        guard let iconItem = item as? IconCollectionViewItem, indexPath.item < displayedItems.count else { return item }
        // 宽度必须取「这个格子实际的 frame 宽度」：effectiveIconCellWidth 是布局刚更新过的值，
        // 与已存在的格子可能差几 pt，会让同一行里的文件名一个按 1 行、一个按 2 行折行。
        let cellWidth = collectionView.collectionViewLayout?
            .layoutAttributesForItem(at: indexPath)?.frame.width ?? effectiveIconCellWidth
        iconItem.configure(with: displayedItems[indexPath.item], paneIndex: index,
                           cellWidth: cellWidth, iconSize: currentIconSize)
        // 只给真正进入可视范围的格子排缩略图任务；大图目录不再在进入时全量解码
        requestThumbnailIfNeeded(at: indexPath.item)
        return iconItem
    }

    /// 正在生成缩略图的文件路径，避免滚动来回复复排队
    private var pendingThumbnails = Set<String>()

    private func requestThumbnailIfNeeded(at index: Int) {
        guard index < displayedItems.count else { return }
        let item = displayedItems[index]
        guard item.isImage, item.thumbnail == nil else { return }
        let path = item.url.path
        guard !pendingThumbnails.contains(path) else { return }
        pendingThumbnails.insert(path)
        let token = loadGeneration
        IconCache.requestThumbnail(for: item.url, modified: item.modified) { [weak self] image in
            guard let self else { return }
            self.pendingThumbnails.remove(path)
            // 已切到别的目录就不再回填
            guard let image, token == self.loadGeneration else { return }
            self.applyThumbnail(image, for: item.url)
        }
    }

    /// 缩略图生成完毕后回填到数据模型与当前可见的那一格
    private func applyThumbnail(_ image: NSImage, for url: URL) {
        var cellIndex: Int?
        if let index = displayedItems.firstIndex(where: { $0.url == url }) {
            if displayedItems[index].thumbnail == nil {
                displayedItems[index].thumbnail = image
                cellIndex = index
            }
        }
        if let index = items.firstIndex(where: { $0.url == url }) {
            items[index].thumbnail = image
        }
        guard viewMode == .icon, let index = cellIndex else { return }
        if let visible = collectionView.item(at: IndexPath(item: index, section: 0)) as? IconCollectionViewItem {
            visible.applyThumbnail(image)
        }
    }

    func collectionView(_ collectionView: NSCollectionView, didSelectItemsAt indexPaths: Set<IndexPath>) {
        refreshStatus()
    }

    func collectionView(_ collectionView: NSCollectionView, didDeselectItemsAt indexPaths: Set<IndexPath>) {
        refreshStatus()
    }

    func collectionView(_ collectionView: NSCollectionView, menuForEvent event: NSEvent) -> NSMenu? {
        let point = collectionView.convert(event.locationInWindow, from: nil)
        let indexPath = collectionView.indexPathForItem(at: point)
        let onBlank = indexPath == nil
        if let indexPath {
            if !collectionView.selectionIndexes.contains(indexPath.item) {
                collectionView.selectItems(at: [indexPath], scrollPosition: [])
            }
        } else {
            collectionView.deselectAll(nil)
        }
        return contextMenu(onBlank: onBlank)
    }

    func collectionView(_ collectionView: NSCollectionView, pasteboardWriterForItemAt indexPath: IndexPath) -> NSPasteboardWriting? {
        guard indexPath.item < displayedItems.count else { return nil }
        (collectionView as? IconCollectionView)?.dragDidStart = true
        return displayedItems[indexPath.item].url.dragPasteboardItem
    }

    /// 本次从本窗格拖出去的文件，拖动结束时补做“同窗格内拖进文件夹”要用
    private var draggingURLs: [URL] = []

    func collectionView(_ collectionView: NSCollectionView, draggingSession session: NSDraggingSession,
                        willBeginAt screenPoint: NSPoint, forItemsAt indexPaths: Set<IndexPath>) {
        draggingURLs = indexPaths.compactMap { $0.item < displayedItems.count ? displayedItems[$0.item].url : nil }
        // 同窗格内的落点由 endedAt 补做，AppKit 收不到“已接受”的回调，松手时会先给拖动图片
        // 播一段飞回原位的动画，等刷新后文件才消失。关掉归位动画，让文件直接落到目标文件夹。
        session.animatesToStartingPositionsOnCancelOrFail = false
        beginDropTracking()
    }

    func collectionView(_ collectionView: NSCollectionView, draggingSession session: NSDraggingSession,
                        endedAt screenPoint: NSPoint, dragOperation operation: NSDragOperation) {
        completeDropInsidePane(atScreenPoint: screenPoint, operation: operation, in: collectionView)
    }

    func tableView(_ tableView: NSTableView, draggingSession session: NSDraggingSession,
                   willBeginAt screenPoint: NSPoint, forRowIndexes rowIndexes: IndexSet) {
        draggingURLs = rowIndexes.compactMap { $0 < displayedItems.count ? displayedItems[$0].url : nil }
        beginDropTracking()
    }

    func tableView(_ tableView: NSTableView, draggingSession session: NSDraggingSession,
                   endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        completeDropInsidePane(atScreenPoint: screenPoint, operation: operation, in: tableView)
    }

    /// 同一个窗格里把文件拖到文件夹上：集合视图 / 表格既是拖动源又是目标时，
    /// AppKit 松手不会派发落点回调（只发 draggingExited），操作类型为空。
    /// 这里在拖动结束时判断松手点是否落在本窗格的文件夹上，是就自己完成移动。
    private func completeDropInsidePane(atScreenPoint screenPoint: NSPoint, operation: NSDragOperation, in view: NSView) {
        defer {
            draggingURLs = []
            endDropTracking()
        }
        // 按 Esc 取消时也会带着空操作结束，此时鼠标键还按着，不能当成“落在文件夹上”
        guard operation.isEmpty, !draggingURLs.isEmpty, NSEvent.pressedMouseButtons == 0 else { return }
        guard let window = view.window else { return }
        let local = view.convert(window.convertPoint(fromScreen: screenPoint), from: nil)
        guard view.bounds.contains(local), let target = folderURL(at: local, in: view) else {
            return
        }
        // 拖到自身上（或自身就是目标）不做任何事，避免把文件夹塞进自己里面
        let sources = draggingURLs.filter { $0.standardizedFileURL != target.standardizedFileURL }
        guard !sources.isEmpty else { return }
        let results = FileOperations.copyItems(sources, into: target,
                                               move: !NSEvent.modifierFlags.contains(.option))
        refresh()
        results.first.map { select(url: $0) }
    }

    /// 视图内坐标 → 该位置的文件夹（图标视图落在文件夹图格上、列表视图落在文件夹行上）
    private func folderURL(at local: NSPoint, in view: NSView) -> URL? {
        if let collection = view as? NSCollectionView {
            guard let indexPath = collection.indexPathForItem(at: local),
                  indexPath.item < displayedItems.count else { return nil }
            let item = displayedItems[indexPath.item]
            return item.isDirectory ? item.url : nil
        }
        if let table = view as? NSTableView {
            let row = table.row(at: local)
            guard row >= 0, row < displayedItems.count else { return nil }
            let item = displayedItems[row]
            return item.isDirectory ? item.url : nil
        }
        return nil
    }

    func collectionView(_ collectionView: NSCollectionView, acceptDrop draggingInfo: NSDraggingInfo, indexPath: IndexPath, dropOperation: NSCollectionView.DropOperation) -> Bool {
        endDropTracking()
        let urls = (draggingInfo.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: nil) as? [URL]) ?? []
        guard !urls.isEmpty else { return false }
        var destination = currentURL
        if dropOperation == .on, indexPath.item < displayedItems.count, displayedItems[indexPath.item].isDirectory {
            destination = displayedItems[indexPath.item].url
        }
        let fromArchive = draggingInfo.draggingPasteboard.string(forType: SevenZip.archiveDragMarker) == "1"
        let results = FileOperations.copyItems(urls, into: destination,
                                               move: !fromArchive && !NSEvent.modifierFlags.contains(.option))
        refresh()
        results.first.map { select(url: $0) }
        return !results.isEmpty
    }

    func collectionView(_ collectionView: NSCollectionView, layout collectionViewLayout: NSCollectionViewLayout, sizeForItemAt indexPath: IndexPath) -> NSSize {
        guard indexPath.item < displayedItems.count else { return iconCellSize() }
        // 直接沿用布局算好的格子尺寸：高度按行内最长文件名定，
        // 自己再算一遍（用另一份宽度）会和实际排布差出一行，文件名就被裁掉。
        if let frame = collectionViewLayout.layoutAttributesForItem(at: indexPath)?.frame, frame.height > 0 {
            return frame.size
        }
        return iconCellSize(lines: iconRowLineCount(forItemAt: indexPath.item,
                                                   cellWidth: effectiveIconCellWidth))
    }

    // MARK: - 供菜单校验使用

    func stateValues() -> (mode: PaneViewMode, sort: PaneSortKey, url: URL) {
        (viewMode, sortKey, currentURL)
    }

    func setValues(mode: PaneViewMode? = nil, sort: PaneSortKey? = nil) {
        if let mode { viewMode = mode }
        if let sort { sortKey = sort }
        applyViewMode()
        applyFilterAndSort()
    }

    var paneViewMode: PaneViewMode { viewMode }
    var paneSortKey: PaneSortKey { sortKey }
}

private extension NSMenu {
    @discardableResult
    func addItem(title: String, action: Selector, target: AnyObject?, keyEquivalent: String) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: keyEquivalent)
        item.target = target
        addItem(item)
        return item
    }
}

extension PaneViewController {
    func collectionView(_ collectionView: NSCollectionView, validateDrop draggingInfo: NSDraggingInfo, proposedIndexPath proposedDropIndexPath: AutoreleasingUnsafeMutablePointer<IndexPath>, dropOperation proposedDropOperation: UnsafeMutablePointer<NSCollectionView.DropOperation>) -> NSDragOperation {
        // 落在文件夹图格上时用 .on（放进文件夹）；落在别处按“放到当前目录”处理
        let index = proposedDropIndexPath.pointee.item
        if index < displayedItems.count, displayedItems[index].isDirectory {
            proposedDropOperation.pointee = .on
        }
        return dragOperation(for: draggingInfo)
    }
}

/// 路径栏容器：点空白区域（面包屑右侧）时回调，用于弹出 bash 路径
final class PathBarView: NSView {
    var onEmptyAreaClick: (() -> Void)?

    override func mouseDown(with event: NSEvent) {
        onEmptyAreaClick?()
    }
}

/// 面包屑路径控件：点中路径元件走原来的跳转逻辑，点空白区域不拦截（交给父视图）
final class PanePathControl: NSPathControl {
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let cell = cell as? NSPathCell, !cell.pathComponentCells.isEmpty else { return nil }
        let local = convert(point, from: superview)
        for component in cell.pathComponentCells {
            if cell.rect(of: component, withFrame: bounds, in: self).contains(local) {
                return super.hitTest(point)
            }
        }
        return nil
    }
}

/// 地址栏切换成 bash 文本时使用的输入框：Esc 直接恢复面包屑
final class PathBashField: NSTextField {
    var onEscape: (() -> Void)?

    override func cancelOperation(_ sender: Any?) {
        onEscape?()
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { // Esc
            onEscape?()
            return
        }
        super.keyDown(with: event)
    }
}

/// 多行重命名时让文字始终贴在输入框顶部，多出的框体高度向下覆盖下一行图标
private final class TopAlignedTextFieldCell: NSTextFieldCell {
    var textHeight: CGFloat = 0

    override func titleRect(forBounds rect: NSRect) -> NSRect {
        // textHeight = 0 用于列表视图单行重命名：交给系统默认布局，
        // 与未编辑的文件名标签使用同一文字区域，避免文字被压小/下移。
        guard textHeight > 0 else { return super.titleRect(forBounds: rect) }
        let height = min(max(1, textHeight), max(1, rect.height - 4))
        // NSTextField 是 flipped 视图：bounds 的 minY 才是顶部。
        // 之前按 maxY 计算会把文字压到框体底部，导致编辑文字与原文件名错开、中间空出一块。
        return NSRect(x: rect.minX + 2,
                      y: rect.minY + 2,
                      width: max(1, rect.width - 4),
                      height: height)
    }

    override func edit(withFrame rect: NSRect, in controlView: NSView, editor textObj: NSText, delegate: Any?, event: NSEvent?) {
        let frame = textHeight > 0 ? titleRect(forBounds: rect) : rect
        super.edit(withFrame: frame, in: controlView, editor: textObj, delegate: delegate, event: event)
    }

    override func select(withFrame rect: NSRect, in controlView: NSView, editor textObj: NSText, delegate: Any?, start selStart: Int, length selLength: Int) {
        let frame = textHeight > 0 ? titleRect(forBounds: rect) : rect
        super.select(withFrame: frame, in: controlView, editor: textObj, delegate: delegate, start: selStart, length: selLength)
    }
}

/// 就地重命名用的输入框：回车 / Tab 提交，Esc 取消
final class InlineRenameField: NSTextField {
    var onCancel: (() -> Void)?
    var preferredTextHeight: CGFloat = 0 {
        didSet {
            (cell as? TopAlignedTextFieldCell)?.textHeight = preferredTextHeight
            needsDisplay = true
        }
    }

    private func installCell() {
        let customCell = TopAlignedTextFieldCell(textCell: "")
        customCell.wraps = true
        customCell.isScrollable = false
        customCell.lineBreakMode = .byWordWrapping
        // 替换 cell 会重置可编辑性，必须显式恢复，否则无法成为第一响应者、无法输入
        customCell.isEditable = true
        customCell.isSelectable = true
        cell = customCell
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        installCell()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        installCell()
    }

    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 53: // Esc
            onCancel?()
            return
        case 36, 76, 48: // Return / 小键盘 Enter / Tab
            if let action, let target {
                NSApp.sendAction(action, to: target, from: self)
            }
            return
        default:
            super.keyDown(with: event)
        }
    }

    override func cancelOperation(_ sender: Any?) {
        onCancel?()
    }
}
