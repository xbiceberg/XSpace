//
//  SessionMonitor.m
//  XSpace
//
//  移植自 Mousecape 的会话监听机制，使自定义光标在登录 / 用户切换 /
//  显示器重配置后仍保持生效，而不是被 macOS 重置为系统默认光标。
//

#import "SessionMonitor.h"
#import "apply.h"
#import "MCPrefs.h"
#import "MCDefs.h"
#import <SystemConfiguration/SystemConfiguration.h>
#import <CoreGraphics/CoreGraphics.h>
#import <AppKit/AppKit.h>

// 监听状态：进程生命周期内常驻，重复调用只安装一次
static SCDynamicStoreRef  sStore = NULL;
static CFRunLoopSourceRef sRunLoopSource = NULL;
static BOOL               sInstalled = NO;
static NSString *         sCapePath = nil;   // Swift 注册进来的真实主题路径（首选）
static NSDictionary *     sCapeDict = nil;   // 已补齐兼容别名的主题字典（优先于路径）
static int                sApplyToken = 0;   // 每次重应用递增，用于和旧回调隔离

// 简单文件日志，便于排查“开机后光标未恢复”：
// ~/Library/Logs/XSpace/cursor.log
static void XSLog(NSString *format, ...) {
    va_list args;
    va_start(args, format);
    NSString *message = [[NSString alloc] initWithFormat:format arguments:args];
    va_end(args);

    NSLog(@"[XSpaceCursor] %@", message);

    static dispatch_once_t onceToken;
    static char logPathBuf[PATH_MAX];
    dispatch_once(&onceToken, ^{
        NSString *logsDir = [NSHomeDirectory() stringByAppendingPathComponent:@"Library/Logs/XSpace"];
        [[NSFileManager defaultManager] createDirectoryAtPath:logsDir
                                  withIntermediateDirectories:YES
                                                   attributes:nil
                                                        error:NULL];
        NSString *p = [logsDir stringByAppendingPathComponent:@"cursor.log"];
        // 项目以 MRR 编译：必须把路径拷进静态缓冲区，不能保存 autoreleased 的 NSString。
        strlcpy(logPathBuf, p.fileSystemRepresentation, sizeof(logPathBuf));
    });

    NSDateFormatter *fmt = [[NSDateFormatter alloc] init];
    fmt.dateFormat = @"yyyy-MM-dd HH:mm:ss";
    NSString *line = [NSString stringWithFormat:@"%@ %@\n", [fmt stringFromDate:[NSDate date]], message];
    [fmt release];

    FILE *fp = fopen(logPathBuf, "a");
    if (fp) {
        fputs(line.UTF8String, fp);
        fclose(fp);
    }
    [message release];
}

// 从 Mousecape 偏好域读取当前已应用主题的 .cape 路径（identifier → 文件名）
static NSString *appliedCapePathFromPreferences(void) {
    NSString *ident = MCDefault(MCPreferencesAppliedCursorKey);
    if (!ident || ident.length == 0 || [ident containsString:@"/"] || [ident containsString:@".."]) {
        return nil;
    }
    NSArray *paths = NSSearchPathForDirectoriesInDomains(NSApplicationSupportDirectory, NSUserDomainMask, YES);
    NSString *support = paths.firstObject ?: [NSHomeDirectory() stringByAppendingPathComponent:@"Library/Application Support"];
    NSString *dir = [[support stringByAppendingPathComponent:@"Mousecape"] stringByAppendingPathComponent:@"capes"];
    NSString *path = [[dir stringByAppendingPathComponent:ident] stringByAppendingPathExtension:@"cape"];

    // 首选精确匹配identifier的文件
    if ([[NSFileManager defaultManager] isReadableFileAtPath:path]) {
        return path;
    }
    // 回退：目录里按“去除非字母数字后的名字”模糊匹配（兼容导入主题显示名与 identifier 不一致）
    NSArray *contents = [[NSFileManager defaultManager] contentsOfDirectoryAtPath:dir error:NULL];
    NSString *normalizedIdent = [[ident componentsSeparatedByCharactersInSet:[[NSCharacterSet alphanumericCharacterSet] invertedSet]] componentsJoinedByString:@""];
    for (NSString *name in contents) {
        if (![[name pathExtension] isEqualToString:@"cape"]) continue;
        NSString *base = [name stringByDeletingPathExtension];
        NSString *normalizedBase = [[base componentsSeparatedByCharactersInSet:[[NSCharacterSet alphanumericCharacterSet] invertedSet]] componentsJoinedByString:@""];
        if ([normalizedBase caseInsensitiveCompare:normalizedIdent] == NSOrderedSame) {
            return [dir stringByAppendingPathComponent:name];
        }
    }
    return nil;
}

