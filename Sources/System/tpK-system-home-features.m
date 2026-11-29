#import "System/tpK-system-home-features.h"
#import "Core/tpK-core-manager.h"
#import "Localization/tpK-localization-manager.h"
#import "System/tpK-system-player-controls.h"
#import "System/tpK-system-player-gestures.h"
#import <objc/message.h>
#import "System/tpK-system-tab-and-launch.h"
#import "Adblock/tpK-adblock-runtime.h"
#import "Adblock/tpK-adblock-settings.h"
#import "Adblock/Proxy/tpK-adblock-data.h"
#import <UIKit/UIKit.h>
#import <objc/runtime.h>
#import <math.h>
#import <limits.h>
#import <os/log.h>
#include <stdlib.h>
#include <string.h>

static NSString *const TPKKeepLiveFeedPlayingKey = @"tpk_keep_live_feed_playing";
static NSString *const TPKHideFollowedRecapsKey = @"tpk_hide_followed_recaps";
static void TPKRefreshFollowedRecaps(void);

static NSUserDefaults *TPKHomeFeatureDefaults(void) {
    return NSUserDefaults.standardUserDefaults;
}

void tpk_registerHomeFeatureDefaults(void) {
    [TPKHomeFeatureDefaults() registerDefaults:@{
        TPKKeepLiveFeedPlayingKey: @YES,
        TPKHideFollowedRecapsKey: @NO,
    }];
}

BOOL tpk_keepLiveFeedPlayingEnabled(void) {
    tpk_registerHomeFeatureDefaults();
    return [TPKHomeFeatureDefaults() boolForKey:TPKKeepLiveFeedPlayingKey];
}

void tpk_setKeepLiveFeedPlayingEnabled(BOOL enabled) {
    [TPKHomeFeatureDefaults() setBool:enabled forKey:TPKKeepLiveFeedPlayingKey];
}

BOOL tpk_hideFollowedRecapsEnabled(void) {
    return [TPKHomeFeatureDefaults() boolForKey:TPKHideFollowedRecapsKey];
}

void tpk_setHideFollowedRecapsEnabled(BOOL enabled) {
    [TPKHomeFeatureDefaults() setBool:enabled forKey:TPKHideFollowedRecapsKey];
    if (NSThread.isMainThread) TPKRefreshFollowedRecaps();
    else dispatch_async(dispatch_get_main_queue(), ^{ TPKRefreshFollowedRecaps(); });
}

static BOOL TPKHomeExchangeInstanceMethod(Class target, Class source,
                                            SEL original, SEL replacement) {
    Method originalMethod = class_getInstanceMethod(target, original);
    Method replacementMethod = class_getInstanceMethod(source, replacement);
    if (!originalMethod || !replacementMethod) return NO;

    // Copier la méthode héritée sur la classe cible avant de l’échanger.
    class_addMethod(target, original, method_getImplementation(originalMethod),
                    method_getTypeEncoding(originalMethod));
    class_addMethod(target, replacement, method_getImplementation(replacementMethod),
                    method_getTypeEncoding(replacementMethod));
    Method concreteOriginal = class_getInstanceMethod(target, original);
    Method concreteReplacement = class_getInstanceMethod(target, replacement);
    if (!concreteOriginal || !concreteReplacement) return NO;
    method_exchangeImplementations(concreteOriginal, concreteReplacement);
    return YES;
}

@interface TPKFollowedRecapState : NSObject
@property (nonatomic, weak) UIView *shelf;
@property (nonatomic, weak) UIScrollView *scroll;
@property (nonatomic) UIEdgeInsets baseInsets;
@property (nonatomic) CGFloat writtenTop;
@property (nonatomic) BOOL originalHidden;
@property (nonatomic) BOOL updating;
@end

@implementation TPKFollowedRecapState
@end

static char TPKRecapStateKey;
static NSHashTable<TPKFollowedRecapState *> *TPKRecapStates;
static NSString *const TPKRecapShelfID = @"feed-recaps-shelf-absorb";

