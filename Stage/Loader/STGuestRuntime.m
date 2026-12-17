#import "STGuestRuntime.h"
#import "fishhook.h"
#import <objc/runtime.h>
#import <objc/message.h>
#import <dlfcn.h>
#import <setjmp.h>
#import <signal.h>
#import <stdlib.h>
#import <limits.h>
#import <mach-o/dyld.h>
#import <mach-o/loader.h>

// How a guest runs in-process (Stage's own implementation):
//  1. The guest's executable was patched into a dylib and re-signed with the
//     same certificate as Stage (see STMachO and GuestLibrary.prepare).
//  2. dlopen maps it. Before that the guest is registered, so every hook below
//     can tell guest code from Stage code by the caller's image path.
//  3. NSHomeDirectory & co. and UIApplicationMain are rebound in the guest's
//     own images with fishhook (BSD). Its main() runs until it calls
//     UIApplicationMain, which captures the delegate class and jumps back.
//  4. Stage creates the delegate and connects its scene delegate to Stage's
//     scene. The windows it makes become the stage's content.

@implementation STHostWindow
@end

@interface STGuest () {
@public
    char *_prefixReal;
    size_t _prefixRealLength;
    char *_prefixShort;
    size_t _prefixShortLength;
}
@property (nonatomic, readwrite) BOOL launched;
@property (nonatomic, readwrite, nullable) id sceneDelegate;
@property (nonatomic, strong) NSMutableArray<UIWindow *> *mutableWindows;
- (BOOL)ownsPath:(const char *)path;
- (void)addWindow:(UIWindow *)window;
@end

static NSArray<STGuest *> *gGuests;
static STGuest *gLaunching;
static char gHostExecutable[PATH_MAX];
static __weak UIWindowScene *gHostScene;
static UISceneConnectionOptions *gHostOptions;

static NSError *STError(NSString *message) {
    return [NSError errorWithDomain:@"Stage.Runtime" code:1 userInfo:@{NSLocalizedDescriptionKey: message}];
}

static void STLog(NSString *format, ...) NS_FORMAT_FUNCTION(1, 2);
static void STLog(NSString *format, ...) {
    va_list args;
    va_start(args, format);
    NSString *line = [[NSString alloc] initWithFormat:format arguments:args];
    va_end(args);
    void (^handler)(NSString *) = STGuestRuntime.shared.logHandler;
    if (handler) handler(line);
}

static const char *STShortPath(const char *path) {
    return strncmp(path, "/private/", 9) == 0 ? path + 8 : path;
}

static BOOL STIsHostImage(const char *path) {
    return gHostExecutable[0] && strcmp(STShortPath(path), STShortPath(gHostExecutable)) == 0;
}

static STGuest *STGuestForAddress(const void *address) {
    NSArray<STGuest *> *guests = gGuests;
    if (guests.count == 0 || !address) return nil;
    Dl_info info;
    if (!dladdr(address, &info) || !info.dli_fname) return nil;
    for (STGuest *guest in guests) {
        if ([guest ownsPath:info.dli_fname]) return guest;
    }
    return nil;
}

// Guest code calling directly resolves to that guest. While a guest is
// starting up, calls from system frameworks also resolve to it (but never
// calls from Stage's own executable).
static STGuest *STResolveGuest(const void *returnAddress) {
    STGuest *guest = STGuestForAddress(returnAddress);
    if (guest) return guest;
    STGuest *launching = gLaunching;
    if (!launching) return nil;
    Dl_info info;
    if (dladdr(returnAddress, &info) && info.dli_fname && STIsHostImage(info.dli_fname)) return nil;
    return launching;
}

static IMP STHook(Class cls, SEL selector, IMP replacement) {
    Method method = class_getInstanceMethod(cls, selector);
    if (!method) return NULL;
    IMP original = method_getImplementation(method);
    if (!class_addMethod(cls, selector, replacement, method_getTypeEncoding(method))) {
        original = method_setImplementation(method, replacement);
    }
    return original;
}

