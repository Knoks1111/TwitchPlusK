#import "System/tpK-system-channel-player-memory.h"
#import <UIKit/UIKit.h>
#import <AVFoundation/AVFoundation.h>
#import <MediaPlayer/MediaPlayer.h>
#import <objc/runtime.h>
#import <objc/message.h>
#import "Core/tpK-health.h"
#import "Core/tpK-feature-flags.h"
#import "Core/tpK-twitch-names.h"
#import "Core/tpK-channel-resolver.h"
#import "System/tpK-system-stream-start.h"
#import "Core/tpK-core-manager.h"
#import "Core/tpK-safe-guard.h"

static NSString *const kTPKChannelPlayerPrefsKey = @"tpk_channel_player_prefs";
static NSString *const kTPKChannelPlayerMemoryEnabledKey = @"tpk_channel_player_memory";
// Twitch applies its own global quality right after load:, so changes in this window are not the user's.
static const NSTimeInterval kTPKLoadGraceSeconds = 6.0;
// Twitch reports the new channel a moment after the stream starts loading.
static const NSTimeInterval kTPKFirstApplyDelay = 2.0;
// If the channel turns out to be a different one shortly after we applied a quality, hand control back to Auto.
static const NSTimeInterval kTPKWrongChannelWindow = 30.0;

BOOL TPKChannelPlayerMemoryEnabled(void) {
    return TPKFlag(kTPKChannelPlayerMemoryEnabledKey, YES);
}

void TPKChannelPlayerMemorySetEnabled(BOOL enabled) {
    TPKSetFlag(kTPKChannelPlayerMemoryEnabledKey, enabled);
}

static void tpk_cpmLog(NSString *format, ...) {
    va_list args;
    va_start(args, format);
    NSString *message = [[NSString alloc] initWithFormat:format arguments:args];
    va_end(args);
    [[TPKManager sharedManager] log:@"[Chat] 🎚 %@", message];
}

static NSString *tpk_cpmCurrentChannelID(void) {
    TPKChannelContext *context = TPKCurrentChannelContext();
    return context.channelID ? [NSString stringWithFormat:@"%u", context.channelID] : nil;
}

static NSString *tpk_cpmChannelLabel(void) {
    TPKChannelContext *context = TPKCurrentChannelContext();
    return context.channelName ?: tpk_cpmCurrentChannelID() ?: @"?";
}

// IVSPlayerState: idle, ready, buffering, playing, ended.
static const NSInteger kTPKCPMStateReady = 1;
static const NSInteger kTPKCPMStatePlaying = 3;

static NSInteger tpk_cpmState(id player) {
    if (![player respondsToSelector:@selector(state)]) return kTPKCPMStatePlaying;  // unknown: don't block
    return ((NSInteger (*)(id, SEL))objc_msgSend)(player, @selector(state));
}

// After a quality switch the player can stop in "ready"; it was playing, so start it again.
static void tpk_cpmResumeIfLeftWaiting(id player) {
    __weak id weakPlayer = player;
    for (NSNumber *delay in @[@1.5, @4.0]) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(delay.doubleValue * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
            id current = weakPlayer;
            if (!current || tpk_cpmState(current) != kTPKCPMStateReady) return;
            if ([current respondsToSelector:@selector(play)]) ((void (*)(id, SEL))objc_msgSend)(current, @selector(play));
        });
    }
}

static id tpk_cpmGet(id object, SEL selector) {
    if (!object || ![object respondsToSelector:selector]) return nil;
    return ((id (*)(id, SEL))objc_msgSend)(object, selector);
}

static long long tpk_cpmLongLong(id object, SEL selector) {
    if (!object || ![object respondsToSelector:selector]) return 0;
    const char *type = [object methodSignatureForSelector:selector].methodReturnType;
    if (type[0] == 'q' || type[0] == 'l') return ((long long (*)(id, SEL))objc_msgSend)(object, selector);
    if (type[0] == 'i') return ((int (*)(id, SEL))objc_msgSend)(object, selector);
    if (type[0] == 'Q' || type[0] == 'L') return (long long)((unsigned long long (*)(id, SEL))objc_msgSend)(object, selector);
    return 0;
}

static float tpk_cpmFloat(id object, SEL selector) {
    if (!object || ![object respondsToSelector:selector]) return 0;
    return ((float (*)(id, SEL))objc_msgSend)(object, selector);
}

