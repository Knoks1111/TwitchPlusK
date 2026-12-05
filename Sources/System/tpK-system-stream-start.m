#import "System/tpK-system-stream-start.h"
#import "Core/tpK-health.h"
#import "Core/tpK-channel-resolver.h"
#import "Adblock/tpK-adblock-settings.h"
#import "Adblock/Proxy/tpK-adblock-failover.h"
#import "System/tpK-system-channel-player-memory.h"
#import <UIKit/UIKit.h>
#import <objc/message.h>
#import <objc/runtime.h>

// IVSPlayerState: idle, ready, buffering, playing, ended.
static const NSInteger kTPKIVSStatePlaying = 3;
static const NSTimeInterval kTPKStartPollInterval = 0.25;
static const NSTimeInterval kTPKStartGiveUp = 45.0;
static const NSTimeInterval kTPKSlowStart = 5.0;
static const NSUInteger kTPKRecentStarts = 10;
// A stream not playing by then is reported as stuck, with the player's state.
static const NSTimeInterval kTPKStuckAfter = 8.0;
static const NSInteger kTPKIVSStateIdle = 0;
static const NSInteger kTPKIVSStateReady = 1;
static const NSInteger kTPKIVSStateBuffering = 2;
// Each stuck stream is retried through another proxy (or none) at most this often.
static const NSUInteger kTPKMaxProxyRetries = 3;

static NSString *tpk_ssStateName(NSInteger state) {
    NSArray *names = @[@"idle", @"ready (waiting for play)", @"buffering", @"playing", @"ended"];
    return state >= 0 && state < (NSInteger)names.count ? names[(NSUInteger)state]
                                                        : [NSString stringWithFormat:@"state %ld", (long)state];
}

static NSString *tpk_ssProxyHost(void) {
    if (!(TPKAdblockIsEnabled() && TPKAdblockActiveMethodUsesProxy() && TPKAdblockProxyIsEnabled())) return nil;
    return TPKAdblockFailoverCurrentHost();
}

static NSString *tpk_ssAdblockText(void) {
    if (!TPKAdblockIsEnabled()) return @"ad-block off";
    NSString *proxy = tpk_ssProxyHost();
    if (proxy) return [NSString stringWithFormat:@"ad-block on (proxy %@)", proxy];
    return TPKAdblockActiveMethodUsesProxy() ? @"ad-block on (proxies skipped, loading without one)"
                                             : @"ad-block on (local)";
}

@interface TPKStreamStartTimer : NSObject
@property (nonatomic, weak) id player;
@property (nonatomic, strong) NSDate *began;
@property (nonatomic, assign) NSTimeInterval listReady;
@property (nonatomic, assign) NSTimeInterval qualitySwitch;
@property (nonatomic, strong) NSTimer *timer;
@property (nonatomic, assign) BOOL reportedStuck;
@property (nonatomic, copy) NSString *stuckDetail;
@property (nonatomic, assign) NSUInteger proxyRetries;
@property (nonatomic, assign) BOOL retrying;
// The most recent stuck stream stays visible for a while after later streams start fine.
@property (nonatomic, copy) NSString *lastStuck;
// What the player itself reported during this start (from its delegate callbacks).
@property (nonatomic, copy) NSString *playerError;
@property (nonatomic, assign) NSTimeInterval adBreakStart;
@property (nonatomic, assign) NSTimeInterval adBreakEnd;
@property (nonatomic, strong) NSDate *lastStuckDate;
@property (nonatomic, strong) NSMutableArray<NSDictionary *> *recent;
@end

@implementation TPKStreamStartTimer

+ (instancetype)shared {
    static TPKStreamStartTimer *timer;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        timer = [TPKStreamStartTimer new];
        timer.recent = [NSMutableArray array];
    });
    return timer;
}

- (NSTimeInterval)elapsed {
    return -self.began.timeIntervalSinceNow;
}

- (void)beginForPlayer:(id)player {
    [self.timer invalidate];
    self.player = player;
    self.began = [NSDate date];
    self.listReady = -1;
    self.qualitySwitch = -1;
    self.reportedStuck = NO;
    self.playerError = nil;
    self.adBreakStart = -1;
    self.adBreakEnd = -1;
    [self hookDelegateOfPlayer:player];
    if (self.retrying) {
        self.retrying = NO;  // a reload we started: keep the retry count and what happened before
    } else {
        self.proxyRetries = 0;
        self.stuckDetail = nil;
    }
    __weak typeof(self) weakSelf = self;
    self.timer = [NSTimer scheduledTimerWithTimeInterval:kTPKStartPollInterval repeats:YES block:^(NSTimer *t) {
        [weakSelf poll];
    }];
}

