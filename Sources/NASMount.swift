import Foundation
import AppKit
import Security

/// NAS 操作错误
struct NASError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

/// 一个已配置的 NAS 挂载点。只存非敏感信息，密码走 Keychain。
struct NASMount: Codable, Equatable {
    var id: UUID
    var host: String          // IPv4 地址
    var share: String         // SMB 共享名
    var username: String
    var displayName: String   // 侧边栏显示名（默认 "NAS · 共享名"）
}

/// Keychain 封装：把 NAS 密码存成 generic password，绝不进 UserDefaults。
enum NASKeychain {
    private static let service = "com.workbuddy.xspace.nas"

    /// 用 host + username + share 组成唯一 account，支持同一 NAS 不同共享用不同账号
    private static func account(host: String, username: String, share: String) -> String {
        "\(host)|\(username)|\(share)"
    }

    static func save(host: String, username: String, share: String, password: String) {
        let acct = account(host: host, username: username, share: share)
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: acct
        ]
        let attrs: [String: Any] = [
            kSecValueData as String: password.data(using: .utf8)!,
            kSecAttrLabel as String: "XSpace NAS: \(host)/\(share)"
        ]
        let status = SecItemAdd(query.merging(attrs) { _, new in new } as CFDictionary, nil)
        if status == errSecDuplicateItem {
            SecItemUpdate(query as CFDictionary, attrs as CFDictionary)
        }
    }

    static func load(host: String, username: String, share: String) -> String? {
        let acct = account(host: host, username: username, share: share)
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: acct,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func remove(host: String, username: String, share: String) {
        let acct = account(host: host, username: username, share: share)
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: acct
        ]
        SecItemDelete(query as CFDictionary)
    }
}

/// 挂载管理器：检测共享、挂载、卸载、后台 5 秒静默重连。
final class NASManager {
    static let shared = NASManager()

    private let queue = DispatchQueue(label: "com.workbuddy.xspace.nas", qos: .utility)
    private var keepAliveTimer: Timer?
    private var isKeepingAlive = false

    // MARK: - 工具

    /// 把密码按 URL 规则转义（@ : / 等特殊字符必须编码，否则 mount_smbfs 解析失败）
    private func percentEncode(_ text: String) -> String {
        var result = ""
        for byte in text.utf8 {
            let c = Character(UnicodeScalar(byte))
            if c.isLetter || c.isNumber || c == "-" || c == "." || c == "_" || c == "~" {
                result.append(c)
            } else {
                result += String(format: "%%%02X", byte)
            }
        }
        return result
    }

    /// 挂载点路径：放在应用自己的目录下（无需 /Volumes 的管理员权限），由侧边栏主动列出
    func mountPath(for mount: NASMount) -> String {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
            .appendingPathComponent("XSpace/NASMounts", isDirectory: true)
        return base.appendingPathComponent(mount.share, isDirectory: true).path
    }

    /// 该挂载点是否已经挂载（查 mount 表确认是 smbfs，而不是同名普通文件夹）
    func isMounted(_ mount: NASMount) -> Bool {
        isSMBMounted(at: mountPath(for: mount))
    }

    func isSMBMounted(at path: String) -> Bool {
        let task = Process()
        task.launchPath = "/sbin/mount"
        let pipe = Pipe()
        task.standardOutput = pipe
        try? task.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        let text = String(data: data, encoding: .utf8) ?? ""
        for line in text.split(separator: "\n") {
            if line.contains("(smbfs") && line.contains(" on \(path) ") { return true }
        }
        return false
    }

    // MARK: - 检测共享列表

    /// 列出 NAS 上的共享文件夹。用户名密码可选；有凭据时认证访问，没凭据时 guest 访问。
    /// 返回 (共享名, 类型) 数组，已剔除 IPC$ 等系统共享。
    func listShares(host: String, username: String?, password: String?, completion: @escaping (Result<[(name: String, type: String)], NASError>) -> Void) {
        queue.async {
            var args: [String] = ["view"]
            if let u = username, let p = password {
                // smbutil view 支持 //user:pass@server，凭据里的特殊字符要转义
                let url = "//\(self.percentEncode(u)):\(self.percentEncode(p))@\(host)"
                args.append(url)
            } else {
                args += ["-g", "//\(host)"]
            }
            let result = self.run("/usr/bin/smbutil", args: args)
            guard result.code == 0 else {
                let msg = result.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
                completion(.failure(NASError(message: msg.isEmpty ? L("无法连接到 NAS，请检查 IPv4 地址和网络") : msg)))
                return
            }
            // smbutil 的列用空格对齐，中文共享名会占多个字节，按空格切分会拆坏名字；
            // 用正则捕获「名字 + 类型」，没类型的行（如“共享文件”）也能兜底取到名字。
            let pattern = #"^\s*(.+?)\s+(Disk|Pipe|Printer|IPC)(?:\s+.*)?$"#
            let regex = try? NSRegularExpression(pattern: pattern, options: [])
            var shares: [(name: String, type: String)] = []
            for rawLine in result.stdout.split(separator: "\n").dropFirst(2) {
                let line = String(rawLine)
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                guard !trimmed.isEmpty else { continue }
                var name = trimmed
                var type = ""
                let nsRange = NSRange(line.startIndex..., in: line)
                if let match = regex?.firstMatch(in: line, range: nsRange),
                   let nameRange = Range(match.range(at: 1), in: line),
                   let typeRange = Range(match.range(at: 2), in: line) {
                    name = String(line[nameRange]).trimmingCharacters(in: .whitespaces)
                    type = String(line[typeRange])
                }
                if name == "IPC$" || name == "ADMIN$" || name == "C$" { continue }
                shares.append((name, type))
            }
            if shares.isEmpty {
                completion(.failure(NASError(message: L("没有找到可添加的共享文件夹"))))
            } else {
                completion(.success(shares))
            }
        }
    }