static NSString *STGuestDirectory(STGuest *guest, NSSearchPathDirectory directory) {
    NSString *sub = nil;
    switch (directory) {
        case NSDocumentDirectory: sub = @"Documents"; break;
        case NSLibraryDirectory: sub = @"Library"; break;
        case NSCachesDirectory: sub = @"Library/Caches"; break;
        case NSApplicationSupportDirectory: sub = @"Library/Application Support"; break;
        default: return nil;
    }
    NSString *path = [guest.dataPath stringByAppendingPathComponent:sub];
    [[NSFileManager defaultManager] createDirectoryAtPath:path withIntermediateDirectories:YES attributes:nil error:NULL];
    return path;
}

#pragma mark - Objective-C hooks

static IMP oMainBundle, oStandardDefaults, oAppDelegate, oSceneDelegate;
static IMP oDeferEdges;

static UIRectEdge st_deferEdges(id self, SEL _cmd) {
    UIRectEdge edges = oDeferEdges ? ((UIRectEdge (*)(id, SEL))oDeferEdges)(self, _cmd) : UIRectEdgeNone;
    return edges | UIRectEdgeBottom;
}
static IMP oURLsForDirectory, oURLForDirectory, oGroupContainer, oMakeKeyAndVisible, oSetHidden;

static id st_mainBundle(id self, SEL _cmd) {
    STGuest *guest = STResolveGuest(__builtin_return_address(0));
    if (guest) return guest.bundle;
    return ((id (*)(id, SEL))oMainBundle)(self, _cmd);
}

static id st_standardDefaults(id self, SEL _cmd) {
    STGuest *guest = STResolveGuest(__builtin_return_address(0));
    if (guest) return guest.defaults;
    return ((id (*)(id, SEL))oStandardDefaults)(self, _cmd);
}

static id st_appDelegate(id self, SEL _cmd) {
    STGuest *guest = STGuestForAddress(__builtin_return_address(0));
    if (guest && guest.appDelegate) return guest.appDelegate;
    return ((id (*)(id, SEL))oAppDelegate)(self, _cmd);
}

static id st_sceneDelegate(id self, SEL _cmd) {
    STGuest *guest = STGuestForAddress(__builtin_return_address(0));
    if (guest && guest.sceneDelegate) return guest.sceneDelegate;
    return ((id (*)(id, SEL))oSceneDelegate)(self, _cmd);
}

static id st_URLsForDirectory(id self, SEL _cmd, NSSearchPathDirectory directory, NSSearchPathDomainMask domains) {
    STGuest *guest = STResolveGuest(__builtin_return_address(0));
    if (guest && (domains & NSUserDomainMask)) {
        NSString *path = STGuestDirectory(guest, directory);
        if (path) return @[[NSURL fileURLWithPath:path isDirectory:YES]];
    }
    return ((id (*)(id, SEL, NSSearchPathDirectory, NSSearchPathDomainMask))oURLsForDirectory)(self, _cmd, directory, domains);
}

static id st_URLForDirectory(id self, SEL _cmd, NSSearchPathDirectory directory, NSSearchPathDomainMask domain, NSURL *appropriate, BOOL create, NSError **error) {
    STGuest *guest = STResolveGuest(__builtin_return_address(0));
    if (guest && domain == NSUserDomainMask && directory != NSItemReplacementDirectory) {
        NSString *path = STGuestDirectory(guest, directory);
        if (path) return [NSURL fileURLWithPath:path isDirectory:YES];
    }
    return ((id (*)(id, SEL, NSSearchPathDirectory, NSSearchPathDomainMask, NSURL *, BOOL, NSError **))oURLForDirectory)(self, _cmd, directory, domain, appropriate, create, error);
}

static id st_groupContainer(id self, SEL _cmd, NSString *identifier) {
    STGuest *guest = STResolveGuest(__builtin_return_address(0));
    if (guest && identifier.length) {
        NSString *path = [[guest.dataPath stringByAppendingPathComponent:@"AppGroups"] stringByAppendingPathComponent:identifier];
        [[NSFileManager defaultManager] createDirectoryAtPath:path withIntermediateDirectories:YES attributes:nil error:NULL];
        return [NSURL fileURLWithPath:path isDirectory:YES];
    }
    return ((id (*)(id, SEL, NSString *))oGroupContainer)(self, _cmd, identifier);
}

