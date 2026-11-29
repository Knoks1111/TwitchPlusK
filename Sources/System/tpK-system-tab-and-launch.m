#import "System/tpK-system-tab-and-launch.h"
#import "Core/tpK-core-manager.h"
#import <CoreFoundation/CoreFoundation.h>
#import <objc/message.h>
#import <objc/runtime.h>
#import <math.h>

static NSString *const kTPKTabKeyPrefix = @"tpk_tab_hidden_";
static NSString *const kTPKTabOrderKey = @"tpk_tab_order";
static NSString *const kTPKTabLiquidGlassKey = @"tpk_tab_liquid_glass";
static NSString *const TPKLaunchDestinationKey = @"tpk_launch_destination";
static TPKLaunchDestination TPKNativeLaunchDestination;
static char TPKHomeFeedSurfaceKey;

TPKLaunchDestination tpk_launchDestination(void) {
    tpk_registerTabVisibilityDefaults();
    NSInteger value = [NSUserDefaults.standardUserDefaults integerForKey:TPKLaunchDestinationKey];
    if (value <= TPKLaunchDestinationDefault || value > TPKLaunchDestinationProfile)
        return TPKLaunchDestinationHomeLive;
    return (TPKLaunchDestination)value;
}

void tpk_setLaunchDestination(TPKLaunchDestination destination) {
    if (destination <= TPKLaunchDestinationDefault || destination > TPKLaunchDestinationProfile)
        destination = TPKLaunchDestinationHomeLive;
    [NSUserDefaults.standardUserDefaults setInteger:destination forKey:TPKLaunchDestinationKey];
}

NSInteger tpk_launchDestinationTab(TPKLaunchDestination destination) {
    switch (destination) {
        case TPKLaunchDestinationHomeFollowing:
        case TPKLaunchDestinationHomeLive:
        case TPKLaunchDestinationHomeClips:
            return TPKTabItemHome;
        case TPKLaunchDestinationBrowseCategories:
        case TPKLaunchDestinationBrowseLiveChannels:
            return TPKTabItemExplore;
        case TPKLaunchDestinationActivity:
            return TPKTabItemActivity;
        case TPKLaunchDestinationProfile:
            return TPKTabItemProfile;
        case TPKLaunchDestinationDefault:
            break;
    }
    return -1;
}

BOOL tpk_tabLiquidGlassAvailable(void) {
    return NSProcessInfo.processInfo.operatingSystemVersion.majorVersion >= 26;
}

BOOL tpk_tabLiquidGlassEnabled(void) {
    return [NSUserDefaults.standardUserDefaults boolForKey:kTPKTabLiquidGlassKey];
}

void tpk_setTabLiquidGlassEnabled(BOOL enabled) {
    [NSUserDefaults.standardUserDefaults setBool:enabled forKey:kTPKTabLiquidGlassKey];
}

void tpk_applyTabLiquidGlassAtLaunch(void) {
    if (!tpk_tabLiquidGlassAvailable() || !tpk_tabLiquidGlassEnabled()) return;

    @try {
        NSString *key = @"UIDesignRequiresCompatibility";
        id info = (__bridge id)CFBundleGetInfoDictionary(CFBundleGetMainBundle());
        if ([info isKindOfClass:NSMutableDictionary.class]) {
            [(NSMutableDictionary *)info setObject:@NO forKey:key];
            if ([[NSBundle.mainBundle objectForInfoDictionaryKey:key] isEqual:@NO]) return;
        }
        NSLog(@"[TwitchPlusK] Unable to set Liquid Glass bundle compatibility.");
    } @catch (NSException *exception) {
        NSLog(@"[TwitchPlusK] Liquid Glass bundle update failed: %@", exception.name);
    }
}

static size_t TPKTabNormalizeOrder(const NSInteger *input, size_t count, NSInteger *output) {
    BOOL seen[TPK_TAB_ITEM_COUNT] = {0};
    size_t used = 0;
    for (size_t i = 0; i < count; i++) {
        NSInteger item = input[i];
        if (item < 0 || item >= TPK_TAB_ITEM_COUNT || seen[item]) continue;
        seen[item] = YES;
        output[used++] = item;
    }
    for (NSInteger item = 0; item < TPK_TAB_ITEM_COUNT; item++)
        if (!seen[item]) output[used++] = item;
    return used;
}

