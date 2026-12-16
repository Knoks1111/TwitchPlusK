/*
 * TwitchPlusK core coordinator.
 *
 * The manager intentionally has a narrow scope.  Provider parsing, emote
 * identity, image transport and catalogue persistence live in Emote/.  This
 * file only owns process-wide preferences, diagnostics, Twitch credentials,
 * the settings affordance and coordination of cache invalidation.
 */

#import "Core/tpK-core-manager.h"
#import "Core/tpK-channel-resolver.h"
#import "Emote/tpK-emote-catalog.h"
#import "Emote/tpK-emote-image-transport.h"
#import "Settings/tpK-chat-appearance-config.h"
#import "Settings/tpK-settings-controller.h"
#import "UI/tpK-ui-logo.h"

#import <objc/message.h>
#import <QuartzCore/QuartzCore.h>

NSString *const TPKLogsDidUpdateNotification =
    @"TPKLogsDidUpdateNotification";
NSString *const TPKTwitchCredentialsDidUpdateNotification =
    @"TPKTwitchCredentialsDidUpdateNotification";

static NSString *const TPKMenuDidDismissNotification = @"TPKMenuDidDismiss";

#define TPK_DEBUG 0
static const NSUInteger TPKLogBufferMax = 5000;

typedef NS_ENUM(NSInteger, TPKLogCategory) {
    TPKLogCategoryError = 0,
    TPKLogCategoryChat,
    TPKLogCategoryChannelPoints,
    TPKLogCategoryTap,
    TPKLogCategoryChannelResolver,
    TPKLogCategoryEmoteProxy,
};

static NSString *const TPKPreferenceDebug = @"tpk_debug";
static NSString *const TPKPreferenceFloatingButton = @"tpk_floating_btn";
static NSString *const TPKPreferenceLogsEnabled = @"tpk_logs_enabled";
static NSString *const TPKPreferenceLogErrors = @"tpk_log_errors";
static NSString *const TPKPreferenceLogChat = @"tpk_log_chat_custom";
static NSString *const TPKPreferenceLogChannelPoints = @"tpk_log_channel_points";
static NSString *const TPKPreferenceLogTap = @"tpk_log_tap";
static NSString *const TPKPreferenceLogResolver = @"tpk_log_channel_resolver";
static NSString *const TPKPreferenceLogProxy = @"tpk_log_emote_proxy";

static NSString *TPKTrimmedString(NSString *value) {
    if (![value isKindOfClass:NSString.class]) return nil;
    NSString *trimmed = [value stringByTrimmingCharactersInSet:
        NSCharacterSet.whitespaceAndNewlineCharacterSet];
    return trimmed.length ? trimmed : nil;
}

