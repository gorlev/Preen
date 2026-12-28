// SPDX-License-Identifier: GPL-3.0-or-later
#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// A throwaway certificate with its key, issued by a CA of its own.
@interface TestIdentity : NSObject
@property (nonatomic, readonly) NSData *certificate;
- (instancetype)initWithName:(NSString *)name serial:(long)serial expiresAt:(NSDate *)expiresAt;
/// Without the key the file holds the certificates alone.
- (NSData *)p12WithPassword:(NSString *)password hasKey:(BOOL)hasKey;
/// A signed message with `content` inside, like a .mobileprovision.
- (NSData *)signedMessage:(NSData *)content;
@end

NS_ASSUME_NONNULL_END
