#import "STCodeSign.h"
#import <Security/Security.h>
#import <CommonCrypto/CommonDigest.h>
#import <mach-o/loader.h>
#import <mach-o/fat.h>
#import <libkern/OSByteOrder.h>
#include <sys/mman.h>
#include <sys/stat.h>
#include <fcntl.h>
#include <unistd.h>
#include <string.h>

#define ST_CSMAGIC_EMBEDDED_SIGNATURE 0xfade0cc0
#define ST_CSSLOT_CODEDIRECTORY 0
#define ST_CSSLOT_SIGNATURESLOT 0x10000

// The iOS SDK's Security framework does not ship CMSDecoder.h. The calls below
// are the same ones that header declares.
typedef struct CMSDecoder *CMSDecoderRef;
extern OSStatus CMSDecoderCreate(CMSDecoderRef *cmsDecoderOut);
extern OSStatus CMSDecoderUpdateMessage(CMSDecoderRef cmsDecoder, const void *msgBytes, size_t msgBytesLen);
extern OSStatus CMSDecoderFinalizeMessage(CMSDecoderRef cmsDecoder);
extern OSStatus CMSDecoderCopyAllCerts(CMSDecoderRef cmsDecoder, CFArrayRef *certsOut);

typedef struct { uint32_t magic, length, count; } STSuperBlob;
typedef struct { uint32_t type, offset; } STBlobIndex;

static NSString *STHex(const uint8_t *bytes, size_t length) {
    NSMutableString *out = [NSMutableString string];
    for (size_t i = 0; i < length; i++) [out appendFormat:@"%02X", bytes[i]];
    return out;
}

/// Offset and size of the arm64 slice in a thin or fat file.
static BOOL STFindArm64Slice(const uint8_t *bytes, size_t length, size_t *sliceOffset, size_t *sliceSize) {
    if (length < sizeof(struct mach_header_64)) return NO;
    uint32_t magic = *(const uint32_t *)bytes;
    if (magic == MH_MAGIC_64) {
        *sliceOffset = 0;
        *sliceSize = length;
        return YES;
    }
    if (magic == FAT_CIGAM || magic == FAT_CIGAM_64) {
        BOOL is64 = magic == FAT_CIGAM_64;
        uint32_t count = OSSwapBigToHostInt32(((const struct fat_header *)bytes)->nfat_arch);
        size_t entrySize = is64 ? sizeof(struct fat_arch_64) : sizeof(struct fat_arch);
        for (uint32_t i = 0; i < count; i++) {
            size_t entryOffset = sizeof(struct fat_header) + i * entrySize;
            if (entryOffset + entrySize > length) break;
            cpu_type_t cpu;
            uint64_t offset, size;
            if (is64) {
                const struct fat_arch_64 *arch = (const struct fat_arch_64 *)(bytes + entryOffset);
                cpu = (cpu_type_t)OSSwapBigToHostInt32((uint32_t)arch->cputype);
                offset = OSSwapBigToHostInt64(arch->offset);
                size = OSSwapBigToHostInt64(arch->size);
            } else {
                const struct fat_arch *arch = (const struct fat_arch *)(bytes + entryOffset);
                cpu = (cpu_type_t)OSSwapBigToHostInt32((uint32_t)arch->cputype);
                offset = OSSwapBigToHostInt32(arch->offset);
                size = OSSwapBigToHostInt32(arch->size);
            }
            if (cpu == CPU_TYPE_ARM64 && offset + size <= length) {
                *sliceOffset = (size_t)offset;
                *sliceSize = (size_t)size;
                return YES;
            }
        }
    }
    return NO;
}

static const uint8_t *STFindSignature(const uint8_t *slice, size_t size, uint32_t *dataOffset, uint32_t *dataSize, const struct linkedit_data_command **commandOut) {
    const struct mach_header_64 *header = (const struct mach_header_64 *)slice;
    const uint8_t *cursor = slice + sizeof(struct mach_header_64);
    const uint8_t *end = cursor + header->sizeofcmds;
    if (end > slice + size) return NULL;
    for (uint32_t i = 0; i < header->ncmds; i++) {
        if (cursor + sizeof(struct load_command) > end) return NULL;
        const struct load_command *command = (const struct load_command *)cursor;
        if (command->cmdsize < sizeof(struct load_command) || cursor + command->cmdsize > end) return NULL;
        if (command->cmd == LC_CODE_SIGNATURE && command->cmdsize >= sizeof(struct linkedit_data_command)) {
            const struct linkedit_data_command *signature = (const struct linkedit_data_command *)cursor;
            if ((size_t)signature->dataoff + signature->datasize > size) return NULL;
            *dataOffset = signature->dataoff;
            *dataSize = signature->datasize;
            if (commandOut) *commandOut = signature;
            return slice + signature->dataoff;
        }
        cursor += command->cmdsize;
    }
    return NULL;
}

