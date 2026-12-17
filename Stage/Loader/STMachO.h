#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

@interface STMachOInfo : NSObject
@property (nonatomic) BOOL encrypted;
@property (nonatomic) BOOL alreadyPatched;
@property (nonatomic) BOOL importsUIApplicationMain;
/// The executable calls SwiftUI's App.main() (an @main SwiftUI App struct).
@property (nonatomic) BOOL importsSwiftUIAppMain;
@end

/// Reads and rewrites a guest app's main executable so it can be loaded
/// into Stage's own process as a library.
@interface STMachO : NSObject
+ (nullable STMachOInfo *)inspectExecutableAtPath:(NSString *)path error:(NSError **)error NS_SWIFT_NAME(inspect(path:));
+ (BOOL)patchExecutableAtPath:(NSString *)path error:(NSError **)error NS_SWIFT_NAME(patch(path:));
@end

NS_ASSUME_NONNULL_END
