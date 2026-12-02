import AppKit

/// 文件复制/移动的线程安全状态：累计字节、暂停/取消标志。
/// 复制线程逐块写入前调用 shouldContinue（暂停时阻塞等待），每块写入后 add(bytes:)。
final class CopyProgressState {
    private let lock = NSCondition()
    private var _copied: Int64 = 0
    private var _paused = false
    private var _cancelled = false
    private var _currentFile: String = ""
    private var _currentIndex: Int = 0

    var copied: Int64 {
        lock.lock(); defer { lock.unlock() }
        return _copied
    }

    var currentFile: (name: String, index: Int) {
        lock.lock(); defer { lock.unlock() }
        return (_currentFile, _currentIndex)
    }

    func setCurrentFile(_ name: String, index: Int) {
        lock.lock()
        _currentFile = name
        _currentIndex = index
        lock.unlock()
    }

    func add(_ bytes: Int64) {
        lock.lock(); _copied += bytes; lock.unlock()
    }

    var isPaused: Bool {
        lock.lock(); defer { lock.unlock() }
        return _paused
    }

    var isCancelled: Bool {
        lock.lock(); defer { lock.unlock() }
        return _cancelled
    }

    func setPaused(_ value: Bool) {
        lock.lock()
        _paused = value
        lock.broadcast()
        lock.unlock()
    }

    func togglePause() {
        setPaused(!isPaused)
    }

    func cancel() {
        lock.lock()
        _cancelled = true
        _paused = false
        lock.broadcast()
        lock.unlock()
    }

    /// 写块前调用：暂停时阻塞，直到继续或取消。返回 false 表示已取消，应中止复制。
    func waitIfPaused() -> Bool {
        lock.lock()
        while _paused && !_cancelled {
            lock.wait()
        }
        let cancelled = _cancelled
        lock.unlock()
        return !cancelled
    }
}

/// Windows 风格的复制/移动进度窗口。
/// 显示百分比、源→目标、速度、剩余时间、当前文件、已完成/总项目数，
/// 支持暂停/继续与取消。通过 CopyProgressState 与复制线程通信。
final class CopyProgressWindowController: NSWindowController {
    private let state: CopyProgressState
    private let totalBytes: Int64
    private let sourceName: String
    private let destinationName: String
    private let isMove: Bool
    private let itemCount: Int
    private var onCancel: (() -> Void)?

    private let titleLabel = NSTextField(labelWithString: "")
    private let summaryLabel = NSTextField(labelWithString: "")
    private let percentLabel = NSTextField(labelWithString: "")
    private let progressBar = NSProgressIndicator()
    private let speedLabel = NSTextField(labelWithString: "")
    private let fileLabel = NSTextField(labelWithString: "")
    private let remainLabel = NSTextField(labelWithString: "")
    private let itemsLabel = NSTextField(labelWithString: "")
    private let pauseButton = NSButton()
    private let cancelButton = NSButton()

    private var startTime: Date?
    private var lastBytes: Int64 = 0
    private var lastTime: Date?
    private var smoothedSpeed: Double = 0
    private var refreshTimer: Timer?