static void TPKRestoreRecapState(TPKFollowedRecapState *state) {
    if (!state || state.updating) return;
    state.updating = YES;
    UIView *shelf = state.shelf;
    UIScrollView *scroll = state.scroll;
    if (objc_getAssociatedObject(shelf, &TPKRecapStateKey) == state)
        objc_setAssociatedObject(shelf, &TPKRecapStateKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    if (objc_getAssociatedObject(scroll, &TPKRecapStateKey) == state) {
        objc_setAssociatedObject(scroll, &TPKRecapStateKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        UIEdgeInsets restored = scroll.contentInset;
        if (fabs(restored.top - state.writtenTop) < 0.5) restored.top = state.baseInsets.top;
        CGPoint position = scroll.contentOffset;
        BOOL nearTop = position.y <= -scroll.adjustedContentInset.top + 1.0;
        scroll.contentInset = restored;
        if (nearTop) scroll.contentOffset = CGPointMake(position.x, -scroll.adjustedContentInset.top);
    }
    shelf.hidden = state.originalHidden;
    state.updating = NO;
}

static void TPKApplyRecapShelf(UIView *shelf) {
    TPKFollowedRecapState *state = objc_getAssociatedObject(shelf, &TPKRecapStateKey);
    if (state.updating) return;
    if (!tpk_hideFollowedRecapsEnabled() || !shelf.window ||
        ![shelf.accessibilityIdentifier isEqualToString:TPKRecapShelfID]) {
        TPKRestoreRecapState(state);
        return;
    }
    UIScrollView *scroll = nil;
    UIView *feedRoot = nil;
    for (UIView *parent = shelf.superview; parent; parent = parent.superview) {
        if (!scroll && [parent isKindOfClass:UIScrollView.class]) scroll = (UIScrollView *)parent;
        if ([parent.accessibilityIdentifier isEqualToString:@"feed-list"]) { feedRoot = parent; break; }
    }
    if (feedRoot && !scroll) {
        NSMutableArray<UIView *> *views = [NSMutableArray arrayWithArray:feedRoot.subviews];
        Class scrollClass = NSClassFromString(@"RCTEnhancedScrollView");
        for (NSUInteger i = 0; i < views.count && i < 128; i++) {
            UIView *candidate = views[i];
            if (scrollClass && [candidate isKindOfClass:scrollClass]) { scroll = (UIScrollView *)candidate; break; }
            [views addObjectsFromArray:candidate.subviews];
        }
    }
    CGFloat height = CGRectGetHeight(shelf.bounds);
    if (!feedRoot || !scroll || !isfinite(height) || height <= 0) {
        TPKRestoreRecapState(state);
        return;
    }
    if (state && state.scroll != scroll) { TPKRestoreRecapState(state); state = nil; }
    if (!state) {
        TPKFollowedRecapState *previous = objc_getAssociatedObject(scroll, &TPKRecapStateKey);
        TPKRestoreRecapState(previous);
        state = [TPKFollowedRecapState new];
        state.shelf = shelf;
        state.scroll = scroll;
        state.baseInsets = scroll.contentInset;
        state.writtenTop = state.baseInsets.top;
        state.originalHidden = shelf.hidden;
        if (!TPKRecapStates) TPKRecapStates = [NSHashTable weakObjectsHashTable];
        [TPKRecapStates addObject:state];
        objc_setAssociatedObject(shelf, &TPKRecapStateKey, state, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        objc_setAssociatedObject(scroll, &TPKRecapStateKey, state, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    state.updating = YES;
    UIEdgeInsets current = scroll.contentInset;
    if (fabs(current.top - state.writtenTop) >= 0.5) state.baseInsets = current;
    current.top = state.baseInsets.top - height;
    state.writtenTop = current.top;
    shelf.hidden = YES;
    if (!UIEdgeInsetsEqualToEdgeInsets(current, scroll.contentInset)) scroll.contentInset = current;
    CGFloat minimum = -scroll.adjustedContentInset.top;
    if (!scroll.tracking && !scroll.dragging && !scroll.decelerating && scroll.contentOffset.y < minimum)
        scroll.contentOffset = CGPointMake(scroll.contentOffset.x, minimum);
    state.updating = NO;
}

static CGPoint TPKRecapAllowedOffset(UIScrollView *scroll, CGPoint proposed) {
    TPKFollowedRecapState *state = objc_getAssociatedObject(scroll, &TPKRecapStateKey);
    if (state && !state.updating && tpk_hideFollowedRecapsEnabled() &&
        !scroll.tracking && !scroll.dragging && !scroll.decelerating &&
        proposed.y < -scroll.adjustedContentInset.top) proposed.y = -scroll.adjustedContentInset.top;
    return proposed;
}

static void TPKRefreshFollowedRecaps(void) {
    for (TPKFollowedRecapState *state in TPKRecapStates.allObjects) {
        if (state.shelf) TPKApplyRecapShelf(state.shelf);
        else TPKRestoreRecapState(state);
    }
    if (!tpk_hideFollowedRecapsEnabled()) return;
    for (UIWindow *window in UIApplication.sharedApplication.windows) {
        if (window.hidden) continue;
        NSMutableArray<UIView *> *views = [NSMutableArray arrayWithObject:window];
        for (NSUInteger i = 0; i < views.count && i < 4096; i++) {
            UIView *view = views[i];
            if ([view.accessibilityIdentifier isEqualToString:TPKRecapShelfID]) TPKApplyRecapShelf(view);
            [views addObjectsFromArray:view.subviews];
        }
    }
}

@interface NSObject (TPKHomeFeaturesRuntime)
- (void)tpk_home_recapComponentLayout;
- (void)tpk_home_recapComponentMoved;
- (void)tpk_home_recapComponentHidden:(BOOL)hidden;
- (void)tpk_home_recapScrollLayout;
- (void)tpk_home_recapOffset:(CGPoint)offset;
- (void)tpk_home_recapOffset:(CGPoint)offset animated:(BOOL)animated;
- (void)tpk_home_discoveryViewDidLayoutSubviews;
@end


@implementation NSObject (TPKHomeFeaturesRuntime)

- (void)tpk_home_recapComponentLayout {
    [self tpk_home_recapComponentLayout];
    UIView *view = (UIView *)self;
    if (objc_getAssociatedObject(view, &TPKRecapStateKey) ||
        [view.accessibilityIdentifier isEqualToString:TPKRecapShelfID]) TPKApplyRecapShelf(view);
}

- (void)tpk_home_recapComponentMoved {
    [self tpk_home_recapComponentMoved];
    UIView *view = (UIView *)self;
    if (objc_getAssociatedObject(view, &TPKRecapStateKey) ||
        [view.accessibilityIdentifier isEqualToString:TPKRecapShelfID]) TPKApplyRecapShelf(view);
}

- (void)tpk_home_recapComponentHidden:(BOOL)hidden {
    UIView *view = (UIView *)self;
    TPKFollowedRecapState *state = objc_getAssociatedObject(view, &TPKRecapStateKey);
    if (state && !state.updating && tpk_hideFollowedRecapsEnabled() &&
        [view.accessibilityIdentifier isEqualToString:TPKRecapShelfID]) {
        state.originalHidden = hidden;
        hidden = YES;
    }
    [self tpk_home_recapComponentHidden:hidden];
}

- (void)tpk_home_recapScrollLayout {
    [self tpk_home_recapScrollLayout];
    TPKFollowedRecapState *state = objc_getAssociatedObject(self, &TPKRecapStateKey);
    if (state.shelf) TPKApplyRecapShelf(state.shelf);
    else if (state) TPKRestoreRecapState(state);
}

- (void)tpk_home_recapOffset:(CGPoint)offset {
    [self tpk_home_recapOffset:TPKRecapAllowedOffset((UIScrollView *)self, offset)];
}

- (void)tpk_home_recapOffset:(CGPoint)offset animated:(BOOL)animated {
    [self tpk_home_recapOffset:TPKRecapAllowedOffset((UIScrollView *)self, offset) animated:animated];
}

- (void)tpk_home_discoveryViewDidLayoutSubviews {
    [self tpk_home_discoveryViewDidLayoutSubviews];

    TPKAdblockHideAdFreeUpsellIfNeeded(((UIViewController *)self).viewIfLoaded);
}

@end

static BOOL TPKDiscoveryHookInstalled = NO;
static BOOL TPKRecapComponentLayoutInstalled, TPKRecapComponentMovedInstalled, TPKRecapComponentHiddenInstalled;
static BOOL TPKRecapScrollLayoutInstalled, TPKRecapOffsetInstalled, TPKRecapAnimatedOffsetInstalled;

static void TPKTryInstallHomeFeatureHooks(void) {
    @synchronized (NSObject.class) {
        tpk_installTabAndLaunchHooks();
        Class component = NSClassFromString(@"RCTViewComponentView");
        Class scroll = NSClassFromString(@"RCTEnhancedScrollView");
        if (!TPKRecapComponentLayoutInstalled)
            TPKRecapComponentLayoutInstalled = TPKHomeExchangeInstanceMethod(component, NSObject.class,
                @selector(layoutSubviews), @selector(tpk_home_recapComponentLayout));
        if (!TPKRecapComponentMovedInstalled)
            TPKRecapComponentMovedInstalled = TPKHomeExchangeInstanceMethod(component, NSObject.class,
                @selector(didMoveToWindow), @selector(tpk_home_recapComponentMoved));
        if (!TPKRecapComponentHiddenInstalled)
            TPKRecapComponentHiddenInstalled = TPKHomeExchangeInstanceMethod(component, NSObject.class,
                @selector(setHidden:), @selector(tpk_home_recapComponentHidden:));
        if (!TPKRecapScrollLayoutInstalled)
            TPKRecapScrollLayoutInstalled = TPKHomeExchangeInstanceMethod(scroll, NSObject.class,
                @selector(layoutSubviews), @selector(tpk_home_recapScrollLayout));
        if (!TPKRecapOffsetInstalled)
            TPKRecapOffsetInstalled = TPKHomeExchangeInstanceMethod(scroll, NSObject.class,
                @selector(setContentOffset:), @selector(tpk_home_recapOffset:));
        if (!TPKRecapAnimatedOffsetInstalled)
            TPKRecapAnimatedOffsetInstalled = TPKHomeExchangeInstanceMethod(scroll, NSObject.class,
                @selector(setContentOffset:animated:), @selector(tpk_home_recapOffset:animated:));
        if (!TPKDiscoveryHookInstalled) {
            Class target = NSClassFromString(@"_TtC6Twitch30DiscoveryFeedTabViewController");
            if (target) {
                TPKDiscoveryHookInstalled = TPKHomeExchangeInstanceMethod(
                    target, NSObject.class, @selector(viewDidLayoutSubviews),
                    @selector(tpk_home_discoveryViewDidLayoutSubviews));
            }
        }
    }
}

typedef void (^TPKFeedRNResolve)(id result);
typedef void (^TPKFeedRNReject)(NSString *code, NSString *message, NSError *error);

static NSUInteger TPKPreloadLimitsNulled;

static id TPKNullLiveFeedWatchLimits(id obj, NSUInteger depth) {
  if (!obj || depth > 40) return obj;
  if ([obj isKindOfClass:NSDictionary.class]) {
    NSMutableDictionary *d = [(NSDictionary *)obj mutableCopy];
    for (id key in [d allKeys]) {
      if ([key isEqual:@"maxStreamWatchSeconds"] || [key isEqual:@"maxWatchSeconds"]) {
        if (d[key] != (id)kCFNull) {
          os_log(OS_LOG_DEFAULT, "[TPK-Home] feed preload: %{public}@ %{public}@ -> null", key, d[key]);
          d[key] = (id)kCFNull;
          TPKPreloadLimitsNulled++;
        }
      } else {
        d[key] = TPKNullLiveFeedWatchLimits(d[key], depth + 1);
      }
    }
    return d;
  }
  if ([obj isKindOfClass:NSArray.class]) {
    NSMutableArray *a = [NSMutableArray arrayWithCapacity:[(NSArray *)obj count]];
    for (id v in (NSArray *)obj) [a addObject:TPKNullLiveFeedWatchLimits(v, depth + 1) ?: (id)kCFNull];
    return a;
  }
  if ([obj isKindOfClass:NSString.class] && [(NSString *)obj containsString:@"atchSeconds"]) {

    static NSRegularExpression *re;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
      re = [NSRegularExpression regularExpressionWithPattern:
              @"(\\\\?\"(?:maxStreamWatchSeconds|maxWatchSeconds)\\\\?\"\\s*:\\s*)\\d+" options:0 error:nil];
    });
    NSString *s = obj;
    NSUInteger before = [re numberOfMatchesInString:s options:0 range:NSMakeRange(0, s.length)];
    if (!before) return obj;
    os_log(OS_LOG_DEFAULT, "[TPK-Home] feed preload: nulled %lu watch limit(s) in JSON text", (unsigned long)before);
    TPKPreloadLimitsNulled += before;
    return [re stringByReplacingMatchesInString:s options:0 range:NSMakeRange(0, s.length)
                                   withTemplate:@"$1null"];
  }
  return obj;
}

static void TPKInstallFeedPreloadHooks(void) {
  SEL sel = NSSelectorFromString(@"awaitFeedPreload:rejecter:");
  BOOL found = NO;
  unsigned int count = 0;
  const char **names = objc_copyClassNamesForImage(NSBundle.mainBundle.executablePath.UTF8String, &count);
  for (unsigned int i = 0; i < count; i++) {

    if (!strstr(names[i], "RN") && !strstr(names[i], "Preload") && !strstr(names[i], "Feed")) continue;
    Class cls = objc_getClass(names[i]);
    Method m = cls ? class_getInstanceMethod(cls, sel) : NULL;
    if (!m) continue;
    Class sup = class_getSuperclass(cls);
    if (sup && class_getInstanceMethod(sup, sel) == m) continue;
    IMP orig = method_getImplementation(m);
    method_setImplementation(m, imp_implementationWithBlock(^(id self, TPKFeedRNResolve resolve, TPKFeedRNReject reject) {
      TPKFeedRNResolve wrapped = resolve;
      BOOL filterPreloadAds = TPKAdblockFeedAdsFilteringEnabled();
      if (resolve && (filterPreloadAds || tpk_keepLiveFeedPlayingEnabled())) {
        wrapped = ^(id result) {

          // La première page préchargée contourne les hooks réseau.
          id clean = TPKAdblockFeedAdsFilteringEnabled()
              ? TPKAdblockStripPreloadFeedAds(result, 0) : result;
          if (!tpk_keepLiveFeedPlayingEnabled()) {
            resolve(clean);
            return;
          }
          NSUInteger before = TPKPreloadLimitsNulled;
          id out = TPKNullLiveFeedWatchLimits(clean, 0);
          os_log(OS_LOG_DEFAULT, "[TPK-Home] feed preload resolved (%{public}@), limits nulled: %lu",
                 NSStringFromClass([result class]), (unsigned long)(TPKPreloadLimitsNulled - before));
          resolve(out);
        };
      }
      ((void (*)(id, SEL, TPKFeedRNResolve, TPKFeedRNReject))orig)(self, sel, wrapped, reject);
    }));
    os_log(OS_LOG_DEFAULT, "[TPK-Home] hooked feed preload bridge on %{public}s", names[i]);
    found = YES;
  }
  free(names);
  if (!found)
    os_log(OS_LOG_DEFAULT, "[TPK-Home] no class implements awaitFeedPreload:rejecter: (pre-31 Twitch?)");
}

void tpk_installHomeFeatureRuntimeHooks(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        tpk_registerHomeFeatureDefaults();
        TPKInstallFeedPreloadHooks();
        TPKTryInstallHomeFeatureHooks();
        for (NSNumber *delay in @[@0.5, @2.0, @5.0, @10.0]) {
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
                (int64_t)(delay.doubleValue * NSEC_PER_SEC)),
                dispatch_get_main_queue(), ^{ TPKTryInstallHomeFeatureHooks(); });
        }
    });
}