static NSString *tpk_cpmQualityName(id quality) {
    NSString *name = tpk_cpmGet(quality, @selector(name));
    return [name isKindOfClass:NSString.class] ? name : nil;
}

@interface TPKChannelPlayerMemory : NSObject
@property (nonatomic, weak) id player;
@property (nonatomic, strong) NSDate *loadDate;
@property (nonatomic, assign) BOOL applying;
@property (nonatomic, assign) BOOL appliedForLoad;
@property (nonatomic, copy) NSString *loadChannelID;
@property (nonatomic, strong) NSTimer *applyTimer;
@property (nonatomic, strong) MPVolumeView *volumeView;
@property (nonatomic, assign) BOOL settingVolume;
@property (nonatomic, copy) NSString *volumeAppliedChannelID;
@property (nonatomic, copy) NSString *qualityAppliedChannelID;
@property (nonatomic, strong) NSDate *qualityAppliedDate;
+ (instancetype)shared;
@end

@implementation TPKChannelPlayerMemory

+ (instancetype)shared {
    static TPKChannelPlayerMemory *instance;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ instance = [TPKChannelPlayerMemory new]; });
    return instance;
}

- (NSDictionary *)prefsForChannel:(NSString *)channelID {
    if (!channelID.length) return nil;
    NSDictionary *prefs = [NSUserDefaults.standardUserDefaults dictionaryForKey:kTPKChannelPlayerPrefsKey][channelID];
    return [prefs isKindOfClass:NSDictionary.class] ? prefs : nil;
}

- (void)updatePrefs:(NSDictionary *)changes forChannel:(NSString *)channelID {
    if (!channelID.length || !changes.count) return;
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    NSMutableDictionary *all = [[defaults dictionaryForKey:kTPKChannelPlayerPrefsKey] mutableCopy] ?:
                               [NSMutableDictionary dictionary];
    if (all.count > 300 && !all[channelID]) {
        NSArray *oldestFirst = [all keysSortedByValueUsingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b) {
            return [a[@"updated"] ?: @0 compare:b[@"updated"] ?: @0];
        }];
        for (NSUInteger i = 0; i < 50 && i < oldestFirst.count; i++) [all removeObjectForKey:oldestFirst[i]];
    }
    NSMutableDictionary *prefs = [all[channelID] isKindOfClass:NSDictionary.class]
        ? [all[channelID] mutableCopy] : [NSMutableDictionary dictionary];
    [prefs addEntriesFromDictionary:changes];
    prefs[@"updated"] = @(NSDate.date.timeIntervalSince1970);
    all[channelID] = prefs;
    [defaults setObject:all forKey:kTPKChannelPlayerPrefsKey];
}

- (BOOL)shouldRecordForPlayer:(id)player {
    if (self.applying || !TPKChannelPlayerMemoryEnabled()) return NO;
    if (player != self.player) return NO;
    if (!self.loadDate || -self.loadDate.timeIntervalSinceNow < kTPKLoadGraceSeconds) return NO;
    return tpk_cpmCurrentChannelID().length > 0;
}

- (void)recordQuality:(id)quality forPlayer:(id)player {
    if (![self shouldRecordForPlayer:player]) return;
    NSString *name = tpk_cpmQualityName(quality);
    if (!name.length) return;
    [self updatePrefs:@{@"quality": name,
                        @"height": @(tpk_cpmLongLong(quality, @selector(height))),
                        @"framerate": @(tpk_cpmFloat(quality, @selector(framerate)))}
           forChannel:tpk_cpmCurrentChannelID()];
    tpk_cpmLog(@"remembered quality %@ for %@", name, tpk_cpmChannelLabel());
}

- (void)recordAutoForPlayer:(id)player {
    if (![self shouldRecordForPlayer:player]) return;
    [self updatePrefs:@{@"quality": @"auto"} forChannel:tpk_cpmCurrentChannelID()];
    tpk_cpmLog(@"remembered quality Auto for %@", tpk_cpmChannelLabel());
}

- (void)recordVolume:(float)volume {
    if (self.settingVolume || !TPKChannelPlayerMemoryEnabled() || !self.player) return;
    if (UIApplication.sharedApplication.applicationState != UIApplicationStateActive) return;
    NSString *channelID = tpk_cpmCurrentChannelID();
    if (!channelID.length) return;
    [self updatePrefs:@{@"volume": @(volume)} forChannel:channelID];
    self.volumeAppliedChannelID = channelID;
}

