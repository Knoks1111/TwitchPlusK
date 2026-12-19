#import "System/tpK-system-default-quality.h"
#import "Core/tpK-core-manager.h"
#import <UIKit/UIKit.h>
#import <Network/Network.h>
#import <objc/runtime.h>
#import <objc/message.h>
#import <stdatomic.h>
#import <math.h>

static NSString *const kTPKDefaultQualityKey = @"tpk_default_quality";
static NSString *const kTPKDefaultQualityCellularKey = @"tpk_default_quality_cellular";
static atomic_bool s_onCellular;
static BOOL s_settingQuality;

NSInteger TPKDefaultQuality(void) {
    return [NSUserDefaults.standardUserDefaults integerForKey:kTPKDefaultQualityKey];
}

void TPKSetDefaultQuality(NSInteger value) {
    [NSUserDefaults.standardUserDefaults setInteger:value forKey:kTPKDefaultQualityKey];
}

NSInteger TPKDefaultQualityCellular(void) {
    return [NSUserDefaults.standardUserDefaults integerForKey:kTPKDefaultQualityCellularKey];
}

void TPKSetDefaultQualityCellular(NSInteger value) {
    [NSUserDefaults.standardUserDefaults setInteger:value forKey:kTPKDefaultQualityCellularKey];
}

static void tpk_dqLog(NSString *format, ...) {
    va_list args;
    va_start(args, format);
    NSString *message = [[NSString alloc] initWithFormat:format arguments:args];
    va_end(args);
    [[TPKManager sharedManager] log:@"[Chat] default quality: %@", message];
}

static NSInteger tpk_dqWantedQuality(void) {
    if (atomic_load(&s_onCellular)) {
        NSInteger cellular = TPKDefaultQualityCellular();
        if (cellular == TPKDefaultQualityValueCellularTwitch) return 0;
        if (cellular != 0) return cellular;
    }
    return TPKDefaultQuality();
}

static id tpk_dqGet(id object, SEL selector) {
    if (!object || ![object respondsToSelector:selector]) return nil;
    return ((id (*)(id, SEL))objc_msgSend)(object, selector);
}

static BOOL tpk_dqBool(id object, SEL selector) {
    if (!object || ![object respondsToSelector:selector]) return NO;
    Method method = class_getInstanceMethod(object_getClass(object), selector);
    if (!method) return NO;
    char type[8] = {0};
    method_getReturnType(method, type, sizeof(type));
    if (type[0] == 'B') return ((BOOL (*)(id, SEL))objc_msgSend)(object, selector);
    if (type[0] == 'c') return ((char (*)(id, SEL))objc_msgSend)(object, selector) != 0;
    return NO;
}

static double tpk_dqNumber(id object, SEL selector) {
    if (!object || ![object respondsToSelector:selector]) return 0;
    Method method = class_getInstanceMethod(object_getClass(object), selector);
    if (!method) return 0;
    char type[8] = {0};
    method_getReturnType(method, type, sizeof(type));
    if (type[0] == 'f') return ((float (*)(id, SEL))objc_msgSend)(object, selector);
    if (type[0] == 'd') return ((double (*)(id, SEL))objc_msgSend)(object, selector);
    if (type[0] == 'q' || type[0] == 'l') return (double)((long long (*)(id, SEL))objc_msgSend)(object, selector);
    if (type[0] == 'Q' || type[0] == 'L') return (double)((unsigned long long (*)(id, SEL))objc_msgSend)(object, selector);
    if (type[0] == 'i') return (double)((int (*)(id, SEL))objc_msgSend)(object, selector);
    return 0;
}

static NSString *tpk_dqQualityName(id quality) {
    if ([quality isKindOfClass:NSString.class]) return quality;
    id name = tpk_dqGet(quality, @selector(name));
    return [name isKindOfClass:NSString.class] ? name : nil;
}

static NSArray *tpk_dqQualities(id player) {
    id qualities = tpk_dqGet(player, @selector(qualities));
    return [qualities isKindOfClass:NSArray.class] ? qualities : nil;
}