static BOOL STIsSystemWindow(UIWindow *window) {
    static Class textEffects;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ textEffects = NSClassFromString(@"UITextEffectsWindow"); });
    if ([window isKindOfClass:[STHostWindow class]]) return YES;
    if (textEffects && [window isKindOfClass:textEffects]) return YES;
    NSString *name = NSStringFromClass([window class]);
    return [name hasPrefix:@"_UI"] || [name containsString:@"Keyboard"];
}

static void STAdoptWindow(UIWindow *window, const void *returnAddress) {
    STGuest *guest = STResolveGuest(returnAddress);
    if (!guest || STIsSystemWindow(window)) return;
    UIWindowScene *scene = gHostScene;
    if (!window.windowScene && scene) window.windowScene = scene;
    BOOL isNew = ![guest.mutableWindows containsObject:window];
    [guest addWindow:window];
    if (isNew && guest.launched) {
        void (^adopted)(STGuest *, UIWindow *) = STGuestRuntime.shared.windowAdopted;
        if (adopted) dispatch_async(dispatch_get_main_queue(), ^{ adopted(guest, window); });
    }
}

static void st_makeKeyAndVisible(UIWindow *self, SEL _cmd) {
    STAdoptWindow(self, __builtin_return_address(0));
    ((void (*)(id, SEL))oMakeKeyAndVisible)(self, _cmd);
}

static void st_setHidden(UIWindow *self, SEL _cmd, BOOL hidden) {
    if (!hidden) STAdoptWindow(self, __builtin_return_address(0));
    ((void (*)(id, SEL, BOOL))oSetHidden)(self, _cmd, hidden);
}

#pragma mark - C functions rebound inside guest images

static NSString *(*oNSHomeDirectory)(void);
static NSString *(*oNSTemporaryDirectory)(void);
static NSArray<NSString *> *(*oNSSearchPath)(NSSearchPathDirectory, NSSearchPathDomainMask, BOOL);
static int (*oUIApplicationMain)(int, char **, NSString *, NSString *);

static NSString *st_NSHomeDirectory(void) {
    STGuest *guest = STResolveGuest(__builtin_return_address(0));
    return guest ? guest.dataPath : oNSHomeDirectory();
}

static NSString *st_NSTemporaryDirectory(void) {
    STGuest *guest = STResolveGuest(__builtin_return_address(0));
    if (guest) return [[guest.dataPath stringByAppendingPathComponent:@"tmp"] stringByAppendingString:@"/"];
    return oNSTemporaryDirectory();
}

static NSArray<NSString *> *st_NSSearchPath(NSSearchPathDirectory directory, NSSearchPathDomainMask domains, BOOL expand) {
    STGuest *guest = STResolveGuest(__builtin_return_address(0));
    if (guest && (domains & NSUserDomainMask)) {
        NSString *path = STGuestDirectory(guest, directory);
        if (path) return @[path];
    }
    return oNSSearchPath(directory, domains, expand);
}

static jmp_buf gLaunchJump;
static volatile sig_atomic_t gCapturing;
static volatile BOOL gCaptured;
static NSString *gCapturedDelegateName;
static volatile BOOL gCapturedSwiftUI;
static const void *gCapturedAppMetadata;
static const void *gCapturedAppWitness;

// static SwiftUI.App.main() ($s7SwiftUI3AppPAAE4mainyyFZ). A guest's @main App
// struct calls it from main(); Swift passes the App type's metadata and its App
// witness table as the first two arguments (x0, x1). Rebound only inside guest
// images, so it's only ever reached from a guest's main() while Stage captures.
static void st_SwiftUIAppMain(const void *metadata, const void *witnessTable) {
    if (gCapturing) {
        gCapturedAppMetadata = metadata;
        gCapturedAppWitness = witnessTable;
        gCapturedSwiftUI = YES;
        gCaptured = YES;
        longjmp(gLaunchJump, 1);
    }
    STLog(@"A guest called SwiftUI's App.main() outside of launch; ignoring it");
}

