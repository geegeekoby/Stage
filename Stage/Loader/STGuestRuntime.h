#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

/// Windows Stage itself owns. The runtime never treats these as guest windows.
@interface STHostWindow : UIWindow
@end

/// One imported app that runs inside Stage's process.
@interface STGuest : NSObject
- (instancetype)initWithBundlePath:(NSString *)bundlePath dataPath:(NSString *)dataPath;
- (instancetype)init NS_UNAVAILABLE;
@property (nonatomic, readonly) NSString *bundlePath;
@property (nonatomic, readonly) NSString *dataPath;
@property (nonatomic, readonly) NSBundle *bundle;
@property (nonatomic, readonly) NSString *bundleIdentifier;
@property (nonatomic, readonly) NSUserDefaults *defaults;
@property (nonatomic, readonly) BOOL launched;
@property (nonatomic, nullable) id appDelegate;
@property (nonatomic, readonly, nullable) id sceneDelegate;
@property (nonatomic, readonly) NSArray<UIWindow *> *windows;
@end

/// Starts a guest built on SwiftUI's App lifecycle. appMetadata and appWitnessTable are the
/// guest's @main App type and its App conformance, captured when its main() called App.main().
/// Returns the guest's windows, or nil after appending a reason to failure.
typedef NSArray<UIWindow *> * _Nullable (^STSwiftUIAppStarter)(STGuest *guest, const void *appMetadata, const void *appWitnessTable, UIWindowScene *scene, NSMutableString *failure);

@interface STGuestRuntime : NSObject
/// Set by the Swift side (SwiftUIGuestHost) at startup.
@property (nonatomic, copy, nullable) STSwiftUIAppStarter swiftUIAppStarter;
@property (class, nonatomic, readonly) STGuestRuntime *shared;
@property (nonatomic, copy, nullable) void (^logHandler)(NSString *line);
/// Called (on the main queue) when a running guest shows a new window later on.
@property (nonatomic, copy, nullable) void (^windowAdopted)(STGuest *guest, UIWindow *window);
- (void)installWithHostScene:(UIWindowScene *)scene options:(nullable UISceneConnectionOptions *)options NS_SWIFT_NAME(install(hostScene:options:));
- (nullable NSArray<UIWindow *> *)launchGuest:(STGuest *)guest error:(NSError **)error NS_SWIFT_NAME(launch(_:));
- (void)forwardLifecycle:(NSString *)event NS_SWIFT_NAME(forwardLifecycle(_:));
@end

NS_ASSUME_NONNULL_END