- (void)poll {
    id player = self.player;
    [self hookDelegateOfPlayer:player];  // Twitch can set the delegate after load
    if (!player || self.elapsed > kTPKStartGiveUp) {
        [self.timer invalidate];
        self.timer = nil;
        return;
    }
    if (self.listReady < 0 && [player respondsToSelector:@selector(qualities)]) {
        id qualities = ((id (*)(id, SEL))objc_msgSend)(player, @selector(qualities));
        if ([qualities respondsToSelector:@selector(count)] && [qualities count] > 0) self.listReady = self.elapsed;
    }
    if (![player respondsToSelector:@selector(state)]) return;
    NSInteger state = ((NSInteger (*)(id, SEL))objc_msgSend)(player, @selector(state));
    if (state != kTPKIVSStatePlaying) {
        if (!self.reportedStuck && self.elapsed >= kTPKStuckAfter) {
            self.reportedStuck = YES;
            if ([self playerDisplaySize] != 1) {
                // Not the stream being watched (a preview, or a player Twitch keeps in the background):
                // stopping is normal for those, so nothing is reported, reloaded or skipped.
                [self.timer invalidate];
                self.timer = nil;
                return;
            }
            [self reportStuckInState:state];
        }
        return;
    }
    [self.timer invalidate];
    self.timer = nil;
    [self finish];
}

// Twitch's own play/pause button (React Native testID). Pressing it is what a person does on the black screen.
static NSString *const kTPKTwitchPlayButtonID = @"player-controls-play-pause";

static UIView *tpk_ssFindView(UIView *root, NSString *identifier) {
    NSMutableArray<UIView *> *queue = [NSMutableArray arrayWithObject:root];
    for (NSUInteger i = 0; i < queue.count && i < 6000; i++) {
        UIView *view = queue[i];
        if ([view.accessibilityIdentifier isEqualToString:identifier] && !view.hidden && view.window) return view;
        [queue addObjectsFromArray:view.subviews];
    }
    return nil;
}

// Returns what happened, for the Health check.
static NSString *tpk_ssPressTwitchPlay(void) {
    UIView *button = nil;
    for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
        if (![scene isKindOfClass:UIWindowScene.class]) continue;
        for (UIWindow *window in ((UIWindowScene *)scene).windows) {
            button = tpk_ssFindView(window, kTPKTwitchPlayButtonID);
            if (button) break;
        }
        if (button) break;
    }
    if (!button) return @"Twitch's play button not on screen";
    if ([button isKindOfClass:UIControl.class]) {
        [(UIControl *)button sendActionsForControlEvents:UIControlEventTouchUpInside];
        return @"pressed Twitch's play button";
    }
    // React Native buttons answer the same "activate" that VoiceOver uses for a tap.
    return [button accessibilityActivate] ? @"pressed Twitch's play button"
                                          : @"Twitch's play button didn't accept the press";
}