static NSUInteger TPKTabVisibleIndex(const NSInteger *order, size_t count, unsigned hidden, NSUInteger stockIndex) {
    if (stockIndex >= TPK_TAB_ITEM_COUNT || (hidden & (1U << stockIndex))) return NSNotFound;
    NSUInteger index = 0;
    for (size_t i = 0; i < count; i++) {
        NSInteger item = order[i];
        if (item < 0 || item >= TPK_TAB_ITEM_COUNT || (hidden & (1U << item))) continue;
        if ((NSUInteger)item == stockIndex) return index;
        index++;
    }
    return NSNotFound;
}

static NSArray<NSNumber *> *TPKTabNormalizedOrder(id value) {
    NSArray *raw = [value isKindOfClass:NSArray.class] ? value : @[];
    NSMutableData *data = [NSMutableData dataWithLength:raw.count * sizeof(NSInteger)];
    NSInteger *input = data.mutableBytes;
    for (NSUInteger i = 0; i < raw.count; i++) {
        id item = raw[i];
        input[i] = [item isKindOfClass:NSNumber.class] && isfinite([item doubleValue]) &&
                   [item doubleValue] == [item integerValue] ? [item integerValue] : -1;
    }
    NSInteger output[TPK_TAB_ITEM_COUNT];
    size_t count = TPKTabNormalizeOrder(input, raw.count, output);
    NSMutableArray *order = [NSMutableArray arrayWithCapacity:count];
    for (size_t i = 0; i < count; i++) [order addObject:@(output[i])];
    return order;
}

NSArray<NSNumber *> *tpk_tabItemOrder(void) {
    return TPKTabNormalizedOrder([NSUserDefaults.standardUserDefaults objectForKey:kTPKTabOrderKey]);
}

void tpk_setTabItemOrder(NSArray<NSNumber *> *order) {
    [NSUserDefaults.standardUserDefaults setObject:TPKTabNormalizedOrder(order) forKey:kTPKTabOrderKey];
}

static NSString *TPKTabKey(TPKTabItem item) {
    return [kTPKTabKeyPrefix stringByAppendingFormat:@"%ld", (long)item];
}

void tpk_registerTabVisibilityDefaults(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSMutableDictionary *defaults = [NSMutableDictionary dictionary];
        for (TPKTabItem item = 0; item < TPK_TAB_ITEM_COUNT; item++) {
            defaults[TPKTabKey(item)] = @NO;
        }
        defaults[TPKLaunchDestinationKey] = @(TPKLaunchDestinationHomeLive);
        [NSUserDefaults.standardUserDefaults registerDefaults:defaults];
    });
}

BOOL tpk_tabItemHidden(TPKTabItem item) {
    if (item < 0 || item >= TPK_TAB_ITEM_COUNT) return NO;
    tpk_registerTabVisibilityDefaults();
    return [NSUserDefaults.standardUserDefaults boolForKey:TPKTabKey(item)];
}

void tpk_setTabItemHidden(TPKTabItem item, BOOL hidden) {
    if (item < 0 || item >= TPK_TAB_ITEM_COUNT) return;
    tpk_registerTabVisibilityDefaults();
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    if (hidden) {
        [defaults setBool:YES forKey:TPKTabKey(item)];
    } else {
        // Clé absente = aucune préférence.
        [defaults removeObjectForKey:TPKTabKey(item)];
    }
}

NSInteger tpk_tabVisibleCount(void) {
    NSInteger visible = 0;
    for (TPKTabItem item = 0; item < TPK_TAB_ITEM_COUNT; item++) {
        if (!tpk_tabItemHidden(item)) visible++;
    }
    return visible;
}