#pragma mark - Orientation lock

static NSString *const kTPKOrientationLockButtonEnabled = @"tpk_orientation_lock_button_enabled";
static NSString *const kTPKAutoOrientationLockMode = @"tpk_auto_orientation_lock_mode";

static __weak UIView *s_orientationHost;
static __weak UIWindowScene *s_lockedScene;
static __weak UIWindow *s_lockedWindow;
static UIInterfaceOrientationMask s_lockMask;
static UIDeviceOrientation s_autoSide;
static NSUInteger s_autoTicket;
static BOOL s_autoWaitForPortrait;
static id s_orientationObserver;
static BOOL s_orientationSuspended;

static void tpk_refreshAutoOrientation(void);

BOOL tpk_orientationLockButtonEnabled(void) {
    return [NSUserDefaults.standardUserDefaults boolForKey:kTPKOrientationLockButtonEnabled];
}

static TPKAutoOrientationLockMode tpk_normalizedAutoOrientationMode(NSInteger mode) {
    return mode >= TPKAutoOrientationLockModeLandscapeLeft && mode <= TPKAutoOrientationLockModeBothLandscapes
        ? (TPKAutoOrientationLockMode)mode : TPKAutoOrientationLockModeDisabled;
}

TPKAutoOrientationLockMode tpk_autoOrientationLockMode(void) {
    return tpk_normalizedAutoOrientationMode(
        [NSUserDefaults.standardUserDefaults integerForKey:kTPKAutoOrientationLockMode]);
}

