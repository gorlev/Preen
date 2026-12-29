// SPDX-License-Identifier: GPL-3.0-or-later
#import "BundlePatcher.h"
#import "ZsignBridge.h"

#import <CoreGraphics/CoreGraphics.h>
#import <ImageIO/ImageIO.h>
#include <TargetConditionals.h>
#include <sys/stat.h>

#include <algorithm>
#include <string>
#include <vector>

#include "MachOEditor.h"

using preen::MachOEditor;

static NSError *PatchError(NSString *message) {
    return [NSError errorWithDomain:@"app.preen.zsign"
                               code:2
                           userInfo:@{ NSLocalizedDescriptionKey: message }];
}

static NSError *PatchErrorFormat(NSString *format, NSString *argument) {
    return PatchError([NSString stringWithFormat:format, argument]);
}

static NSError *MachOError(MachOEditor::Error code, NSString *fileName) {
    switch (code) {
    case MachOEditor::Error::NoSpace:
        return PatchErrorFormat(NSLocalizedString(@"%@ dosyasında yeni yükleme komutu için yeterli boş alan yok.", nil), fileName);
    case MachOEditor::Error::NotMachO:
    case MachOEditor::Error::Malformed:
        return PatchErrorFormat(NSLocalizedString(@"%@ geçerli bir Mach-O dosyası değil.", nil), fileName);
    default:
        return PatchErrorFormat(NSLocalizedString(@"%@ dosyası okunamadı veya yazılamadı.", nil), fileName);
    }
}

/// Compares dotted version strings numerically ("7.0" < "12.4.1").
static NSComparisonResult CompareVersions(NSString *a, NSString *b) {
    NSArray<NSString *> *pa = [a componentsSeparatedByString:@"."];
    NSArray<NSString *> *pb = [b componentsSeparatedByString:@"."];
    NSUInteger count = MAX(pa.count, pb.count);
    for (NSUInteger i = 0; i < count; i++) {
        NSInteger va = i < pa.count ? pa[i].integerValue : 0;
        NSInteger vb = i < pb.count ? pb[i].integerValue : 0;
        if (va < vb) return NSOrderedAscending;
        if (va > vb) return NSOrderedDescending;
    }
    return NSOrderedSame;
}

static BOOL IsMachOFile(NSString *path) {
    FILE *fp = fopen(path.fileSystemRepresentation, "rb");
    if (!fp) return NO;
    uint32_t magic = 0;
    size_t n = fread(&magic, sizeof(magic), 1, fp);
    fclose(fp);
    if (n != 1) return NO;
    return magic == 0xfeedface || magic == 0xfeedfacf ||   // MH_MAGIC, MH_MAGIC_64
           magic == 0xbebafeca || magic == 0xbfbafeca;     // FAT_MAGIC, FAT_MAGIC_64 (read little-endian)
}

#pragma mark - Injection items

typedef NS_ENUM(NSInteger, PreenInjectKind) {
    PreenInjectKindDylib,
    PreenInjectKindFramework,
    PreenInjectKindBundle,
};

@interface PreenInjectItem : NSObject
@property (nonatomic) PreenInjectKind kind;
@property (nonatomic, copy) NSString *sourcePath;
/// Root of the unpacked .deb the item came from: absolute symlinks inside it
/// are resolved against this folder instead of the Mac's file system.
@property (nonatomic, copy, nullable) NSString *packageRoot;
@property (nonatomic, copy) NSString *installedPath;
/// The path the main executable loads it from (dylibs and frameworks).
@property (nonatomic, copy, nullable) NSString *loadPath;
/// The Mach-O that `loadPath` points at.
@property (nonatomic, copy, nullable) NSString *binaryPath;
@end

@implementation PreenInjectItem
@end

/// Lower-cased file name without extension, used to recognize hooking libraries.
static NSString *LibraryKey(PreenInjectItem *item) {
    return item.sourcePath.lastPathComponent.stringByDeletingPathExtension.lowercaseString;
}

#pragma mark - Hooking libraries

/// Load paths jailbreak tweaks use for their hooking library, and which
/// injected libraries (by lower-cased name without extension) may stand in for
/// them, in order of preference. CydiaSubstrate, libsubstrate and ElleKit all
/// export the MSHook* API; libsubstitute only maps to Substitute.
static NSArray<NSArray *> *HookingLibraryTable(void) {
    static NSArray<NSArray *> *table;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSArray *substrate = @[ @"cydiasubstrate", @"libsubstrate", @"ellekit", @"libellekit" ];
        NSArray *ellekit = @[ @"libellekit", @"ellekit", @"cydiasubstrate", @"libsubstrate" ];
        NSArray *substitute = @[ @"libsubstitute", @"substitute" ];
        table = @[
            @[ @"/Library/Frameworks/CydiaSubstrate.framework/CydiaSubstrate", substrate ],
            @[ @"/var/jb/Library/Frameworks/CydiaSubstrate.framework/CydiaSubstrate", substrate ],
            @[ @"@rpath/CydiaSubstrate.framework/CydiaSubstrate", substrate ],
            @[ @"/usr/lib/libsubstrate.dylib", substrate ],
            @[ @"/var/jb/usr/lib/libsubstrate.dylib", substrate ],
            @[ @"/usr/lib/libellekit.dylib", ellekit ],
            @[ @"/var/jb/usr/lib/libellekit.dylib", ellekit ],
            @[ @"/usr/lib/libsubstitute.dylib", substitute ],
            @[ @"/var/jb/usr/lib/libsubstitute.dylib", substitute ],
        ];
    });
    return table;
}

/// Where a tweak finds CydiaSubstrate.framework inside an app.
static NSString *const kSubstrateLoadPath = @"@rpath/CydiaSubstrate.framework/CydiaSubstrate";

/// Files in hooking library packages that load tweaks into other processes or
/// show safe mode. They only work on jailbroken devices, where they do not
/// belong inside an app either.
static BOOL IsJailbreakLoader(NSString *dylibName) {
    static NSSet<NSString *> *names;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        names = [NSSet setWithArray:@[
            @"libinjector.dylib", @"tweakinject.dylib", @"tweakloader.dylib", @"pspawn.dylib",
            @"mobilesafety.dylib", @"substrateinserter.dylib", @"substrateloader.dylib",
            @"substratelauncher.dylib", @"substratebootstrap.dylib",
        ]];
    });
    return [names containsObject:dylibName.lowercaseString];
}

#pragma mark - Patcher

