// SPDX-License-Identifier: GPL-3.0-or-later
#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// One Info.plist change. A nil `value` deletes the key.
@interface ZsignPlistEdit : NSObject
@property (nonatomic, copy) NSString *key;
/// NSString, NSNumber (booleans as @YES / @NO), NSArray, NSDictionary, NSDate
/// or NSData; nil removes the key.
@property (nonatomic, strong, nullable) id value;
- (instancetype)initWithKey:(NSString *)key value:(nullable id)value;
@end

/// Everything one signing job needs. Nil / empty / NO means "leave as is".
@interface ZsignSignOptions : NSObject

// Identity
/// Ad-hoc signature: no certificate, no provisioning profile.
@property (nonatomic) BOOL adhoc;
@property (nonatomic, copy, nullable) NSString *p12Path;
@property (nonatomic, copy, nullable) NSString *provisionPath;
@property (nonatomic, copy, nullable) NSString *password;
/// Profiles of extensions that have an App ID of their own, by the bundle id
/// they are signed with. They keep that profile's entitlements; every other
/// extension is signed with the app's profile.
@property (nonatomic, copy) NSDictionary<NSString *, NSString *> *extensionProvisionPaths;
/// Entitlements plist to sign with instead of the profile's.
@property (nonatomic, copy, nullable) NSString *entitlementsPath;
/// For a second copy of an app: it and its extensions get a keychain group of
/// their own, `<team>.<bundleIdentifier>`, where a profile allows any, and no
/// app group of a wildcard profile. The team's other apps, and with them the
/// first copy, would share both. Not with `entitlementsPath`.
@property (nonatomic) BOOL separatesData;

// Main app Info.plist
@property (nonatomic, copy, nullable) NSString *bundleIdentifier;
@property (nonatomic, copy, nullable) NSString *displayName;
@property (nonatomic, copy, nullable) NSString *bundleVersion;
/// MinimumOSVersion is lowered to this value (never raised).
@property (nonatomic, copy, nullable) NSString *minimumOSVersion;
/// Removes UISupportedDevices and opens iOS apps to iPhone and iPad.
@property (nonatomic) BOOL removeDeviceLimits;
/// UIFileSharingEnabled + LSSupportsOpeningDocumentsInPlace.
@property (nonatomic) BOOL enableFileSharing;
/// Adds a URL scheme only this app has, `preen-app-<bundle id>`, so that Preen
/// on the iPhone can open it (iOS apps only).
@property (nonatomic) BOOL addsOpenScheme;
/// Applied last, in order, so they win over the options above.
@property (nonatomic, copy) NSArray<ZsignPlistEdit *> *plistEdits;

// Bundle contents
/// Deletes PlugIns, Extensions, the Watch app and every nested .appex.
@property (nonatomic) BOOL removeExtensions;
/// PNG / JPEG that replaces the app icon (iOS apps only).
@property (nonatomic, copy, nullable) NSString *iconPath;
/// .dylib files, .framework / .bundle folders and .deb packages.
@property (nonatomic, copy) NSArray<NSString *> *injectionPaths;
/// Inject dylibs and frameworks with LC_LOAD_WEAK_DYLIB.
@property (nonatomic) BOOL weakInject;
/// Folder with the hooking library (binary, Info.plist, license) that is added
/// as CydiaSubstrate.framework when an injected file needs one and neither the
/// app nor `injectionPaths` has it. Nil: only a remark is made.
@property (nonatomic, copy, nullable) NSString *hookingLibraryPath;

@end

/// Thin Objective-C facade over the vendored (MIT-licensed) zsign C++ library,
/// so Swift can re-sign an .ipa without touching C++ directly.
@interface ZsignBridge : NSObject

/// Unpacks the .ipa at `inputPath`, applies `options` to the app bundle,
/// re-signs every Mach-O and writes the signed .ipa to `outputPath`.
///
/// `notes` receives (localized) remarks about options that were skipped, e.g.
/// an icon change on a tvOS app. Returns YES on success; on failure returns NO
/// and fills `error` with a localized message.
+ (BOOL)signIPAAtPath:(NSString *)inputPath
           outputPath:(NSString *)outputPath
              options:(ZsignSignOptions *)options
                notes:(NSArray<NSString *> * _Nullable * _Nullable)notes
                error:(NSError * _Nullable * _Nullable)error;

@end

NS_ASSUME_NONNULL_END