// Index d'origine → index réel.
NSUInteger tpk_tabVisibilityIndexForStockIndex(NSUInteger stockIndex) {
    NSInteger order[TPK_TAB_ITEM_COUNT];
    NSArray<NSNumber *> *items = tpk_tabItemOrder();
    unsigned hidden = 0;
    for (NSUInteger i = 0; i < TPK_TAB_ITEM_COUNT; i++) {
        order[i] = items[i].integerValue;
        if (tpk_tabItemHidden((TPKTabItem)i)) hidden |= 1U << i;
    }
    return TPKTabVisibleIndex(order, TPK_TAB_ITEM_COUNT, hidden, stockIndex);
}

// Contrôleurs d'origine (Twitch).
static NSArray<UIViewController *> *s_stockControllers = nil;
static BOOL TPKTabApplying;

static BOOL TPKTabVisibilityAnythingHidden(void) {
    for (TPKTabItem item = 0; item < TPK_TAB_ITEM_COUNT; item++) {
        if (tpk_tabItemHidden(item)) return YES;
    }
    return NO;
}

// Référence sans les onglets masqués.
static NSArray<UIViewController *> *TPKDesiredControllers(void) {
    if (!s_stockControllers.count) return @[];
    NSMutableArray<UIViewController *> *desired = [NSMutableArray array];
    for (NSNumber *raw in tpk_tabItemOrder()) {
        NSUInteger i = raw.unsignedIntegerValue;
        if (i < s_stockControllers.count && !tpk_tabItemHidden((TPKTabItem)i))
            [desired addObject:s_stockControllers[i]];
    }
    return desired;
}

// Liste incomplète : intacte.
static NSArray<UIViewController *> *TPKFilterStockControllers(
    NSArray<UIViewController *> *incoming) {
    if (TPKTabApplying || incoming.count != TPK_TAB_ITEM_COUNT) return incoming;
    if (s_stockControllers.count && [incoming isEqualToArray:TPKDesiredControllers()]) return incoming;

    // Nouvelle référence.
    s_stockControllers = [incoming copy];

    NSArray<UIViewController *> *desired = TPKDesiredControllers();
    return desired.count ? desired : incoming;   // jamais zéro onglet
}

// Barre déjà réduite par le masquage ?
static BOOL TPKIsManagedTabBar(UITabBarController *controller) {
    if (!TPKTabVisibilityAnythingHidden()) return NO;
    NSUInteger count = controller.viewControllers.count;
    return count > 0 && count == (NSUInteger)tpk_tabVisibleCount();
}

@interface TPKTabVisibilityHooks : NSObject
- (void)tpk_setViewControllers:(NSArray<UIViewController *> *)viewControllers;
- (void)tpk_setViewControllers:(NSArray<UIViewController *> *)viewControllers
                       animated:(BOOL)animated;
- (void)tpk_setSelectedIndex:(NSUInteger)selectedIndex;
- (void)tpk_setSelectedViewController:(UIViewController *)viewController;
- (void)tpk_tabBarViewDidLayoutSubviews;
- (void)tpk_homeFeedDidLayoutSubviews;
- (UIView *)tpk_launchViewWithModuleName:(NSString *)moduleName initialProperties:(NSDictionary *)properties;
- (void)tpk_launchTabBarViewDidAppear:(BOOL)animated;
- (void)tpk_launchBrowseViewDidAppear:(BOOL)animated;
@end

@implementation TPKTabVisibilityHooks

- (void)tpk_setViewControllers:(NSArray<UIViewController *> *)viewControllers {
    [self tpk_setViewControllers:TPKFilterStockControllers(viewControllers)];
}

- (void)tpk_setViewControllers:(NSArray<UIViewController *> *)viewControllers
                       animated:(BOOL)animated {
    [self tpk_setViewControllers:TPKFilterStockControllers(viewControllers)
                         animated:animated];
}