static id tpk_cpmBestQuality(id qualities, NSDictionary *prefs) {
    NSString *wanted = prefs[@"quality"];
    long long wantedHeight = [prefs[@"height"] longLongValue];
    float wantedRate = [prefs[@"framerate"] floatValue];
    id best = nil;
    long long bestScore = LLONG_MAX;
    for (id quality in qualities) {
        if ([tpk_cpmQualityName(quality) isEqualToString:wanted]) return quality;
        long long height = tpk_cpmLongLong(quality, @selector(height));
        if (height <= 0 || wantedHeight <= 0) continue;
        long long score = llabs(height - wantedHeight) * 10 + (height > wantedHeight ? 5000 : 0) +
            (long long)fabsf(tpk_cpmFloat(quality, @selector(framerate)) - wantedRate);
        if (score < bestScore) { bestScore = score; best = quality; }
    }
    return best;
}

// iOS only lets apps change the system volume through an MPVolumeView slider.
- (UISlider *)volumeSlider {
    UIWindow *window = nil;
    for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
        if (![scene isKindOfClass:UIWindowScene.class]) continue;
        for (UIWindow *candidate in ((UIWindowScene *)scene).windows) {
            if (candidate.isKeyWindow) window = candidate;
        }
    }
    if (!window) return nil;
    if (!self.volumeView) {
        self.volumeView = [[MPVolumeView alloc] initWithFrame:CGRectMake(-120, -32, 120, 32)];
        self.volumeView.alpha = 0.01;
        self.volumeView.userInteractionEnabled = NO;
        self.volumeView.accessibilityElementsHidden = YES;
    }
    if (self.volumeView.superview != window) {
        [self.volumeView removeFromSuperview];
        [window addSubview:self.volumeView];
        [self.volumeView layoutIfNeeded];
    }
    NSMutableArray<UIView *> *pending = [NSMutableArray arrayWithObject:self.volumeView];
    for (NSUInteger i = 0; i < pending.count; i++) {
        if ([pending[i] isKindOfClass:UISlider.class]) return (UISlider *)pending[i];
        [pending addObjectsFromArray:pending[i].subviews];
    }
    return nil;
}

- (void)applyVolumeFromPrefs:(NSDictionary *)prefs channel:(NSString *)channelID {
    NSNumber *volume = prefs[@"volume"];
    if (!volume || [self.volumeAppliedChannelID isEqualToString:channelID]) return;
    self.volumeAppliedChannelID = channelID;
    UISlider *slider = [self volumeSlider];
    if (!slider) return;
    float target = MAX(0, MIN(1, volume.floatValue));
    if (fabsf(AVAudioSession.sharedInstance.outputVolume - target) < 0.02) return;
    self.settingVolume = YES;
    // The slider ignores changes until it has been attached to the window for a moment.
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.15 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        [slider setValue:target animated:NO];
        [slider sendActionsForControlEvents:UIControlEventValueChanged];
        tpk_cpmLog(@"volume %d%% for %@", (int)lroundf(target * 100), tpk_cpmChannelLabel());
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.6 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            self.settingVolume = NO;
        });
    });
}

- (void)applyQuality:(NSString *)wanted prefs:(NSDictionary *)prefs qualities:(id)qualities player:(id)player {
    self.applying = YES;
    @try {
        if ([wanted isEqualToString:@"auto"]) {
            if ([player respondsToSelector:@selector(setAutoQualityMode:)]) {
                ((void (*)(id, SEL, BOOL))objc_msgSend)(player, @selector(setAutoQualityMode:), YES);
                tpk_cpmLog(@"quality Auto for %@", tpk_cpmChannelLabel());
            }
            return;
        }
        id quality = tpk_cpmBestQuality(qualities, prefs);
        NSString *current = tpk_cpmQualityName(tpk_cpmGet(player, @selector(quality)));
        BOOL autoMode = [player respondsToSelector:@selector(autoQualityMode)] &&
            ((BOOL (*)(id, SEL))objc_msgSend)(player, @selector(autoQualityMode));
        if (!quality || (!autoMode && [current isEqualToString:tpk_cpmQualityName(quality)])) return;
        if ([player respondsToSelector:@selector(setQuality:adaptive:)]) {
            ((void (*)(id, SEL, id, BOOL))objc_msgSend)(player, @selector(setQuality:adaptive:), quality, NO);
        } else if ([player respondsToSelector:@selector(setQuality:)]) {
            ((void (*)(id, SEL, id))objc_msgSend)(player, @selector(setQuality:), quality);
        }
        TPKStreamStartNoteQualitySwitch();
        tpk_cpmLog(@"quality %@ for %@", tpk_cpmQualityName(quality), tpk_cpmChannelLabel());
        TPKHealthReport(TPKHealthQualityMemory, TPKHealthStatusOK,
            [NSString stringWithFormat:@"set %@ for %@", tpk_cpmQualityName(quality), tpk_cpmChannelLabel()]);
    } @finally {
        self.applying = NO;
    }
}