static int st_UIApplicationMain(int argc, char **argv, NSString *principalClassName, NSString *delegateClassName) {
    if (gCapturing) {
        gCapturedDelegateName = [delegateClassName copy];
        gCapturedSwiftUI = NO;
        gCaptured = YES;
        longjmp(gLaunchJump, 1);
    }
    return oUIApplicationMain(argc, argv, principalClassName, delegateClassName);
}

typedef int (*STEntryPoint)(int, char **, char **, char **);

__attribute__((noinline))
static BOOL STRunGuestEntry(STEntryPoint entry, const char *executablePath) {
    static char *argv[2];
    static char *envp[1];
    static char *apple[2];
    static char appleString[PATH_MAX + 32];
    argv[0] = strdup(executablePath);
    argv[1] = NULL;
    envp[0] = NULL;
    snprintf(appleString, sizeof(appleString), "executable_path=%s", executablePath);
    apple[0] = appleString;
    apple[1] = NULL;
    gCaptured = NO;
    gCapturedSwiftUI = NO;
    gCapturedAppMetadata = NULL;
    gCapturedAppWitness = NULL;
    gCapturing = 1;
    if (setjmp(gLaunchJump) == 0) {
        entry(1, argv, envp, apple);
        gCapturing = 0;
        return NO;
    }
    gCapturing = 0;
    return gCaptured;
}

static void STRebindGuestImages(STGuest *guest) {
    struct rebinding rebindings[] = {
        {"NSHomeDirectory", (void *)st_NSHomeDirectory, NULL},
        {"NSTemporaryDirectory", (void *)st_NSTemporaryDirectory, NULL},
        {"NSSearchPathForDirectoriesInDomains", (void *)st_NSSearchPath, NULL},
        {"UIApplicationMain", (void *)st_UIApplicationMain, NULL},
        {"$s7SwiftUI3AppPAAE4mainyyFZ", (void *)st_SwiftUIAppMain, NULL},
    };
    uint32_t count = _dyld_image_count();
    for (uint32_t i = 0; i < count; i++) {
        const char *name = _dyld_get_image_name(i);
        if (!name || ![guest ownsPath:name]) continue;
        rebind_symbols_image((void *)_dyld_get_image_header(i), _dyld_get_image_vmaddr_slide(i), rebindings, sizeof(rebindings) / sizeof(rebindings[0]));
    }
}

static const struct mach_header_64 *STFindImageHeader(const char *executable, STGuest *guest) {
    uint32_t count = _dyld_image_count();
    for (uint32_t i = 0; i < count; i++) {
        const char *name = _dyld_get_image_name(i);
        if (!name || ![guest ownsPath:name]) continue;
        char resolved[PATH_MAX];
        const char *candidate = realpath(name, resolved) ? resolved : name;
        if (strcmp(STShortPath(candidate), STShortPath(executable)) == 0) {
            return (const struct mach_header_64 *)_dyld_get_image_header(i);
        }
    }
    return NULL;
}

static uint64_t STEntryOffset(const struct mach_header_64 *header) {
    const uint8_t *cursor = (const uint8_t *)(header + 1);
    for (uint32_t i = 0; i < header->ncmds; i++) {
        const struct load_command *command = (const struct load_command *)cursor;
        if (command->cmd == LC_MAIN) return ((const struct entry_point_command *)command)->entryoff;
        cursor += command->cmdsize;
    }
    return 0;
}

#pragma mark - STGuest

@implementation STGuest

- (instancetype)initWithBundlePath:(NSString *)bundlePath dataPath:(NSString *)dataPath {
    if ((self = [super init])) {
        char resolved[PATH_MAX];
        NSString *real = realpath(bundlePath.fileSystemRepresentation, resolved) ? [NSString stringWithUTF8String:resolved] : bundlePath;
        _bundlePath = [real copy];
        _dataPath = [dataPath copy];
        _bundle = [NSBundle bundleWithPath:real];
        _bundleIdentifier = [(_bundle.bundleIdentifier ?: real.lastPathComponent) copy];
        // One defaults suite per data container, so two imported copies of the same
        // app never share settings. (A container named after the bundle ID, as all
        // older imports are, keeps its old suite name.)
        NSString *container = dataPath.lastPathComponent.length ? dataPath.lastPathComponent : _bundleIdentifier;
        _defaults = [[NSUserDefaults alloc] initWithSuiteName:[@"stage.guest." stringByAppendingString:container]];
        _mutableWindows = [NSMutableArray array];
        NSString *withSlash = [real stringByAppendingString:@"/"];
        _prefixReal = strdup(withSlash.fileSystemRepresentation);
        _prefixRealLength = strlen(_prefixReal);
        _prefixShort = strdup(STShortPath(_prefixReal));
        _prefixShortLength = strlen(_prefixShort);
    }
    return self;
}

