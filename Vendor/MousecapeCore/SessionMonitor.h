//
//  SessionMonitor.h
//  XSpace
//
//  光标主题的会话级持久化监听。
//  移植自 alexzielenski/Mousecape（及 sdmj76/Mousecape-swiftUI）的 listen 机制：
//  macOS 在登录 / 注销 / 切换用户 / 显示器重配置时会把光标重置为系统默认，
//  仅靠 App 启动时应用一次无法可靠覆盖这些重置时机。本模块注册系统级回调，
//  在这些事件发生、WindowServer 会话就绪时重新应用用户选定的主题。
//

#ifndef XSpace_SessionMonitor_h
#define XSpace_SessionMonitor_h

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// 启动会话监听。传入当前主题的 .cape 完整路径（首选），为空时回退到偏好读取。
/// 在以下时机重新应用：
///   - 启动监听时立即应用一次
///   - 控制台用户变化（登录 / 注销 / 快速用户切换）
///   - 显示器连接配置变化（外接屏插拔、分辨率/旋转变化）
/// 监听挂在主 RunLoop 上，非阻塞；重复调用只会安装一次并刷新路径。
extern void MCStartSessionMonitorWithPath(NSString * _Nullable capePath);

/// 启动会话监听并直接传入已补齐（macOS 26 兼容）的 .cape 字典。
/// 首个参数优先：字典非空时每次重应用都用它，避免再次按路径读取旧文件而丢掉兼容别名；
/// 为空时回退到 capePath，再回退到偏好里记录的主题。
extern void MCStartSessionMonitorWithCape(NSDictionary * _Nullable cape, NSString * _Nullable capePath);

/// 停止监听并释放资源（一般无需调用，进程生命周期内常驻）。
extern void MCStopSessionMonitor(void);

NS_ASSUME_NONNULL_END

#endif
