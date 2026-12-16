#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// Reads code signatures and certificates so Stage can check, before loading a
/// guest, that the guest is signed the way iOS needs it to be, and say why not.
@interface STCodeSign : NSObject

/// Summary of a Mach-O's header and signature:
/// filetype, flags, pie, signatureOffset, signatureSize, signatureEnd, sliceEnd,
/// cms (whether a CMS signature blob is present), leafSHA1, leafName, teamID, identifier.
+ (nullable NSDictionary<NSString *, id> *)inspectBinaryAtPath:(NSString *)path;

/// SHA-1 and name of the leaf certificate inside a .p12 (needs its password).
+ (nullable NSDictionary<NSString *, id> *)inspectP12AtPath:(NSString *)path password:(NSString *)password;

/// Repairs what Stage can repair without the signing key:
///  - a dylib made from an executable that still has MH_PIE set (cleared, as dylibs need)
///  - an LC_CODE_SIGNATURE that doesn't reach the end of its slice (datasize extended)
/// Neither changes signed bytes. Returns what it changed (empty if nothing).
+ (NSArray<NSString *> *)repairBinaryAtPath:(NSString *)path;

/// Clears MH_PIE on every dylib converted from an executable inside an app bundle
/// (main executable, frameworks, dylibs). Returns the paths it changed.
+ (NSArray<NSString *> *)clearPIEInBundleAtPath:(NSString *)bundlePath
    NS_SWIFT_NAME(clearPIE(inBundleAtPath:));

@end

NS_ASSUME_NONNULL_END
