import Foundation
import AppKit

/// 嵌入「布局」页底部的网络 NAS 管理区块：已配置列表 + 添加 / 移除。
/// 添加走三步向导（地址 → 账号密码 → 多选共享），移除会清钥匙串并卸载挂载。
final class NASSettingsView: NSView {
    private let tableView = NSTableView()
    private let scrollView = NSScrollView()
    private let addButton = NSButton()
    private let renameButton = NSButton()
    private let removeButton = NSButton()
    private let hintLabel = NSTextField(labelWithString: "")
    private var mounts: [NASMount] = []
    // 必须强引用向导：NSButton.target 是弱引用，局部变量释放后「检测」等按钮会全部失效
    private var wizard: NASWizard?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        build()
        reload()
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func build() {
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.borderType = .bezelBorder
        scrollView.drawsBackground = true

        let nameCol = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("name"))
        nameCol.title = L("名称")
        nameCol.width = 140
        let pathCol = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("path"))
        pathCol.title = L("地址")
        pathCol.width = 320
        tableView.addTableColumn(nameCol)
        tableView.addTableColumn(pathCol)
        tableView.rowHeight = 21
        tableView.intercellSpacing = NSSize(width: 0, height: 1)
        tableView.usesAlternatingRowBackgroundColors = true
        tableView.allowsMultipleSelection = false
        tableView.allowsEmptySelection = true
        tableView.dataSource = self
        tableView.delegate = self
        scrollView.documentView = tableView
        addSubview(scrollView)

        addButton.title = L("添加 NAS…")
        addButton.bezelStyle = .rounded
        addButton.target = self
        addButton.action = #selector(addNAS)
        addSubview(addButton)

        renameButton.title = L("重命名")
        renameButton.bezelStyle = .rounded
        renameButton.target = self
        renameButton.action = #selector(renameNAS)
        addSubview(renameButton)

        removeButton.title = L("移除")
        removeButton.bezelStyle = .rounded
        removeButton.target = self
        removeButton.action = #selector(removeNAS)
        addSubview(removeButton)

        // 双击名称单元格直接改名
        tableView.doubleAction = #selector(renameNAS)
        tableView.target = self

        hintLabel.stringValue = L("选中后点「重命名」可改显示名称")
        hintLabel.font = NSFont.systemFont(ofSize: 11)
        hintLabel.textColor = .tertiaryLabelColor
        hintLabel.lineBreakMode = .byTruncatingTail
        addSubview(hintLabel)
    }

    override func layout() {
        super.layout()
        let w = bounds.width, h = bounds.height
        scrollView.frame = NSRect(x: 0, y: 34, width: w, height: max(0, h - 38))
        addButton.frame = NSRect(x: 0, y: 4, width: 100, height: 26)
        renameButton.frame = NSRect(x: 108, y: 4, width: 64, height: 26)
        removeButton.frame = NSRect(x: 180, y: 4, width: 64, height: 26)
        hintLabel.frame = NSRect(x: 252, y: 8, width: max(0, w - 252), height: 18)
    }

    /// 供外部（布局页重建 / 配置变化）刷新列表
    func refresh() { reload() }

    private func reload() {
        mounts = AppSettings.nasMounts
        // 无数据时关掉斑马纹，避免空行看起来像有内容
        tableView.usesAlternatingRowBackgroundColors = !mounts.isEmpty
        tableView.reloadData()
    }

    @objc private func addNAS() {
        let wizard = NASWizard { [weak self] in
            self?.reload()
        }
        self.wizard = wizard
        guard let sheet = wizard.window else { return }
        if let parent = window {
            parent.beginSheet(sheet) { [weak self] _ in
                self?.wizard = nil
            }
        } else {
            // 非 sheet 场景下结束时也释放强引用
            NotificationCenter.default.addObserver(
                forName: NSWindow.willCloseNotification, object: sheet, queue: .main
            ) { [weak self] _ in
                self?.wizard = nil
            }
            sheet.makeKeyAndOrderFront(nil)
        }
    }

    @objc private func renameNAS() {
        // 双击时优先用点击行，按钮点击时用选中行
        let row = tableView.clickedRow >= 0 ? tableView.clickedRow : tableView.selectedRow
        guard row >= 0, row < mounts.count else { return }
        let mount = mounts[row]

        let alert = NSAlert()
        alert.messageText = L("重命名 NAS")
        alert.informativeText = L("输入新的显示名称，侧边栏与列表会同步更新。")
        alert.addButton(withTitle: L("确定"))
        alert.addButton(withTitle: L("取消"))
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
        field.stringValue = mount.displayName
        field.font = NSFont.systemFont(ofSize: 13)
        alert.accessoryView = field
        alert.window.initialFirstResponder = field
        guard alert.runModal() == .alertFirstButtonReturn else { return }

        let newName = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !newName.isEmpty, newName != mount.displayName else { return }

        var list = AppSettings.nasMounts
        if let idx = list.firstIndex(where: { $0.id == mount.id }) {
            list[idx].displayName = newName
            AppSettings.nasMounts = list   // setter 会发通知，侧边栏随之刷新
        }
        reload()
    }

    @objc private func removeNAS() {
        let row = tableView.selectedRow
        guard row >= 0, row < mounts.count else { return }
        let mount = mounts[row]
        let alert = NSAlert()
        alert.messageText = L("移除 NAS 挂载点")
        alert.informativeText = L("确定要移除「\(mount.displayName)」吗？密码也会一并从钥匙串删除。")
        alert.addButton(withTitle: L("移除"))
        alert.addButton(withTitle: L("取消"))
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        NASKeychain.remove(host: mount.host, username: mount.username, share: mount.share)
        NASManager.shared.unmount(mount)
        var list = AppSettings.nasMounts
        list.removeAll { $0.id == mount.id }
        AppSettings.nasMounts = list
        reload()
    }
}