- (void)dealloc {
    free(_prefixReal);
    free(_prefixShort);
}

- (NSArray<UIWindow *> *)windows {
    return [self.mutableWindows copy];
}

- (BOOL)ownsPath:(const char *)path {
    return strncmp(path, _prefixReal, _prefixRealLength) == 0 || strncmp(path, _prefixShort, _prefixShortLength) == 0;
}

- (void)addWindow:(UIWindow *)window {
    if (window && ![self.mutableWindows containsObject:window]) [self.mutableWindows addObject:window];
}

@end

#pragma mark - STGuestRuntime

@implementation STGuestRuntime {
    BOOL _installed;
}

+ (STGuestRuntime *)shared {
    static STGuestRuntime *runtime;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        gGuests = @[];
        runtime = [STGuestRuntime new];
    });
    return runtime;
}

- (void)installWithHostScene:(UIWindowScene *)scene options:(UISceneConnectionOptions *)options {
    gHostScene = scene;
    if (options) gHostOptions = options;
    if (_installed) return;
    _installed = YES;

    NSString *executable = NSBundle.mainBundle.executablePath;
    char resolved[PATH_MAX];
    if (executable && realpath(executable.fileSystemRepresentation, resolved)) {
        strlcpy(gHostExecutable, resolved, sizeof(gHostExecutable));
    } else if (executable) {
        strlcpy(gHostExecutable, executable.fileSystemRepresentation, sizeof(gHostExecutable));
    }

    oNSHomeDirectory = (NSString *(*)(void))dlsym(RTLD_DEFAULT, "NSHomeDirectory");
    oNSTemporaryDirectory = (NSString *(*)(void))dlsym(RTLD_DEFAULT, "NSTemporaryDirectory");
    oNSSearchPath = (NSArray<NSString *> *(*)(NSSearchPathDirectory, NSSearchPathDomainMask, BOOL))dlsym(RTLD_DEFAULT, "NSSearchPathForDirectoriesInDomains");
    oUIApplicationMain = (int (*)(int, char **, NSString *, NSString *))dlsym(RTLD_DEFAULT, "UIApplicationMain");

    oMainBundle = STHook(object_getClass([NSBundle class]), @selector(mainBundle), (IMP)st_mainBundle);
    oStandardDefaults = STHook(object_getClass([NSUserDefaults class]), @selector(standardUserDefaults), (IMP)st_standardDefaults);
    oAppDelegate = STHook([UIApplication class], @selector(delegate), (IMP)st_appDelegate);
    oSceneDelegate = STHook([UIScene class], @selector(delegate), (IMP)st_sceneDelegate);
    oURLsForDirectory = STHook([NSFileManager class], @selector(URLsForDirectory:inDomains:), (IMP)st_URLsForDirectory);
    oURLForDirectory = STHook([NSFileManager class], @selector(URLForDirectory:inDomain:appropriateForURL:create:error:), (IMP)st_URLForDirectory);
    oGroupContainer = STHook([NSFileManager class], @selector(containerURLForSecurityApplicationGroupIdentifier:), (IMP)st_groupContainer);
    oMakeKeyAndVisible = STHook([UIWindow class], @selector(makeKeyAndVisible), (IMP)st_makeKeyAndVisible);
    oSetHidden = STHook([UIWindow class], @selector(setHidden:), (IMP)st_setHidden);
    // The bottom edge belongs to Stage (swipe up to go home), so every view
    // controller, guest ones included, asks iOS to wait before taking it as the home gesture.
    oDeferEdges = STHook([UIViewController class], @selector(preferredScreenEdgesDeferringSystemGestures), (IMP)st_deferEdges);
    STLog(@"Runtime hooks installed");
}