// 实际执行重新应用（reapply 模式：跳过 reset/backup，避免把系统留在默认光标的窗口期）。
// 多次延迟覆盖 WindowServer 逐步就绪的过程；reapply 幂等，重复执行无副作用。
static void reapplyNow(const char *reason) {
    // 监听已停止（用户恢复系统光标）时不再重应用，避免把主题又改回去
    if (!sInstalled) return;
    if (sCapeDict) {
        BOOL ok = applyCapeReapply(sCapeDict);
        XSLog(@"%s: reapply dict(%@) -> %@", reason,
              sCapeDict[MCCursorDictionaryCapeNameKey] ?: @"?", ok ? @"OK" : @"FAILED");
        return;
    }
    NSString *path = sCapePath;
    if (!path || ![[NSFileManager defaultManager] isReadableFileAtPath:path]) {
        path = appliedCapePathFromPreferences();
    }
    if (!path) {
        XSLog(@"%s: no cape path configured", reason);
        return;
    }
    BOOL ok = applyCapeAtPathReapply(path);
    XSLog(@"%s: reapply %@ -> %@", reason, path.lastPathComponent, ok ? @"OK" : @"FAILED");
}

static void scheduleReapplyWithDelays(NSArray *delays) {
    int token = ++sApplyToken;
    for (NSNumber *delay in delays) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(delay.doubleValue * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
            if (token != sApplyToken) return;  // 已有更新事件，丢弃过期调度
            reapplyNow("scheduled");
        });
    }
}

// 登录早期 WindowServer 还没完全就绪，给三次短间隔补发即可（对齐 Mousecape：
// 只在“系统确实会重置光标”的时机补应用，绝不把补发拖到一两分钟之后）。
static void scheduleStartupReapply(void) {
    scheduleReapplyWithDelays(@[@0.5, @2.0, @6.0]);
}

// 唤醒 / 解锁 / 换屏 / 切换用户：事件自身的处理需要一点时间，两次短补发足够。
static void scheduleEventReapply(void) {
    scheduleReapplyWithDelays(@[@0.5, @2.0]);
}

// 控制台用户变化：登录 / 注销 / 快速切换用户会触发
static void consoleUserChanged(SCDynamicStoreRef store, CFArrayRef changedKeys, void *info) {
    CFStringRef user = SCDynamicStoreCopyConsoleUser(store, NULL, NULL);
    NSString *userName = (NSString *)CFBridgingRelease(user);
    XSLog(@"console user changed -> %@", userName ?: @"(null)");
    // loginwindow 或无用户时跳过（此时没有可用的图形会话）
    if (!userName || [userName isEqualToString:@"loginwindow"]) {
        return;
    }
    dispatch_async(dispatch_get_main_queue(), ^{
        scheduleEventReapply();
    });
}

// 显示器配置变化：外接屏插拔 / 分辨率变化会重置光标
static void displayReconfigured(CGDirectDisplayID display,
                                CGDisplayChangeSummaryFlags flags,
                                void *userInfo) {
    // 只在配置结束时应用一次，忽略开始标志，避免重复
    if (flags & kCGDisplayBeginConfigurationFlag) {
        return;
    }
    XSLog(@"display reconfigured (flags=0x%x)", (unsigned)flags);
    dispatch_async(dispatch_get_main_queue(), ^{
        scheduleEventReapply();
    });
}

void MCStartSessionMonitorWithCape(NSDictionary *cape, NSString *capePath) {
    if (cape) {
        [sCapeDict release];
        sCapeDict = [cape copy];
    }
    MCStartSessionMonitorWithPath(capePath);
}