// Index hors liste filtrée : vient de l'ordre d'origine, à traduire.
- (void)tpk_setSelectedIndex:(NSUInteger)selectedIndex {
    UITabBarController *controller = (UITabBarController *)self;
    NSUInteger visible = controller.viewControllers.count;

    if (TPKIsManagedTabBar(controller) && selectedIndex >= visible) {
        NSUInteger translated = tpk_tabVisibilityIndexForStockIndex(selectedIndex);
        if (translated != NSNotFound && translated < visible) {
            [self tpk_setSelectedIndex:translated];
            return;
        }
        // Masqué : ignorer.
        return;
    }
    [self tpk_setSelectedIndex:selectedIndex];
}

// Contrôleur absent de la barre : ignorer.
- (void)tpk_setSelectedViewController:(UIViewController *)viewController {
    UITabBarController *controller = (UITabBarController *)self;
    NSArray<UIViewController *> *list = controller.viewControllers;
    BOOL inList = list.count &&
        [list indexOfObjectIdenticalTo:viewController] != NSNotFound;

    if (viewController && !inList && TPKTabVisibilityAnythingHidden()) return;
    [self tpk_setSelectedViewController:viewController];
}

- (void)tpk_tabBarViewDidLayoutSubviews {
    [self tpk_tabBarViewDidLayoutSubviews];
    tpk_tabVisibilityApply((UITabBarController *)self);
}

- (void)tpk_homeFeedDidLayoutSubviews {
    [self tpk_homeFeedDidLayoutSubviews];
    UIViewController *controller = (UIViewController *)self;
    UIView *container = controller.viewIfLoaded;
    UITabBar *bar = controller.tabBarController.tabBar;
    if (!container.window || bar.window != container.window || bar.hidden) return;

    CGRect bounds = container.bounds;
    CGFloat bottom = container.safeAreaInsets.bottom;
    if (bottom <= 0 || bottom >= CGRectGetHeight(bounds)) return;
    CGRect clipped = bounds;
    clipped.size.height -= bottom;
    CGRect barFrame = [bar convertRect:bar.bounds toView:container];
    CGRect gap = CGRectMake(CGRectGetMinX(bounds), CGRectGetMaxY(clipped),
                            CGRectGetWidth(bounds), bottom);
    if (!CGRectIntersectsRect(barFrame, gap)) return;

    for (UIView *surface in container.subviews) {
        if (objc_getAssociatedObject(surface, &TPKHomeFeedSurfaceKey) &&
            CGRectEqualToRect(surface.frame, clipped)) {
            surface.frame = bounds;
            break;
        }
    }
}

- (UIView *)tpk_launchViewWithModuleName:(NSString *)moduleName initialProperties:(NSDictionary *)properties {
    if (![moduleName isEqualToString:@"TwitchRNDiscoveryFeed"] || ![properties isKindOfClass:NSDictionary.class])
        return [self tpk_launchViewWithModuleName:moduleName initialProperties:properties];

    __block NSDictionary *initialProperties = properties;
    static dispatch_once_t firstHome;
    dispatch_once(&firstHome, ^{
        if (![properties[@"isAppLaunchDestination"] isEqual:@YES] ||
            [properties[@"isFromDeeplink"] isEqual:@YES] ||
            tpk_tabVisibilityIndexForStockIndex(TPKTabItemHome) == NSNotFound) return;
        for (NSString *key in @[@"subfeedSlug", @"clipSlug", @"seedClipSlug"]) {
            id value = properties[key];
            if ([value isKindOfClass:NSString.class] && [value length]) return;
        }

        NSString *tab;
        switch (tpk_launchDestination()) {
            case TPKLaunchDestinationHomeFollowing: tab = @"following"; break;
            case TPKLaunchDestinationHomeLive:      tab = @"live"; break;
            case TPKLaunchDestinationHomeClips:     tab = @"clips"; break;
            default: return;
        }
        NSMutableDictionary *updated = [properties mutableCopy];
        updated[@"subfeedTab"] = tab;
        initialProperties = updated;
    });
    UIView *surface = [self tpk_launchViewWithModuleName:moduleName initialProperties:initialProperties];
    if (surface && tpk_tabLiquidGlassAvailable() && tpk_tabLiquidGlassEnabled())
        objc_setAssociatedObject(surface, &TPKHomeFeedSurfaceKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    return surface;
}

- (void)tpk_launchTabBarViewDidAppear:(BOOL)animated {
    [self tpk_launchTabBarViewDidAppear:animated];
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSInteger tab = tpk_launchDestinationTab(TPKNativeLaunchDestination);
        if (tab < 0 || tab == TPKTabItemHome) return;
        NSUInteger index = tpk_tabVisibilityIndexForStockIndex((NSUInteger)tab);
        UITabBarController *controller = (UITabBarController *)self;
        if (index != NSNotFound && index < controller.viewControllers.count)
            controller.selectedIndex = index;
    });
}