static NSString *TPKNormalizedAuthorization(NSString *value) {
    NSString *trimmed = TPKTrimmedString(value);
    if (!trimmed.length) return nil;

    NSRange separator = [trimmed rangeOfCharacterFromSet:
        NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if (separator.location == NSNotFound) {
        // Twitch occasionally supplies a bare OAuth value to a mutable request.
        return [@"Bearer " stringByAppendingString:trimmed];
    }

    NSString *scheme = [trimmed substringToIndex:separator.location];
    if ([scheme caseInsensitiveCompare:@"OAuth"] != NSOrderedSame &&
        [scheme caseInsensitiveCompare:@"Bearer"] != NSOrderedSame) return nil;

    NSString *credential = TPKTrimmedString(
        [trimmed substringFromIndex:separator.location + 1]);
    if (!credential.length || [credential rangeOfCharacterFromSet:
        NSCharacterSet.whitespaceAndNewlineCharacterSet].location != NSNotFound) return nil;
    return [@"Bearer " stringByAppendingString:credential];
}

static NSString *TPKNormalizedClientID(NSString *value) {
    NSString *trimmed = TPKTrimmedString(value);
    if (!trimmed.length || [trimmed rangeOfCharacterFromSet:
        NSCharacterSet.whitespaceAndNewlineCharacterSet].location != NSNotFound) return nil;
    return trimmed;
}

static void TPKSetBoolPreference(BOOL value, NSString *key) {
    // NSUserDefaults persists asynchronously; a switch tap must not force a
    // synchronous disk write.
    [NSUserDefaults.standardUserDefaults setBool:value forKey:key];
}

static UIWindowScene *TPKCurrentWindowScene(void) {
    UIApplication *application = UIApplication.sharedApplication;
    UIWindowScene *fallback = nil;
    for (UIScene *scene in application.connectedScenes) {
        if (![scene isKindOfClass:UIWindowScene.class]) continue;
        UIWindowScene *windowScene = (UIWindowScene *)scene;
        if (!fallback) fallback = windowScene;
        if (windowScene.activationState == UISceneActivationStateForegroundActive)
            return windowScene;
    }
    return fallback;
}

#pragma mark - Small UI helpers

@interface TPKManagerRootViewController : UIViewController
@end

@implementation TPKManagerRootViewController

- (BOOL)shouldAutorotate { return YES; }
- (UIInterfaceOrientationMask)supportedInterfaceOrientations {
    return UIInterfaceOrientationMaskAll;
}

@end

@interface TPKFloatingWindow : UIWindow
@end

@implementation TPKFloatingWindow

- (UIView *)hitTest:(CGPoint)point withEvent:(UIEvent *)event {
    UIView *hit = [super hitTest:point withEvent:event];
    if (hit == nil || hit == self || hit == self.rootViewController.view) return nil;
    return hit;
}

@end

@interface TPKManagerPresentationController : UIPresentationController
@property (nonatomic, strong) UIView *dimmingView;
@end

@implementation TPKManagerPresentationController

- (void)presentationTransitionWillBegin {
    UIView *dimming = [[UIView alloc] initWithFrame:self.containerView.bounds];
    dimming.backgroundColor = [UIColor colorWithWhite:0 alpha:0.52];
    dimming.autoresizingMask = UIViewAutoresizingFlexibleWidth |
        UIViewAutoresizingFlexibleHeight;
    dimming.alpha = 0;
    [self.containerView insertSubview:dimming atIndex:0];
    self.dimmingView = dimming;
    [dimming addGestureRecognizer:[[UITapGestureRecognizer alloc]
        initWithTarget:self action:@selector(tpk_dimmingTapped:)]];

    id<UIViewControllerTransitionCoordinator> coordinator =
        self.presentingViewController.transitionCoordinator;
    if (coordinator) {
        [coordinator animateAlongsideTransition:^(__unused id context) {
            dimming.alpha = 1;
        } completion:nil];
    } else {
        dimming.alpha = 1;
    }
}

- (void)dismissalTransitionWillBegin {
    id<UIViewControllerTransitionCoordinator> coordinator =
        self.presentingViewController.transitionCoordinator;
    if (coordinator) {
        [coordinator animateAlongsideTransition:^(__unused id context) {
            self.dimmingView.alpha = 0;
        } completion:nil];
    } else {
        self.dimmingView.alpha = 0;
    }
}

- (CGRect)frameOfPresentedViewInContainerView {
    CGRect container = self.containerView.bounds;
    // Preserve the validated presentation: full screen on iPhone, with a
    // 16-point card inset on the larger iPad dimensions.
    CGFloat hInset = (container.size.width > 500.0) ? 16.0 : 0.0;
    CGFloat vInset = (container.size.height > 700.0) ? 16.0 : 0.0;
    return CGRectInset(container, hInset, vInset);
}

- (void)containerViewWillLayoutSubviews {
    [super containerViewWillLayoutSubviews];
    self.dimmingView.frame = self.containerView.bounds;
    self.presentedView.frame = [self frameOfPresentedViewInContainerView];
    self.presentedView.layer.cornerRadius = 16.0;
    self.presentedView.layer.masksToBounds = YES;
}

- (void)tpk_dimmingTapped:(UITapGestureRecognizer *)gesture {
    if (gesture.state != UIGestureRecognizerStateEnded) return;
    [self.presentingViewController dismissViewControllerAnimated:YES completion:^{
        [NSNotificationCenter.defaultCenter
            postNotificationName:TPKMenuDidDismissNotification object:nil];
    }];
}

@end

@interface TPKManagerNavigationController : UINavigationController
    <UIViewControllerTransitioningDelegate>
@end

@implementation TPKManagerNavigationController

- (instancetype)initWithRootViewController:(UIViewController *)root {
    self = [super initWithRootViewController:root];
    if (!self) return nil;
    self.modalPresentationStyle = UIModalPresentationCustom;
    self.transitioningDelegate = self;
    self.navigationBar.tintColor = TPKAccent();
    return self;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.tintColor = TPKAccent();
}

- (UIPresentationController *)presentationControllerForPresentedViewController:
        (UIViewController *)presented
        presentingViewController:(UIViewController *)presenting
        sourceViewController:(UIViewController *)source {
    return [[TPKManagerPresentationController alloc]
        initWithPresentedViewController:presented presentingViewController:presenting];
}

@end

#pragma mark - Manager

@interface TPKManager ()
@property (nonatomic, strong) TPKFloatingWindow *floatingWindow;
@property (nonatomic, weak) UIButton *settingsButton;
@property (nonatomic, strong) UIWindow *menuWindow;
@property (nonatomic, strong) id menuDismissObserver;

@property (nonatomic, strong) NSMutableArray<NSString *> *logBuffer;
@property (nonatomic, strong) NSLock *logLock;
@property (nonatomic, strong) NSDateFormatter *logFormatter;
@property (nonatomic, assign) BOOL logNotificationScheduled;

@property (nonatomic, copy, readwrite) NSString *twitchToken;
@property (nonatomic, copy, readwrite) NSString *twitchClientID;
@property (nonatomic, assign) BOOL didSetup;
@end

@implementation TPKManager

@dynamic currentChannelName, currentChannelTwitchID;

+ (instancetype)sharedManager {
    static TPKManager *manager;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        manager = [self new];
    });
    return manager;
}

