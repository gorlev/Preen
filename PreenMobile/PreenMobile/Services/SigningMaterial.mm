// SPDX-License-Identifier: GPL-3.0-or-later
#import "SigningMaterial.h"

#include <memory>
#include <string>
#include <time.h>

#include <openssl/bn.h>
#include <openssl/err.h>
#include <openssl/pkcs12.h>
#include <openssl/provider.h>
#include <openssl/x509.h>

#include "common/common.h"
#include "openssl.h"

NSErrorDomain const SigningMaterialErrorDomain = @"SigningMaterial";

namespace {
template <typename T, void (*Free)(T *)>
struct Deleter {
    void operator()(T *value) const { Free(value); }
};
using Store = std::unique_ptr<PKCS12, Deleter<PKCS12, PKCS12_free>>;
using Certificate = std::unique_ptr<X509, Deleter<X509, X509_free>>;
using Key = std::unique_ptr<EVP_PKEY, Deleter<EVP_PKEY, EVP_PKEY_free>>;

NSString *commonName(X509 *certificate) {
    X509_NAME *subject = X509_get_subject_name(certificate);
    int index = X509_NAME_get_index_by_NID(subject, NID_commonName, -1);
    if (index < 0) return @"";
    unsigned char *text = nullptr;
    int length = ASN1_STRING_to_UTF8(&text, X509_NAME_ENTRY_get_data(X509_NAME_get_entry(subject, index)));
    if (length < 0) return @"";
    NSString *name = [[NSString alloc] initWithBytes:text length:(NSUInteger)length encoding:NSUTF8StringEncoding];
    OPENSSL_free(text);
    return name ?: @"";
}

NSString *serial(X509 *certificate) {
    BIGNUM *number = ASN1_INTEGER_to_BN(X509_get0_serialNumber(certificate), nullptr);
    char *digits = number ? BN_bn2hex(number) : nullptr;
    NSString *text = digits ? @(digits) : @"";
    OPENSSL_free(digits);
    BN_free(number);
    NSUInteger start = 0;
    while (start < text.length && [text characterAtIndex:start] == '0') start++;
    return [text substringFromIndex:start];
}

NSData *encoded(X509 *certificate) {
    unsigned char *bytes = nullptr;
    int length = i2d_X509(certificate, &bytes);
    NSData *data = length > 0 ? [NSData dataWithBytes:bytes length:(NSUInteger)length] : nil;
    OPENSSL_free(bytes);
    return data;
}
} // namespace

@interface SigningIdentity ()
@property (nonatomic, copy, readwrite) NSString *commonName;
@property (nonatomic, copy, readwrite) NSString *serial;
@property (nonatomic, copy, readwrite) NSDate *expiresAt;
@property (nonatomic, copy, readwrite) NSData *certificate;
@end

@implementation SigningIdentity
@end

@implementation SigningMaterial

+ (SigningIdentity *)readIdentity:(NSData *)data password:(NSString *)password error:(NSError **)error {
    auto fail = [&](SigningMaterialError code) -> SigningIdentity * {
        ERR_clear_error();
        if (error) *error = [NSError errorWithDomain:SigningMaterialErrorDomain code:code userInfo:nil];
        return nil;
    };
    // Older .p12 files use ciphers from the legacy provider.
    OSSL_PROVIDER_load(nullptr, "default");
    OSSL_PROVIDER_load(nullptr, "legacy");

    const unsigned char *bytes = static_cast<const unsigned char *>(data.bytes);
    Store store(d2i_PKCS12(nullptr, &bytes, static_cast<long>(data.length)));
    if (!store) return fail(SigningMaterialErrorUnreadable);

    EVP_PKEY *foundKey = nullptr;
    X509 *foundCertificate = nullptr;
    STACK_OF(X509) *others = nullptr;
    int isParsed = PKCS12_parse(store.get(), password.UTF8String, &foundKey, &foundCertificate, &others);
    Key key(foundKey);
    Certificate certificate(foundCertificate);
    sk_X509_pop_free(others, X509_free);
    if (!isParsed) return fail(SigningMaterialErrorWrongPassword);
    if (!key || !certificate) return fail(SigningMaterialErrorNoPrivateKey);

    struct tm end = {};
    NSData *der = encoded(certificate.get());
    if (!der || !ASN1_TIME_to_tm(X509_get0_notAfter(certificate.get()), &end)) return fail(SigningMaterialErrorUnreadable);
    SigningIdentity *identity = [SigningIdentity new];
    identity.commonName = commonName(certificate.get());
    identity.serial = serial(certificate.get());
    identity.expiresAt = [NSDate dateWithTimeIntervalSince1970:timegm(&end)];
    identity.certificate = der;
    return identity;
}

+ (NSData *)profileContentOf:(NSData *)profile {
    std::string content;
    std::string input(static_cast<const char *>(profile.bytes), profile.length);
    bool isRead = !input.empty() && ZSignAsset::GetCMSContent(input, content) && !content.empty();
    ERR_clear_error();
    return isRead ? [NSData dataWithBytes:content.data() length:content.size()] : nil;
}

@end