- (void)stopApplyTimer {
    [self.applyTimer invalidate];
    self.applyTimer = nil;
}

- (void)tryApply {
    id player = self.player;
    NSString *channelID = tpk_cpmCurrentChannelID();
    if (!player || self.appliedForLoad) { [self stopApplyTimer]; return; }
    if (!channelID.length || !TPKChannelPlayerMemoryEnabled()) return;
    if (self.loadDate && -self.loadDate.timeIntervalSinceNow < kTPKFirstApplyDelay) return;
    NSDictionary *prefs = [self prefsForChannel:channelID];
    if (!prefs[@"quality"] && self.qualityAppliedChannelID.length &&
        ![self.qualityAppliedChannelID isEqualToString:channelID] &&
        self.qualityAppliedDate && -self.qualityAppliedDate.timeIntervalSinceNow < kTPKWrongChannelWindow) {
        prefs = @{@"quality": @"auto"};
    }
    if (!prefs) {
        self.appliedForLoad = YES;
        self.loadChannelID = channelID;
        return;
    }
    [self applyVolumeFromPrefs:prefs channel:channelID];
    NSString *wanted = prefs[@"quality"];
    if (!wanted.length) { self.appliedForLoad = YES; return; }
    id qualities = tpk_cpmGet(player, @selector(qualities));
    if (![qualities respondsToSelector:@selector(countByEnumeratingWithState:objects:count:)] ||
        [qualities count] == 0) return;
    // Switching before the first frames resets the player into "ready" and nothing presses play again.
    if (tpk_cpmState(player) != kTPKCPMStatePlaying) return;
    self.appliedForLoad = YES;
    self.loadChannelID = channelID;
    self.qualityAppliedChannelID = channelID;
    self.qualityAppliedDate = [NSDate date];
    [self applyQuality:wanted prefs:prefs qualities:qualities player:player];
    [self stopApplyTimer];
    tpk_cpmResumeIfLeftWaiting(player);
}

- (void)scheduleApply {
    [self stopApplyTimer];
    __block NSUInteger ticks = 0;
    __weak typeof(self) weakSelf = self;
    self.applyTimer = [NSTimer scheduledTimerWithTimeInterval:0.5 repeats:YES block:^(NSTimer *timer) {
        TPKChannelPlayerMemory *memory = weakSelf;
        TPKGuardRun(TPKGuardFeatureLiveEvents, @"channel quality memory", ^{ [memory tryApply]; });
        if (++ticks >= 40 || memory.appliedForLoad) {
            [timer invalidate];
            if (memory.applyTimer == timer) memory.applyTimer = nil;
        }
    }];
}

- (void)playerDidLoad:(id)player {
    self.player = player;
    self.loadDate = [NSDate date];
    TPKStreamStartBegan(player);
    BOOL hasQualities = [player respondsToSelector:@selector(qualities)];
    TPKHealthReport(TPKHealthPlayer, hasQualities ? TPKHealthStatusOK : TPKHealthStatusWarning,
        hasQualities ? @"player found when the stream started" : @"player found, but its quality list is missing");
    self.appliedForLoad = NO;
    if (![self.loadChannelID isEqualToString:tpk_cpmCurrentChannelID()]) self.volumeAppliedChannelID = nil;
    if (TPKChannelPlayerMemoryEnabled()) [self scheduleApply];
}

- (void)channelDidChange {
    NSString *channelID = tpk_cpmCurrentChannelID();
    if (!self.player || !channelID.length || [channelID isEqualToString:self.loadChannelID]) return;
    if (!self.loadDate || -self.loadDate.timeIntervalSinceNow >= 20) return;
    self.appliedForLoad = NO;
    self.volumeAppliedChannelID = nil;
    if (TPKChannelPlayerMemoryEnabled()) [self scheduleApply];
}