- (void)tpk_launchBrowseViewDidAppear:(BOOL)animated {
    [self tpk_launchBrowseViewDidAppear:animated];
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        if (TPKNativeLaunchDestination != TPKLaunchDestinationBrowseCategories &&
            TPKNativeLaunchDestination != TPKLaunchDestinationBrowseLiveChannels) return;
        SEL select = NSSelectorFromString(@"selectViewControllerAtIndex:animated:");
        if ([self respondsToSelector:select])
            ((void (*)(id, SEL, NSInteger, BOOL))objc_msgSend)(self, select,
                TPKNativeLaunchDestination == TPKLaunchDestinationBrowseLiveChannels ? 1 : 0, NO);
    });
}

@end

// Fige l'implémentation héritée avant swizzle.
static void TPKTabPinOriginalMethod(Class target, SEL selector) {
    Method method = class_getInstanceMethod(target, selector);
    if (!method) return;
    class_addMethod(target, selector, method_getImplementation(method),
                    method_getTypeEncoding(method));
}

static BOOL TPKTabSelectionHooksInstalled = NO;
static BOOL TPKTabFilterHooksInstalled = NO;
static BOOL TPKTabLayoutHookInstalled = NO;
static BOOL TPKHomeRootHookInstalled, TPKLaunchTabHookInstalled, TPKBrowseLaunchHookInstalled;
static BOOL TPKHomeFeedLayoutHookInstalled;

static BOOL TPKTabInstallHook(Class target, SEL original, SEL replacement) {
    if (!class_getInstanceMethod(target, original)) return NO;
    TPKTabPinOriginalMethod(target, original);
    tpk_swizzle(target, TPKTabVisibilityHooks.class, original, replacement);
    return YES;
}

void tpk_installTabAndLaunchHooks(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{ TPKNativeLaunchDestination = tpk_launchDestination(); });
    @synchronized (NSObject.class) {
        Class target = NSClassFromString(@"_TtC6Twitch16TabBarController");
        if (!TPKHomeRootHookInstalled)
            TPKHomeRootHookInstalled = TPKTabInstallHook(NSClassFromString(@"RCTRootViewFactory"),
                @selector(viewWithModuleName:initialProperties:), @selector(tpk_launchViewWithModuleName:initialProperties:));
        if (!TPKHomeFeedLayoutHookInstalled && tpk_tabLiquidGlassAvailable() && tpk_tabLiquidGlassEnabled())
            TPKHomeFeedLayoutHookInstalled = TPKTabInstallHook(NSClassFromString(@"Twitch.TwitchRNDiscoveryFeedViewController"),
                @selector(viewDidLayoutSubviews), @selector(tpk_homeFeedDidLayoutSubviews));
        if (!TPKLaunchTabHookInstalled)
            TPKLaunchTabHookInstalled = TPKTabInstallHook(target,
                @selector(viewDidAppear:), @selector(tpk_launchTabBarViewDidAppear:));
        if (!TPKBrowseLaunchHookInstalled)
            TPKBrowseLaunchHookInstalled = TPKTabInstallHook(NSClassFromString(@"_TtC6Twitch20BrowseViewController"),
                @selector(viewDidAppear:), @selector(tpk_launchBrowseViewDidAppear:));

        if (!TPKTabSelectionHooksInstalled) {
            TPKTabSelectionHooksInstalled = YES;
            TPKTabPinOriginalMethod(UITabBarController.class,
                                     @selector(setSelectedIndex:));
            TPKTabPinOriginalMethod(UITabBarController.class,
                                     @selector(setSelectedViewController:));
            tpk_swizzle(UITabBarController.class, TPKTabVisibilityHooks.class,
                         @selector(setSelectedIndex:),
                         @selector(tpk_setSelectedIndex:));
            tpk_swizzle(UITabBarController.class, TPKTabVisibilityHooks.class,
                         @selector(setSelectedViewController:),
                         @selector(tpk_setSelectedViewController:));
        }

        if (!target) return;
        if (!TPKTabLayoutHookInstalled)
            TPKTabLayoutHookInstalled = TPKTabInstallHook(target,
                @selector(viewDidLayoutSubviews), @selector(tpk_tabBarViewDidLayoutSubviews));
        if (TPKTabFilterHooksInstalled) return;
        TPKTabFilterHooksInstalled = YES;

        TPKTabPinOriginalMethod(target, @selector(setViewControllers:));
        TPKTabPinOriginalMethod(target, @selector(setViewControllers:animated:));
        tpk_swizzle(target, TPKTabVisibilityHooks.class,
                     @selector(setViewControllers:),
                     @selector(tpk_setViewControllers:));
        tpk_swizzle(target, TPKTabVisibilityHooks.class,
                     @selector(setViewControllers:animated:),
                     @selector(tpk_setViewControllers:animated:));
    }
}