@implementation PreenBundlePatcher {
    BOOL _isTV;
    NSString *_appPath;
    ZsignSignOptions *_options;
    NSString *_scratchDir;
    NSMutableArray<NSString *> *_notes;
    NSFileManager *_fm;
}

+ (nullable NSString *)appBundleInFolder:(NSString *)folder {
    NSFileManager *fm = [NSFileManager defaultManager];
    for (NSString *base in @[ [folder stringByAppendingPathComponent:@"Payload"], folder ]) {
        NSArray<NSString *> *names = [[fm contentsOfDirectoryAtPath:base error:nil]
            sortedArrayUsingSelector:@selector(compare:)];
        for (NSString *name in names) {
            NSString *path = [base stringByAppendingPathComponent:name];
            BOOL isDir = NO;
            if ([name.pathExtension.lowercaseString isEqualToString:@"app"] &&
                [fm fileExistsAtPath:path isDirectory:&isDir] && isDir) {
                return path;
            }
        }
    }
    return nil;
}

- (instancetype)initWithAppPath:(NSString *)appPath
                        options:(ZsignSignOptions *)options
                     scratchDir:(NSString *)scratchDir {
    if ((self = [super init])) {
        _appPath = [appPath copy];
        _options = options;
        _scratchDir = [scratchDir copy];
        _notes = [NSMutableArray array];
        _fm = [NSFileManager defaultManager];
    }
    return self;
}

- (NSArray<NSString *> *)notes {
    return [_notes copy];
}