- (instancetype)init {
    self = [super init];
    if (!self) return nil;

    _logBuffer = [NSMutableArray arrayWithCapacity:256];
    _logLock = [NSLock new];
    _logFormatter = [NSDateFormatter new];
    _logFormatter.locale = [NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
    _logFormatter.dateFormat = @"HH:mm:ss.SSS";
    [self loadPreferences];
    return self;
}

#pragma mark Preferences

- (void)loadPreferences {
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    // Always start from the historical defaults.  This matters after an
    // import/reset removed a key while this singleton was already alive: an
    // absent key must not leave the previous in-memory value enabled.
    BOOL (^boolPreference)(NSString *, BOOL) = ^BOOL(NSString *key, BOOL fallback) {
        return [defaults objectForKey:key] == nil ? fallback : [defaults boolForKey:key];
    };
    _debugLogging = boolPreference(TPKPreferenceDebug, TPK_DEBUG == 1);
    _showFloatingButton = boolPreference(TPKPreferenceFloatingButton, NO);
    _logsEnabled = boolPreference(TPKPreferenceLogsEnabled, YES);
    _logErrors = boolPreference(TPKPreferenceLogErrors, YES);
    _logChat = boolPreference(TPKPreferenceLogChat, NO);
    _logChannelPoints = boolPreference(TPKPreferenceLogChannelPoints, NO);
    _logTap = boolPreference(TPKPreferenceLogTap, NO);
    _logChannelResolver = boolPreference(TPKPreferenceLogResolver, NO);
    _logEmoteProxy = boolPreference(TPKPreferenceLogProxy, NO);
}

- (void)reloadPreferencesFromDefaults {
    [self loadPreferences];
    dispatch_async(dispatch_get_main_queue(), ^{
        self.floatingWindow.hidden = !self.showFloatingButton;
        [NSNotificationCenter.defaultCenter
            postNotificationName:TPKChatAppearanceConfigDidChangeNotification object:self];
    });
}

- (void)setShowFloatingButton:(BOOL)value {
    if (_showFloatingButton == value) return;
    _showFloatingButton = value;
    TPKSetBoolPreference(value, TPKPreferenceFloatingButton);
    dispatch_async(dispatch_get_main_queue(), ^{
        self.floatingWindow.hidden = !value;
    });
}

- (void)setDebugLogging:(BOOL)value {
    if (_debugLogging == value) return;
    _debugLogging = value;
    TPKSetBoolPreference(value, TPKPreferenceDebug);
}

- (void)setLogsEnabled:(BOOL)value {
    if (_logsEnabled == value) return;
    _logsEnabled = value;
    TPKSetBoolPreference(value, TPKPreferenceLogsEnabled);
}

- (void)setLogErrors:(BOOL)value {
    if (_logErrors == value) return;
    _logErrors = value;
    TPKSetBoolPreference(value, TPKPreferenceLogErrors);
}

- (void)setLogChat:(BOOL)value {
    if (_logChat == value) return;
    _logChat = value;
    TPKSetBoolPreference(value, TPKPreferenceLogChat);
}

- (void)setLogChannelPoints:(BOOL)value {
    if (_logChannelPoints == value) return;
    _logChannelPoints = value;
    TPKSetBoolPreference(value, TPKPreferenceLogChannelPoints);
}

- (void)setLogTap:(BOOL)value {
    if (_logTap == value) return;
    _logTap = value;
    TPKSetBoolPreference(value, TPKPreferenceLogTap);
}

- (void)setLogChannelResolver:(BOOL)value {
    if (_logChannelResolver == value) return;
    _logChannelResolver = value;
    TPKSetBoolPreference(value, TPKPreferenceLogResolver);
}

- (void)setLogEmoteProxy:(BOOL)value {
    if (_logEmoteProxy == value) return;
    _logEmoteProxy = value;
    TPKSetBoolPreference(value, TPKPreferenceLogProxy);
}

#pragma mark Lifecycle

- (NSString *)currentChannelName {
    // The resolver is the sole source of active-channel identity; no manager
    // ivar can become a stale fallback when it clears or changes context.
    return TPKCurrentChannelContext().channelName;
}

- (NSString *)currentChannelTwitchID {
    uint32_t channelID = TPKCurrentChannelContext().channelID;
    return channelID ? [NSString stringWithFormat:@"%u", channelID] : nil;
}

- (void)setup {
    @synchronized (self) {
        if (self.didSetup) return;
        self.didSetup = YES;
    }

    // The catalogue is the sole owner of migration and persistence for
    // favourites.  No copy is kept by the manager.
    TPKEmoteCatalog *catalog = TPKEmoteCatalog.sharedCatalog;
    [catalog reloadFavoritesFromDefaults];
    [catalog loadGlobalProviders];
}

#pragma mark Twitch credentials

- (NSDictionary<NSString *, NSString *> *)tpk_twitchCredentialsSnapshot {
    @synchronized (self) {
        if (!self.twitchToken.length || !self.twitchClientID.length) return @{};
        return @{ @"Authorization": self.twitchToken,
                  @"Client-ID": self.twitchClientID };
    }
}

- (void)saveTwitchToken:(NSString *)token clientID:(NSString *)clientID {
    NSString *authorization = TPKNormalizedAuthorization(token);
    NSString *client = TPKNormalizedClientID(clientID);
    if (!authorization.length || !client.length) {
        if (token.length || clientID.length)
            [self log:@"⚠️ Credentials Twitch ignorés: Authorization ou Client-ID invalide"];
        return;
    }

    BOOL changed = NO;
    @synchronized (self) {
        changed = ![authorization isEqualToString:self.twitchToken] ||
            ![client isEqualToString:self.twitchClientID];
        if (changed) {
            self.twitchToken = authorization;
            self.twitchClientID = client;
        }
    }
    if (!changed) return;
    dispatch_async(dispatch_get_main_queue(), ^{
        [NSNotificationCenter.defaultCenter
            postNotificationName:TPKTwitchCredentialsDidUpdateNotification object:self];
    });
}

#pragma mark Floating button and settings

- (void)addSettingsButton {
    dispatch_async(dispatch_get_main_queue(), ^{
        if (self.floatingWindow) {
            self.floatingWindow.hidden = !self.showFloatingButton;
            return;
        }

        UIWindowScene *scene = TPKCurrentWindowScene();
        TPKFloatingWindow *window = scene
            ? [[TPKFloatingWindow alloc] initWithWindowScene:scene]
            : [[TPKFloatingWindow alloc] initWithFrame:UIScreen.mainScreen.bounds];
        window.windowLevel = UIWindowLevelStatusBar + 1.0;
        window.backgroundColor = UIColor.clearColor;

        TPKManagerRootViewController *root = [TPKManagerRootViewController new];
        root.view.backgroundColor = UIColor.clearColor;
        window.rootViewController = root;
        self.floatingWindow = window;

        CGFloat size = 44.0;
        CGFloat margin = 16.0;
        CGRect bounds = root.view.bounds;
        if (CGRectIsEmpty(bounds)) bounds = UIScreen.mainScreen.bounds;
        UIButton *button = [UIButton buttonWithType:UIButtonTypeCustom];
        button.frame = CGRectMake(MAX(0, CGRectGetWidth(bounds) - size - margin),
                                  MAX(0, CGRectGetHeight(bounds) - size - margin - 80.0),
                                  size, size);
        button.backgroundColor = [UIColor colorWithWhite:0 alpha:0.92];
        button.layer.cornerRadius = size / 2.0;
        button.layer.borderWidth = 1.0;
        button.layer.borderColor = [UIColor colorWithWhite:1 alpha:0.85].CGColor;
        button.layer.shadowColor = UIColor.blackColor.CGColor;
        button.layer.shadowOffset = CGSizeMake(0, 2);
        button.layer.shadowRadius = 4;
        button.layer.shadowOpacity = 0.4;

        NSData *data = [[NSData alloc]
            initWithBase64EncodedString:kTPKTwitchPlusKLogoBase64
                                options:NSDataBase64DecodingIgnoreUnknownCharacters];
        UIImage *image = [UIImage imageWithData:data scale:UIScreen.mainScreen.scale];
        if (image) {
            CGFloat side = size - 16.0;
            CGFloat ratio = MIN(side / MAX(image.size.width, 1.0),
                                side / MAX(image.size.height, 1.0));
            CGSize target = CGSizeMake(image.size.width * ratio, image.size.height * ratio);
            UIGraphicsImageRendererFormat *format =
                [UIGraphicsImageRendererFormat preferredFormat];
            format.opaque = NO;
            format.scale = UIScreen.mainScreen.scale;
            UIGraphicsImageRenderer *renderer =
                [[UIGraphicsImageRenderer alloc] initWithSize:CGSizeMake(side, side)
                                                       format:format];
            UIImage *fitted = [renderer imageWithActions:^(UIGraphicsImageRendererContext *ctx) {
                [image drawInRect:CGRectMake((side - target.width) / 2.0,
                                             (side - target.height) / 2.0,
                                             target.width, target.height)];
            }];
            [button setImage:[fitted imageWithRenderingMode:UIImageRenderingModeAlwaysOriginal]
                    forState:UIControlStateNormal];
            button.imageView.contentMode = UIViewContentModeScaleAspectFit;
        }
        [button addTarget:self action:@selector(tpk_settingsButtonTapped:)
         forControlEvents:UIControlEventTouchUpInside];
        [button addGestureRecognizer:[[UIPanGestureRecognizer alloc]
            initWithTarget:self action:@selector(tpk_dragSettingsButton:)]];
        [root.view addSubview:button];
        self.settingsButton = button;
        window.hidden = !self.showFloatingButton;
    });
}

- (void)tpk_settingsButtonTapped:(UIButton *)button {
    (void)button;
    [self presentSettingsMenu];
}

- (void)tpk_dragSettingsButton:(UIPanGestureRecognizer *)gesture {
    UIView *button = gesture.view;
    UIView *parent = button.superview;
    if (!button || !parent) return;
    CGPoint translation = [gesture translationInView:parent];
    CGFloat halfWidth = button.bounds.size.width / 2.0;
    CGFloat halfHeight = button.bounds.size.height / 2.0;
    button.center = CGPointMake(
        MAX(halfWidth, MIN(CGRectGetWidth(parent.bounds) - halfWidth,
                           button.center.x + translation.x)),
        MAX(halfHeight, MIN(CGRectGetHeight(parent.bounds) - halfHeight,
                            button.center.y + translation.y)));
    [gesture setTranslation:CGPointZero inView:parent];
}

- (void)presentSettingsMenu {
    dispatch_async(dispatch_get_main_queue(), ^{
        if (self.menuWindow) return;
        UIWindowScene *scene = TPKCurrentWindowScene();
        UIWindow *window = scene
            ? [[UIWindow alloc] initWithWindowScene:scene]
            : [[UIWindow alloc] initWithFrame:UIScreen.mainScreen.bounds];
        window.windowLevel = UIWindowLevelStatusBar + 2.0;
        window.backgroundColor = UIColor.clearColor;

        TPKManagerRootViewController *root = [TPKManagerRootViewController new];
        root.view.backgroundColor = UIColor.clearColor;
        window.rootViewController = root;
        self.menuWindow = window;

        TPKSettingsController *settings = [TPKSettingsController new];
        settings.openedAsModal = YES;
        TPKManagerNavigationController *navigation =
            [[TPKManagerNavigationController alloc] initWithRootViewController:settings];

        __weak typeof(self) weakSelf = self;
        self.menuDismissObserver = [NSNotificationCenter.defaultCenter
            addObserverForName:TPKMenuDidDismissNotification
                        object:nil
                         queue:NSOperationQueue.mainQueue
                    usingBlock:^(__unused NSNotification *note) {
            [weakSelf tpk_closeMenuWindow];
        }];
        window.hidden = NO;
        [root presentViewController:navigation animated:YES completion:nil];
    });
}

- (void)tpk_closeMenuWindow {
    if (self.menuDismissObserver) {
        [NSNotificationCenter.defaultCenter removeObserver:self.menuDismissObserver];
        self.menuDismissObserver = nil;
    }
    self.menuWindow.hidden = YES;
    self.menuWindow = nil;
}

#pragma mark Logging

static BOOL TPKCategoryForMessage(NSString *message, TPKLogCategory *category) {
    if (!message.length || !category) return NO;
    if ([message hasPrefix:@"[EmoteProxy]"]) {
        *category = TPKLogCategoryEmoteProxy;
        return YES;
    }
    if ([message hasPrefix:@"[ChannelResolver]"]) {
        *category = TPKLogCategoryChannelResolver;
        return YES;
    }
    if ([message containsString:@"[ChannelPoints]"]) {
        *category = TPKLogCategoryChannelPoints;
        return YES;
    }
    if ([message containsString:@"[Chat]"]) {
        *category = TPKLogCategoryChat;
        return YES;
    }
    if ([message containsString:@"\u274c"] || [message containsString:@"\u26a0\ufe0f"]) {
        *category = TPKLogCategoryError;
        return YES;
    }
    if ([message hasPrefix:@"\U0001f446"] || [message hasPrefix:@"  "] ||
        [message containsString:@"FIRST_RESPONDER"] ||
        [message containsString:@"HIT:"] ||
        [message containsString:@"fin hi\u00e9rarchie"]) {
        *category = TPKLogCategoryTap;
        return YES;
    }
    return NO;
}

- (BOOL)tpk_isCategoryEnabled:(TPKLogCategory)category {
    switch (category) {
        case TPKLogCategoryError: return self.logErrors;
        case TPKLogCategoryChat: return self.logChat;
        case TPKLogCategoryChannelPoints: return self.logChannelPoints;
        case TPKLogCategoryTap: return self.logTap;
        case TPKLogCategoryChannelResolver: return self.logChannelResolver;
        case TPKLogCategoryEmoteProxy: return self.logEmoteProxy;
    }
    return NO;
}

- (void)log:(NSString *)format, ... {
    if (!self.logsEnabled || !format.length) return;
    va_list arguments;
    va_start(arguments, format);
    NSString *message = [[NSString alloc] initWithFormat:format arguments:arguments];
    va_end(arguments);
    TPKLogCategory category;
    if (!TPKCategoryForMessage(message, &category) ||
        ![self tpk_isCategoryEnabled:category]) return;

    [self.logLock lock];
    // NSDateFormatter is reused but protected by the same lock as the buffer;
    // this keeps timestamp formatting safe when logs arrive from many hooks.
    NSString *line = [NSString stringWithFormat:@"[%@] %@",
                      [self.logFormatter stringFromDate:NSDate.date], message];
    [self.logBuffer addObject:line];
    if (self.logBuffer.count > TPKLogBufferMax) {
        NSUInteger excess = self.logBuffer.count - TPKLogBufferMax;
        [self.logBuffer removeObjectsInRange:NSMakeRange(0, excess)];
    }
    BOOL shouldNotify = !self.logNotificationScheduled;
    self.logNotificationScheduled = YES;
    [self.logLock unlock];

    if (self.debugLogging) NSLog(@"[TwitchTPK] %@", message);
    if (shouldNotify) {
        dispatch_async(dispatch_get_main_queue(), ^{
            [self.logLock lock];
            self.logNotificationScheduled = NO;
            [self.logLock unlock];
            [NSNotificationCenter.defaultCenter
                postNotificationName:TPKLogsDidUpdateNotification
                              object:self userInfo:@{ @"line": line }];
        });
    }
}

- (NSArray<NSString *> *)allLogs {
    [self.logLock lock];
    NSArray *result = self.logBuffer.copy;
    [self.logLock unlock];
    return result;
}

- (void)clearLogs {
    [self.logLock lock];
    [self.logBuffer removeAllObjects];
    [self.logLock unlock];
    dispatch_async(dispatch_get_main_queue(), ^{
        [NSNotificationCenter.defaultCenter
            postNotificationName:TPKLogsDidUpdateNotification
                          object:self userInfo:@{ @"cleared": @YES }];
    });
}

#pragma mark Cache coordination

- (void)clearAllCaches {
    [self clearAllCachesWithCompletion:nil];
}

- (void)clearAllCachesWithCompletion:(void (^)(NSUInteger))completion {
    NSUInteger diskBytes = completion ? [TPKURLProtocol sharedEmoteCache].currentDiskUsage : 0;
    dispatch_group_t group = dispatch_group_create();

    dispatch_group_enter(group);
    [TPKURLProtocol clearAllEmoteCachesWithCompletion:^{
        dispatch_group_leave(group);
    }];

    dispatch_group_enter(group);
    [TPKEmoteCatalog.sharedCatalog clearCachedDataWithCompletion:^{
        dispatch_group_leave(group);
    }];

    dispatch_group_notify(group, dispatch_get_main_queue(), ^{
        TPKEmoteCatalog *catalog = TPKEmoteCatalog.sharedCatalog;
        NSString *channelID = self.currentChannelTwitchID;
        [catalog loadGlobalProviders];
        if (channelID.length) [catalog loadChannelProvidersForTwitchID:channelID];
        if (completion) completion(diskBytes);
    });
}

@end