static const uint8_t *STBlobOfType(const uint8_t *superblob, size_t available, uint32_t type, uint32_t *length) {
    if (available < sizeof(STSuperBlob)) return NULL;
    const STSuperBlob *super = (const STSuperBlob *)superblob;
    if (OSSwapBigToHostInt32(super->magic) != ST_CSMAGIC_EMBEDDED_SIGNATURE) return NULL;
    uint32_t count = OSSwapBigToHostInt32(super->count);
    if (sizeof(STSuperBlob) + (size_t)count * sizeof(STBlobIndex) > available) return NULL;
    const STBlobIndex *index = (const STBlobIndex *)(superblob + sizeof(STSuperBlob));
    for (uint32_t i = 0; i < count; i++) {
        if (OSSwapBigToHostInt32(index[i].type) != type) continue;
        uint32_t offset = OSSwapBigToHostInt32(index[i].offset);
        if ((size_t)offset + 8 > available) return NULL;
        uint32_t blobLength = OSSwapBigToHostInt32(*(const uint32_t *)(superblob + offset + 4));
        if ((size_t)offset + blobLength > available) return NULL;
        *length = blobLength;
        return superblob + offset;
    }
    return NULL;
}

static NSArray *STCertificatesInCMS(NSData *cms) {
    CMSDecoderRef decoder = NULL;
    if (CMSDecoderCreate(&decoder) != errSecSuccess) return @[];
    NSArray *certificates = @[];
    if (CMSDecoderUpdateMessage(decoder, cms.bytes, cms.length) == errSecSuccess && CMSDecoderFinalizeMessage(decoder) == errSecSuccess) {
        CFArrayRef certs = NULL;
        if (CMSDecoderCopyAllCerts(decoder, &certs) == errSecSuccess && certs) {
            certificates = CFBridgingRelease(certs);
        }
    }
    CFRelease(decoder);
    return certificates;
}

static NSDictionary *STDescribeCertificate(SecCertificateRef certificate) {
    NSData *data = CFBridgingRelease(SecCertificateCopyData(certificate));
    uint8_t digest[CC_SHA1_DIGEST_LENGTH];
    CC_SHA1(data.bytes, (CC_LONG)data.length, digest);
    NSString *name = CFBridgingRelease(SecCertificateCopySubjectSummary(certificate)) ?: @"";
    return @{ @"sha1": STHex(digest, sizeof(digest)), @"name": name };
}

@implementation STCodeSign

+ (NSDictionary<NSString *, id> *)inspectBinaryAtPath:(NSString *)path {
    NSData *data = [NSData dataWithContentsOfFile:path options:NSDataReadingMappedIfSafe error:NULL];
    if (!data) return nil;
    const uint8_t *bytes = data.bytes;
    size_t sliceOffset = 0, sliceSize = 0;
    if (!STFindArm64Slice(bytes, data.length, &sliceOffset, &sliceSize)) return nil;
    const uint8_t *slice = bytes + sliceOffset;
    const struct mach_header_64 *header = (const struct mach_header_64 *)slice;
    NSMutableDictionary *info = [NSMutableDictionary dictionary];
    info[@"filetype"] = @(header->filetype);
    info[@"flags"] = [NSString stringWithFormat:@"0x%x", header->flags];
    info[@"pie"] = @((header->flags & MH_PIE) != 0);
    info[@"sliceEnd"] = @(sliceSize);
    info[@"cms"] = @NO;
    uint32_t dataOffset = 0, dataSize = 0;
    const uint8_t *signature = STFindSignature(slice, sliceSize, &dataOffset, &dataSize, NULL);
    if (!signature) return info;
    info[@"signatureOffset"] = @(dataOffset);
    info[@"signatureSize"] = @(dataSize);
    info[@"signatureEnd"] = @(dataOffset + dataSize);

    uint32_t length = 0;
    const uint8_t *directory = STBlobOfType(signature, dataSize, ST_CSSLOT_CODEDIRECTORY, &length);
    if (directory && length >= 44) {
        uint32_t version = OSSwapBigToHostInt32(*(const uint32_t *)(directory + 8));
        uint32_t identifierOffset = OSSwapBigToHostInt32(*(const uint32_t *)(directory + 20));
        if (identifierOffset < length) info[@"identifier"] = [NSString stringWithUTF8String:(const char *)directory + identifierOffset] ?: @"";
        if (version >= 0x20200 && length >= 48) {
            uint32_t teamOffset = OSSwapBigToHostInt32(*(const uint32_t *)(directory + 48));
            if (teamOffset && teamOffset < length) info[@"teamID"] = [NSString stringWithUTF8String:(const char *)directory + teamOffset] ?: @"";
        }
    }
    const uint8_t *cms = STBlobOfType(signature, dataSize, ST_CSSLOT_SIGNATURESLOT, &length);
    if (cms && length > 8) {
        info[@"cms"] = @YES;
        NSArray *certificates = STCertificatesInCMS([NSData dataWithBytes:cms + 8 length:length - 8]);
        // The leaf is the certificate that isn't the issuer of another one in the set.
        SecCertificateRef leaf = certificates.count ? (__bridge SecCertificateRef)certificates[0] : NULL;
        for (id candidate in certificates) {
            SecCertificateRef cert = (__bridge SecCertificateRef)candidate;
            NSData *subject = CFBridgingRelease(SecCertificateCopyNormalizedSubjectSequence(cert));
            BOOL issuerOfOther = NO;
            for (id other in certificates) {
                if (other == candidate) continue;
                NSData *issuer = CFBridgingRelease(SecCertificateCopyNormalizedIssuerSequence((__bridge SecCertificateRef)other));
                if ([issuer isEqualToData:subject]) { issuerOfOther = YES; break; }
            }
            if (!issuerOfOther) { leaf = cert; break; }
        }
        if (leaf) {
            NSDictionary *described = STDescribeCertificate(leaf);
            info[@"leafSHA1"] = described[@"sha1"];
            info[@"leafName"] = described[@"name"];
        }
        info[@"cmsCertificates"] = @(certificates.count);
    }
    return info;
}