// Listens to the player's own error and ad-break callbacks on the delegate Twitch gave it.
- (void)hookDelegateOfPlayer:(id)player {
    static NSMutableSet<NSString *> *hooked;
    if (!hooked) hooked = [NSMutableSet set];
    id delegate = [player respondsToSelector:@selector(delegate)]
        ? ((id (*)(id, SEL))objc_msgSend)(player, @selector(delegate)) : nil;
    Class cls = delegate ? object_getClass(delegate) : Nil;
    if (!cls || [hooked containsObject:NSStringFromClass(cls)]) return;
    [hooked addObject:NSStringFromClass(cls)];
    __weak typeof(self) weakSelf = self;
    void (^hook)(SEL, id) = ^(SEL selector, id block) {
        Method method = class_getInstanceMethod(cls, selector);
        IMP replacement = imp_implementationWithBlock(block);
        if (method) {
            IMP original = method_setImplementation(method, replacement);
            objc_setAssociatedObject(cls, sel_getName(selector), [NSValue valueWithPointer:(const void *)original],
                                     OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        } else {
            class_addMethod(cls, selector, replacement, "v@:@@");
        }
    };
    #define TPK_SS_ORIGINAL(cls, sel) ((void (*)(id, SEL, id, id))[objc_getAssociatedObject(cls, sel_getName(sel)) pointerValue])
    SEL failSel = NSSelectorFromString(@"player:didFailWithError:");
    hook(failSel, ^(id d, id p, NSError *error) {
        void (*orig)(id, SEL, id, id) = TPK_SS_ORIGINAL(cls, failSel);
        if (orig) orig(d, failSel, p, error);
        dispatch_async(dispatch_get_main_queue(), ^{
            TPKStreamStartTimer *timer = weakSelf;
            if (timer.player != p) return;
            timer.playerError = [NSString stringWithFormat:@"%@ (%@ %ld)", error.localizedDescription ?: @"?",
                                 error.domain ?: @"?", (long)error.code];
        });
    });
    SEL adStartSel = NSSelectorFromString(@"player:didStartAdBreak:");
    hook(adStartSel, ^(id d, id p, id adBreak) {
        void (*orig)(id, SEL, id, id) = TPK_SS_ORIGINAL(cls, adStartSel);
        if (orig) orig(d, adStartSel, p, adBreak);
        dispatch_async(dispatch_get_main_queue(), ^{
            TPKStreamStartTimer *timer = weakSelf;
            if (timer.player == p && timer.adBreakStart < 0) timer.adBreakStart = timer.elapsed;
        });
    });
    SEL adEndSel = NSSelectorFromString(@"player:didEndAdBreak:");
    hook(adEndSel, ^(id d, id p, id adBreak) {
        void (*orig)(id, SEL, id, id) = TPK_SS_ORIGINAL(cls, adEndSel);
        if (orig) orig(d, adEndSel, p, adBreak);
        dispatch_async(dispatch_get_main_queue(), ^{
            TPKStreamStartTimer *timer = weakSelf;
            if (timer.player == p) timer.adBreakEnd = timer.elapsed;
        });
    });
    #undef TPK_SS_ORIGINAL
}

// Names and codecs the stream offers, e.g. "1080p60 avc1, 1440p60 hev1".
- (NSString *)qualityList {
    id player = self.player;
    id qualities = [player respondsToSelector:@selector(qualities)]
        ? ((id (*)(id, SEL))objc_msgSend)(player, @selector(qualities)) : nil;
    NSMutableArray *parts = [NSMutableArray array];
    for (id quality in [qualities respondsToSelector:@selector(countByEnumeratingWithState:objects:count:)] ? qualities : @[]) {
        NSString *name = [quality respondsToSelector:@selector(name)]
            ? ((id (*)(id, SEL))objc_msgSend)(quality, @selector(name)) : @"?";
        NSString *codecs = [quality respondsToSelector:NSSelectorFromString(@"codecs")]
            ? ((id (*)(id, SEL))objc_msgSend)(quality, NSSelectorFromString(@"codecs")) : @"";
        NSString *codec = [[codecs componentsSeparatedByString:@"."].firstObject ?: @"" copy];
        [parts addObject:[NSString stringWithFormat:@"%@ %@", name, codec]];
        if (parts.count >= 8) break;
    }
    return parts.count ? [parts componentsJoinedByString:@", "] : @"none";
}

- (NSString *)playerReportsText {
    NSMutableArray *parts = [NSMutableArray array];
    if (self.playerError) [parts addObject:[@"player error: " stringByAppendingString:self.playerError]];
    if (self.adBreakStart >= 0) {
        [parts addObject:self.adBreakEnd >= 0
            ? [NSString stringWithFormat:@"ad break %.1f–%.1f s", self.adBreakStart, self.adBreakEnd]
            : [NSString stringWithFormat:@"ad break started at %.1f s and never ended", self.adBreakStart]];
    }
    [parts addObject:[@"qualities: " stringByAppendingString:[self qualityList]]];
    return [parts componentsJoinedByString:@", "];
}

// Twitch also plays small muted previews (home feed, search). A stopped preview looks exactly like a
// stuck stream, so only the player shown large on screen counts.
static BOOL tpk_ssLayerShows(CALayer *layer, id player, NSUInteger depth, CGRect *outRect, CALayer *root) {
    if (!layer || depth > 3) return NO;
    if ([layer respondsToSelector:@selector(player)] &&
        ((id (*)(id, SEL))objc_msgSend)(layer, @selector(player)) == player && !layer.hidden) {
        *outRect = [layer convertRect:layer.bounds toLayer:root];
        return YES;
    }
    for (CALayer *sub in layer.sublayers) {
        if (tpk_ssLayerShows(sub, player, depth + 1, outRect, root)) return YES;
    }
    return NO;
}

// 1 = shown large, 0 = shown small (a preview), -1 = not found on screen (can't tell).
- (NSInteger)playerDisplaySize {
    id player = self.player;
    if (!player) return -1;
    BOOL seenSmall = NO;
    for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
        if (![scene isKindOfClass:UIWindowScene.class]) continue;
        for (UIWindow *window in ((UIWindowScene *)scene).windows) {
            if (window.hidden) continue;
            NSMutableArray<UIView *> *queue = [NSMutableArray arrayWithObject:window];
            for (NSUInteger i = 0; i < queue.count && i < 8000; i++) {
                UIView *view = queue[i];
                if (view.hidden || view.alpha < 0.01) continue;
                CGRect rect = CGRectNull;
                BOOL shows = NO;
                if ([view respondsToSelector:@selector(player)] &&
                    ((id (*)(id, SEL))objc_msgSend)(view, @selector(player)) == player) {
                    rect = [view convertRect:view.bounds toView:nil];
                    shows = YES;
                } else {
                    shows = tpk_ssLayerShows(view.layer, player, 0, &rect, window.layer);
                }
                if (shows) {
                    CGRect visible = CGRectIntersection(rect, window.bounds);
                    if (!CGRectIsNull(visible) && visible.size.width >= window.bounds.size.width * 0.45) return 1;
                    seenSmall = YES;
                }
                [queue addObjectsFromArray:view.subviews];
            }
        }
    }
    return seenSmall ? 0 : -1;
}

