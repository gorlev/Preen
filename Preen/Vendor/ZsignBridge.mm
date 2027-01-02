// SPDX-License-Identifier: GPL-3.0-or-later
#import "ZsignBridge.h"
#import "BundlePatcher.h"

#include <list>
#include <string>
#include <vector>

#include "common.h"
#include "archive.h"
#include "openssl.h"
#include "bundle.h"

using std::string;
using std::vector;

static NSError *ZsignError(NSString *message) {
    return [NSError errorWithDomain:@"app.preen.zsign"
                               code:1
                           userInfo:@{ NSLocalizedDescriptionKey: message }];
}

/// Narrows the entitlements of a profile to one app; see `separatesData`.
static void SeparateData(ZSignAsset &asset, NSString *bundleIdentifier) {
    NSData *data = [NSData dataWithBytes:asset.m_strEntitleData.data() length:asset.m_strEntitleData.size()];
    NSMutableDictionary *entitlements = [NSPropertyListSerialization propertyListWithData:data
                                                                                  options:NSPropertyListMutableContainers
                                                                                   format:nil error:nil];
    NSString *team = @(asset.m_strTeamId.c_str());
    if (![entitlements isKindOfClass:[NSMutableDictionary class]] || team.length == 0) return;
    NSString *own = [NSString stringWithFormat:@"%@.%@", team, bundleIdentifier];
    BOOL (^covers)(id) = ^BOOL(id pattern) {
        return [pattern isKindOfClass:[NSString class]] && [pattern hasSuffix:@"*"]
            && [own hasPrefix:[pattern substringToIndex:[pattern length] - 1]];
    };
    NSArray *groups = entitlements[@"keychain-access-groups"];
    if ([groups isKindOfClass:[NSArray class]]) {
        NSMutableOrderedSet *separate = [NSMutableOrderedSet orderedSet];
        for (id group in groups) [separate addObject:covers(group) ? own : group];
        entitlements[@"keychain-access-groups"] = separate.array;
    }
    // This one is a keychain group too.
    if (covers(entitlements[@"application-identifier"])) {
        entitlements[@"application-identifier"] = own;
        [entitlements removeObjectForKey:@"com.apple.security.application-groups"];
    }
    NSData *written = [NSPropertyListSerialization dataWithPropertyList:entitlements format:NSPropertyListXMLFormat_v1_0
                                                                options:0 error:nil];
    if (written) asset.m_strEntitleData.assign((const char *)written.bytes, written.length);
}

@implementation ZsignPlistEdit

- (instancetype)initWithKey:(NSString *)key value:(nullable id)value {
    if ((self = [super init])) {
        _key = [key copy];
        _value = value;
    }
    return self;
}

@end

@implementation ZsignSignOptions

- (instancetype)init {
    if ((self = [super init])) {
        _plistEdits = @[];
        _injectionPaths = @[];
        _extensionProvisionPaths = @{};
    }
    return self;
}

@end

@implementation ZsignBridge