static NSString *tpk_dqGroupKey(id group) {
    if (!group) return nil;
    if ([group isKindOfClass:NSString.class]) return group;
    static const char *names[] = {"name", "identifier", "groupId", "groupID", "sourceGroup", "rawValue", "value"};
    for (size_t i = 0; i < sizeof(names) / sizeof(names[0]); i++) {
        SEL selector = sel_registerName(names[i]);
        Method method = class_getInstanceMethod(object_getClass(group), selector);
        if (!method) continue;
        char type[8] = {0};
        method_getReturnType(method, type, sizeof(type));
        if (type[0] != '@') continue;
        id value = ((id (*)(id, SEL))method_getImplementation(method))(group, selector);
        if ([value isKindOfClass:NSString.class]) return value;
    }
    return nil;
}

static BOOL tpk_dqInGroup(id quality, NSString *group) {
    if (!group.length) return YES;
    id groups = tpk_dqGet(quality, @selector(sourceGroups));
    if (![groups isKindOfClass:NSArray.class] || ![groups count]) return YES;
    for (id item in groups) {
        if ([tpk_dqGroupKey(item) isEqualToString:group]) return YES;
    }
    return NO;
}

static NSInteger tpk_dqQualityLines(id quality) {
    return tpk_dqQualityName(quality).integerValue;
}

static id tpk_dqPickQuality(id player, NSInteger wanted) {
    NSString *group = tpk_dqGroupKey(tpk_dqGet(player, @selector(sourceGroup)));
    id best = nil;
    id lowest = nil;
    double bestLines = 0, lowestLines = 0, bestBitrate = 0, lowestBitrate = 0, bestRate = 0;
    for (id quality in tpk_dqQualities(player)) {
        NSInteger lines = tpk_dqQualityLines(quality);
        if (lines <= 0) continue;
        if (!tpk_dqInGroup(quality, group)) continue;
        double bitrate = tpk_dqNumber(quality, @selector(bitrate));
        double framerate = tpk_dqNumber(quality, @selector(framerate));
        if (!lowest || lines < lowestLines || (lines == lowestLines && bitrate < lowestBitrate)) {
            lowest = quality;
            lowestLines = lines;
            lowestBitrate = bitrate;
        }
        if (lines > wanted) continue;
        if (!best || lines > bestLines ||
            (lines == bestLines && (framerate > bestRate + 1 || (fabs(framerate - bestRate) <= 1 && bitrate > bestBitrate)))) {
            best = quality;
            bestLines = lines;
            bestBitrate = bitrate;
            bestRate = framerate;
        }
    }
    return best ?: lowest;
}

static NSString *tpk_dqStreamURL(id view) {
    id url = tpk_dqGet(view, @selector(streamUrl));
    if ([url isKindOfClass:NSURL.class]) return ((NSURL *)url).absoluteString;
    return [url isKindOfClass:NSString.class] ? url : nil;
}

static NSString *tpk_dqContentKey(NSString *url) {
    NSString *path = [NSURL URLWithString:url ?: @""].path.lowercaseString;
    if (![path hasSuffix:@".m3u8"]) return nil;
    NSString *last = path.lastPathComponent.stringByDeletingPathExtension;
    if ([path containsString:@"/vod/"]) return [@"vod/" stringByAppendingString:last];
    if ([path containsString:@"/channel/hls/"]) return [@"channel/" stringByAppendingString:last];
    return nil;
}

static BOOL tpk_dqViewIsPreview(id view) {
    if (!tpk_dqBool(view, @selector(ownsMediaSession))) return YES;
    return tpk_dqBool(view, @selector(qualityCapEnabled));
}

static NSString *tpk_dqQualitySummary(id player) {
    NSMutableArray *names = [NSMutableArray array];
    for (id quality in tpk_dqQualities(player)) {
        NSString *name = tpk_dqQualityName(quality);
        if (name.length) [names addObject:name];
    }
    return [names componentsJoinedByString:@","];
}

static Class tpk_dqPlayerViewClass(void) {
    static Class cls;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ cls = NSClassFromString(@"IVSPlayerView"); });
    return cls;
}

