#import <AppKit/AppKit.h>
//
//  restore.h
//  Mousecape
//
//  Created by Alex Zielenski on 2/1/14.
//  Copyright (c) 2014 Alex Zielenski. All rights reserved.
//

#ifndef Mousecape_restore_h
#define Mousecape_restore_h

extern NSString *restoreStringForIdentifier(NSString *identifier);
extern void restoreCursorForIdentifier(NSString *ident);
extern void resetAllCursors(void);
/// 某个标识的系统原始光标备份（没备份过返回 nil）
extern NSDictionary *MCBackupCapeForIdentifier(NSString *ident);
/// 用一个状态的光标图像全局覆盖某个标识（用于按状态分组恢复别名）
extern BOOL MCRegisterCapeForIdentifier(NSDictionary *cape, NSString *ident);

#endif