+ (BOOL)signIPAAtPath:(NSString *)inputPath
           outputPath:(NSString *)outputPath
              options:(ZsignSignOptions *)options
                notes:(NSArray<NSString *> * _Nullable * _Nullable)notes
                error:(NSError * _Nullable * _Nullable)error {
    if (notes) *notes = @[];
    if (!options.adhoc) {
        if (options.p12Path.length == 0) {
            if (error) *error = ZsignError(NSLocalizedString(@"Sertifikaya ait .p12 dosyası bulunamadı.", nil));
            return NO;
        }
        if (options.provisionPath.length == 0) {
            // zsign cannot sign with a real identity without a profile (it reads
            // the team ID and entitlements from it).
            if (error) *error = ZsignError(NSLocalizedString(@"İmzalamak için bir .mobileprovision profili gerekli.", nil));
            return NO;
        }
    }

    // zsign keeps some shared state (e.g. a static JSON sink); serialize jobs.
    static NSLock *signLock = [NSLock new];
    [signLock lock];
    BOOL success = NO;
    NSError *failure = nil;
    NSMutableArray<NSString *> *collectedNotes = [NSMutableArray array];
    NSFileManager *fm = [NSFileManager defaultManager];
    NSString *workDir = [NSTemporaryDirectory()
        stringByAppendingPathComponent:[@"Preen-sign-" stringByAppendingString:[[NSUUID UUID] UUIDString]]];
    NSString *payloadDir = [workDir stringByAppendingPathComponent:@"ipa"];
    NSString *scratchDir = [workDir stringByAppendingPathComponent:@"scratch"];
    @autoreleasepool {
        do {
            [fm createDirectoryAtPath:scratchDir withIntermediateDirectories:YES attributes:nil error:nil];

            // 1. Load the signing identity first, so a wrong password fails fast.
            ZSignAsset asset;
            const string entitlements = options.entitlementsPath.length
                ? string(options.entitlementsPath.fileSystemRepresentation) : string();
            if (options.entitlementsPath.length &&
                ![fm isReadableFileAtPath:options.entitlementsPath]) {
                failure = ZsignError(NSLocalizedString(@"Entitlements dosyası okunamadı.", nil));
                break;
            }
            if (options.adhoc) {
                // Ad-hoc: no certificate, profile or team; zsign writes an empty
                // CMS slot and still embeds the given entitlements.
                if (!asset.Init("", "", "", entitlements, "", true, true, false)) {
                    failure = ZsignError(NSLocalizedString(@"Entitlements dosyası okunamadı.", nil));
                    break;
                }
            } else {
                if (!asset.Init("", options.p12Path.fileSystemRepresentation,
                                options.provisionPath.fileSystemRepresentation, entitlements,
                                (options.password ?: @"").UTF8String, false, true, false)) {
                    failure = ZsignError(NSLocalizedString(@"Sertifika, parola veya profil geçersiz.", nil));
                    break;
                }
            }

            std::list<ZSignAsset> extensionAssets;
            ZBundle bundle;
            if (!options.adhoc) {
                for (NSString *identifier in options.extensionProvisionPaths) {
                    extensionAssets.emplace_back();
                    if (!extensionAssets.back().Init("", options.p12Path.fileSystemRepresentation,
                                                     options.extensionProvisionPaths[identifier].fileSystemRepresentation,
                                                     "", (options.password ?: @"").UTF8String, false, true, false)) {
                        failure = ZsignError(NSLocalizedString(@"Sertifika, parola veya profil geçersiz.", nil));
                        break;
                    }
                    bundle.SetExtensionAsset(identifier.UTF8String, &extensionAssets.back());
                }
                if (failure) break;
            }
            if (options.separatesData && !options.adhoc && entitlements.empty() && options.bundleIdentifier.length) {
                SeparateData(asset, options.bundleIdentifier);
                for (ZSignAsset &extension : extensionAssets) SeparateData(extension, options.bundleIdentifier);
            }

            // 2. Unpack the IPA into a temporary folder.
            if (!Zip::Extract(inputPath.fileSystemRepresentation, payloadDir.fileSystemRepresentation)) {
                failure = ZsignError(NSLocalizedString(@"IPA arşivi açılamadı.", nil));
                break;
            }

            // 3. Find the app bundle.
            NSString *appPath = [PreenBundlePatcher appBundleInFolder:payloadDir];
            if (!appPath) {
                failure = ZsignError(NSLocalizedString(@"IPA içinde bir uygulama paketi (Payload/*.app) bulunamadı.", nil));
                break;
            }

            // 4. Bundle changes: extensions, Info.plist, icon, injections. They
            //    happen before signing so the resource seal covers them.
            PreenBundlePatcher *patcher = [[PreenBundlePatcher alloc] initWithAppPath:appPath
                                                                             options:options
                                                                          scratchDir:scratchDir];
            NSError *patchError = nil;
            if (![patcher apply:&patchError]) {
                failure = patchError ?: ZsignError(NSLocalizedString(@"Uygulama paketi değiştirilemedi.", nil));
                break;
            }
            [collectedNotes addObjectsFromArray:patcher.notes];

            // 5. Re-sign every Mach-O in the app bundle, injected items included.
            //    Bundle ID, name and version were already written by the patcher
            //    (so plist overrides can win), and the load commands for injected
            //    items are in place, so zsign gets no overrides or dylibs here.
            const bool signed_ok = bundle.SignFolder(&asset, string(appPath.fileSystemRepresentation),
                                                     "", "", "",
                                                     vector<string>(), vector<string>(),
                                                     true /*force*/, options.weakInject ? true : false,
                                                     false /*cache*/, false /*rmProvision*/);
            if (!signed_ok) {
                failure = ZsignError(NSLocalizedString(@"İmzalama başarısız oldu.", nil));
                break;
            }

            // 6. Repackage into the output IPA.
            [fm removeItemAtPath:outputPath error:nil];
            if (!Zip::Archive(string(payloadDir.fileSystemRepresentation),
                              string(outputPath.fileSystemRepresentation), 0)) {
                [fm removeItemAtPath:outputPath error:nil];
                failure = ZsignError(NSLocalizedString(@"İmzalı IPA paketlenemedi.", nil));
                break;
            }
            success = YES;
        } while (0);

        [fm removeItemAtPath:workDir error:nil];
    }
    [signLock unlock];

    if (notes) *notes = [collectedNotes copy];
    if (!success && error) *error = failure;
    return success;
}

@end