    // MARK: - 挂载 / 卸载

    /// 挂载单个共享（同步，在调用方队列执行）
    @discardableResult
    func mount(_ mount: NASMount) -> Bool {
        guard let password = NASKeychain.load(host: mount.host, username: mount.username, share: mount.share) else {
            return false
        }
        if isMounted(mount) { return true }

        let url = "//\(percentEncode(mount.username)):\(percentEncode(password))@\(mount.host)/\(percentEncode(mount.share))"
        let mountPoint = mountPath(for: mount)
        // 挂载点目录必须有且为空；残留的同名普通目录先清掉再重建
        var isDir: ObjCBool = false
        if FileManager.default.fileExists(atPath: mountPoint, isDirectory: &isDir) && !isSMBMounted(at: mountPoint) {
            try? FileManager.default.removeItem(atPath: mountPoint)
        }
        if !FileManager.default.fileExists(atPath: mountPoint) {
            try? FileManager.default.createDirectory(atPath: mountPoint, withIntermediateDirectories: true)
        }
        let result = run("/sbin/mount_smbfs", args: ["-N", url, mountPoint])
        if result.code != 0 { return false }
        return isMounted(mount)
    }

    /// 卸载单个共享
    func unmount(_ mount: NASMount) {
        unmountPath(mountPath(for: mount))
    }

    /// 卸载指定挂载路径。macOS 的 umount 在 /sbin/umount，不是 /usr/bin/umount。
    func unmountPath(_ path: String) {
        guard isSMBMounted(at: path) else { return }
        let task = Process()
        task.launchPath = "/sbin/umount"
        task.arguments = [path]
        try? task.run()
        task.waitUntilExit()
    }

    /// 清理「已经挂载、但配置里已不存在」的孤儿 SMB 挂载点。
    /// 用户删除 NAS 连接后，若卸载失败（旧版本用了错误的 umount 路径）会残留挂载，
    /// 侧边栏的通用卷列表会把它当成磁盘显示出来。启动时和每次保活都清理一次。
    func cleanupOrphanMounts() {
        let configured = Set(AppSettings.nasMounts.map { mountPath(for: $0) })
        // 只清理由本 App 管理的 NASMounts 目录，绝不碰系统其它挂载
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
            .appendingPathComponent("XSpace/NASMounts", isDirectory: true).path
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: base) else { return }
        for name in names {
            let path = (base as NSString).appendingPathComponent(name)
            if isSMBMounted(at: path) && !configured.contains(path) {
                unmountPath(path)
                try? FileManager.default.removeItem(atPath: path)
            }
        }
    }

    private func run(_ path: String, args: [String]) -> (stdout: String, stderr: String, code: Int32) {
        let task = Process()
        task.launchPath = path
        task.arguments = args
        let out = Pipe(), err = Pipe()
        task.standardOutput = out
        task.standardError = err
        do { try task.run() } catch {
            return ("", error.localizedDescription, -1)
        }
        let outData = out.fileHandleForReading.readDataToEndOfFile()
        let errData = err.fileHandleForReading.readDataToEndOfFile()
        task.waitUntilExit()
        return (String(data: outData, encoding: .utf8) ?? "",
                String(data: errData, encoding: .utf8) ?? "",
                task.terminationStatus)
    }

    // MARK: - 后台保活

    /// 启动 5 秒一次的静默重连；成功失败都不提示
    func startKeepAlive() {
        guard !isKeepingAlive else { return }
        isKeepingAlive = true
        connectAll()
        let timer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in
            self?.connectAll()
        }
        RunLoop.main.add(timer, forMode: .common)
        keepAliveTimer = timer
    }

    func stopKeepAlive() {
        keepAliveTimer?.invalidate()
        keepAliveTimer = nil
        isKeepingAlive = false
    }

    /// 对所有已配置 NAS 尝试连接；只在挂载状态变化时刷新侧边栏
    private func connectAll() {
        let mounts = AppSettings.nasMounts
        queue.async {
            var changed = false
            // 先清理已删除配置的残留挂载（配置为空时也要清），避免侧边栏继续显示旧 NAS
            self.cleanupOrphanMounts()
            for mount in mounts {
                if self.isMounted(mount) { continue }
                if self.mount(mount) { changed = true }
            }
            if changed {
                DispatchQueue.main.async {
                    NotificationCenter.default.post(name: .xspaceCustomPathsChanged, object: nil)
                }
            }
        }
    }
}