- (BOOL)apply:(NSError **)error {
    if (_options.removeExtensions) {
        [self removeExtensions];
    }

    NSString *infoPath = [_appPath stringByAppendingPathComponent:@"Info.plist"];
    NSData *infoData = [NSData dataWithContentsOfFile:infoPath];
    NSPropertyListFormat format = NSPropertyListXMLFormat_v1_0;
    id plist = infoData ? [NSPropertyListSerialization propertyListWithData:infoData
                                                                    options:NSPropertyListMutableContainersAndLeaves
                                                                     format:&format
                                                                      error:nil] : nil;
    if (![plist isKindOfClass:[NSMutableDictionary class]]) {
        if (error) *error = PatchError(NSLocalizedString(@"Uygulamanın Info.plist dosyası okunamadı.", nil));
        return NO;
    }
    NSMutableDictionary *info = plist;
    const BOOL isTV = [self isTVApp:info];
    _isTV = isTV;

    [self applyIdentityChanges:info];
    [self applyToggles:info isTV:isTV];
    if (_options.iconPath.length) {
        if (isTV) {
            [_notes addObject:NSLocalizedString(@"Apple TV uygulamalarının simgesi değiştirilemez; simge olduğu gibi bırakıldı.", nil)];
        } else if (![self replaceIcon:info error:error]) {
            return NO;
        }
    }
    // Explicit overrides come last so they win over everything above.
    for (ZsignPlistEdit *edit in _options.plistEdits) {
        NSString *key = [edit.key stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
        if (key.length == 0) continue;
        if (edit.value) {
            info[key] = edit.value;
        } else {
            [info removeObjectForKey:key];
        }
    }

    NSData *outData = [NSPropertyListSerialization dataWithPropertyList:info format:format options:0 error:nil];
    if (!outData || ![outData writeToFile:infoPath atomically:YES]) {
        if (error) *error = PatchError(NSLocalizedString(@"Info.plist dosyası kaydedilemedi.", nil));
        return NO;
    }

    if (_options.injectionPaths.count) {
        NSString *executable = info[@"CFBundleExecutable"];
        if (![executable isKindOfClass:[NSString class]] || executable.length == 0) {
            if (error) *error = PatchError(NSLocalizedString(@"Uygulamanın çalıştırılabilir dosyası bulunamadı.", nil));
            return NO;
        }
        if (![self injectIntoExecutable:[_appPath stringByAppendingPathComponent:executable] error:error]) {
            return NO;
        }
    }
    return YES;
}

#pragma mark Platform

- (BOOL)isTVApp:(NSDictionary *)info {
    id families = info[@"UIDeviceFamily"];
    if ([families isKindOfClass:[NSNumber class]]) families = @[ families ];
    if ([families isKindOfClass:[NSArray class]]) {
        for (id family in families) {
            if ([family respondsToSelector:@selector(integerValue)] && [family integerValue] == 3) return YES;
        }
    }
    NSMutableArray *platforms = [NSMutableArray array];
    if ([info[@"CFBundleSupportedPlatforms"] isKindOfClass:[NSArray class]]) {
        [platforms addObjectsFromArray:info[@"CFBundleSupportedPlatforms"]];
    }
    if ([info[@"DTPlatformName"] isKindOfClass:[NSString class]]) [platforms addObject:info[@"DTPlatformName"]];
    for (id platform in platforms) {
        if ([platform isKindOfClass:[NSString class]] && [[platform lowercaseString] hasPrefix:@"appletv"]) return YES;
    }
    return NO;
}

#pragma mark Extensions

- (void)removeExtensions {
    for (NSString *name in @[ @"PlugIns", @"Extensions", @"Watch", @"WatchKit", @"com.apple.WatchPlaceholder" ]) {
        [_fm removeItemAtPath:[_appPath stringByAppendingPathComponent:name] error:nil];
    }
    // Any .appex left elsewhere in the bundle (e.g. inside a framework).
    NSMutableArray<NSString *> *appexes = [NSMutableArray array];
    NSDirectoryEnumerator<NSString *> *enumerator = [_fm enumeratorAtPath:_appPath];
    for (NSString *relative in enumerator) {
        if ([relative.pathExtension.lowercaseString isEqualToString:@"appex"]) {
            [appexes addObject:[_appPath stringByAppendingPathComponent:relative]];
            [enumerator skipDescendants];
        }
    }
    for (NSString *path in appexes) {
        [_fm removeItemAtPath:path error:nil];
    }
}

#pragma mark Info.plist

- (void)applyIdentityChanges:(NSMutableDictionary *)info {
    NSString *newId = _options.bundleIdentifier;
    if (newId.length) {
        NSString *oldId = info[@"CFBundleIdentifier"];
        info[@"CFBundleIdentifier"] = newId;
        if ([oldId isKindOfClass:[NSString class]] && oldId.length && ![oldId isEqualToString:newId]) {
            [self renameNestedBundleIdsFrom:oldId to:newId];
        }
    }
    NSString *name = _options.displayName;
    if (name.length) {
        info[@"CFBundleDisplayName"] = name;
        info[@"CFBundleName"] = name;
        [self renameLocalizedDisplayNames:name];
    }
    NSString *version = _options.bundleVersion;
    if (version.length) {
        info[@"CFBundleVersion"] = version;
        info[@"CFBundleShortVersionString"] = version;
    }
}

static id ReplacedBundleId(id value, NSString *oldId, NSString *newId) {
    if (![value isKindOfClass:[NSString class]]) return nil;
    NSString *string = value;
    if ([string isEqualToString:oldId]) return newId;
    if ([string hasPrefix:[oldId stringByAppendingString:@"."]]) {
        return [newId stringByAppendingString:[string substringFromIndex:oldId.length]];
    }
    return nil;
}

/// Nested apps and extensions must keep the main app's ID as their prefix.
- (void)renameNestedBundleIdsFrom:(NSString *)oldId to:(NSString *)newId {
    NSDirectoryEnumerator<NSString *> *enumerator = [_fm enumeratorAtPath:_appPath];
    for (NSString *relative in enumerator) {
        NSString *ext = relative.pathExtension.lowercaseString;
        if (![ext isEqualToString:@"app"] && ![ext isEqualToString:@"appex"]) continue;
        NSString *plistPath = [[_appPath stringByAppendingPathComponent:relative]
            stringByAppendingPathComponent:@"Info.plist"];
        NSData *data = [NSData dataWithContentsOfFile:plistPath];
        if (!data) continue;
        NSPropertyListFormat format = NSPropertyListXMLFormat_v1_0;
        NSMutableDictionary *nested = [NSPropertyListSerialization
            propertyListWithData:data options:NSPropertyListMutableContainersAndLeaves format:&format error:nil];
        if (![nested isKindOfClass:[NSMutableDictionary class]]) continue;
        BOOL changed = NO;
        id replaced = ReplacedBundleId(nested[@"CFBundleIdentifier"], oldId, newId);
        if (replaced) { nested[@"CFBundleIdentifier"] = replaced; changed = YES; }
        replaced = ReplacedBundleId(nested[@"WKCompanionAppBundleIdentifier"], oldId, newId);
        if (replaced) { nested[@"WKCompanionAppBundleIdentifier"] = replaced; changed = YES; }
        NSMutableDictionary *attributes = nested[@"NSExtension"][@"NSExtensionAttributes"];
        if ([attributes isKindOfClass:[NSMutableDictionary class]]) {
            replaced = ReplacedBundleId(attributes[@"WKAppBundleIdentifier"], oldId, newId);
            if (replaced) { attributes[@"WKAppBundleIdentifier"] = replaced; changed = YES; }
        }
        if (changed) {
            NSData *out = [NSPropertyListSerialization dataWithPropertyList:nested format:format options:0 error:nil];
            [out writeToFile:plistPath atomically:YES];
        }
    }
}

/// Localized InfoPlist.strings override CFBundleDisplayName on the home
/// screen, so the new name has to be written there too.
- (void)renameLocalizedDisplayNames:(NSString *)name {
    for (NSString *entry in [_fm contentsOfDirectoryAtPath:_appPath error:nil]) {
        if (![entry.pathExtension isEqualToString:@"lproj"]) continue;
        NSString *path = [[_appPath stringByAppendingPathComponent:entry]
            stringByAppendingPathComponent:@"InfoPlist.strings"];
        NSData *data = [NSData dataWithContentsOfFile:path];
        if (!data) continue;
        NSPropertyListFormat format = NSPropertyListBinaryFormat_v1_0;
        id parsed = [NSPropertyListSerialization propertyListWithData:data
                                                              options:NSPropertyListMutableContainersAndLeaves
                                                               format:&format
                                                                error:nil];
        if (![parsed isKindOfClass:[NSDictionary class]]) {
            // Plain-text .strings ("key" = "value";).
            NSString *text = [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding]
                ?: [[NSString alloc] initWithData:data encoding:NSUTF16StringEncoding];
            parsed = [[text propertyListFromStringsFileFormat] mutableCopy];
            format = NSPropertyListBinaryFormat_v1_0;
        }
        if (![parsed isKindOfClass:[NSDictionary class]]) continue;
        NSMutableDictionary *strings = [parsed mutableCopy];
        BOOL changed = NO;
        for (NSString *key in @[ @"CFBundleDisplayName", @"CFBundleName" ]) {
            if (strings[key]) { strings[key] = name; changed = YES; }
        }
        if (!changed) continue;
        if (format == NSPropertyListOpenStepFormat) format = NSPropertyListBinaryFormat_v1_0;
        NSData *out = [NSPropertyListSerialization dataWithPropertyList:strings format:format options:0 error:nil];
        [out writeToFile:path atomically:YES];
    }
}

- (void)applyToggles:(NSMutableDictionary *)info isTV:(BOOL)isTV {
    NSString *minimum = _options.minimumOSVersion;
    // tvOS starts at 9.0; going lower only makes the value meaningless.
    if (isTV && minimum.length && CompareVersions(minimum, @"9.0") == NSOrderedAscending) {
        minimum = @"9.0";
    }
    if (minimum.length) {
        NSString *current = info[@"MinimumOSVersion"];
        if ([current isKindOfClass:[NSString class]] && CompareVersions(current, minimum) == NSOrderedDescending) {
            info[@"MinimumOSVersion"] = minimum;
        }
    }
    if (_options.removeDeviceLimits) {
        [info removeObjectForKey:@"UISupportedDevices"];
        if (!isTV) {
            info[@"UIDeviceFamily"] = @[ @1, @2 ];
        }
    }
    if (_options.enableFileSharing) {
        info[@"UIFileSharingEnabled"] = @YES;
        info[@"LSSupportsOpeningDocumentsInPlace"] = @YES;
    }
    if (_options.addsOpenScheme && !isTV) {
        [self addOpenScheme:info];
    }
}

- (void)addOpenScheme:(NSMutableDictionary *)info {
    static NSString *const prefix = @"preen-app-";
    NSString *identifier = _options.bundleIdentifier.length ? _options.bundleIdentifier : info[@"CFBundleIdentifier"];
    if (![identifier isKindOfClass:[NSString class]] || identifier.length == 0) return;
    NSMutableArray *types = [NSMutableArray array];
    id current = info[@"CFBundleURLTypes"];
    if ([current isKindOfClass:[NSArray class]]) {
        for (id type in current) {
            // The one from an earlier signature may name another bundle id.
            NSArray *schemes = [type isKindOfClass:[NSDictionary class]] ? type[@"CFBundleURLSchemes"] : nil;
            id first = [schemes isKindOfClass:[NSArray class]] ? schemes.firstObject : nil;
            if ([first isKindOfClass:[NSString class]] && [first hasPrefix:prefix]) continue;
            [types addObject:type];
        }
    }
    [types addObject:@{ @"CFBundleTypeRole" : @"None",
                        @"CFBundleURLSchemes" : @[ [prefix stringByAppendingString:identifier.lowercaseString] ] }];
    info[@"CFBundleURLTypes"] = types;
}

#pragma mark Icon

/// Draws `image` aspect-filled into an opaque square PNG of `pixels` size.
static BOOL WriteIconPNG(CGImageRef image, size_t pixels, NSString *path) {
    CGColorSpaceRef space = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CGContextRef ctx = CGBitmapContextCreate(NULL, pixels, pixels, 8, 0, space,
                                             (CGBitmapInfo)kCGImageAlphaNoneSkipLast);
    CGColorSpaceRelease(space);
    if (!ctx) return NO;
    // Home screen icons have no transparency; fill white under any alpha.
    CGContextSetRGBFillColor(ctx, 1, 1, 1, 1);
    CGContextFillRect(ctx, CGRectMake(0, 0, pixels, pixels));
    CGContextSetInterpolationQuality(ctx, kCGInterpolationHigh);
    const CGFloat w = CGImageGetWidth(image), h = CGImageGetHeight(image);
    const CGFloat scale = MAX(pixels / w, pixels / h);
    const CGRect rect = CGRectMake((pixels - w * scale) / 2, (pixels - h * scale) / 2, w * scale, h * scale);
    CGContextDrawImage(ctx, rect, image);
    CGImageRef rendered = CGBitmapContextCreateImage(ctx);
    CGContextRelease(ctx);
    if (!rendered) return NO;
    BOOL ok = NO;
    CGImageDestinationRef dest = CGImageDestinationCreateWithURL(
        (__bridge CFURLRef)[NSURL fileURLWithPath:path], CFSTR("public.png"), 1, NULL);
    if (dest) {
        CGImageDestinationAddImage(dest, rendered, NULL);
        ok = CGImageDestinationFinalize(dest);
        CFRelease(dest);
    }
    CGImageRelease(rendered);
    return ok;
}

- (BOOL)replaceIcon:(NSMutableDictionary *)info error:(NSError **)error {
    CGImageSourceRef source = CGImageSourceCreateWithURL(
        (__bridge CFURLRef)[NSURL fileURLWithPath:_options.iconPath], NULL);
    CGImageRef image = source ? CGImageSourceCreateImageAtIndex(source, 0, NULL) : NULL;
    if (source) CFRelease(source);
    if (!image || CGImageGetWidth(image) == 0 || CGImageGetHeight(image) == 0) {
        if (image) CGImageRelease(image);
        if (error) *error = PatchError(NSLocalizedString(@"Simge dosyası okunamadı. PNG veya JPEG bir görsel seçin.", nil));
        return NO;
    }

    // File name -> pixel size. iOS finds "<base>@2x.png" / "<base>@2x~ipad.png"
    // for each base name listed in CFBundleIconFiles.
    NSDictionary<NSString *, NSNumber *> *files = @{
        @"PreenIcon60x60@2x.png": @120,
        @"PreenIcon60x60@3x.png": @180,
        @"PreenIcon76x76~ipad.png": @76,
        @"PreenIcon76x76@2x~ipad.png": @152,
        @"PreenIcon83.5x83.5@2x~ipad.png": @167,
    };
    BOOL ok = YES;
    for (NSString *name in files) {
        if (!WriteIconPNG(image, files[name].unsignedIntegerValue, [_appPath stringByAppendingPathComponent:name])) {
            ok = NO;
            break;
        }
    }
    CGImageRelease(image);
    if (!ok) {
        if (error) *error = PatchError(NSLocalizedString(@"Uygulama simgesi yazılamadı.", nil));
        return NO;
    }

    NSDictionary *lists = @{
        @"CFBundleIcons": @[ @"PreenIcon60x60" ],
        @"CFBundleIcons~ipad": @[ @"PreenIcon60x60", @"PreenIcon76x76", @"PreenIcon83.5x83.5" ],
    };
    for (NSString *key in lists) {
        NSMutableDictionary *icons = [info[key] isKindOfClass:[NSDictionary class]]
            ? [info[key] mutableCopy] : [NSMutableDictionary dictionary];
        NSMutableDictionary *primary = [icons[@"CFBundlePrimaryIcon"] isKindOfClass:[NSDictionary class]]
            ? [icons[@"CFBundlePrimaryIcon"] mutableCopy] : [NSMutableDictionary dictionary];
        primary[@"CFBundleIconFiles"] = lists[key];
        // Without the name the asset catalog icon (Assets.car) is not used.
        [primary removeObjectForKey:@"CFBundleIconName"];
        icons[@"CFBundlePrimaryIcon"] = primary;
        info[key] = icons;
    }
    [info removeObjectForKey:@"CFBundleIconName"];
    return YES;
}

#pragma mark Injection

- (BOOL)injectIntoExecutable:(NSString *)executablePath error:(NSError **)error {
    // 1. Collect what to inject (unpacking .deb packages).
    NSMutableArray<PreenInjectItem *> *items = [NSMutableArray array];
    NSUInteger debIndex = 0;
    for (NSString *path in _options.injectionPaths) {
        NSString *name = path.lastPathComponent;
        BOOL isDir = NO;
        if (![_fm fileExistsAtPath:path isDirectory:&isDir]) {
            if (error) *error = PatchErrorFormat(NSLocalizedString(@"Enjekte edilecek dosya bulunamadı: %@", nil), name);
            return NO;
        }
        NSString *ext = path.pathExtension.lowercaseString;
        PreenInjectItem *item = [PreenInjectItem new];
        item.sourcePath = path;
        if ([ext isEqualToString:@"dylib"] && !isDir) {
            item.kind = PreenInjectKindDylib;
        } else if ([ext isEqualToString:@"framework"] && isDir) {
            item.kind = PreenInjectKindFramework;
        } else if ([ext isEqualToString:@"bundle"] && isDir) {
            item.kind = PreenInjectKindBundle;
        } else if ([ext isEqualToString:@"deb"] && !isDir) {
            if (![self collectItemsFromDeb:path index:debIndex++ into:items error:error]) return NO;
            continue;
        } else {
            if (error) *error = PatchErrorFormat(NSLocalizedString(@"Bu dosya türü enjekte edilemez: %@", nil), name);
            return NO;
        }
        [items addObject:item];
    }

    // 2. Copy them into the app. Same-named items are copied once.
    NSMutableSet<NSString *> *seen = [NSMutableSet set];
    NSMutableArray<PreenInjectItem *> *installed = [NSMutableArray array];
    for (PreenInjectItem *item in items) {
        NSString *name = item.sourcePath.lastPathComponent;
        if ([seen containsObject:name.lowercaseString]) continue;
        [seen addObject:name.lowercaseString];
        if (![self installItem:item error:error]) return NO;
        [installed addObject:item];
    }

    // Tweaks rarely ship their hooking library: add the bundled one if needed.
    PreenInjectItem *hooking = [self hookingLibraryNeededBy:installed];
    if (hooking) {
        if (![self installItem:hooking error:error]) return NO;
        [installed addObject:hooking];
    }

    // 3. Injected code must contain an ARM slice, or the app would crash at launch.
    for (PreenInjectItem *item in installed) {
        if (!item.binaryPath) continue;
        MachOEditor editor;
        MachOEditor::Error code;
        if (!editor.Load(std::string(item.binaryPath.fileSystemRepresentation), code)) {
            if (error) *error = MachOError(code, item.sourcePath.lastPathComponent);
            return NO;
        }
        if (!editor.HasDeviceSlice()) {
            if (error) *error = PatchErrorFormat(NSLocalizedString(@"%@ iOS cihazları için derlenmemiş (ARM mimarisi yok).", nil),
                                                 item.sourcePath.lastPathComponent);
            return NO;
        }
    }

    // 4. Point hooking-library references at a bundled copy when one was injected.
    BOOL usesRpath = NO;
    if (![self relinkHookingLibraries:installed usesRpath:&usesRpath error:error]) return NO;

    // 5. Make the main executable load the injected dylibs and frameworks.
    MachOEditor main;
    MachOEditor::Error code;
    NSString *mainName = executablePath.lastPathComponent;
    if (!main.Load(std::string(executablePath.fileSystemRepresentation), code)) {
        if (error) *error = MachOError(code, mainName);
        return NO;
    }
    for (PreenInjectItem *item in installed) {
        if (!item.loadPath) continue;
        if ([item.loadPath hasPrefix:@"@rpath/"]) usesRpath = YES;
        if (!main.AddDylib(std::string(item.loadPath.UTF8String), _options.weakInject, code)) {
            if (error) *error = MachOError(code, mainName);
            return NO;
        }
    }
    if (usesRpath && !main.AddRpath("@executable_path/Frameworks", code)) {
        if (error) *error = MachOError(code, mainName);
        return NO;
    }
    if (!main.Save(code)) {
        if (error) *error = MachOError(code, mainName);
        return NO;
    }
    [self noteMissingLibraries:installed];
    return YES;
}

/// Every Mach-O of the injected items: dylibs and the code inside frameworks
/// and bundles.
- (NSArray<NSString *> *)binariesOf:(NSArray<PreenInjectItem *> *)items {
    NSMutableArray<NSString *> *binaries = [NSMutableArray array];
    for (PreenInjectItem *item in items) {
        if (item.kind == PreenInjectKindDylib) {
            [binaries addObject:item.installedPath];
            continue;
        }
        for (NSString *relative in [_fm enumeratorAtPath:item.installedPath]) {
            NSString *path = [item.installedPath stringByAppendingPathComponent:relative];
            BOOL isDir = NO;
            if ([_fm fileExistsAtPath:path isDirectory:&isDir] && !isDir && IsMachOFile(path)) {
                [binaries addObject:path];
            }
        }
    }
    return binaries;
}

/// CydiaSubstrate.framework that is already in the app, for example because
/// the .ipa was tweaked before.
- (BOOL)appHasSubstrate {
    return IsMachOFile([_appPath stringByAppendingPathComponent:@"Frameworks/CydiaSubstrate.framework/CydiaSubstrate"]);
}

/// The bundled hooking library as an item to install, or nil when nothing
/// needs it, something else provides it, or it cannot run in this app.
- (nullable PreenInjectItem *)hookingLibraryNeededBy:(NSArray<PreenInjectItem *> *)items {
    NSString *library = _options.hookingLibraryPath;
    // The bundled library is an iOS build; tvOS refuses to load it.
    if (library.length == 0 || _isTV || [self appHasSubstrate]) return nil;

    NSMutableSet<NSString *> *names = [NSMutableSet set];
    for (PreenInjectItem *item in items) {
        if (item.loadPath) [names addObject:LibraryKey(item)];
    }
    BOOL needed = NO;
    for (NSString *binary in [self binariesOf:items]) {
        MachOEditor editor;
        MachOEditor::Error code;
        if (!editor.Load(std::string(binary.fileSystemRepresentation), code)) continue;
        for (const std::string &path : editor.DylibPaths()) {
            for (NSArray *row in HookingLibraryTable()) {
                NSArray<NSString *> *providers = row[1];
                if (path != std::string([row[0] UTF8String])) continue;
                if (![providers containsObject:@"cydiasubstrate"]) continue; // Substitute has its own API
                if (![names intersectsSet:[NSSet setWithArray:providers]]) needed = YES;
            }
        }
    }
    if (!needed) return nil;

    NSString *framework = [_scratchDir stringByAppendingPathComponent:@"hooking/CydiaSubstrate.framework"];
    [_fm createDirectoryAtPath:framework.stringByDeletingLastPathComponent
   withIntermediateDirectories:YES attributes:nil error:nil];
    if (![_fm copyItemAtPath:library toPath:framework error:nil]) return nil;
    PreenInjectItem *item = [PreenInjectItem new];
    item.kind = PreenInjectKindFramework;
    item.sourcePath = framework;
    return item;
}

/// Adds a remark for every library an injected file cannot start without and
/// that is not in the app: such an app closes as soon as it is opened.
- (void)noteMissingLibraries:(NSArray<PreenInjectItem *> *)items {
    NSMutableSet<NSString *> *hookPaths = [NSMutableSet set];
    for (NSArray *row in HookingLibraryTable()) [hookPaths addObject:row[0]]; // reported while relinking
    NSString *frameworks = [_appPath stringByAppendingPathComponent:@"Frameworks"];
    NSMutableSet<NSString *> *reported = [NSMutableSet set];
    for (NSString *binary in [self binariesOf:items]) {
        MachOEditor editor;
        MachOEditor::Error code;
        if (!editor.Load(std::string(binary.fileSystemRepresentation), code)) continue;
        for (const std::string &linked : editor.DylibPaths(true)) {
            NSString *path = @(linked.c_str());
            if (!path || [hookPaths containsObject:path]) continue;
            if ([path hasPrefix:@"@rpath/"]) {
                NSString *relative = [path substringFromIndex:@"@rpath/".length];
                if ([relative hasPrefix:@"libswift"]) continue; // part of iOS
                NSString *folder = binary.stringByDeletingLastPathComponent;
                BOOL found = NO;
                for (NSString *base in @[ frameworks, _appPath, folder,
                                          [folder stringByAppendingPathComponent:@"Frameworks"] ]) {
                    if ([_fm fileExistsAtPath:[base stringByAppendingPathComponent:relative]]) found = YES;
                }
                if (found) continue;
            } else if (![path hasPrefix:@"/Library/"] && ![path hasPrefix:@"/var/jb/"]) {
                continue; // a system library
            }
            NSString *key = [NSString stringWithFormat:@"%@\n%@", binary.lastPathComponent, path];
            if ([reported containsObject:key]) continue;
            [reported addObject:key];
            [_notes addObject:[NSString stringWithFormat:
                NSLocalizedString(@"%1$@, uygulamada bulunmayan %2$@ kütüphanesine ihtiyaç duyuyor. Bu kütüphane eklenmezse uygulama açılmayabilir.", nil),
                binary.lastPathComponent, path.lastPathComponent]];
        }
    }
}

- (BOOL)installItem:(PreenInjectItem *)item error:(NSError **)error {
    NSString *name = item.sourcePath.lastPathComponent;
    NSString *destination;
    if (item.kind == PreenInjectKindFramework) {
        NSString *frameworks = [_appPath stringByAppendingPathComponent:@"Frameworks"];
        [_fm createDirectoryAtPath:frameworks withIntermediateDirectories:YES attributes:nil error:nil];
        destination = [frameworks stringByAppendingPathComponent:name];
    } else {
        destination = [_appPath stringByAppendingPathComponent:name];
    }
    [_fm removeItemAtPath:destination error:nil];
    if (![self copyResolvingLinks:item.sourcePath to:destination root:item.packageRoot depth:0]) {
        [_fm removeItemAtPath:destination error:nil];
        if (error) *error = PatchErrorFormat(NSLocalizedString(@"%@ kopyalanamadı.", nil), name);
        return NO;
    }
    item.installedPath = destination;

    switch (item.kind) {
    case PreenInjectKindDylib:
        item.binaryPath = destination;
        item.loadPath = [@"@executable_path/" stringByAppendingString:name];
        break;
    case PreenInjectKindFramework: {
        NSString *plistPath = [destination stringByAppendingPathComponent:@"Info.plist"];
        NSMutableDictionary *plist = [[NSDictionary dictionaryWithContentsOfFile:plistPath] mutableCopy];
        NSString *exe = [plist[@"CFBundleExecutable"] isKindOfClass:[NSString class]] ? plist[@"CFBundleExecutable"] : nil;
        if (exe.length == 0) exe = name.stringByDeletingPathExtension;
        NSString *binary = [destination stringByAppendingPathComponent:exe];
        if (!IsMachOFile(binary)) {
            if (error) *error = PatchErrorFormat(NSLocalizedString(@"%@ içinde framework'ün çalıştırılabilir dosyası bulunamadı.", nil), name);
            return NO;
        }
        // zsign seals a framework as a bundle only when it has an Info.plist
        // with an identifier and executable; frameworks taken from .deb
        // packages often have none.
        if (![plist[@"CFBundleIdentifier"] isKindOfClass:[NSString class]] || !plist[@"CFBundleExecutable"]) {
            if (!plist) plist = [NSMutableDictionary dictionary];
            if (![plist[@"CFBundleIdentifier"] isKindOfClass:[NSString class]]) {
                NSString *identifier = [[name.stringByDeletingPathExtension componentsSeparatedByCharactersInSet:
                    [[NSCharacterSet alphanumericCharacterSet] invertedSet]] componentsJoinedByString:@"-"];
                plist[@"CFBundleIdentifier"] = [@"app.preen.injected." stringByAppendingString:identifier];
            }
            plist[@"CFBundleExecutable"] = exe;
            if (!plist[@"CFBundlePackageType"]) plist[@"CFBundlePackageType"] = @"FMWK";
            if (!plist[@"CFBundleName"]) plist[@"CFBundleName"] = exe;
            NSData *data = [NSPropertyListSerialization dataWithPropertyList:plist
                                                                      format:NSPropertyListBinaryFormat_v1_0
                                                                     options:0
                                                                       error:nil];
            [data writeToFile:plistPath atomically:YES];
        }
        item.binaryPath = binary;
        item.loadPath = [NSString stringWithFormat:@"@rpath/%@/%@", name, exe];
        break;
    }
    case PreenInjectKindBundle:
        break; // resources only; code inside is signed but not loaded
    }
    return YES;
}

/// Resolves a chain of symlinks. Inside an unpacked package (`root` set),
/// absolute targets are looked up in the package (also under its rootless
/// /var/jb prefix) and targets outside the package count as missing.
- (nullable NSString *)resolveLinks:(NSString *)path root:(nullable NSString *)root {
    NSString *current = path;
    for (int hop = 0; hop < 32; hop++) {
        struct stat st;
        if (lstat(current.fileSystemRepresentation, &st) != 0) return nil;
        if (!S_ISLNK(st.st_mode)) {
            if (root) {
                NSString *standard = current.stringByStandardizingPath;
                NSString *rootStandard = root.stringByStandardizingPath;
                if (![standard isEqualToString:rootStandard] &&
                    ![standard hasPrefix:[rootStandard stringByAppendingString:@"/"]]) {
                    return nil;
                }
            }
            return current;
        }
        NSString *target = [_fm destinationOfSymbolicLinkAtPath:current error:nil];
        if (!target) return nil;
        if (target.isAbsolutePath) {
            if (root) {
                NSString *direct = [root stringByAppendingPathComponent:target];
                NSString *rootless = [[root stringByAppendingPathComponent:@"var/jb"] stringByAppendingPathComponent:target];
                struct stat probe;
                current = (lstat(direct.fileSystemRepresentation, &probe) == 0) ? direct : rootless;
            } else {
                current = target;
            }
        } else {
            current = [[current stringByDeletingLastPathComponent] stringByAppendingPathComponent:target]
                .stringByStandardizingPath;
        }
    }
    return nil;
}

/// Copies a file or folder, replacing symlinks with what they point at
/// (installed apps must not contain links to the jailbreak file system).
/// Dangling links are skipped.
- (BOOL)copyResolvingLinks:(NSString *)source to:(NSString *)destination
                      root:(nullable NSString *)root depth:(int)depth {
    if (depth > 64) return NO;
    NSString *resolved = [self resolveLinks:source root:root];
    if (!resolved) return depth > 0; // a dangling link inside a folder is skipped
    BOOL isDir = NO;
    [_fm fileExistsAtPath:resolved isDirectory:&isDir];
    if (!isDir) {
        return [_fm copyItemAtPath:resolved toPath:destination error:nil];
    }
    if (![_fm createDirectoryAtPath:destination withIntermediateDirectories:YES attributes:nil error:nil]) {
        return NO;
    }
    for (NSString *child in [_fm contentsOfDirectoryAtPath:resolved error:nil]) {
        if (![self copyResolvingLinks:[resolved stringByAppendingPathComponent:child]
                                   to:[destination stringByAppendingPathComponent:child]
                                 root:root
                                depth:depth + 1]) {
            return NO;
        }
    }
    return YES;
}

#if TARGET_OS_OSX
/// Unpacks an archive into an existing folder with the system tar.
static BOOL UnpackArchive(NSString *archivePath, NSString *folder) {
    NSTask *task = [NSTask new];
    task.executableURL = [NSURL fileURLWithPath:@"/usr/bin/tar"];
    task.arguments = @[ @"-xf", archivePath, @"-C", folder ];
    task.standardOutput = [NSFileHandle fileHandleWithNullDevice];
    task.standardError = [NSFileHandle fileHandleWithNullDevice];
    if (![task launchAndReturnError:nil]) return NO;
    [task waitUntilExit];
    return task.terminationStatus == 0;
}
#else
// iOS cannot start programs, so libarchive (which the system tar is built on)
// is used directly. The SDK has the library (link with -larchive) but not its
// header, hence the declarations.
extern "C" {
struct archive;
struct archive_entry;
struct archive *archive_read_new(void);
int archive_read_support_filter_all(struct archive *);
int archive_read_support_format_all(struct archive *);
int archive_read_open_filename(struct archive *, const char *, size_t);
int archive_read_next_header(struct archive *, struct archive_entry **);
int archive_read_data_block(struct archive *, const void **, size_t *, long long *);
int archive_read_free(struct archive *);
struct archive *archive_write_disk_new(void);
int archive_write_disk_set_options(struct archive *, int);
int archive_write_header(struct archive *, struct archive_entry *);
ssize_t archive_write_data_block(struct archive *, const void *, size_t, long long);
int archive_write_finish_entry(struct archive *);
int archive_write_free(struct archive *);
const char *archive_entry_pathname(struct archive_entry *);
const char *archive_entry_hardlink(struct archive_entry *);
void archive_entry_set_pathname(struct archive_entry *, const char *);
void archive_entry_set_hardlink(struct archive_entry *, const char *);
}

/// The place inside `root` for a path stored in an archive; nil when the path
/// would leave it.
static NSString *PathInside(NSString *root, const char *stored) {
    if (!stored) return nil;
    NSString *path = [NSFileManager.defaultManager stringWithFileSystemRepresentation:stored
                                                                               length:strlen(stored)];
    if ([path.pathComponents containsObject:@".."]) return nil;
    return [root stringByAppendingPathComponent:path];
}

/// Unpacks an archive into an existing folder.
static BOOL UnpackArchive(NSString *archivePath, NSString *folder) {
    // Values from libarchive's archive.h.
    const int kEOF = 1, kWarn = -20;
    const int kExtractTime = 0x0004, kSecureSymlinks = 0x0100, kSecureNoDotDot = 0x0200;

    // The symlink check below looks at every part of the destination path, and
    // the temporary folder is reached through one (/var).
    char resolved[PATH_MAX];
    if (!realpath(folder.fileSystemRepresentation, resolved)) return NO;
    NSString *root = @(resolved);

    struct archive *reader = archive_read_new();
    struct archive *writer = archive_write_disk_new();
    archive_read_support_filter_all(reader);
    archive_read_support_format_all(reader);
    archive_write_disk_set_options(writer, kExtractTime | kSecureSymlinks | kSecureNoDotDot);

    BOOL ok = archive_read_open_filename(reader, archivePath.fileSystemRepresentation, 65536) >= kWarn;
    while (ok) {
        struct archive_entry *entry = NULL;
        int status = archive_read_next_header(reader, &entry);
        if (status == kEOF) break;
        if (status < kWarn) { ok = NO; break; }

        NSString *path = PathInside(root, archive_entry_pathname(entry));
        const char *storedLink = archive_entry_hardlink(entry);
        NSString *link = storedLink ? PathInside(root, storedLink) : nil;
        if (!path || (storedLink && !link)) { ok = NO; break; }
        archive_entry_set_pathname(entry, path.fileSystemRepresentation);
        if (link) archive_entry_set_hardlink(entry, link.fileSystemRepresentation);

        if (archive_write_header(writer, entry) < kWarn) { ok = NO; break; }
        const void *block = NULL;
        size_t size = 0;
        long long offset = 0;
        while ((status = archive_read_data_block(reader, &block, &size, &offset)) != kEOF) {
            if (status < kWarn || archive_write_data_block(writer, block, size, offset) < kWarn) {
                ok = NO;
                break;
            }
        }
        if (archive_write_finish_entry(writer) < kWarn) ok = NO;
    }
    archive_read_free(reader);
    archive_write_free(writer);
    return ok;
}
#endif

/// Unpacks a .deb (libarchive reads the outer ar archive
/// and the inner data.tar.*) and collects its dylibs, frameworks and bundles.
/// Substrate filter .plist files and everything else are ignored.
- (BOOL)collectItemsFromDeb:(NSString *)debPath index:(NSUInteger)index
                       into:(NSMutableArray<PreenInjectItem *> *)items error:(NSError **)error {
    NSString *name = debPath.lastPathComponent;
    NSString *debDir = [_scratchDir stringByAppendingPathComponent:[NSString stringWithFormat:@"deb-%lu", (unsigned long)index]];
    NSString *dataDir = [debDir stringByAppendingPathComponent:@"data"];
    [_fm createDirectoryAtPath:dataDir withIntermediateDirectories:YES attributes:nil error:nil];

    NSString *dataTar = nil;
    if (UnpackArchive(debPath, debDir)) {
        for (NSString *entry in [_fm contentsOfDirectoryAtPath:debDir error:nil]) {
            if ([entry hasPrefix:@"data.tar"]) {
                dataTar = [debDir stringByAppendingPathComponent:entry];
                break;
            }
        }
    }
    if (!dataTar || !UnpackArchive(dataTar, dataDir)) {
        if (error) *error = PatchErrorFormat(NSLocalizedString(@".deb paketi açılamadı: %@", nil), name);
        return NO;
    }

    NSMutableSet<NSString *> *dylibNames = [NSMutableSet set];
    NSMutableArray<PreenInjectItem *> *found = [NSMutableArray array];
    NSURL *dataURL = [NSURL fileURLWithPath:dataDir isDirectory:YES];
    NSDirectoryEnumerator<NSURL *> *enumerator =
        [_fm enumeratorAtURL:dataURL
  includingPropertiesForKeys:@[ NSURLIsDirectoryKey, NSURLIsSymbolicLinkKey ]
                     options:0
                errorHandler:nil];
    for (NSURL *url in enumerator) {
        NSNumber *isLink = nil, *isDir = nil;
        [url getResourceValue:&isLink forKey:NSURLIsSymbolicLinkKey error:nil];
        [url getResourceValue:&isDir forKey:NSURLIsDirectoryKey error:nil];
        if (isLink.boolValue) continue; // the real file is in the package too
        NSString *ext = url.pathExtension.lowercaseString;
        PreenInjectItem *item = nil;
        if (isDir.boolValue) {
            if ([ext isEqualToString:@"framework"]) {
                item = [PreenInjectItem new];
                item.kind = PreenInjectKindFramework;
            } else if ([ext isEqualToString:@"bundle"]) {
                item = [PreenInjectItem new];
                item.kind = PreenInjectKindBundle;
            } else if ([ext isEqualToString:@"app"] || [ext isEqualToString:@"appex"]) {
                [enumerator skipDescendants];
                continue;
            }
            if (item) [enumerator skipDescendants];
        } else if ([ext isEqualToString:@"dylib"] && IsMachOFile(url.path)) {
            if (IsJailbreakLoader(url.lastPathComponent)) continue;
            if ([dylibNames containsObject:url.lastPathComponent.lowercaseString]) continue;
            [dylibNames addObject:url.lastPathComponent.lowercaseString];
            item = [PreenInjectItem new];
            item.kind = PreenInjectKindDylib;
        }
        if (!item) continue;
        item.sourcePath = url.path;
        item.packageRoot = dataDir;
        [found addObject:item];
    }
    // Hooking library packages contain the same library as a framework and as a
    // dylib; loading both would hook everything twice.
    BOOL hasSubstrate = NO;
    for (PreenInjectItem *item in found) {
        if ([LibraryKey(item) isEqualToString:@"cydiasubstrate"]) hasSubstrate = YES;
    }
    for (PreenInjectItem *item in found) {
        NSString *key = LibraryKey(item);
        if (hasSubstrate && ([key isEqualToString:@"libellekit"] || [key isEqualToString:@"libsubstrate"])) continue;
        [items addObject:item];
    }
    if (found.count == 0) {
        if (error) *error = PatchErrorFormat(NSLocalizedString(@"Bu .deb paketinde enjekte edilecek dylib, framework veya bundle yok: %@", nil), name);
        return NO;
    }
    return YES;
}

- (BOOL)relinkHookingLibraries:(NSArray<PreenInjectItem *> *)items
                     usesRpath:(BOOL *)usesRpath
                         error:(NSError **)error {
    NSMutableDictionary<NSString *, PreenInjectItem *> *providers = [NSMutableDictionary dictionary];
    for (PreenInjectItem *item in items) {
        if (item.loadPath) providers[LibraryKey(item)] = item;
    }
    if (!providers[@"cydiasubstrate"] && [self appHasSubstrate]) {
        PreenInjectItem *existing = [PreenInjectItem new];
        existing.kind = PreenInjectKindFramework;
        existing.loadPath = kSubstrateLoadPath;
        providers[@"cydiasubstrate"] = existing;
    }

    NSArray<NSString *> *binaries = [self binariesOf:items];

    NSMutableSet<NSString *> *reported = [NSMutableSet set];
    for (NSString *binary in binaries) {
        MachOEditor editor;
        MachOEditor::Error code;
        if (!editor.Load(std::string(binary.fileSystemRepresentation), code)) {
            continue; // not every Mach-O in a bundle is loadable code; zsign decides
        }
        std::vector<std::string> linked = editor.DylibPaths();
        bool dirty = false;
        for (NSArray *row in HookingLibraryTable()) {
            NSString *hookPath = row[0];
            if (std::find(linked.begin(), linked.end(), std::string(hookPath.UTF8String)) == linked.end()) continue;
            PreenInjectItem *provider = nil;
            for (NSString *key in row[1]) {
                if (providers[key]) { provider = providers[key]; break; }
            }
            if (!provider) {
                NSString *noteKey = [binary.lastPathComponent stringByAppendingString:hookPath];
                if (![reported containsObject:noteKey]) {
                    [reported addObject:noteKey];
                    [_notes addObject:[NSString stringWithFormat:
                        NSLocalizedString(@"%1$@, uygulamayla birlikte enjekte edilmeyen bir kanca kütüphanesine (%2$@) bağlı. Uygulama yalnızca bu kütüphanenin kurulu olduğu cihazlarda açılır.", nil),
                        binary.lastPathComponent, hookPath.lastPathComponent]];
                }
                continue;
            }
            if ([provider.binaryPath isEqualToString:binary]) continue;
            if ([provider.loadPath isEqualToString:hookPath]) {
                *usesRpath = YES; // already right, as long as the app has the search path
                continue;
            }
            bool changed = false;
            if (!editor.ChangeDylib(std::string(hookPath.UTF8String), std::string(provider.loadPath.UTF8String),
                                    changed, code)) {
                if (error) *error = MachOError(code, binary.lastPathComponent);
                return NO;
            }
            if (changed) {
                dirty = true;
                if ([provider.loadPath hasPrefix:@"@rpath/"]) *usesRpath = YES;
            }
        }
        if (dirty && !editor.Save(code)) {
            if (error) *error = MachOError(code, binary.lastPathComponent);
            return NO;
        }
    }
    return YES;
}

@end
