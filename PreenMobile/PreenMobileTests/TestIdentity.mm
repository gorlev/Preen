// SPDX-License-Identifier: GPL-3.0-or-later
#import "TestIdentity.h"

#include <openssl/cms.h>
#include <openssl/evp.h>
#include <openssl/pkcs12.h>
#include <openssl/rsa.h>
#include <openssl/x509v3.h>

static X509 *MakeCertificate(NSString *name, long serial, NSDate *expiresAt, EVP_PKEY *key, X509 *issuer, EVP_PKEY *issuerKey) {
    X509 *certificate = X509_new();
    X509_set_version(certificate, 2);
    ASN1_INTEGER_set(X509_get_serialNumber(certificate), serial);
    ASN1_TIME_set(X509_getm_notBefore(certificate), 0);
    ASN1_TIME_set(X509_getm_notAfter(certificate), (time_t)expiresAt.timeIntervalSince1970);
    X509_NAME *subject = X509_get_subject_name(certificate);
    X509_NAME_add_entry_by_txt(subject, "CN", MBSTRING_UTF8, (const unsigned char *)name.UTF8String, -1, -1, 0);
    X509_set_issuer_name(certificate, issuer ? X509_get_subject_name(issuer) : subject);
    X509_set_pubkey(certificate, key);
    int uses[] = {NID_basic_constraints, NID_key_usage, NID_ext_key_usage};
    const char *values[] = {issuer ? "critical,CA:FALSE" : "critical,CA:TRUE",
                            issuer ? "critical,digitalSignature" : "critical,keyCertSign", "critical,codeSigning"};
    for (int i = 0; i < (issuer ? 3 : 2); i++) {
        X509_EXTENSION *use = X509V3_EXT_conf_nid(nullptr, nullptr, uses[i], values[i]);
        X509_add_ext(certificate, use, -1);
        X509_EXTENSION_free(use);
    }
    X509_sign(certificate, issuerKey, EVP_sha256());
    return certificate;
}

static NSData *TakeData(BIO *output) {
    char *bytes = nullptr;
    long length = BIO_get_mem_data(output, &bytes);
    NSData *data = [NSData dataWithBytes:bytes length:(NSUInteger)length];
    BIO_free(output);
    return data;
}

@implementation TestIdentity {
    EVP_PKEY *_key, *_issuerKey;
    X509 *_leaf, *_issuer;
}

- (instancetype)initWithName:(NSString *)name serial:(long)serial expiresAt:(NSDate *)expiresAt {
    if ((self = [super init])) {
        _key = EVP_RSA_gen(2048);
        _issuerKey = EVP_RSA_gen(2048);
        _issuer = MakeCertificate(@"Test CA", 1, expiresAt, _issuerKey, nullptr, _issuerKey);
        _leaf = MakeCertificate(name, serial, expiresAt, _key, _issuer, _issuerKey);
    }
    return self;
}

- (void)dealloc {
    X509_free(_leaf);
    X509_free(_issuer);
    EVP_PKEY_free(_key);
    EVP_PKEY_free(_issuerKey);
}

- (NSData *)certificate {
    BIO *output = BIO_new(BIO_s_mem());
    i2d_X509_bio(output, _leaf);
    return TakeData(output);
}

- (NSData *)p12WithPassword:(NSString *)password hasKey:(BOOL)hasKey {
    STACK_OF(X509) *chain = sk_X509_new_null();
    sk_X509_push(chain, _issuer);
    PKCS12 *store = PKCS12_create(password.UTF8String, "test", hasKey ? _key : nullptr, _leaf, chain, 0, 0, 0, 0, 0);
    sk_X509_free(chain);
    BIO *output = BIO_new(BIO_s_mem());
    i2d_PKCS12_bio(output, store);
    PKCS12_free(store);
    return TakeData(output);
}

- (NSData *)signedMessage:(NSData *)content {
    BIO *input = BIO_new_mem_buf(content.bytes, (int)content.length);
    CMS_ContentInfo *message = CMS_sign(_leaf, _key, nullptr, input, CMS_BINARY | CMS_NOSMIMECAP);
    BIO_free(input);
    BIO *output = BIO_new(BIO_s_mem());
    i2d_CMS_bio(output, message);
    CMS_ContentInfo_free(message);
    return TakeData(output);
}

@end
