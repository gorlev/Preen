// SPDX-License-Identifier: GPL-3.0-or-later
#import <Foundation/Foundation.h>

@class ZsignSignOptions;

NS_ASSUME_NONNULL_BEGIN

/// Applies the advanced signing options to an unpacked .app bundle before it
/// is signed: removes extensions, edits the main Info.plist, replaces the
/// icon and copies in / links injected dylibs, frameworks and bundles.
@interface PreenBundlePatcher : NSObject

/// The first `Payload/*.app` folder below `folder`, or nil.
+ (nullable NSString *)appBundleInFolder:(NSString *)folder;

- (instancetype)initWithAppPath:(NSString *)appPath
                        options:(ZsignSignOptions *)options
                     scratchDir:(NSString *)scratchDir NS_DESIGNATED_INITIALIZER;
- (instancetype)init NS_UNAVAILABLE;

/// Localized remarks about options that were skipped.
@property (nonatomic, readonly) NSArray<NSString *> *notes;

/// Applies every option. On failure returns NO with a localized `error`.
- (BOOL)apply:(NSError * _Nullable * _Nullable)error;

@end

NS_ASSUME_NONNULL_END