- (void)observeValueForKeyPath:(NSString *)keyPath ofObject:(id)object
                        change:(NSDictionary *)change context:(void *)context {
    float volume = [change[NSKeyValueChangeNewKey] floatValue];
    dispatch_async(dispatch_get_main_queue(), ^{ [self recordVolume:volume]; });
}

@end

static IMP s_origLoad, s_origLoadConfig, s_origLoadSource, s_origLoadSourceConfig, s_origPlay;
static IMP s_origSetQuality, s_origSetQualityAdaptive, s_origSetAuto;

static void tpk_cpmOnMain(dispatch_block_t block) {
    if (NSThread.isMainThread) block(); else dispatch_async(dispatch_get_main_queue(), block);
}

// The last load call, so a stuck stream can be loaded again the same way.
static __weak id s_lastLoadPlayer;
static SEL s_lastLoadSelector;
static NSArray *s_lastLoadArgs;

static void tpk_cpmRememberLoad(id player, SEL selector, NSArray *args) {
    @synchronized ([TPKChannelPlayerMemory class]) {
        s_lastLoadPlayer = player;
        s_lastLoadSelector = selector;
        s_lastLoadArgs = args;
    }
}

BOOL TPKPlayerReloadStream(id player) {
    SEL selector;
    NSArray *args;
    @synchronized ([TPKChannelPlayerMemory class]) {
        if (!player || s_lastLoadPlayer != player || !s_lastLoadArgs.count) return NO;
        selector = s_lastLoadSelector;
        args = s_lastLoadArgs;
    }
    if (![player respondsToSelector:selector]) return NO;
    dispatch_async(dispatch_get_main_queue(), ^{
        if (args.count == 1) {
            ((void (*)(id, SEL, id))objc_msgSend)(player, selector, args[0]);
        } else {
            id configuration = args[1] == NSNull.null ? nil : args[1];
            ((void (*)(id, SEL, id, id))objc_msgSend)(player, selector, args[0], configuration);
        }
        if ([player respondsToSelector:@selector(play)]) ((void (*)(id, SEL))objc_msgSend)(player, @selector(play));
    });
    return YES;
}

static void tpk_cpmNoteLoad(id player) {
    dispatch_async(dispatch_get_main_queue(), ^{ [[TPKChannelPlayerMemory shared] playerDidLoad:player]; });
}

static void tpk_cpmLoad(id self, SEL _cmd, id url) {
    ((void (*)(id, SEL, id))s_origLoad)(self, _cmd, url);
    if (url) tpk_cpmRememberLoad(self, _cmd, @[url]);
    tpk_cpmNoteLoad(self);
}

static void tpk_cpmLoadConfig(id self, SEL _cmd, id url, id configuration) {
    ((void (*)(id, SEL, id, id))s_origLoadConfig)(self, _cmd, url, configuration);
    if (url) tpk_cpmRememberLoad(self, _cmd, @[url, configuration ?: NSNull.null]);
    tpk_cpmNoteLoad(self);
}

static void tpk_cpmLoadSource(id self, SEL _cmd, id source) {
    ((void (*)(id, SEL, id))s_origLoadSource)(self, _cmd, source);
    if (source) tpk_cpmRememberLoad(self, _cmd, @[source]);
    tpk_cpmNoteLoad(self);
}

static void tpk_cpmLoadSourceConfig(id self, SEL _cmd, id source, id configuration) {
    ((void (*)(id, SEL, id, id))s_origLoadSourceConfig)(self, _cmd, source, configuration);
    if (source) tpk_cpmRememberLoad(self, _cmd, @[source, configuration ?: NSNull.null]);
    tpk_cpmNoteLoad(self);
}

// Fallback when the app starts playback through a path we do not hook: a new player that starts playing counts as a load.
static void tpk_cpmPlay(id self, SEL _cmd) {
    ((void (*)(id, SEL))s_origPlay)(self, _cmd);
    dispatch_async(dispatch_get_main_queue(), ^{
        TPKChannelPlayerMemory *memory = [TPKChannelPlayerMemory shared];
        if (memory.player != self) [memory playerDidLoad:self];
    });
}

static void tpk_cpmSetQuality(id self, SEL _cmd, id quality) {
    ((void (*)(id, SEL, id))s_origSetQuality)(self, _cmd, quality);
    tpk_cpmOnMain(^{ [[TPKChannelPlayerMemory shared] recordQuality:quality forPlayer:self]; });
}

