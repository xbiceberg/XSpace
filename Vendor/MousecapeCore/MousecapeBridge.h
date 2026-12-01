//
//  MousecapeBridge.h
//  XSpace
//
//  为 Swift 设置页提供的精简接口；底层实现来自 Alex Zielenski 的 Mousecape。
//

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

@interface MousecapeBridge : NSObject

/// 应用一个 .cape 光标主题文件
+ (BOOL)applyCapeAtPath:(NSString *)path;
/// 重新应用 .cape（跳过 reset/backup）
+ (BOOL)applyCapeAtPathReapply:(NSString *)path;
/// 直接应用内存中的 .cape 字典（用于 VNC 静态光标等运行时变换）
+ (BOOL)applyCapeDictionary:(NSDictionary *)cape;
/// 重新应用（跳过 reset/backup）：切换主题时使用，
/// 否则 reset 会先把旧主题重新注册一遍，导致新主题的注册被系统忽略。
+ (BOOL)applyCapeDictionaryReapply:(NSDictionary *)cape;
/// 恢复 macOS 系统默认光标
+ (void)resetCursors;
/// 停止会话监听：恢复系统光标后必须调用，否则监听会按旧主题把光标又改回去
+ (void)stopSessionMonitor;
/// 备份这些标识的“系统原始光标”。
/// 必须在本次登录的第一次注册之前调用：系统光标图像一旦被全局覆盖，
/// 系统不会再提供原始版本，只有这份备份能恢复回来。
+ (void)backupCursors:(NSArray<NSString *> *)identifiers;
/// 取某个标识的系统原始光标备份（含别名补全前的状态），没有备份返回 nil
+ (nullable NSDictionary *)backupCapeForIdentifier:(NSString *)identifier;
/// 全局注册某个状态的光标图像（与主题应用同一路径）
+ (BOOL)registerCape:(NSDictionary *)cape forIdentifier:(NSString *)identifier;
/// 当前已应用的主题 Identifier（Mousecape 偏好域）
+ (NSString *)appliedCapeIdentifier;
/// 左手模式：鼠标光标水平镜像
+ (BOOL)isLeftHanded;
+ (void)setLeftHanded:(BOOL)enabled;
/// 兼容 Mousecape 的主题目录：~/Library/Application Support/Mousecape/capes
+ (NSString *)capesDirectory;
/// 启动会话监听（登录 / 用户切换 / 显示器变化后自动重新应用主题），传入当前主题路径
+ (void)startSessionMonitorWithPath:(NSString *)capePath;
/// 启动会话监听并传入已补齐的 .cape 字典（字典优先，路径仅作记录）
+ (void)startSessionMonitorWithCape:(NSDictionary *)cape path:(NSString *)capePath;

@end

NS_ASSUME_NONNULL_END
