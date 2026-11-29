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
static int                sApplyToken = 0;   // 每次重应用递增，用于和旧回调隔离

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

// 实际执行重新应用。带延迟，让 WindowServer 完成会话切换后再注册光标。
static void scheduleReapply(void) {
    int token = ++sApplyToken;
    // 主队列上分两次：0.4s（会话刚就绪）和 2.5s（兜住更晚的重置）
    for (NSNumber *delay in @[@0.4, @2.5]) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(delay.doubleValue * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
            if (token != sApplyToken) return;  // 已有更新事件，丢弃过期调度
            NSString *path = sCapePath;
            if (!path || ![[NSFileManager defaultManager] isReadableFileAtPath:path]) {
                path = appliedCapePathFromPreferences();
            }
            if (path) {
                applyCapeAtPath(path);
            }
        });
    }
}

// 控制台用户变化：登录 / 注销 / 快速切换用户会触发
static void consoleUserChanged(SCDynamicStoreRef store, CFArrayRef changedKeys, void *info) {
    CFStringRef user = SCDynamicStoreCopyConsoleUser(store, NULL, NULL);
    NSString *userName = (NSString *)CFBridgingRelease(user);
    // loginwindow 或无用户时跳过（此时没有可用的图形会话）
    if (!userName || [userName isEqualToString:@"loginwindow"]) {
        return;
    }
    dispatch_async(dispatch_get_main_queue(), ^{
        scheduleReapply();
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
    dispatch_async(dispatch_get_main_queue(), ^{
        scheduleReapply();
    });
}

void MCStartSessionMonitorWithPath(NSString *capePath) {
    // 记录 Swift 传入的真实主题路径（首选），为空时回退到偏好读取
    if (capePath && capePath.length) {
        [sCapePath release];
        sCapePath = [capePath copy];
    }

    if (sInstalled) {
        // 已安装：仅刷新路径并立即重应用一次
        scheduleReapply();
        return;
    }

    // 关键：确保 AppKit / WindowServer 连接已初始化。
    // 后台启动（LaunchAgent）的 App 从未被激活时，CGSMainConnectionID() 可能
    // 尚未关联到有效图形会话，导致光标注册“静默失败”——这正是“手动点开才变”的根因。
    NSApplicationLoad();

    SCDynamicStoreRef store = SCDynamicStoreCreate(NULL,
                                                   CFSTR("com.workbuddy.xspace.cursor"),
                                                   consoleUserChanged, NULL);
    if (!store) return;

    CFStringRef key = SCDynamicStoreKeyCreateConsoleUser(NULL);
    if (!key) { CFRelease(store); return; }
    CFArrayRef keys = CFArrayCreate(NULL, (const void **)&key, 1, &kCFTypeArrayCallBacks);
    CFRelease(key);
    if (!keys) { CFRelease(store); return; }

    if (!SCDynamicStoreSetNotificationKeys(store, keys, NULL)) {
        CFRelease(keys);
        CFRelease(store);
        return;
    }
    CFRelease(keys);

    CFRunLoopSourceRef rls = SCDynamicStoreCreateRunLoopSource(NULL, store, 0);
    if (!rls) { CFRelease(store); return; }

    sStore = store;
    sRunLoopSource = rls;
    sInstalled = YES;

    CGDisplayRegisterReconfigurationCallback(displayReconfigured, NULL);
    CFRunLoopAddSource(CFRunLoopGetMain(), rls, kCFRunLoopDefaultMode);

    // 启动时立即应用一次（此时若会话已就绪即可直接生效）
    scheduleReapply();
}

void MCStopSessionMonitor(void) {
    if (!sInstalled) return;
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
