#import "MCDefs.h"
#import "CGSInternal/CGSCursor.h"
//
//  apply.m
//  Mousecape
//
//  Created by Alex Zielenski on 2/1/14.
//  Copyright (c) 2014 Alex Zielenski. All rights reserved.
//

#import "create.h"
#import "backup.h"
#import "restore.h"
#import "MCPrefs.h"
#import "NSBitmapImageRep+ColorSpace.h"

BOOL applyCursorForIdentifier(NSUInteger frameCount, CGFloat frameDuration, CGPoint hotSpot, CGSize size, NSArray *images, NSString *ident, NSUInteger repeatCount) {
    if (frameCount > 24 || frameCount < 1) {
        MMLog(BOLD RED "Frame count of %s out of range [1...24]", ident.UTF8String);
        return NO;
    }

    char *idenfifier = (char *)ident.UTF8String;
    int seed = 0;
    CGError err = CGSRegisterCursorWithImages(CGSMainConnectionID(),
                                              idenfifier,
                                              true,
                                              true,
                                              size,
                                              hotSpot,
                                              frameCount,
                                              frameDuration,
                                              (__bridge CFArrayRef)images,
                                              &seed);
    
    return (err == kCGErrorSuccess);
}

BOOL applyCapeForIdentifier(NSDictionary *cursor, NSString *identifier, BOOL restore) {
    if (!cursor || !identifier) {
        NSLog(@"bad seed");
        return NO;
    }

    BOOL lefty = MCFlag(MCPreferencesHandednessKey);
    BOOL pointer = MCCursorIsPointer(identifier);
    NSNumber *frameCount    = cursor[MCCursorDictionaryFrameCountKey];
    NSNumber *frameDuration = cursor[MCCursorDictionaryFrameDuratiomKey];
    //    NSNumber *repeatCount   = cursor[MCCursorDictionaryRepeatCountKey];
    
    CGPoint hotSpot         = CGPointMake([cursor[MCCursorDictionaryHotSpotXKey] doubleValue],
                                          [cursor[MCCursorDictionaryHotSpotYKey] doubleValue]);
    CGSize size             = CGSizeMake([cursor[MCCursorDictionaryPointsWideKey] doubleValue],
                                         [cursor[MCCursorDictionaryPointsHighKey] doubleValue]);
    // Mousecape / Mousecape-swiftUI：热点必须落在光标内部（0 <= x < width），
    // 落在右/下边缘会被 CGSRegisterCursorWithImages 以 CGError 1000 拒绝。
    // 从 .ani/.cur 转换来的主题常把热点写在 32/32 这种边缘值上，统一内移 1 点。
    if (hotSpot.x < 0) hotSpot.x = 0;
    if (hotSpot.y < 0) hotSpot.y = 0;
    if (size.width > 0 && hotSpot.x >= size.width) hotSpot.x = size.width - 1;
    if (size.height > 0 && hotSpot.y >= size.height) hotSpot.y = size.height - 1;
    NSArray *reps           = cursor[MCCursorDictionaryRepresentationsKey];
    NSMutableArray *images  = [NSMutableArray array];

    if (lefty && !restore && pointer) {
        MMLog("Lefty mode for %s", identifier.UTF8String);
        hotSpot.x = size.width - hotSpot.x - 1;
    }

    for (id object in reps) {
        CFTypeID type = CFGetTypeID((__bridge CFTypeRef)object);
        NSBitmapImageRep *rep;
        if (type == CGImageGetTypeID()) {
            rep = [[[NSBitmapImageRep alloc] initWithCGImage:(__bridge CGImageRef)object] autorelease];
        } else {
            rep = [[[NSBitmapImageRep alloc] initWithData:object] autorelease];
        }
        rep = rep.retaggedSRGBSpace;

        if (!lefty || restore || !pointer) {
            // special case if array has a type of CGImage already there is no need to convert it
            if (type == CGImageGetTypeID()) {
                images[images.count] = object;
                continue;
            }
            
            images[images.count] = (__bridge id)[rep CGImage];
            
        } else {
            NSBitmapImageRep *newRep = [[[NSBitmapImageRep alloc] initWithBitmapDataPlanes:NULL
                                                                               pixelsWide:rep.pixelsWide
                                                                               pixelsHigh:rep.pixelsHigh
                                                                            bitsPerSample:8
                                                                          samplesPerPixel:4
                                                                                 hasAlpha:YES
                                                                                 isPlanar:NO
                                                                           colorSpaceName:NSCalibratedRGBColorSpace
                                                                              bytesPerRow:4 * rep.pixelsWide
                                                                             bitsPerPixel:32] autorelease];
            NSGraphicsContext *ctx = [NSGraphicsContext graphicsContextWithBitmapImageRep:newRep];
            [NSGraphicsContext saveGraphicsState];
            [NSGraphicsContext setCurrentContext:ctx];
            NSAffineTransform *transform = [NSAffineTransform transform];
            [transform translateXBy:rep.pixelsWide yBy:0];
            [transform scaleXBy:-1 yBy:1];
            [transform concat];

            [rep drawInRect:NSMakeRect(0, 0, rep.pixelsWide, rep.pixelsHigh)
                   fromRect:NSZeroRect
                  operation:NSCompositingOperationSourceOver
                   fraction:1.0
             respectFlipped:NO
                      hints:nil];
            [NSGraphicsContext restoreGraphicsState];
            images[images.count] = (__bridge id)[newRep CGImage];
        }
    }
    
    return applyCursorForIdentifier(frameCount.unsignedIntegerValue, frameDuration.doubleValue, hotSpot, size, images, identifier, 0);
}

