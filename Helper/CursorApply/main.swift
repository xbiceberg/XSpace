import AppKit

// 独立进程里应用 / 恢复光标主题。
//
// macOS 26 起 WindowServer 只接受“普通应用进程”（NSApplicationActivationPolicyRegular）
// 对主光标标识（com.apple.coregraphics.Arrow / IBeam 及其 ArrowS / IBeamS 别名）的注册，
// 而且同一个进程内对同一标识的后续注册会被静默忽略——命令行或 accessory 进程则完全无效。
// 于是主 App 在设置页里切换主题、恢复系统光标时，都由这里重新注册一次：
//   CursorApply <cape 路径> <状态分组>   备份系统光标 + 应用主题
//   CursorApply --reset <状态分组>       恢复系统默认光标
// <状态分组> 形如 "Arrow,ArrowCtx,ArrowS,cursor.24;cursor.40;…"（分号分组、逗号分标识），
// 由主 App 按标准状态表拼好传进来，避免助手再重复一份映射。
let arguments = CommandLine.arguments
guard arguments.count >= 2 else { exit(2) }
let argument = arguments[1]
let groupSpec = arguments.count >= 3 ? arguments[2] : ""

/// 解析 "a,b;c,d" → [["a","b"], ["c","d"]]
func parseGroups(_ spec: String) -> [[String]] {
    spec.split(separator: ";").map { $0.split(separator: ",").map(String.init) }.filter { !$0.isEmpty }
}

let groups = parseGroups(groupSpec)

_ = NSApplication.shared
NSApp.setActivationPolicy(.regular)

if argument == "--reset" {
    // 按标准状态恢复：macOS 26 真正使用的是 ArrowS / IBeamS 这类别名，
    // 它们不在系统光标清单里也没有独立备份，必须用同组的备份一起覆盖回去。
    for identifiers in groups {
        guard let backup = identifiers.lazy
            .compactMap({ MousecapeBridge.backupCape(forIdentifier: $0) })
            .first else { continue }
        for identifier in identifiers {
            _ = MousecapeBridge.registerCape(backup, forIdentifier: identifier)
        }
    }
    // 兜底：核心光标重新指向系统定义光标
    _ = MousecapeBridge.resetCursors()
} else {
    let identifiers = groups.flatMap { $0 }
    if !identifiers.isEmpty {
        _ = MousecapeBridge.backupCursors(identifiers)
    }
    // 同一个标识在本次登录里只认第一次注册：换主题必须走完整应用（先 reset 再注册），
    // 只有重新应用同一主题才用 reapply。
    if arguments.contains("--fresh") {
        _ = MousecapeBridge.applyCape(atPath: argument)
    } else {
        _ = MousecapeBridge.applyCape(atPathReapply: argument)
    }
}
// 让 WindowServer 有时间完成注册再退出；退出后注册依然生效。
Thread.sleep(forTimeInterval: 0.8)
exit(0)