- (NSArray<UIWindow *> *)launchGuest:(STGuest *)guest error:(NSError **)error {
    if (guest.launched) return guest.windows;
    UIWindowScene *scene = gHostScene;
    if (!scene) {
        if (error) *error = STError(@"Stage isn't ready yet. Try again in a moment.");
        return nil;
    }
    NSFileManager *fileManager = NSFileManager.defaultManager;
    for (NSString *sub in @[@"Documents", @"Library/Caches", @"Library/Application Support", @"Library/Preferences", @"tmp"]) {
        [fileManager createDirectoryAtPath:[guest.dataPath stringByAppendingPathComponent:sub] withIntermediateDirectories:YES attributes:nil error:NULL];
    }
    NSString *executable = guest.bundle.executablePath;
    char realExecutable[PATH_MAX];
    if (!executable || !realpath(executable.fileSystemRepresentation, realExecutable)) {
        if (error) *error = STError(@"The app's executable is missing.");
        return nil;
    }

    if (![gGuests containsObject:guest]) gGuests = [gGuests arrayByAddingObject:guest];
    gLaunching = guest;
    NSArray<UIWindow *> *result = nil;
    @try {
        result = [self startGuest:guest executable:realExecutable scene:scene error:error];
    } @catch (NSException *exception) {
        STLog(@"%@ threw %@: %@", guest.bundleIdentifier, exception.name, exception.reason);
        if (error) *error = STError([NSString stringWithFormat:@"The app stopped while starting (%@: %@).", exception.name, exception.reason ?: @""]);
        result = nil;
    }
    gLaunching = nil;
    return result;
}