static id tpk_dqPlayerInView(UIView *view, int depth) {
    Class cls = tpk_dqPlayerViewClass();
    if (cls && [view isKindOfClass:cls]) return tpk_dqGet(view, @selector(player));
    if (depth <= 0) return nil;
    for (UIView *subview in view.subviews) {
        id player = tpk_dqPlayerInView(subview, depth - 1);
        if (player) return player;
    }
    return nil;
}

static NSHashTable<UIView *> *tpk_dqViews(void) {
    static NSHashTable *views;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ views = [NSHashTable weakObjectsHashTable]; });
    return views;
}

@interface TPKDefaultQualityState : NSObject
@property (atomic) BOOL loading;
@property (nonatomic, weak) id view;
@property (nonatomic, copy) NSString *url;
@property (nonatomic, copy) NSString *content;
@property (nonatomic) CFAbsoluteTime appliedAt;
@property (nonatomic) BOOL manual;
@property (nonatomic) NSInteger manualLines;
@property (nonatomic) NSInteger reapplies;
@end

@implementation TPKDefaultQualityState
@end

static char kTPKDefaultQualityStateKey;

static TPKDefaultQualityState *tpk_dqState(id player) {
    @synchronized (player) {
        TPKDefaultQualityState *state = objc_getAssociatedObject(player, &kTPKDefaultQualityStateKey);
        if (!state) {
            state = [TPKDefaultQualityState new];
            objc_setAssociatedObject(player, &kTPKDefaultQualityStateKey, state, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
        return state;
    }
}

static BOOL tpk_dqSetViewQuality(id view, NSString *name) {
    SEL selector = @selector(setQuality:);
    Method method = class_getInstanceMethod(object_getClass(view), selector);
    if (!method) return NO;
    char type[8] = {0};
    method_getArgumentType(method, 2, type, sizeof(type));
    if (type[0] != '@') return NO;
    s_settingQuality = YES;
    ((void (*)(id, SEL, id))objc_msgSend)(view, selector, name);
    s_settingQuality = NO;
    return YES;
}

static void tpk_dqApply(id view, id player, NSString *reason) {
    if (!view || !player) return;
    NSInteger wanted = tpk_dqWantedQuality();
    if (!wanted || tpk_dqViewIsPreview(view)) return;
    TPKDefaultQualityState *state = tpk_dqState(player);
    NSString *url = tpk_dqStreamURL(view);
    NSString *content = tpk_dqContentKey(url);
    if (state.loading || !content.length || !tpk_dqQualities(player).count) return;
    BOOL sameView = state.view == view;
    if (!sameView || ![state.content isEqualToString:content]) {
        state.manual = NO;
        state.manualLines = 0;
    }
    if (!sameView) state.content = content;
    state.view = view;
    state.url = url ?: @"";
    state.reapplies = 0;
    state.appliedAt = CFAbsoluteTimeGetCurrent();
    NSInteger target = state.manual ? state.manualLines : wanted;
    if (target <= 0) return;
    id quality = tpk_dqPickQuality(player, target);
    NSString *name = tpk_dqQualityName(quality);
    if (!name.length) return;
    BOOL autoMode = tpk_dqBool(player, @selector(autoQualityMode));
    NSString *current = tpk_dqQualityName(tpk_dqGet(player, @selector(quality)));
    if (autoMode || ![current isEqualToString:name]) tpk_dqSetViewQuality(view, name);
    tpk_dqLog(@"%@ (%@), offers %@", name, reason, tpk_dqQualitySummary(player));
}

static void tpk_dqChangedElsewhere(id player, NSString *name) {
    if (!NSThread.isMainThread) {
        dispatch_async(dispatch_get_main_queue(), ^{ tpk_dqChangedElsewhere(player, name); });
        return;
    }
    TPKDefaultQualityState *state = tpk_dqState(player);
    if (!state.url.length || state.loading || !tpk_dqWantedQuality()) return;
    if (CFAbsoluteTimeGetCurrent() - state.appliedAt >= 3.0) {
        id view = state.view;
        if (![view isKindOfClass:UIView.class] || !((UIView *)view).window) return;
        state.manual = YES;
        state.manualLines = name.integerValue;
        tpk_dqLog(@"%@ picked by hand", name);
        return;
    }
    if (state.reapplies >= 3) return;
    state.reapplies++;
    __weak id weakView = state.view;
    dispatch_async(dispatch_get_main_queue(), ^{
        id view = weakView;
        if (!view || state.loading) return;
        NSString *url = tpk_dqStreamURL(view);
        if ([state.url isEqualToString:url ?: @""]) tpk_dqApply(view, player, @"reapply");
    });
}

static void tpk_dqViewChanged(id view) {
    if (!view) return;
    if (!NSThread.isMainThread) {
        dispatch_async(dispatch_get_main_queue(), ^{ tpk_dqViewChanged(view); });
        return;
    }
    [tpk_dqViews() addObject:view];
    __weak id weakView = view;
    dispatch_async(dispatch_get_main_queue(), ^{
        id current = weakView;
        if (!current) return;
        id player = tpk_dqPlayerInView(current, 5);
        if (player) tpk_dqApply(current, player, @"opened");
    });
}

static void tpk_dqPlayerReady(id player) {
    if (!tpk_dqWantedQuality()) return;
    dispatch_async(dispatch_get_main_queue(), ^{
        for (UIView *view in tpk_dqViews().allObjects) {
            if (tpk_dqPlayerInView(view, 5) == player) tpk_dqApply(view, player, @"opened");
        }
    });
}

static IMP s_origLoad, s_origLoadConfig, s_origLoadSource, s_origLoadSourceConfig;
static IMP s_origStateChanged, s_origSetQuality, s_origSetQualityAdaptive, s_origSetAuto;
static IMP s_origViewOwns, s_origViewWindow, s_origViewURL;

static void tpk_dqLoadMarkLoading(id self, SEL _cmd, id a) {
    tpk_dqState(self).loading = YES;
    ((void (*)(id, SEL, id))s_origLoad)(self, _cmd, a);
}

static void tpk_dqLoadConfig(id self, SEL _cmd, id url, id configuration) {
    tpk_dqState(self).loading = YES;
    ((void (*)(id, SEL, id, id))s_origLoadConfig)(self, _cmd, url, configuration);
}

static void tpk_dqLoadSource(id self, SEL _cmd, id source) {
    tpk_dqState(self).loading = YES;
    ((void (*)(id, SEL, id))s_origLoadSource)(self, _cmd, source);
}

static void tpk_dqLoadSourceConfig(id self, SEL _cmd, id source, id configuration) {
    tpk_dqState(self).loading = YES;
    ((void (*)(id, SEL, id, id))s_origLoadSourceConfig)(self, _cmd, source, configuration);
}

static void tpk_dqStateChanged(id self, SEL _cmd, int state) {
    ((void (*)(id, SEL, int))s_origStateChanged)(self, _cmd, state);
    if (state != 1 && state != 3) return;
    tpk_dqState(self).loading = NO;
    tpk_dqPlayerReady(self);
}

static void tpk_dqPlayerSetQuality(id self, SEL _cmd, id quality) {
    ((void (*)(id, SEL, id))s_origSetQuality)(self, _cmd, quality);
    if (!NSThread.isMainThread || s_settingQuality) return;
    tpk_dqChangedElsewhere(self, tpk_dqQualityName(quality) ?: @"-");
}

static void tpk_dqPlayerSetQualityAdaptive(id self, SEL _cmd, id quality, BOOL adaptive) {
    ((void (*)(id, SEL, id, BOOL))s_origSetQualityAdaptive)(self, _cmd, quality, adaptive);
    if (!NSThread.isMainThread || s_settingQuality) return;
    tpk_dqChangedElsewhere(self, tpk_dqQualityName(quality) ?: @"-");
}

static void tpk_dqPlayerSetAuto(id self, SEL _cmd, BOOL enabled) {
    BOOL wasEnabled = tpk_dqBool(self, @selector(autoQualityMode));
    ((void (*)(id, SEL, BOOL))s_origSetAuto)(self, _cmd, enabled);
    if (enabled && !wasEnabled && !(NSThread.isMainThread && s_settingQuality)) {
        tpk_dqChangedElsewhere(self, @"Auto");
    }
}

static void tpk_dqViewOwns(id self, SEL _cmd, BOOL owns) {
    ((void (*)(id, SEL, BOOL))s_origViewOwns)(self, _cmd, owns);
    if (owns) tpk_dqViewChanged(self);
}

static void tpk_dqViewWindow(id self, SEL _cmd) {
    ((void (*)(id, SEL))s_origViewWindow)(self, _cmd);
    if (((UIView *)self).window) tpk_dqViewChanged(self);
}

static void tpk_dqViewURL(id self, SEL _cmd, id url) {
    ((void (*)(id, SEL, id))s_origViewURL)(self, _cmd, url);
    tpk_dqViewChanged(self);
}

static IMP tpk_dqHook(Class cls, SEL selector, IMP replacement) {
    Method method = class_getInstanceMethod(cls, selector);
    if (!method) return NULL;
    IMP original = method_getImplementation(method);
    const char *types = method_getTypeEncoding(method);
    if (!class_addMethod(cls, selector, replacement, types)) {
        return method_setImplementation(class_getInstanceMethod(cls, selector), replacement);
    }
    return original;
}

static BOOL tpk_dqInstallHooks(void) {
    static BOOL installed;
    if (installed) return YES;
    Class player = NSClassFromString(@"IVSPlayer");
    Class view = NSClassFromString(@"TwitchIVSPlayerView");
    if (!player || !view) return NO;
    installed = YES;
    s_origLoad = tpk_dqHook(player, @selector(load:), (IMP)tpk_dqLoadMarkLoading);
    s_origLoadConfig = tpk_dqHook(player, @selector(load:configuration:), (IMP)tpk_dqLoadConfig);
    s_origLoadSource = tpk_dqHook(player, @selector(loadSource:), (IMP)tpk_dqLoadSource);
    s_origLoadSourceConfig = tpk_dqHook(player, NSSelectorFromString(@"loadSource:configuration:"),
                                       (IMP)tpk_dqLoadSourceConfig);
    s_origStateChanged = tpk_dqHook(player, @selector(onStateChanged:), (IMP)tpk_dqStateChanged);
    s_origSetQuality = tpk_dqHook(player, @selector(setQuality:), (IMP)tpk_dqPlayerSetQuality);
    s_origSetQualityAdaptive = tpk_dqHook(player, @selector(setQuality:adaptive:),
                                          (IMP)tpk_dqPlayerSetQualityAdaptive);
    s_origSetAuto = tpk_dqHook(player, @selector(setAutoQualityMode:), (IMP)tpk_dqPlayerSetAuto);
    s_origViewOwns = tpk_dqHook(view, @selector(setOwnsMediaSession:), (IMP)tpk_dqViewOwns);
    s_origViewWindow = tpk_dqHook(view, @selector(didMoveToWindow), (IMP)tpk_dqViewWindow);
    s_origViewURL = tpk_dqHook(view, @selector(setStreamUrl:), (IMP)tpk_dqViewURL);
    if (!s_origStateChanged || !(s_origSetQuality || s_origSetQualityAdaptive) || !s_origSetAuto) {
        tpk_dqLog(@"player hooks incomplete");
    }
    return YES;
}

void TPKDefaultQualitySetup(void) {
    if (!tpk_dqInstallHooks()) {
        [NSNotificationCenter.defaultCenter addObserverForName:UIApplicationDidFinishLaunchingNotification
                                                        object:nil queue:NSOperationQueue.mainQueue
                                                    usingBlock:^(__unused NSNotification *note) {
            tpk_dqInstallHooks();
        }];
    }
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        nw_path_monitor_t monitor = nw_path_monitor_create();
        nw_path_monitor_set_update_handler(monitor, ^(nw_path_t path) {
            atomic_store(&s_onCellular, nw_path_uses_interface_type(path, nw_interface_type_cellular));
        });
        nw_path_monitor_set_queue(monitor, dispatch_get_global_queue(QOS_CLASS_UTILITY, 0));
        nw_path_monitor_start(monitor);
    });
}