BOOL tpk_isOrientationLocked(void) {
    return s_lockMask != 0 && s_lockedScene != nil;
}

static BOOL tpk_orientationAppIsActive(void) {
    return !s_orientationSuspended && UIApplication.sharedApplication.applicationState == UIApplicationStateActive;
}

static UIInterfaceOrientationMask tpk_orientationMaskForWindow(UIWindow *window) {
    UIWindowScene *scene = s_lockedScene;
    return s_lockMask && scene && window.windowScene == scene && tpk_orientationAppIsActive()
        ? s_lockMask : 0;
}

static UIWindow *tpk_orientationLockWindow(void) {
    UIWindow *window = s_orientationHost.window;
    return window && window.windowScene == s_lockedScene ? window : s_lockedWindow;
}

@implementation UIApplication (TPKOrientationLock)
- (UIInterfaceOrientationMask)tpk_supportedInterfaceOrientationsForWindow:(UIWindow *)window {
    return tpk_orientationMaskForWindow(window ?: tpk_orientationLockWindow()) ?: [self tpk_supportedInterfaceOrientationsForWindow:window];
}
@end

@implementation UIViewController (TPKOrientationLock)
- (UIInterfaceOrientationMask)tpk_supportedInterfaceOrientations {
    return tpk_orientationMaskForWindow(self.viewIfLoaded.window) ?: [self tpk_supportedInterfaceOrientations];
}