- (nullable NSArray<UIWindow *> *)startGuest:(STGuest *)guest executable:(const char *)executable scene:(UIWindowScene *)scene error:(NSError **)error {
    STLog(@"Loading %@", guest.bundleIdentifier);
    void *handle = dlopen(executable, RTLD_LAZY | RTLD_LOCAL);
    if (!handle) {
        const char *reason = dlerror();
        NSMutableArray<STGuest *> *remaining = [gGuests mutableCopy];
        [remaining removeObject:guest];
        gGuests = [remaining copy];
        NSString *message = [NSString stringWithFormat:@"iOS wouldn't load the app: %s", reason ?: "unknown error"];
        STLog(@"%@", message);
        if (error) *error = STError(message);
        return nil;
    }
    STLog(@"Loaded %@", guest.bundleIdentifier);
    STRebindGuestImages(guest);

    const struct mach_header_64 *header = STFindImageHeader(executable, guest);
    uint64_t entryOffset = header ? STEntryOffset(header) : 0;
    if (!entryOffset) {
        if (error) *error = STError(@"Couldn't find the app's entry point.");
        return nil;
    }
    STEntryPoint entry = (STEntryPoint)(void *)((const uint8_t *)header + entryOffset);

    NSSet<UIWindow *> *before = [NSSet setWithArray:scene.windows];
    if (!STRunGuestEntry(entry, executable)) {
        STLog(@"%@: main() returned without calling UIApplicationMain or SwiftUI's App.main()", guest.bundleIdentifier);
        if (error) *error = STError(@"The app's main() finished without starting UIKit or SwiftUI, so Stage had nothing to show. Details are in View log.");
        return nil;
    }
    if (gCapturedSwiftUI) {
        return [self startSwiftUIGuest:guest scene:scene before:before error:error];
    }
    STLog(@"%@ reached UIApplicationMain (delegate %@)", guest.bundleIdentifier, gCapturedDelegateName ?: @"none");

    UIApplication *application = UIApplication.sharedApplication;
    Class delegateClass = gCapturedDelegateName.length ? NSClassFromString(gCapturedDelegateName) : Nil;
    id<UIApplicationDelegate> delegate = delegateClass ? [delegateClass new] : nil;
    guest.appDelegate = delegate;

    NSDictionary *info = guest.bundle.infoDictionary;
    NSDictionary *manifest = [info[@"UIApplicationSceneManifest"] isKindOfClass:[NSDictionary class]] ? info[@"UIApplicationSceneManifest"] : nil;
    NSDictionary *configuration = nil;
    id roles = manifest[@"UISceneConfigurations"][@"UIWindowSceneSessionRoleApplication"];
    if ([roles isKindOfClass:[NSArray class]] && [roles count] > 0 && [roles[0] isKindOfClass:[NSDictionary class]]) configuration = roles[0];

    // Apps without scenes get their main storyboard window before launch finishes, like UIKit does.
    NSString *legacyStoryboard = info[@"UIMainStoryboardFile"];
    if (!manifest && legacyStoryboard.length && [delegate respondsToSelector:@selector(setWindow:)]) {
        UIWindow *window = [[UIWindow alloc] initWithWindowScene:scene];
        window.rootViewController = [[UIStoryboard storyboardWithName:legacyStoryboard bundle:guest.bundle] instantiateInitialViewController];
        [delegate setWindow:window];
    }

    NSDictionary<UIApplicationLaunchOptionsKey, id> *launchOptions = @{};
    if ([delegate respondsToSelector:@selector(application:willFinishLaunchingWithOptions:)]) {
        [delegate application:application willFinishLaunchingWithOptions:launchOptions];
    }
    if ([delegate respondsToSelector:@selector(application:didFinishLaunchingWithOptions:)]) {
        [delegate application:application didFinishLaunchingWithOptions:launchOptions];
    }

    Class sceneDelegateClass = Nil;
    UIStoryboard *storyboard = nil;
    if (configuration) {
        NSString *name = configuration[@"UISceneDelegateClassName"];
        if (name.length) sceneDelegateClass = NSClassFromString(name);
        NSString *storyboardName = configuration[@"UISceneStoryboardFile"];
        if (storyboardName.length) storyboard = [UIStoryboard storyboardWithName:storyboardName bundle:guest.bundle];
    }
    if (manifest && !sceneDelegateClass && gHostOptions && [delegate respondsToSelector:@selector(application:configurationForConnectingSceneSession:options:)]) {
        UISceneConfiguration *dynamic = [delegate application:application configurationForConnectingSceneSession:scene.session options:gHostOptions];
        sceneDelegateClass = dynamic.delegateClass;
        if (!storyboard) storyboard = dynamic.storyboard;
    }

    if (sceneDelegateClass) {
        id<UIWindowSceneDelegate> sceneDelegate = [sceneDelegateClass new];
        guest.sceneDelegate = sceneDelegate;
        UIWindow *storyboardWindow = nil;
        if (storyboard) {
            storyboardWindow = [[UIWindow alloc] initWithWindowScene:scene];
            storyboardWindow.rootViewController = [storyboard instantiateInitialViewController];
            if ([sceneDelegate respondsToSelector:@selector(setWindow:)]) [sceneDelegate setWindow:storyboardWindow];
            [guest addWindow:storyboardWindow];
        }
        if (gHostOptions && [sceneDelegate respondsToSelector:@selector(scene:willConnectToSession:options:)]) {
            [sceneDelegate scene:scene willConnectToSession:scene.session options:gHostOptions];
        }
        if ([sceneDelegate respondsToSelector:@selector(window)]) {
            UIWindow *window = sceneDelegate.window;
            if ([window isKindOfClass:[UIWindow class]]) [guest addWindow:window];
        }
        if (storyboardWindow.hidden) [storyboardWindow makeKeyAndVisible];
        if ([sceneDelegate respondsToSelector:@selector(sceneWillEnterForeground:)]) [sceneDelegate sceneWillEnterForeground:scene];
        if ([sceneDelegate respondsToSelector:@selector(sceneDidBecomeActive:)]) [sceneDelegate sceneDidBecomeActive:scene];
    } else {
        UIWindow *window = [delegate respondsToSelector:@selector(window)] ? delegate.window : nil;
        if ([window isKindOfClass:[UIWindow class]]) {
            if (!window.windowScene) window.windowScene = scene;
            [guest addWindow:window];
            if (window.hidden) [window makeKeyAndVisible];
        }
        if ([delegate respondsToSelector:@selector(applicationDidBecomeActive:)]) [delegate applicationDidBecomeActive:application];
    }

    for (UIWindow *window in scene.windows) {
        if (![before containsObject:window] && !STIsSystemWindow(window)) [guest addWindow:window];
    }
    guest.launched = YES;
    STLog(@"%@ is running with %lu window(s)", guest.bundleIdentifier, (unsigned long)guest.windows.count);
    return guest.windows;
}

