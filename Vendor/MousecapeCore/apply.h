#import <AppKit/AppKit.h>
//
//  apply.h
//  Mousecape
//
//  Created by Alex Zielenski on 2/1/14.
//  Copyright (c) 2014 Alex Zielenski. All rights reserved.
//

#ifndef Mousecape_apply_h
#define Mousecape_apply_h

extern BOOL applyCursorForIdentifier(NSUInteger frameCount, CGFloat frameDuration, CGPoint hotSpot, CGSize size, NSArray *images, NSString *ident, NSUInteger repeatCount);
extern BOOL applyCapeForIdentifier(NSDictionary *cursor, NSString *identifier, BOOL restore);
extern BOOL applyCape(NSDictionary *dictionary);
// 重新应用（跳过 reset/backup）：用于登录 / 用户切换 / 显示器变化时恢复主题，
// 避免重置成默认光标的窗口期。
extern BOOL applyCapeReapply(NSDictionary *dictionary);
extern BOOL applyCapeAtPath(NSString *path);
extern BOOL applyCapeAtPathReapply(NSString *path);

#endif
