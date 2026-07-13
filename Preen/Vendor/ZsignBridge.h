// SPDX-License-Identifier: GPL-3.0-or-later
#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// Thin Objective-C facade over the vendored (MIT-licensed) zsign C++ library,
/// so Swift can re-sign an .ipa without touching C++ directly.
@interface ZsignBridge : NSObject

/// Re-signs the .ipa at `inputPath` with the given `.p12` and (optional)
/// `.mobileprovision`, writing a signed .ipa to `outputPath`.
/// Returns YES on success; on failure returns NO and fills `error`.
+ (BOOL)signIPAAtPath:(NSString *)inputPath
           outputPath:(NSString *)outputPath
              p12Path:(NSString *)p12Path
        provisionPath:(nullable NSString *)provisionPath
             password:(NSString *)password
                error:(NSError * _Nullable * _Nullable)error;

@end

NS_ASSUME_NONNULL_END