void MCStartSessionMonitorWithPath(NSString *capePath) {
    // 记录 Swift 传入的真实主题路径（首选），为空时回退到偏好读取
    if (capePath && capePath.length) {
        [sCapePath release];
        sCapePath = [capePath copy];
    }
    XSLog(@"startSessionMonitor path=%@", sCapePath ?: @"(nil)");

    if (sInstalled) {
        // 手动切换主题时也会走到这里：只更新监听用的主题，不再排队重应用。
        // 旧实现会在此排 7 次（0.5～120 秒）reapply，切换后一两分钟里光标反复
        // 被重注册，表现为短暂变回默认 / 动画断续，正是 Mousecape 没有的问题。
        XSLog(@"monitor already installed, refreshing path only");
        return;
    }

    // 关键：确保 AppKit / WindowServer 连接已初始化。
    // 后台启动（LaunchAgent）的 App 从未被激活时，CGSMainConnectionID() 可能
    // 尚未关联到有效图形会话，导致光标注册“静默失败”——这正是“手动点开才变”的根因。
    NSApplicationLoad();

    SCDynamicStoreRef store = SCDynamicStoreCreate(NULL,
                                                   CFSTR("com.workbuddy.xspace.cursor"),
                                                   consoleUserChanged, NULL);
    if (!store) { XSLog(@"SCDynamicStoreCreate failed"); return; }

    CFStringRef key = SCDynamicStoreKeyCreateConsoleUser(NULL);
    if (!key) { XSLog(@"consoleUser key failed"); CFRelease(store); return; }
    CFArrayRef keys = CFArrayCreate(NULL, (const void **)&key, 1, &kCFTypeArrayCallBacks);
    CFRelease(key);
    if (!keys) { XSLog(@"keys array failed"); CFRelease(store); return; }

    if (!SCDynamicStoreSetNotificationKeys(store, keys, NULL)) {
        XSLog(@"setNotificationKeys failed");
        CFRelease(keys);
        CFRelease(store);
        return;
    }
    CFRelease(keys);

    CFRunLoopSourceRef rls = SCDynamicStoreCreateRunLoopSource(NULL, store, 0);
    if (!rls) { XSLog(@"runloop source failed"); CFRelease(store); return; }

    sStore = store;
    sRunLoopSource = rls;
    sInstalled = YES;

    CGDisplayRegisterReconfigurationCallback(displayReconfigured, NULL);
    CFRunLoopAddSource(CFRunLoopGetMain(), rls, kCFRunLoopDefaultMode);
    XSLog(@"monitor installed (console user + display reconf)");

    // 补充监听：登录会话激活 / 解锁屏幕 后 macOS 也会重置光标；唤醒同理。
    NSNotificationCenter *wsnc = [[NSWorkspace sharedWorkspace] notificationCenter];
    [wsnc addObserverForName:NSWorkspaceSessionDidBecomeActiveNotification
                      object:nil queue:[NSOperationQueue mainQueue]
                  usingBlock:^(NSNotification *note) {
        XSLog(@"session did become active");
        scheduleEventReapply();
    }];
    [wsnc addObserverForName:NSWorkspaceDidWakeNotification
                      object:nil queue:[NSOperationQueue mainQueue]
                  usingBlock:^(NSNotification *note) {
        XSLog(@"system did wake");
        scheduleEventReapply();
    }];
    // 屏幕解锁（锁屏后重新使用，系统可能重置光标）
    NSDistributedNotificationCenter *dnc = [NSDistributedNotificationCenter defaultCenter];
    [dnc addObserverForName:@"com.apple.screenIsUnlocked" object:nil queue:[NSOperationQueue mainQueue]
                usingBlock:^(NSNotification *note) {
        XSLog(@"screen unlocked");
        scheduleEventReapply();
    }];

    // 先同步应用一次（此时若会话已就绪即可直接生效），再走多次延迟兜底。
    reapplyNow("initial");
    scheduleStartupReapply();
}

void MCStopSessionMonitor(void) {
    // 先作废所有已排队的延迟重应用，否则停止后仍会被旧 token 改回主题
    ++sApplyToken;
    [sCapeDict release];
    sCapeDict = nil;
    if (!sInstalled) {
        [sCapePath release];
        sCapePath = nil;
        return;
    }
    CGDisplayRemoveReconfigurationCallback(displayReconfigured, NULL);
    CFRunLoopRemoveSource(CFRunLoopGetMain(), sRunLoopSource, kCFRunLoopDefaultMode);
    CFRunLoopSourceInvalidate(sRunLoopSource);
    CFRelease(sRunLoopSource);
    CFRelease(sStore);
    sRunLoopSource = NULL;
    sStore = NULL;
    sInstalled = NO;
    [sCapePath release];
    sCapePath = nil;
}
