#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// Last-gasp crash logging: if Stage dies from a signal, one line naming the
/// step it was on is written straight to the log file (async-signal-safe).
@interface STCrashGuard : NSObject
+ (void)installWithLogPath:(NSString *)path;
+ (void)setStep:(NSString *)step;
/// Gives the calling thread its own signal stack, so a stack overflow can still be logged.
+ (void)enableAltStackOnCurrentThread;
@end

NS_ASSUME_NONNULL_END