- (BOOL)tpk_prefersInterfaceOrientationLocked {
    return tpk_orientationMaskForWindow(self.viewIfLoaded.window) != 0 || [self tpk_prefersInterfaceOrientationLocked];
}
@end

static void tpk_installOrientationHooks(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        tpk_swizzle(UIApplication.class, UIApplication.class,
            @selector(supportedInterfaceOrientationsForWindow:), @selector(tpk_supportedInterfaceOrientationsForWindow:));
        tpk_swizzle(UIViewController.class, UIViewController.class,
            @selector(supportedInterfaceOrientations), @selector(tpk_supportedInterfaceOrientations));
        if ([UIViewController instancesRespondToSelector:@selector(prefersInterfaceOrientationLocked)])
            tpk_swizzle(UIViewController.class, UIViewController.class,
                @selector(prefersInterfaceOrientationLocked), @selector(tpk_prefersInterfaceOrientationLocked));
    });
}

static void tpk_refreshOrientationController(UIViewController *controller) API_AVAILABLE(ios(16.0)) {
    [controller setNeedsUpdateOfSupportedInterfaceOrientations];
    SEL selector = NSSelectorFromString(@"setNeedsUpdateOfPrefersInterfaceOrientationLocked");
    if ([controller respondsToSelector:selector])
        ((void (*)(id, SEL))objc_msgSend)(controller, selector);
}

