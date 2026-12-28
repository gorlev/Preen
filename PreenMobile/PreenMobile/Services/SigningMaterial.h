// SPDX-License-Identifier: GPL-3.0-or-later
#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

extern NSErrorDomain const SigningMaterialErrorDomain;

typedef NS_ERROR_ENUM(SigningMaterialErrorDomain, SigningMaterialError) {
    SigningMaterialErrorUnreadable = 1,
    SigningMaterialErrorWrongPassword,
    SigningMaterialErrorNoPrivateKey,
};

/// The certificate of a .p12 file that its private key belongs to.
@interface SigningIdentity : NSObject
@property (nonatomic, copy, readonly) NSString *commonName;
/// Uppercase hex without leading zeros.
@property (nonatomic, copy, readonly) NSString *serial;
@property (nonatomic, copy, readonly) NSDate *expiresAt;
/// The DER bytes, to look for in a profile.
@property (nonatomic, copy, readonly) NSData *certificate;
@end

/// Reads .p12 and .mobileprovision files with the library that signs the apps,
/// so what is accepted here can be signed with.
@interface SigningMaterial : NSObject
+ (nullable SigningIdentity *)readIdentity:(NSData *)p12
                                  password:(NSString *)password
                                     error:(NSError **)error NS_SWIFT_NAME(identity(in:password:));
/// The property list inside a profile; nil when it is not one.
+ (nullable NSData *)profileContentOf:(NSData *)profile NS_SWIFT_NAME(profileContent(of:));
@end

NS_ASSUME_NONNULL_END
