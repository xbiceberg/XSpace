//
//  MousecapeBridge.m
//  XSpace
//
//  为 Swift 设置页提供的精简接口；底层实现来自 Alex Zielenski 的 Mousecape。
//

#import "MousecapeBridge.h"
#import "apply.h"
#import "backup.h"
#import "restore.h"
#import "MCPrefs.h"
#import "SessionMonitor.h"

@implementation MousecapeBridge

+ (BOOL)applyCapeAtPath:(NSString *)path {
    return applyCapeAtPath(path);
}

+ (BOOL)applyCapeAtPathReapply:(NSString *)path {
    return applyCapeAtPathReapply(path);
}

+ (BOOL)applyCapeDictionary:(NSDictionary *)cape {
    return applyCape(cape);
}

+ (BOOL)applyCapeDictionaryReapply:(NSDictionary *)cape {
    return applyCapeReapply(cape);
}

+ (void)resetCursors {
    resetAllCursors();
}

+ (void)stopSessionMonitor {
    MCStopSessionMonitor();
}

+ (void)backupCursors:(NSArray<NSString *> *)identifiers {
    for (NSString *identifier in identifiers) {
        backupCursorForIdentifier(identifier);
    }
}

+ (NSDictionary *)backupCapeForIdentifier:(NSString *)identifier {
    return MCBackupCapeForIdentifier(identifier);
}

+ (BOOL)registerCape:(NSDictionary *)cape forIdentifier:(NSString *)identifier {
    return MCRegisterCapeForIdentifier(cape, identifier);
}

+ (NSString *)appliedCapeIdentifier {
    CFPropertyListRef value = CFPreferencesCopyValue(
        (CFStringRef)MCPreferencesAppliedCursorKey,
        (CFStringRef)kMCDomain,
        kCFPreferencesCurrentUser,
        kCFPreferencesCurrentHost
    );
    // 项目以 MRR 方式编译 Objective-C：CFPreferencesCopyValue 返回 +1，需手动释放
    NSString *identifier = value ? [(NSString *)value autorelease] : nil;
    return identifier ?: @"";
}

+ (BOOL)isLeftHanded {
    BOOL value = MCFlag(MCPreferencesHandednessKey);
    return value;
}

+ (void)setLeftHanded:(BOOL)enabled {
    MCSetDefaultFor(@(enabled), MCPreferencesHandednessKey,
                    (__bridge NSString *)kCFPreferencesCurrentUser,
                    (__bridge NSString *)kCFPreferencesCurrentHost);
    CFPreferencesAppSynchronize((CFStringRef)kMCDomain);
}

+ (NSString *)capesDirectory {
    NSArray *paths = NSSearchPathForDirectoriesInDomains(NSApplicationSupportDirectory, NSUserDomainMask, YES);
    NSString *support = paths.firstObject ?: [NSHomeDirectory() stringByAppendingPathComponent:@"Library/Application Support"];
    return [[support stringByAppendingPathComponent:@"Mousecape"] stringByAppendingPathComponent:@"capes"];
}

+ (void)startSessionMonitorWithPath:(NSString *)capePath {
    MCStartSessionMonitorWithPath(capePath);
}

+ (void)startSessionMonitorWithCape:(NSDictionary *)cape path:(NSString *)capePath {
    MCStartSessionMonitorWithCape(cape, capePath);
}

@end