static void tpk_applyOrientation(UIWindow *window, UIInterfaceOrientation target) {
    UIWindowScene *scene = window.windowScene;
    if (!scene || !tpk_orientationAppIsActive()) return;

    if (@available(iOS 16.0, *)) {
        UIViewController *root = window.rootViewController;
        UIViewController *visible = root;
        while (visible.presentedViewController.viewIfLoaded.window == window)
            visible = visible.presentedViewController;
        tpk_refreshOrientationController(root);
        if (visible != root) tpk_refreshOrientationController(visible);
        if (!s_lockMask || (target != UIInterfaceOrientationUnknown && scene.interfaceOrientation != target)) {
            UIInterfaceOrientationMask mask = s_lockMask;
            if (!mask) {
                mask = [UIApplication.sharedApplication supportedInterfaceOrientationsForWindow:window];
                if (visible) mask &= visible.supportedInterfaceOrientations;
                if (target != UIInterfaceOrientationUnknown && (mask & (1UL << target))) mask = 1UL << target;
            }
            if (!mask) return;
            UIWindowSceneGeometryPreferencesIOS *preferences = [[UIWindowSceneGeometryPreferencesIOS alloc]
                initWithInterfaceOrientations:mask];
            [scene requestGeometryUpdateWithPreferences:preferences errorHandler:nil];
        }
    } else {
        SEL setOrientation = NSSelectorFromString(@"setStatusBarOrientation:animated:");
        UIApplication *app = UIApplication.sharedApplication;
        if (target != UIInterfaceOrientationUnknown && scene.interfaceOrientation != target &&
            [app respondsToSelector:setOrientation])
            ((void (*)(id, SEL, UIInterfaceOrientation, BOOL))objc_msgSend)(app, setOrientation, target, NO);
        [UIViewController attemptRotationToDeviceOrientation];
    }
}

