// SPDX-License-Identifier: GPL-3.0-or-later
#import "ZsignBridge.h"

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

@implementation ZsignBridge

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
                error:(NSError * _Nullable * _Nullable)error {
    @autoreleasepool {
        NSFileManager *fm = [NSFileManager defaultManager];
        NSString *workDir = [NSTemporaryDirectory()
            stringByAppendingPathComponent:[[NSUUID UUID] UUIDString]];
        const string strFolder = workDir.UTF8String;

        // 1. Unpack the IPA into a temporary folder.
        if (!Zip::Extract(inputPath.UTF8String, strFolder.c_str())) {
            if (error) *error = ZsignError(@"IPA arşivi açılamadı.");
            return NO;
        }

        BOOL success = NO;
        do {
            // 2. Load the signing identity (p12 + optional provisioning profile).
            ZSignAsset asset;
            const string prov = provisionPath ? string(provisionPath.UTF8String) : string();
            if (!asset.Init("", p12Path.UTF8String, prov, "",
                            password.UTF8String, false, true, false)) {
                if (error) *error = ZsignError(@"Sertifika, parola veya profil geçersiz.");
                break;
            }

            // 3. Optional overrides and dylibs to inject.
            const string strBundleId = bundleId ? string(bundleId.UTF8String) : string();
            const string strBundleName = bundleName ? string(bundleName.UTF8String) : string();
            const string strBundleVersion = bundleVersion ? string(bundleVersion.UTF8String) : string();
            vector<string> injectDylibs;
            for (NSString *path in dylibs) {
                injectDylibs.push_back(string(path.UTF8String));
            }

            // 4. Re-sign every Mach-O in the app bundle.
            ZBundle bundle;
            const bool signed_ok = bundle.SignFolder(&asset, strFolder,
                                                     strBundleId, strBundleVersion, strBundleName,
                                                     injectDylibs, vector<string>(),
                                                     true /*force*/, weakInject ? true : false,
                                                     false /*cache*/, false /*rmProvision*/);
            if (!signed_ok) {
                if (error) *error = ZsignError(@"İmzalama başarısız oldu.");
                break;
            }

            // 4. Repackage into the output IPA.
            [fm removeItemAtPath:outputPath error:nil];
            if (!Zip::Archive(strFolder, outputPath.UTF8String, 0)) {
                if (error) *error = ZsignError(@"İmzalı IPA paketlenemedi.");
                break;
            }
            success = YES;
        } while (0);

        [fm removeItemAtPath:workDir error:nil];
        return success;
    }
}

@end