// MARK: - TableView 数据源

extension NASSettingsView: NSTableViewDataSource, NSTableViewDelegate {
    func numberOfRows(in tableView: NSTableView) -> Int { mounts.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let mount = mounts[row]
        let cell = NSTextField(labelWithString: "")
        cell.font = NSFont.systemFont(ofSize: 12)
        cell.lineBreakMode = .byTruncatingMiddle
        if tableColumn?.identifier.rawValue == "name" {
            cell.stringValue = mount.displayName
        } else {
            cell.stringValue = "smb://\(mount.host)/\(mount.share)  (\(mount.username))"
        }
        return cell
    }
}

// MARK: - 添加 NAS 向导

/// sheet 弹出时没有标题栏红绿灯，用自定义 contentView 捕获 Esc 关闭
private final class NASWizardContentView: NSView {
    var onCancel: (() -> Void)?
    override func cancelOperation(_ sender: Any?) {
        onCancel?()
    }
}

final class NASWizard: NSObject {
    var window: NSWindow?
    private var host = ""
    private var username = ""
    private var password = ""
    private var shares: [(name: String, type: String)] = []
    private var selectedShares: Set<String> = []
    private var onDone: (() -> Void)?

    private let titleLabel = NSTextField(labelWithString: "")
    private let messageLabel = NSTextField(labelWithString: "")
    private let inputField = NSTextField()
    private let passwordField = NSSecureTextField()
    private let shareTableView = NSTableView()
    private let shareScrollView = NSScrollView()
    private let progress = NSProgressIndicator()
    private let backButton = NSButton()
    private let nextButton = NSButton()
    private let cancelButton = NSButton()

    private enum Step { case host, credentials, shares }
    private var step: Step = .host