// 核心应用逻辑。
//
// isReapply = NO：首次应用，先恢复系统默认光标再备份当前状态（完整切换）。
// isReapply = YES：重新应用同一主题，跳过 reset/backup——登录 / 用户切换 /
//   显示器变化时用这种模式，避免“先重置成默认、再逐个注册”的窗口期；即使
//   个别光标注册失败，也不会把系统留在默认状态。
//
// 另一个关键点（对齐 Mousecape-swiftUI 的做法）：单个光标失败不再整体 bail out。
// 旧实现一旦某个 identifier 注册失败就 return NO 中途退出，而此时 resetAllCursors()
// 已经执行，结果就是系统被留在默认光标上——这正是“开机后鼠标仍是系统默认”的机制。
static BOOL applyCapeInternal(NSDictionary *dictionary, BOOL isReapply) {
    @autoreleasepool {
        NSDictionary *cursors = dictionary[MCCursorDictionaryCursorsKey];
        NSString *name = dictionary[MCCursorDictionaryCapeNameKey];
        NSNumber *version = dictionary[MCCursorDictionaryCapeVersionKey];

        // 备份“系统原始光标”必须发生在本次登录的第一次注册之前：
        // 系统光标图像被全局覆盖后不再提供原始版本，只有备份能恢复。
        // backupAllCursors 内部会跳过已备份的标识，重复调用无副作用。
        backupAllCursors();
        if (!isReapply) {
            resetAllCursors();
        }

        MMLog("Applying cape (%s): %s %.02f", isReapply ? "reapply" : "fresh",
              name.UTF8String, version.floatValue);

        NSUInteger successCount = 0;
        NSUInteger skippedCount = 0;
        NSUInteger failedCount = 0;

        for (NSString *key in cursors) {
            NSDictionary *cape = cursors[key];
            NSArray *reps = cape[MCCursorDictionaryRepresentationsKey];
            if (!reps || reps.count == 0) {
                skippedCount++;
                continue;
            }
            BOOL success = applyCapeForIdentifier(cape, key, NO);
            if (success) {
                successCount++;
            } else {
                failedCount++;
                MMLog(BOLD RED "  Failed cursor %s (continuing)" RESET, key.UTF8String);
            }
        }

        // 对齐 Mousecape-swiftUI：注册后 Dock 可能在短时间内把指针覆盖回默认图，
        // 明确关掉它的覆盖，切换后立即呈现主题光标。
        CGSSetDockCursorOverride(CGSMainConnectionID(), false);

        MMLog("Cape result: success=%lu skipped=%lu failed=%lu",
              (unsigned long)successCount, (unsigned long)skippedCount, (unsigned long)failedCount);

        // 至少成功注册一个光标才算成功；全失败时保持原状态（reapply 模式下不会污染成默认）
        if (successCount == 0) {
            MMLog(BOLD RED "No cursor applied successfully." RESET);
            return NO;
        }

        MCSetDefault(dictionary[MCCursorDictionaryIdentifierKey], MCPreferencesAppliedCursorKey);
        MMLog(BOLD GREEN "Applied %s (success=%lu failed=%lu)" RESET,
              name.UTF8String, (unsigned long)successCount, (unsigned long)failedCount);
        return YES;
    }
}

BOOL applyCape(NSDictionary *dictionary) {
    return applyCapeInternal(dictionary, NO);
}

BOOL applyCapeReapply(NSDictionary *dictionary) {
    return applyCapeInternal(dictionary, YES);
}

BOOL applyCapeAtPath(NSString *path) {
    NSDictionary *cape = [NSDictionary dictionaryWithContentsOfFile:path];
    if (cape)
        return applyCape(cape);
    MMLog(BOLD RED "Could not find valid file at %s to apply" RESET, path.UTF8String);
    return NO;
}

BOOL applyCapeAtPathReapply(NSString *path) {
    NSDictionary *cape = [NSDictionary dictionaryWithContentsOfFile:path];
    if (cape)
        return applyCapeReapply(cape);
    MMLog(BOLD RED "Could not find valid file at %s to reapply" RESET, path.UTF8String);
    return NO;
}