static void tpk_setOrientationLock(UIWindow *window, UIInterfaceOrientation target, BOOL feedback) {
    s_autoTicket++;
    if (target != UIInterfaceOrientationUnknown) {
        tpk_installOrientationHooks();
        s_autoWaitForPortrait = NO;
        s_lockedScene = window.windowScene;
        s_lockedWindow = window;
        s_lockMask = 1UL << target;
    } else {
        s_autoWaitForPortrait = feedback && (s_lockMask & UIInterfaceOrientationMaskLandscape) != 0;
        s_lockMask = 0;
        s_lockedScene = nil;
        s_lockedWindow = nil;
        s_autoSide = UIDevice.currentDevice.orientation;
    }
    tpk_applyOrientation(window, target);
    tpk_refreshPlayerOrientationButtons();
    tpk_refreshAutoOrientation();

    if (feedback) {
        BOOL locked = tpk_isOrientationLocked();
        UIView *geometry = tpk_playerOrientationGeometryView(s_orientationHost);
        UIColor *tint = locked ? [UIColor colorWithRed:0.55 green:0.25 blue:0.95 alpha:1] : UIColor.whiteColor;
        if (geometry) tpk_showPlayerGestureOverlayWithTint(geometry,
            locked ? L(@"lock_locked") : L(@"lock_unlocked"),
            locked ? @"lock.rotation" : @"lock.rotation.open", tint);
    }
}

static BOOL tpk_autoOrientationEligible(void) {
    UIWindow *window = s_orientationHost.window;
    return window && !window.hidden && tpk_orientationAppIsActive() && !tpk_isOrientationLocked() &&
        tpk_orientationLockButtonEnabled() && tpk_autoOrientationLockMode() != TPKAutoOrientationLockModeDisabled;
}

static UIInterfaceOrientation tpk_autoOrientationTarget(UIDeviceOrientation side) {
    TPKAutoOrientationLockMode mode = tpk_autoOrientationLockMode();
    if (side == UIDeviceOrientationLandscapeLeft &&
        (mode == TPKAutoOrientationLockModeLandscapeLeft || mode == TPKAutoOrientationLockModeBothLandscapes))
        return UIInterfaceOrientationLandscapeRight;
    if (side == UIDeviceOrientationLandscapeRight &&
        (mode == TPKAutoOrientationLockModeLandscapeRight || mode == TPKAutoOrientationLockModeBothLandscapes))
        return UIInterfaceOrientationLandscapeLeft;
    return UIInterfaceOrientationUnknown;
}

static void tpk_checkAutoOrientation(BOOL deviceChanged) {
    if (!tpk_autoOrientationEligible()) return;
    UIDeviceOrientation side = UIDevice.currentDevice.orientation;
    if (s_autoWaitForPortrait) {
        if (!deviceChanged || !UIDeviceOrientationIsPortrait(side)) return;
        s_autoWaitForPortrait = NO;
        s_autoSide = side;
        UIInterfaceOrientation target = side == UIDeviceOrientationPortraitUpsideDown
            ? UIInterfaceOrientationPortraitUpsideDown : UIInterfaceOrientationPortrait;
        tpk_applyOrientation(s_orientationHost.window, target);
        return;
    }
    if (!UIDeviceOrientationIsLandscape(side) && !UIDeviceOrientationIsPortrait(side)) return;
    if (side == s_autoSide) return;
    s_autoSide = side;
    NSUInteger ticket = ++s_autoTicket;
    UIInterfaceOrientation target = tpk_autoOrientationTarget(side);
    if (target == UIInterfaceOrientationUnknown) return;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 250 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
        if (ticket == s_autoTicket && UIDevice.currentDevice.orientation == side &&
            tpk_autoOrientationEligible() && tpk_autoOrientationTarget(side) == target)
            tpk_setOrientationLock(s_orientationHost.window, target, YES);
    });
}

