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
@property (nonatomic, readonly, nullable) id appDelegate;
@property (nonatomic, readonly, nullable) id sceneDelegate;
@property (nonatomic, readonly) NSArray<UIWindow *> *windows;
@end

@interface STGuestRuntime : NSObject
@property (class, nonatomic, readonly) STGuestRuntime *shared;
@property (nonatomic, copy, nullable) void (^logHandler)(NSString *line);
/// Called (on the main queue) when a running guest shows a new window later on.
@property (nonatomic, copy, nullable) void (^windowAdopted)(STGuest *guest, UIWindow *window);
- (void)installWithHostScene:(UIWindowScene *)scene options:(nullable UISceneConnectionOptions *)options NS_SWIFT_NAME(install(hostScene:options:));
- (nullable NSArray<UIWindow *> *)launchGuest:(STGuest *)guest error:(NSError **)error NS_SWIFT_NAME(launch(_:));
- (void)forwardLifecycle:(NSString *)event NS_SWIFT_NAME(forwardLifecycle(_:));
@end

NS_ASSUME_NONNULL_END