    init(onDone: @escaping () -> Void) {
        super.init()
        self.onDone = onDone
        let win = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 460, height: 340),
                           styleMask: [.titled, .closable], backing: .buffered, defer: false)
        win.title = L("添加 NAS")
        win.isReleasedWhenClosed = false
        let content = NASWizardContentView(frame: NSRect(x: 0, y: 0, width: 460, height: 340))
        content.onCancel = { [weak self] in self?.close() }
        win.contentView = content
        window = win
        build()
        showStep(.host)
    }

    private func build() {
        guard let content = window?.contentView else { return }
        titleLabel.font = NSFont.systemFont(ofSize: 15, weight: .semibold)
        content.addSubview(titleLabel)

        messageLabel.font = NSFont.systemFont(ofSize: 12)
        messageLabel.textColor = .secondaryLabelColor
        messageLabel.lineBreakMode = .byWordWrapping
        content.addSubview(messageLabel)

        inputField.font = NSFont.systemFont(ofSize: 13)
        inputField.placeholderString = "192.168.1.100"
        content.addSubview(inputField)

        passwordField.font = NSFont.systemFont(ofSize: 13)
        passwordField.placeholderString = L("密码")
        content.addSubview(passwordField)

        shareScrollView.hasVerticalScroller = true
        shareScrollView.borderType = .bezelBorder
        let col = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("share"))
        col.title = L("共享文件夹")
        col.width = 380
        shareTableView.addTableColumn(col)
        shareTableView.rowHeight = 24
        shareTableView.dataSource = self
        shareTableView.delegate = self
        shareScrollView.documentView = shareTableView
        content.addSubview(shareScrollView)

        progress.style = .spinning
        progress.isIndeterminate = true
        progress.isHidden = true
        content.addSubview(progress)

        backButton.title = L("上一步")
        backButton.bezelStyle = .rounded
        backButton.target = self
        backButton.action = #selector(back)
        content.addSubview(backButton)

        nextButton.title = L("下一步")
        nextButton.bezelStyle = .rounded
        nextButton.target = self
        nextButton.action = #selector(next)
        content.addSubview(nextButton)

        // sheet 弹出时窗口不显示标题栏红绿灯，必须提供显式「取消」按钮
        cancelButton.title = L("取消")
        cancelButton.bezelStyle = .rounded
        cancelButton.target = self
        cancelButton.action = #selector(cancelWizard)
        content.addSubview(cancelButton)
    }

    private func showStep(_ newStep: Step) {
        step = newStep
        guard let content = window?.contentView else { return }
        let w = content.bounds.width
        titleLabel.frame = NSRect(x: 24, y: 292, width: w - 48, height: 22)
        messageLabel.frame = NSRect(x: 24, y: 250, width: w - 48, height: 40)
        backButton.frame = NSRect(x: 24, y: 20, width: 80, height: 28)
        backButton.isHidden = (newStep == .host)
        cancelButton.frame = NSRect(x: w - 192, y: 20, width: 80, height: 28)
        nextButton.frame = NSRect(x: w - 104, y: 20, width: 80, height: 28)
        progress.frame = NSRect(x: w - 228, y: 24, width: 20, height: 20)

        inputField.isHidden = true
        passwordField.isHidden = true
        shareScrollView.isHidden = true

        switch newStep {
        case .host:
            titleLabel.stringValue = L("第 1 步：输入 NAS 地址")
            messageLabel.stringValue = L("请输入 NAS 的 IPv4 地址，软件会自动拼接 smb://地址/ 进行检测。")
            inputField.isHidden = false
            inputField.frame = NSRect(x: 24, y: 210, width: w - 48, height: 26)
            inputField.stringValue = host
            nextButton.title = L("检测")
            focus(inputField)
        case .credentials:
            titleLabel.stringValue = L("第 2 步：输入用户名和密码")
            messageLabel.stringValue = L("正在检测 smb://\(host)/ ，请输入访问该 NAS 的账号。")
            inputField.isHidden = false
            passwordField.isHidden = false
            inputField.frame = NSRect(x: 24, y: 210, width: w - 48, height: 26)
            passwordField.frame = NSRect(x: 24, y: 172, width: w - 48, height: 26)
            inputField.placeholderString = L("用户名")
            inputField.stringValue = username
            passwordField.stringValue = password
            nextButton.title = L("检测共享")
            focus(inputField)
        case .shares:
            titleLabel.stringValue = L("第 3 步：选择要添加的共享文件夹")
            messageLabel.stringValue = L("找到 \(shares.count) 个共享文件夹，勾选要添加为挂载点的目录。")
            shareScrollView.isHidden = false
            shareScrollView.frame = NSRect(x: 24, y: 70, width: w - 48, height: 160)
            shareTableView.reloadData()
            nextButton.title = L("完成")
        }
    }

    private func focus(_ field: NSView) {
        window?.makeFirstResponder(field)
    }

    private func setBusy(_ busy: Bool) {
        progress.isHidden = !busy
        if busy { progress.startAnimation(nil) } else { progress.stopAnimation(nil) }
        nextButton.isEnabled = !busy
        backButton.isEnabled = !busy
        cancelButton.isEnabled = !busy
    }

    @objc private func cancelWizard() {
        close()
    }

    @objc private func back() {
        switch step {
        case .shares: showStep(.credentials)
        case .credentials: showStep(.host)
        case .host: break
        }
    }

    @objc private func next() {
        switch step {
        case .host:
            let value = inputField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !value.isEmpty else { alert(L("请输入 IPv4 地址")); return }
            host = value
            showStep(.credentials)
        case .credentials:
            username = inputField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            password = passwordField.stringValue
            guard !username.isEmpty, !password.isEmpty else { alert(L("请输入用户名和密码")); return }
            setBusy(true)
            NASManager.shared.listShares(host: host, username: username, password: password) { [weak self] result in
                DispatchQueue.main.async {
                    guard let self else { return }
                    self.setBusy(false)
                    switch result {
                    case .failure(let err): self.alert(err.localizedDescription)
                    case .success(let shares):
                        self.shares = shares
                        self.selectedShares = []
                        self.showStep(.shares)
                    }
                }
            }
        case .shares:
            guard !selectedShares.isEmpty else { alert(L("请至少勾选一个共享文件夹")); return }
            setBusy(true)
            for share in selectedShares {
                NASKeychain.save(host: host, username: username, share: share, password: password)
                let mount = NASMount(id: UUID(), host: host, share: share,
                                     username: username, displayName: "NAS · \(share)")
                var list = AppSettings.nasMounts
                if !list.contains(where: { $0.host == host && $0.share == share && $0.username == username }) {
                    list.append(mount)
                    AppSettings.nasMounts = list
                }
                _ = NASManager.shared.mount(mount)
            }
            setBusy(false)
            onDone?()
            close()
        }
    }

    private func alert(_ message: String) {
        let a = NSAlert()
        a.messageText = L("无法继续")
        a.informativeText = message
        a.addButton(withTitle: L("好"))
        if let win = window { a.beginSheetModal(for: win) { _ in } }
    }

    private func close() {
        guard let win = window else { return }
        if win.isSheet { win.sheetParent?.endSheet(win) } else { win.orderOut(nil) }
    }
}

// MARK: - 共享列表

extension NASWizard: NSTableViewDataSource, NSTableViewDelegate {
    func numberOfRows(in tableView: NSTableView) -> Int { shares.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let share = shares[row]
        let cell = NSTableCellView()
        let check = NSButton(checkboxWithTitle: "\(share.name)   (\(share.type))", target: self, action: #selector(toggleShare(_:)))
        check.tag = row
        check.state = selectedShares.contains(share.name) ? .on : .off
        check.frame = NSRect(x: 4, y: 2, width: 370, height: 20)
        cell.addSubview(check)
        return cell
    }

    @objc private func toggleShare(_ sender: NSButton) {
        let name = shares[sender.tag].name
        if sender.state == .on { selectedShares.insert(name) } else { selectedShares.remove(name) }
    }
}