+ (NSDictionary<NSString *, id> *)inspectP12AtPath:(NSString *)path password:(NSString *)password {
    NSData *data = [NSData dataWithContentsOfFile:path];
    if (!data) return nil;
    CFArrayRef items = NULL;
    NSDictionary *options = @{ (__bridge id)kSecImportExportPassphrase: password ?: @"" };
    if (SecPKCS12Import((__bridge CFDataRef)data, (__bridge CFDictionaryRef)options, &items) != errSecSuccess || !items) return nil;
    NSArray *list = CFBridgingRelease(items);
    for (NSDictionary *item in list) {
        SecIdentityRef identity = (__bridge SecIdentityRef)item[(__bridge id)kSecImportItemIdentity];
        if (!identity) continue;
        SecCertificateRef certificate = NULL;
        if (SecIdentityCopyCertificate(identity, &certificate) == errSecSuccess && certificate) {
            NSDictionary *described = STDescribeCertificate(certificate);
            CFRelease(certificate);
            return described;
        }
    }
    return nil;
}

static NSArray<NSString *> *STRepair(NSString *path, BOOL pie, BOOL signatureEnd) {
    NSMutableArray<NSString *> *changes = [NSMutableArray array];
    int fd = open(path.fileSystemRepresentation, O_RDWR);
    if (fd < 0) return changes;
    struct stat st;
    if (fstat(fd, &st) != 0 || st.st_size <= 0) { close(fd); return changes; }
    size_t length = (size_t)st.st_size;
    uint8_t *map = mmap(NULL, length, PROT_READ | PROT_WRITE, MAP_SHARED, fd, 0);
    if (map == MAP_FAILED) { close(fd); return changes; }
    size_t sliceOffset = 0, sliceSize = 0;
    if (STFindArm64Slice(map, length, &sliceOffset, &sliceSize)) {
        uint8_t *slice = map + sliceOffset;
        struct mach_header_64 *header = (struct mach_header_64 *)slice;
        if (pie && header->filetype == MH_DYLIB && (header->flags & MH_PIE)) {
            header->flags &= ~MH_PIE;
            [changes addObject:@"cleared MH_PIE"];
        }
        if (signatureEnd) {
            uint32_t dataOffset = 0, dataSize = 0;
            const struct linkedit_data_command *found = NULL;
            STFindSignature(slice, sliceSize, &dataOffset, &dataSize, &found);
            {
                if (found && (size_t)dataOffset + dataSize + 7 < sliceSize) {
                    ((struct linkedit_data_command *)found)->datasize = (uint32_t)(sliceSize - dataOffset);
                    [changes addObject:@"extended LC_CODE_SIGNATURE to the end of the file"];
                }
            }
        }
        msync(map, length, MS_SYNC);
    }
    munmap(map, length);
    close(fd);
    return changes;
}

+ (NSArray<NSString *> *)repairBinaryAtPath:(NSString *)path {
    return STRepair(path, YES, YES);
}

+ (NSArray<NSString *> *)clearPIEInBundleAtPath:(NSString *)bundlePath {
    NSMutableArray<NSString *> *changed = [NSMutableArray array];
    NSDirectoryEnumerator *walker = [NSFileManager.defaultManager enumeratorAtPath:bundlePath];
    for (NSString *relative in walker) {
        NSString *full = [bundlePath stringByAppendingPathComponent:relative];
        BOOL isDirectory = NO;
        if (![NSFileManager.defaultManager fileExistsAtPath:full isDirectory:&isDirectory] || isDirectory) continue;
        NSString *parent = relative.stringByDeletingLastPathComponent.lastPathComponent;
        NSString *leaf = relative.lastPathComponent;
        BOOL candidate = [leaf hasSuffix:@".dylib"] || ([parent hasSuffix:@".framework"] && [leaf isEqualToString:parent.stringByDeletingPathExtension]) || ![relative containsString:@"/"];
        if (!candidate) continue;
        NSArray *changes = STRepair(full, YES, NO);
        if (changes.count) [changed addObject:relative];
    }
    return changed;
}

@end