void tpk_tabVisibilityApply(UITabBarController *controller) {
    if (![controller isKindOfClass:UITabBarController.class]) return;

    NSArray<UIViewController *> *current = controller.viewControllers;
    if (!current.count) return;

    // Barre complète = nouvelle référence.
    if (current.count == TPK_TAB_ITEM_COUNT) {
        BOOL sameControllers = s_stockControllers.count == current.count;
        for (UIViewController *candidate in current)
            if ([s_stockControllers indexOfObjectIdenticalTo:candidate] == NSNotFound) sameControllers = NO;
        if (!sameControllers) s_stockControllers = [current copy];
    }
    if (!s_stockControllers.count) return;

    NSArray<UIViewController *> *desired = TPKDesiredControllers();
    if (!desired.count || [current isEqualToArray:desired]) return;

    // Barre inconnue : ne rien toucher.
    BOOL recognised = NO;
    for (UIViewController *candidate in current) {
        if ([s_stockControllers indexOfObjectIdenticalTo:candidate] != NSNotFound) {
            recognised = YES;
            break;
        }
    }
    if (!recognised) return;

    // La sélection suit le contrôleur, pas l'index.
    UIViewController *selected = controller.selectedViewController;
    TPKTabApplying = YES;
    controller.viewControllers = desired;
    TPKTabApplying = NO;
    NSUInteger index = selected ? [desired indexOfObjectIdenticalTo:selected] : NSNotFound;
    controller.selectedIndex = (index == NSNotFound) ? 0 : index;
}

// Barre principale, même sous un écran présenté.
static UITabBarController *TPKFindTabBarController(UIViewController *root) {
    if (!root) return nil;

    if ([root isKindOfClass:UITabBarController.class]) {
        Class twitchClass = NSClassFromString(@"_TtC6Twitch16TabBarController");
        if (!twitchClass || [root isKindOfClass:twitchClass]) {
            return (UITabBarController *)root;
        }
    }

    UITabBarController *found = TPKFindTabBarController(root.presentedViewController);
    if (found) return found;
    for (UIViewController *child in root.childViewControllers) {
        found = TPKFindTabBarController(child);
        if (found) return found;
    }
    return nil;
}

void tpk_tabVisibilityApplyNow(void) {
    for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
        if (![scene isKindOfClass:UIWindowScene.class]) continue;
        for (UIWindow *window in ((UIWindowScene *)scene).windows) {
            UITabBarController *controller =
                TPKFindTabBarController(window.rootViewController);
            if (controller) {
                tpk_tabVisibilityApply(controller);
                return;
            }
        }
    }
}