    init(state: CopyProgressState, totalBytes: Int64, source: String, destination: String,
         move: Bool, itemCount: Int) {
        self.state = state
        self.totalBytes = totalBytes
        self.sourceName = source
        self.destinationName = destination
        self.isMove = move
        self.itemCount = itemCount

        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 520, height: 250),
                              styleMask: [.titled, .closable, .miniaturizable],
                              backing: .buffered, defer: false)
        window.title = L("\(move ? L("移动") : L("复制"))文件")
        window.isReleasedWhenClosed = false
        super.init(window: window)
        buildUI()
        startTime = Date()
        lastTime = startTime
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    deinit {
        refreshTimer?.invalidate()
    }

    func setCancelHandler(_ handler: @escaping () -> Void) {
        onCancel = handler
    }

    /// 居中显示并启动刷新定时器
    func show() {
        if let window {
            let screen = NSApp.keyWindow?.screen ?? NSScreen.main
            if let visible = screen?.visibleFrame {
                window.setFrameOrigin(NSPoint(x: visible.midX - window.frame.width / 2,
                                              y: visible.midY - window.frame.height / 2))
            } else {
                window.center()
            }
        }
        showWindow(nil)
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
        refreshTimer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
            self?.refresh()
        }
        refresh()
    }

    /// 复制完成时调用：停表、显示 100%、稍后关闭
    func finish(success: Bool) {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.refreshTimer?.invalidate()
            self.refreshTimer = nil
            if success {
                self.progressBar.doubleValue = 100
                self.updateLabels(bytes: self.totalBytes)
            }
        }
    }

    /// 立即关闭窗口
    func closeWindow() {
        DispatchQueue.main.async { [weak self] in
            self?.refreshTimer?.invalidate()
            self?.refreshTimer = nil
            self?.window?.close()
        }
    }

    private func buildUI() {
        guard let root = window?.contentView else { return }

        // 顶部：已完成 X%
        titleLabel.frame = NSRect(x: 20, y: 210, width: 300, height: 22)
        titleLabel.font = NSFont.systemFont(ofSize: 13, weight: .semibold)
        root.addSubview(titleLabel)

        // 摘要：正在将 N 个项目从 X 复制到 Y
        summaryLabel.frame = NSRect(x: 20, y: 180, width: 480, height: 20)
        summaryLabel.font = NSFont.systemFont(ofSize: 12)
        summaryLabel.textColor = .secondaryLabelColor
        summaryLabel.lineBreakMode = .byTruncatingTail
        root.addSubview(summaryLabel)

        // 百分比大字
        percentLabel.frame = NSRect(x: 20, y: 140, width: 120, height: 26)
        percentLabel.font = NSFont.systemFont(ofSize: 18, weight: .medium)
        root.addSubview(percentLabel)

        // 暂停 / 取消按钮（右上角）
        pauseButton.title = L("暂停")
        pauseButton.bezelStyle = .rounded
        pauseButton.frame = NSRect(x: 355, y: 140, width: 78, height: 28)
        pauseButton.target = self
        pauseButton.action = #selector(togglePause(_:))
        root.addSubview(pauseButton)

        cancelButton.title = L("取消")
        cancelButton.bezelStyle = .rounded
        cancelButton.frame = NSRect(x: 440, y: 140, width: 62, height: 28)
        cancelButton.target = self
        cancelButton.action = #selector(cancel(_:))
        root.addSubview(cancelButton)

        // 进度条
        progressBar.frame = NSRect(x: 20, y: 100, width: 480, height: 20)
        progressBar.isIndeterminate = false
        progressBar.minValue = 0
        progressBar.maxValue = 100
        progressBar.doubleValue = 0
        progressBar.style = .bar
        progressBar.isBezeled = true
        root.addSubview(progressBar)

        // 速度
        speedLabel.frame = NSRect(x: 20, y: 72, width: 480, height: 18)
        speedLabel.font = NSFont.systemFont(ofSize: 11)
        speedLabel.alignment = .right
        speedLabel.textColor = .secondaryLabelColor
        root.addSubview(speedLabel)

        // 当前文件名
        fileLabel.frame = NSRect(x: 20, y: 45, width: 480, height: 18)
        fileLabel.font = NSFont.systemFont(ofSize: 12)
        fileLabel.lineBreakMode = .byTruncatingMiddle
        root.addSubview(fileLabel)

        // 剩余时间 + 项目计数
        remainLabel.frame = NSRect(x: 20, y: 20, width: 240, height: 18)
        remainLabel.font = NSFont.systemFont(ofSize: 11)
        remainLabel.textColor = .secondaryLabelColor
        root.addSubview(remainLabel)

        itemsLabel.frame = NSRect(x: 260, y: 20, width: 240, height: 18)
        itemsLabel.font = NSFont.systemFont(ofSize: 11)
        itemsLabel.alignment = .right
        itemsLabel.textColor = .secondaryLabelColor
        root.addSubview(itemsLabel)

        summaryLabel.stringValue = L("正在将 \(itemCount) 个项目从 \(sourceName) 复制到 \(destinationName)")
        itemsLabel.stringValue = L("剩余项目: \(itemCount) (\(itemCount)/\(itemCount))")
        fileLabel.stringValue = L("正在准备…")
        speedLabel.stringValue = ""
        remainLabel.stringValue = ""
        updateLabels(bytes: 0)
    }

    @objc private func togglePause(_ sender: NSButton) {
        state.togglePause()
        sender.title = state.isPaused ? L("继续") : L("暂停")
    }

    @objc private func cancel(_ sender: NSButton) {
        state.cancel()
        sender.isEnabled = false
        onCancel?()
    }

    @objc private func refresh() {
        let bytes = state.copied
        let current = state.currentFile
        if !current.name.isEmpty {
            fileLabel.stringValue = L("名称: \(current.name)")
            let done = min(current.index, itemCount)
            itemsLabel.stringValue = L("剩余项目: \(max(0, itemCount - done)) (\(done)/\(itemCount))")
        }
        updateLabels(bytes: bytes)
    }

    private func updateLabels(bytes: Int64) {
        let total = max(totalBytes, 1)
        let fraction = min(1.0, Double(bytes) / Double(total))
        let pct = Int(fraction * 100)
        progressBar.doubleValue = Double(pct)
        percentLabel.stringValue = "\(pct)%"
        titleLabel.stringValue = L("已完成 \(pct)%")

        // 速度（滑动瞬时速度）
        let now = Date()
        if let last = lastTime, let start = startTime {
            let dt = now.timeIntervalSince(last)
            if dt >= 0.2 {
                let db = Double(bytes - lastBytes)
                let instant = dt > 0 ? db / dt : 0
                smoothedSpeed = smoothedSpeed == 0 ? instant : smoothedSpeed * 0.6 + instant * 0.4
                lastBytes = bytes
                lastTime = now
            }
            // 平均速度作为兜底，避免瞬时为 0
            let elapsed = max(now.timeIntervalSince(start), 0.001)
            if smoothedSpeed <= 0, elapsed > 0.5 {
                smoothedSpeed = Double(bytes) / elapsed
            }
        }

        if smoothedSpeed > 0 {
            speedLabel.stringValue = L("速度: \(Self.formatSpeed(smoothedSpeed))")
            let remaining = Double(max(0, totalBytes - bytes)) / smoothedSpeed
            remainLabel.stringValue = L("剩余时间: \(Self.formatTime(remaining))")
        }
    }

    static func formatSpeed(_ bytesPerSec: Double) -> String {
        if bytesPerSec >= 1024 * 1024 * 1024 {
            return String(format: "%.1f ", bytesPerSec / (1024 * 1024 * 1024)) + L("GB/秒")
        } else if bytesPerSec >= 1024 * 1024 {
            return String(format: "%.1f ", bytesPerSec / (1024 * 1024)) + L("MB/秒")
        } else if bytesPerSec >= 1024 {
            return String(format: "%.1f ", bytesPerSec / 1024) + L("KB/秒")
        }
        return String(format: "%.0f ", bytesPerSec) + L("字节/秒")
    }

    static func formatTime(_ seconds: Double) -> String {
        if seconds < 1 { return L("即将完成") }
        if seconds < 60 { return L("大约 \(Int(seconds)) 秒") }
        let mins = Int(seconds / 60)
        let secs = Int(seconds.truncatingRemainder(dividingBy: 60))
        return L("大约 \(mins) 分 \(secs) 秒")
    }
}