static void tpk_cpmSetQualityAdaptive(id self, SEL _cmd, id quality, BOOL adaptive) {
    ((void (*)(id, SEL, id, BOOL))s_origSetQualityAdaptive)(self, _cmd, quality, adaptive);
    tpk_cpmOnMain(^{
        TPKChannelPlayerMemory *memory = [TPKChannelPlayerMemory shared];
        if (adaptive) [memory recordAutoForPlayer:self]; else [memory recordQuality:quality forPlayer:self];
    });
}

static void tpk_cpmSetAuto(id self, SEL _cmd, BOOL enabled) {
    ((void (*)(id, SEL, BOOL))s_origSetAuto)(self, _cmd, enabled);
    if (enabled) tpk_cpmOnMain(^{ [[TPKChannelPlayerMemory shared] recordAutoForPlayer:self]; });
}

static BOOL tpk_cpmHook(Class cls, SEL selector, IMP replacement, IMP *original) {
    Method method = class_getInstanceMethod(cls, selector);
    if (!method) return NO;
    *original = method_setImplementation(method, replacement);
    return YES;
}

static BOOL tpk_cpmInstallHooks(void) {
    static BOOL installed;
    if (installed) return YES;
    Class cls = NSClassFromString(TPK_TWITCH_PLAYER_CLASS);
    if (!cls) {
        TPKHealthReport(TPKHealthPlayer, TPKHealthStatusFailed,
                        [NSString stringWithFormat:@"%@ class not found", TPK_TWITCH_PLAYER_CLASS]);
        return NO;
    }
    installed = YES;
    BOOL loadURL = tpk_cpmHook(cls, @selector(load:), (IMP)tpk_cpmLoad, &s_origLoad);
    BOOL loadConfig = tpk_cpmHook(cls, @selector(load:configuration:), (IMP)tpk_cpmLoadConfig, &s_origLoadConfig);
    BOOL loadSource = tpk_cpmHook(cls, @selector(loadSource:), (IMP)tpk_cpmLoadSource, &s_origLoadSource);
    BOOL loadSourceConfig = tpk_cpmHook(cls, NSSelectorFromString(@"loadSource:configuration:"),
                                        (IMP)tpk_cpmLoadSourceConfig, &s_origLoadSourceConfig);
    BOOL play = tpk_cpmHook(cls, @selector(play), (IMP)tpk_cpmPlay, &s_origPlay);
    BOOL load = loadURL || loadConfig || loadSource || loadSourceConfig || play;
    BOOL quality = tpk_cpmHook(cls, @selector(setQuality:), (IMP)tpk_cpmSetQuality, &s_origSetQuality);
    BOOL adaptive = tpk_cpmHook(cls, @selector(setQuality:adaptive:), (IMP)tpk_cpmSetQualityAdaptive,
                                &s_origSetQualityAdaptive);
    BOOL autoMode = tpk_cpmHook(cls, @selector(setAutoQualityMode:), (IMP)tpk_cpmSetAuto, &s_origSetAuto);
    BOOL complete = load && (quality || adaptive) && autoMode;
    TPKHealthReport(TPKHealthQualityMemory, complete ? TPKHealthStatusOK : TPKHealthStatusFailed,
        complete ? @"player hooks ready"
                 : [NSString stringWithFormat:@"missing player methods (load %d, quality %d/%d, auto %d)",
                    load, quality, adaptive, autoMode]);
    TPKHealthReport(TPKHealthPlayer, load ? TPKHealthStatusWarning : TPKHealthStatusFailed,
                    load ? @"waiting for a stream" : @"player load: method missing");
    return YES;
}

void TPKChannelPlayerMemorySetup(void) {
    if (!tpk_cpmInstallHooks()) {
        [NSNotificationCenter.defaultCenter addObserverForName:UIApplicationDidFinishLaunchingNotification
                                                        object:nil queue:NSOperationQueue.mainQueue
                                                    usingBlock:^(__unused NSNotification *note) {
            tpk_cpmInstallHooks();
        }];
    }
    dispatch_async(dispatch_get_main_queue(), ^{
        [AVAudioSession.sharedInstance addObserver:[TPKChannelPlayerMemory shared] forKeyPath:@"outputVolume"
                                           options:NSKeyValueObservingOptionNew context:NULL];
    });
    [NSNotificationCenter.defaultCenter addObserverForName:TPKChannelResolverDidChangeNotification
                                                    object:nil queue:NSOperationQueue.mainQueue
                                                usingBlock:^(__unused NSNotification *note) {
        [[TPKChannelPlayerMemory shared] channelDidChange];
    }];
}