- (void)reportStuckInState:(NSInteger)state {
    TPKChannelContext *context = TPKCurrentChannelContext();
    NSMutableString *detail = [NSMutableString stringWithFormat:@"STUCK: %@ not playing after %.0f s, player %@",
        context.channelName ?: @"?", self.elapsed, tpk_ssStateName(state)];
    [detail appendString:self.listReady >= 0
        ? [NSString stringWithFormat:@", stream info ready after %.1f s", self.listReady]
        : @", stream info never arrived"];
    if (self.qualitySwitch >= 0) [detail appendFormat:@", saved quality switched at %.1f s", self.qualitySwitch];
    [detail appendFormat:@", %@, %@, video %@", tpk_ssAdblockText(), [self playerReportsText],
     [self playerDisplaySize] == 1 ? @"shown large" : @"not found on screen"];
    NSString *proxy = tpk_ssProxyHost();
    if (state == kTPKIVSStateReady) {
        // Loaded but never started: start it, as tapping play would.
        id player = self.player;
        if ([player respondsToSelector:@selector(play)]) ((void (*)(id, SEL))objc_msgSend)(player, @selector(play));
        [detail appendString:@" → started it"];
        [self pressPlayIfStillStuckAfter:3.0];
    }
    // Still buffering after 8 s through a proxy counts too: the next proxy may serve it fine.
    BOOL failed = state == kTPKIVSStateIdle || self.listReady < 0 || state == kTPKIVSStateBuffering;
    if (failed && proxy && self.proxyRetries < kTPKMaxProxyRetries) {
        NSString *next = TPKAdblockFailoverSkipHost(proxy);
        self.proxyRetries += 1;
        self.retrying = TPKPlayerReloadStream(self.player);
        [self pressPlayIfStillStuckAfter:self.retrying ? 5.0 : 1.0];
        [detail appendFormat:@" → skipped proxy %@ for 15 min, %@", proxy,
         !self.retrying ? @"open the stream again to use the next one"
                        : next ? [NSString stringWithFormat:@"reloading via %@", next] : @"reloading without a proxy"];
    }
    self.stuckDetail = self.stuckDetail ? [NSString stringWithFormat:@"%@ · then %@", self.stuckDetail, detail] : detail;
    self.lastStuck = self.stuckDetail;
    self.lastStuckDate = [NSDate date];
    TPKHealthReport(TPKHealthStreamStart, TPKHealthStatusFailed, self.stuckDetail);
}

