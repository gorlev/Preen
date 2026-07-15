// SPDX-License-Identifier: GPL-3.0-or-later
#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// Thin Objective-C facade over the vendored (MIT-licensed) zsign C++ library,
/// so Swift can re-sign an .ipa without touching C++ directly.
@interface ZsignBridge : NSObject

/// Re-signs the .ipa at `inputPath` with the given `.p12` and (optional)
/// `.mobileprovision`, writing a signed .ipa to `outputPath`.
///
/// Advanced (all optional): pass a non-empty `bundleId` / `bundleName` /
/// `bundleVersion` to rewrite them, `dylibs` (local .dylib paths) to inject, and
/// `weakInject` to inject them as weak load commands.
///
/// Returns YES on success; on failure returns NO and fills `error`.
+ (BOOL)signIPAAtPath:(NSString *)inputPath
           outputPath:(NSString *)outputPath
              p12Path:(NSString *)p12Path
        provisionPath:(nullable NSString *)provisionPath
             password:(NSString *)password
             bundleId:(nullable NSString *)bundleId
           bundleName:(nullable NSString *)bundleName
        bundleVersion:(nullable NSString *)bundleVersion
               dylibs:(nullable NSArray<NSString *> *)dylibs
           weakInject:(BOOL)weakInject
                error:(NSError * _Nullable * _Nullable)error;

@end

NS_ASSUME_NONNULL_END