static void tpk_refreshAutoOrientation(void) {
    BOOL observe = tpk_autoOrientationEligible();
    NSNotificationCenter *center = NSNotificationCenter.defaultCenter;
    if (observe && !s_orientationObserver) {
        [UIDevice.currentDevice beginGeneratingDeviceOrientationNotifications];
        s_orientationObserver = [center addObserverForName:UIDeviceOrientationDidChangeNotification
            object:nil queue:NSOperationQueue.mainQueue usingBlock:^(__unused NSNotification *note) {
                tpk_checkAutoOrientation(YES);
            }];
        tpk_checkAutoOrientation(NO);
    } else if (!observe && s_orientationObserver) {
        [center removeObserver:s_orientationObserver];
        s_orientationObserver = nil;
        [UIDevice.currentDevice endGeneratingDeviceOrientationNotifications];
        s_autoTicket++;
    }
}

void tpk_trackPlayerHostViewLifecycle(UIView *view) {
    if (view.window && !view.window.hidden && tpk_isPlayerTheaterHostView(view)) {
        if (view == s_orientationHost) return;
        s_orientationHost = view;
    } else if (view == s_orientationHost && !view.window) {
        s_orientationHost = nil;
    } else {
        return;
    }
    s_autoSide = UIDeviceOrientationUnknown;
    s_autoTicket++;
    tpk_refreshAutoOrientation();
    tpk_checkAutoOrientation(NO);
}

void tpk_togglePlayerOrientationLock(UIView *sender) {
    UIWindow *window = sender.window;
    if (!window.windowScene || !tpk_orientationLockButtonEnabled()) return;
    if (tpk_isOrientationLocked()) {
        tpk_setOrientationLock(tpk_orientationLockWindow(), UIInterfaceOrientationUnknown, YES);
    } else {
        UIInterfaceOrientation orientation = window.windowScene.interfaceOrientation;
        tpk_setOrientationLock(window, orientation ?: UIInterfaceOrientationPortrait, YES);
    }
}

void tpk_setOrientationLockButtonEnabled(BOOL enabled) {
    [NSUserDefaults.standardUserDefaults setBool:enabled forKey:kTPKOrientationLockButtonEnabled];
    dispatch_async(dispatch_get_main_queue(), ^{
        tpk_swizzle_orientation_lock();
        if (!tpk_orientationLockButtonEnabled() && s_lockMask) {
            tpk_setOrientationLock(tpk_orientationLockWindow(), UIInterfaceOrientationUnknown, NO);
        } else {
            tpk_refreshPlayerOrientationButtons();
            tpk_refreshAutoOrientation();
        }
    });
}

void tpk_setAutoOrientationLockMode(TPKAutoOrientationLockMode mode) {
    [NSUserDefaults.standardUserDefaults setInteger:tpk_normalizedAutoOrientationMode(mode)
                                             forKey:kTPKAutoOrientationLockMode];
    dispatch_async(dispatch_get_main_queue(), ^{
        s_autoTicket++;
        s_autoWaitForPortrait = NO;
        s_autoSide = UIDeviceOrientationUnknown;
        tpk_refreshAutoOrientation();
        tpk_checkAutoOrientation(NO);
    });
}

void tpk_swizzle_orientation_lock(void) {
    if (!tpk_orientationLockButtonEnabled()) return;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSNotificationCenter *center = NSNotificationCenter.defaultCenter;
        NSOperationQueue *queue = NSOperationQueue.mainQueue;
        [center addObserverForName:UIApplicationWillResignActiveNotification object:nil queue:queue
            usingBlock:^(__unused NSNotification *note) {
                s_orientationSuspended = YES;
                tpk_refreshAutoOrientation();
            }];
        [center addObserverForName:UIApplicationDidBecomeActiveNotification object:nil queue:queue
            usingBlock:^(__unused NSNotification *note) {
                s_orientationSuspended = NO;
                tpk_refreshAutoOrientation();
                if (tpk_isOrientationLocked()) tpk_applyOrientation(tpk_orientationLockWindow(), UIInterfaceOrientationUnknown);
            }];
    });
}