// Second step when a reload alone doesn't bring the picture back.
- (void)pressPlayIfStillStuckAfter:(NSTimeInterval)delay {
    __weak typeof(self) weakSelf = self;
    __weak id player = self.player;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(delay * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        TPKStreamStartTimer *timer = weakSelf;
        id current = player;
        if (!timer || !current || timer.player != current || ![current respondsToSelector:@selector(state)]) return;
        NSInteger state = ((NSInteger (*)(id, SEL))objc_msgSend)(current, @selector(state));
        if (state == kTPKIVSStatePlaying) return;
        NSString *result = tpk_ssPressTwitchPlay();
        timer.stuckDetail = [NSString stringWithFormat:@"%@ · still %@ after the reload, %@ (%@)",
                             timer.stuckDetail ?: @"", tpk_ssStateName(state), result, [timer playerReportsText]];
        timer.lastStuck = timer.stuckDetail;
        TPKHealthReport(TPKHealthStreamStart, TPKHealthStatusFailed, timer.stuckDetail);
    });
}

- (void)finish {
    NSInteger displaySize = [self playerDisplaySize];
    if (displaySize == 0) return;  // previews don't count towards start times
    TPKChannelContext *context = TPKCurrentChannelContext();
    NSString *channel = context.channelName ?: @"?";
    NSTimeInterval total = self.elapsed;
    NSString *proxy = tpk_ssProxyHost();
    [self.recent addObject:@{@"channel": channel, @"total": @(total)}];
    if (self.recent.count > kTPKRecentStarts) [self.recent removeObjectAtIndex:0];
    NSDictionary *slowest = self.recent.firstObject;
    for (NSDictionary *start in self.recent) {
        if ([start[@"total"] doubleValue] > [slowest[@"total"] doubleValue]) slowest = start;
    }
    NSMutableString *detail = [TPKStreamStartSummary(channel, total, self.listReady, self.qualitySwitch, proxy) mutableCopy];
    [detail appendString:displaySize == 1 ? @", video shown large" : @", video not found on screen"];
    if (self.recent.count > 1) {
        [detail appendFormat:@" · slowest of last %lu: %.1f s (%@)", (unsigned long)self.recent.count,
         [slowest[@"total"] doubleValue], slowest[@"channel"]];
    }
    if (self.stuckDetail) {
        [detail insertString:@"played after: " atIndex:0];
        [detail appendFormat:@" · what happened: %@", self.stuckDetail];
        TPKHealthReport(TPKHealthStreamStart, TPKHealthStatusFailed, detail);
        return;
    }
    if (self.lastStuck && -self.lastStuckDate.timeIntervalSinceNow < 30 * 60) {
        NSDateFormatter *formatter = [NSDateFormatter new];
        formatter.dateFormat = @"HH:mm";
        [detail appendFormat:@" · earlier stuck stream (%@): %@", [formatter stringFromDate:self.lastStuckDate],
         self.lastStuck];
        TPKHealthReport(TPKHealthStreamStart, TPKHealthStatusWarning, detail);
        return;
    }
    TPKHealthReport(TPKHealthStreamStart, total > kTPKSlowStart ? TPKHealthStatusWarning : TPKHealthStatusOK, detail);
}

@end

NSString *TPKStreamStartSummary(NSString *channel, NSTimeInterval total, NSTimeInterval listReady,
                                NSTimeInterval qualitySwitch, NSString *proxy) {
    NSMutableString *text = [NSMutableString stringWithFormat:@"last: %.1f s (%@)", total, channel];
    if (listReady >= 0) [text appendFormat:@", stream info ready after %.1f s", listReady];
    if (qualitySwitch >= 0) [text appendFormat:@", saved quality switched at %.1f s", qualitySwitch];
    [text appendString:proxy.length ? [NSString stringWithFormat:@", ad-block proxy %@", proxy] : @", no ad-block proxy"];
    return text;
}

void TPKStreamStartBegan(id player) {
    dispatch_async(dispatch_get_main_queue(), ^{ [[TPKStreamStartTimer shared] beginForPlayer:player]; });
}

void TPKStreamStartNoteQualitySwitch(void) {
    dispatch_async(dispatch_get_main_queue(), ^{
        TPKStreamStartTimer *timer = [TPKStreamStartTimer shared];
        if (timer.timer && timer.qualitySwitch < 0) timer.qualitySwitch = timer.elapsed;
    });
}