- (nullable NSArray<UIWindow *> *)startSwiftUIGuest:(STGuest *)guest scene:(UIWindowScene *)scene before:(NSSet<UIWindow *> *)before error:(NSError **)error {
    STLog(@"%@ reached SwiftUI's App.main() (SwiftUI App lifecycle)", guest.bundleIdentifier);
    STSwiftUIAppStarter starter = self.swiftUIAppStarter;
    const void *metadata = gCapturedAppMetadata;
    const void *witness = gCapturedAppWitness;
    if (!starter || !metadata || !witness) {
        STLog(@"%@: SwiftUI starter %@, metadata %p, witness table %p", guest.bundleIdentifier, starter ? @"set" : @"missing", metadata, witness);
        if (error) *error = STError(@"Stage couldn't start this SwiftUI app (its App type wasn't captured). Details are in View log.");
        return nil;
    }
    NSMutableString *failure = [NSMutableString string];
    NSArray<UIWindow *> *windows = starter(guest, metadata, witness, scene, failure);
    if (windows.count == 0) {
        NSString *reason = failure.length ? [failure copy] : @"it didn't create a window";
        STLog(@"%@: starting the SwiftUI app failed: %@", guest.bundleIdentifier, reason);
        if (error) *error = STError([NSString stringWithFormat:@"Stage couldn't start this SwiftUI app: %@ Details are in View log.", reason]);
        return nil;
    }
    for (UIWindow *window in windows) [guest addWindow:window];
    for (UIWindow *window in scene.windows) {
        if (![before containsObject:window] && !STIsSystemWindow(window)) [guest addWindow:window];
    }
    guest.launched = YES;
    STLog(@"%@ (SwiftUI) is running with %lu window(s)", guest.bundleIdentifier, (unsigned long)guest.windows.count);
    return guest.windows;
}

- (void)forwardLifecycle:(NSString *)event {
    UIWindowScene *scene = gHostScene;
    UIApplication *application = UIApplication.sharedApplication;
    SEL sceneSelector = NULL;
    SEL appSelector = NULL;
    if ([event isEqualToString:@"foreground"]) { sceneSelector = @selector(sceneWillEnterForeground:); appSelector = @selector(applicationWillEnterForeground:); }
    else if ([event isEqualToString:@"active"]) { sceneSelector = @selector(sceneDidBecomeActive:); appSelector = @selector(applicationDidBecomeActive:); }
    else if ([event isEqualToString:@"resign"]) { sceneSelector = @selector(sceneWillResignActive:); appSelector = @selector(applicationWillResignActive:); }
    else if ([event isEqualToString:@"background"]) { sceneSelector = @selector(sceneDidEnterBackground:); appSelector = @selector(applicationDidEnterBackground:); }
    if (!sceneSelector) return;
    for (STGuest *guest in gGuests) {
        if (!guest.launched) continue;
        id sceneDelegate = guest.sceneDelegate;
        id appDelegate = guest.appDelegate;
        @try {
            if (sceneDelegate && scene && [sceneDelegate respondsToSelector:sceneSelector]) {
                ((void (*)(id, SEL, id))objc_msgSend)(sceneDelegate, sceneSelector, scene);
            } else if (appDelegate && [appDelegate respondsToSelector:appSelector]) {
                ((void (*)(id, SEL, id))objc_msgSend)(appDelegate, appSelector, application);
            }
        } @catch (NSException *exception) {
            STLog(@"%@ threw during %@: %@", guest.bundleIdentifier, event, exception.reason);
        }
    }
}

@end
