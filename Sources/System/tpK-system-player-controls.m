#import <CoreMedia/CoreMedia.h>
#import <UIKit/UIKit.h>
#import <objc/message.h>
#import <objc/runtime.h>
#import <math.h>

#import "System/tpK-system-home-features.h"
#import "System/tpK-system-player-controls.h"
#import "System/tpK-system-player-gestures.h"
#import "Localization/tpK-localization-manager.h"
#import "UI/tpK-oled-mode.h"

static NSString *const kTPKToolsKey = @"tpk_player_tools_enabled";
static NSString *const kTPKStatsKey = @"tpk_player_stats_enabled";
static NSString *const kTPKOverlayID = @"player-controls-overlay";
static char kTPKControlsStateKey, kTPKTheaterVODKey, kTPKStatsPanelKey;
static NSHashTable<UIView *> *tpk_playerViews;
static NSHashTable<UIView *> *tpk_controlsViews;

static Class tpk_legacyControlsClass(void) {
    static Class cls;
    if (!cls) cls = NSClassFromString(@"Twitch.TheaterPlayerControlsView");
    return cls;
}

BOOL tpk_isReactPlayerControlsContainer(UIView *view) {
    if (![view.accessibilityIdentifier isEqualToString:kTPKOverlayID]) return NO;
    Class cls = NSClassFromString(@"RCTViewComponentView");
    if (!cls || ![view isKindOfClass:cls]) return NO;

    BOOL back = NO, share = NO, secondary = NO;
    for (UIView *child in view.subviews) {
        NSString *identifier = child.accessibilityIdentifier;
        back |= [identifier isEqualToString:@"player-controls-back"];
        share |= [identifier isEqualToString:@"player-controls-share"];
        secondary |= [identifier isEqualToString:@"player-controls-cast"] ||
                     [identifier isEqualToString:@"player-controls-settings"];
    }
    if (!back || !share || !secondary) return NO;
    for (UIView *parent = view.superview; parent; parent = parent.superview) {
        NSString *identifier = parent.accessibilityIdentifier;
        if ([identifier isEqualToString:@"theatre-video-zoom-gesture-surface"] ||
            [identifier isEqualToString:@"theatre-screen"] ||
            [identifier isEqualToString:@"theatre-portrait-layout"]) return YES;
    }
    return NO;
}

BOOL tpk_isPlayerControlsContainer(UIView *view) {
    return view && (view.class == tpk_legacyControlsClass() ||
                    tpk_isReactPlayerControlsContainer(view));
}

BOOL tpk_isPlayerTheaterHostView(UIView *view) {
    if ([view.accessibilityIdentifier isEqualToString:@"theatre-screen"] ||
        [NSStringFromClass(view.class) isEqualToString:@"Twitch.TheaterView"]) return YES;

    UIResponder *responder = view.nextResponder;
    return [responder isKindOfClass:UIViewController.class] &&
           [NSStringFromClass(responder.class) containsString:@"PortalTheaterViewController"] &&
           ((UIViewController *)responder).viewIfLoaded == view;
}

UIView *tpk_playerTheaterHostForView(UIView *view) {
    for (UIView *parent = view; parent; parent = parent.superview) {
        if (tpk_isPlayerTheaterHostView(parent)) return parent;
    }
    return nil;
}

static BOOL tpk_playerViewIsVisible(UIView *view) {
    for (UIView *parent = view; parent; parent = parent.superview)
        if (parent.hidden || parent.alpha <= 0) return NO;
    return YES;
}

static id tpk_playerObject(id object, SEL selector) {
    return [object respondsToSelector:selector] ? ((id (*)(id, SEL))objc_msgSend)(object, selector) : nil;
}

static UIView *tpk_findPlayerVideoView(UIView *view, BOOL forGesture, id *resolvedPlayer) {
    UIWindow *window = [view isKindOfClass:UIWindow.class] ? (UIWindow *)view : view.window;
    if (!window || window.hidden) return nil;

    UIView *theater = tpk_playerTheaterHostForView(view);
    BOOL inPiP = forGesture && [NSStringFromClass(window.class) isEqualToString:@"Twitch.PictureInPictureWindow"];
    if (!theater && !inPiP && (forGesture || view != window)) return nil;

    UIView *videoView = nil;
    id player = nil;
    for (UIView *playerView in tpk_playerViews) {
        if (playerView.window != window) continue;
        UIView *host = theater ?: (inPiP ? window : tpk_playerTheaterHostForView(playerView));
        if (!host || ![playerView isDescendantOfView:host]) continue;
        if (!tpk_playerViewIsVisible(playerView)) continue;

        id candidate = tpk_playerObject(playerView, @selector(player));
        if (![candidate respondsToSelector:@selector(setRebufferToLive:)] ||
            ![candidate respondsToSelector:@selector(liveLatency)]) continue;
        if (player && player != candidate) return nil;
        player = candidate;
        videoView = playerView;
    }
    if (resolvedPlayer) *resolvedPlayer = player;
    return videoView;
}

id tpk_playerActivePlayerForView(UIView *view) {
    id player = nil;
    tpk_findPlayerVideoView(view, NO, &player);
    return player;
}

UIView *tpk_playerGestureVideoView(UIView *view) {
    return tpk_findPlayerVideoView(view, YES, NULL);
}

static BOOL tpk_reloadPlayerToLive(id player) {
    id media = tpk_playerObject(player, @selector(path));
    SEL load = @selector(load:), loadConfigured = @selector(load:configuration:);
    if (!media) {
        media = tpk_playerObject(player, @selector(source));
        load = @selector(loadSource:);
        loadConfigured = @selector(loadSource:configuration:);
    }
    if (!media) return NO;
    id configuration = tpk_playerObject(player, @selector(configuration));
    BOOL useConfiguration = configuration && [player respondsToSelector:loadConfigured];
    if (!useConfiguration && ![player respondsToSelector:load]) return NO;

    ((void (*)(id, SEL, BOOL))objc_msgSend)(player, @selector(setRebufferToLive:), YES);
    if (useConfiguration)
        ((void (*)(id, SEL, id, id))objc_msgSend)(player, loadConfigured, media, configuration);
    else
        ((void (*)(id, SEL, id))objc_msgSend)(player, load, media);
    if ([player respondsToSelector:@selector(play)])
        ((void (*)(id, SEL))objc_msgSend)(player, @selector(play));
    return YES;
}

BOOL tpk_playerToolsEnabled(void) {
    return [NSUserDefaults.standardUserDefaults boolForKey:kTPKToolsKey];
}

BOOL tpk_playerStatsEnabled(void) {
    return [NSUserDefaults.standardUserDefaults boolForKey:kTPKStatsKey];
}

static NSString *const kTPKMissingStat = @"—";

static double tpk_playerSeconds(id player, SEL selector) {
    if (![player respondsToSelector:selector]) return NAN;
    CMTime time = ((CMTime (*)(id, SEL))objc_msgSend)(player, selector);
    double seconds = CMTimeGetSeconds(time);
    return CMTIME_IS_NUMERIC(time) && isfinite(seconds) && seconds >= 0 ? seconds : NAN;
}

static NSString *tpk_secondsText(double seconds) {
    return isfinite(seconds) ? [NSString stringWithFormat:@"%.2fs", seconds] : kTPKMissingStat;
}

static long long tpk_playerInteger(id object, SEL selector) {
    return [object respondsToSelector:selector] ? ((long long (*)(id, SEL))objc_msgSend)(object, selector) : 0;
}

static float tpk_playerFloat(id object, SEL selector) {
    return [object respondsToSelector:selector] ? ((float (*)(id, SEL))objc_msgSend)(object, selector) : 0;
}

static NSString *tpk_bitrateText(long long bitrate) {
    if (bitrate <= 0) return kTPKMissingStat;
    if (bitrate >= 1000000) return [NSString stringWithFormat:@"%.2f Mbps", bitrate / 1000000.0];
    return [NSString stringWithFormat:@"%lld kbps", bitrate / 1000];
}

@interface TPKPlayerStatsPanel : UIView
- (void)setOpen:(BOOL)open;
@end

@implementation TPKPlayerStatsPanel {
    NSArray<UILabel *> *_rows;
    UILabel *_heading;
    NSTimer *_timer;
    __weak id _lastPlayer;
    double _lastLatency;
}

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (!self) return nil;
    self.accessibilityIdentifier = @"tpk_player_stats_panel";
    self.hidden = YES;
    self.layer.zPosition = 2000;
    self.layer.cornerRadius = 8;
    self.layer.borderWidth = 1;
    self.layer.borderColor = [UIColor colorWithWhite:1 alpha:0.18].CGColor;
    self.clipsToBounds = YES;
    UIPanGestureRecognizer *pan = [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(drag:)];
    pan.cancelsTouchesInView = NO;
    [self addGestureRecognizer:pan];

    _heading = [UILabel new];
    _heading.text = @"Video Player Stats";
    _heading.textColor = UIColor.whiteColor;
    _heading.font = [UIFont boldSystemFontOfSize:12.5];
    _heading.textAlignment = NSTextAlignmentCenter;
    [self addSubview:_heading];

    NSMutableArray *rows = [NSMutableArray arrayWithCapacity:13];
    for (NSUInteger i = 0; i < 13; i++) {
        UILabel *label = [UILabel new];
        label.textColor = UIColor.whiteColor;
        label.font = [UIFont systemFontOfSize:10.5];
        label.adjustsFontSizeToFitWidth = YES;
        label.minimumScaleFactor = 0.75;
        [self addSubview:label];
        [rows addObject:label];
    }
    _rows = [rows copy];
    return self;
}

- (void)layoutSubviews {
    [super layoutSubviews];
    CGFloat width = CGRectGetWidth(self.bounds);
    _heading.frame = CGRectMake(7, 7, width - 14, 15);
    CGFloat rowHeight = (CGRectGetHeight(self.bounds) - 32) / _rows.count;
    for (NSUInteger i = 0; i < _rows.count; i++)
        _rows[i].frame = CGRectMake(8, 25 + i * rowHeight, width - 16, rowHeight);
}

static CGRect tpk_clampStatsFrame(CGRect frame, CGRect bounds) {
    if (CGRectGetWidth(bounds) >= CGRectGetWidth(frame))
        frame.origin.x = MIN(MAX(frame.origin.x, CGRectGetMinX(bounds)), CGRectGetMaxX(bounds) - CGRectGetWidth(frame));
    if (CGRectGetHeight(bounds) >= CGRectGetHeight(frame))
        frame.origin.y = MIN(MAX(frame.origin.y, CGRectGetMinY(bounds)), CGRectGetMaxY(bounds) - CGRectGetHeight(frame));
    return frame;
}

- (void)drag:(UIPanGestureRecognizer *)gesture {
    UIView *host = self.superview;
    if (!host) return;
    CGPoint offset = [gesture translationInView:host];
    self.frame = tpk_clampStatsFrame(CGRectOffset(self.frame, offset.x, offset.y), host.bounds);
    [gesture setTranslation:CGPointZero inView:host];
}

- (void)didMoveToWindow {
    [super didMoveToWindow];
    if (!self.window) [self setOpen:NO];
}

- (void)setOpen:(BOOL)open {
    self.hidden = !open;
    [_timer invalidate];
    _timer = nil;
    if (!open) return;

    _lastLatency = NAN;
    [self refreshStats];
    if (self.hidden) return;
    __weak typeof(self) weakSelf = self;
    _timer = [NSTimer scheduledTimerWithTimeInterval:1 repeats:YES block:^(NSTimer *timer) {
        TPKPlayerStatsPanel *panel = weakSelf;
        if (panel) [panel refreshStats];
        else [timer invalidate];
    }];
    _timer.tolerance = 0.1;
}

- (void)refreshStats {
    UIView *host = self.superview;
    if (!self.window || !tpk_playerToolsEnabled() || !tpk_playerStatsEnabled() ||
        [objc_getAssociatedObject(host, &kTPKTheaterVODKey) boolValue]) {
        [self setOpen:NO];
        return;
    }
    if (!tpk_playerViewIsVisible(host)) return;
    id player = tpk_playerActivePlayerForView(host);
    if (player && player != _lastPlayer) {
        _lastPlayer = player;
        _lastLatency = NAN;
    }
    double latency = tpk_playerSeconds(player, @selector(liveLatency));
    if (isfinite(latency)) _lastLatency = latency;
    self.backgroundColor = TPKOLEDModeEnabled() ? UIColor.blackColor : [UIColor colorWithWhite:0.07 alpha:0.97];

    NSString *latencyLine = [@"Latency: " stringByAppendingString:tpk_secondsText(_lastLatency)];
    if (!player) {
        for (UILabel *row in _rows) row.text = kTPKMissingStat;
        _rows[0].text = latencyLine;
        _rows[1].text = @"Player: unavailable";
        return;
    }

    id quality = tpk_playerObject(player, @selector(quality));
    CGSize size = [player respondsToSelector:@selector(videoSize)]
        ? ((CGSize (*)(id, SEL))objc_msgSend)(player, @selector(videoSize)) : CGSizeZero;
    long long width = tpk_playerInteger(quality, @selector(width));
    long long height = tpk_playerInteger(quality, @selector(height));
    if (width <= 0) width = (long long)size.width;
    if (height <= 0) height = (long long)size.height;
    long long bitrate = tpk_playerInteger(player, @selector(videoBitrate));
    if (bitrate <= 0) bitrate = tpk_playerInteger(quality, @selector(bitrate));
    float fps = tpk_playerFloat(quality, @selector(framerate));
    SEL lowLatencySelector = [player respondsToSelector:@selector(liveLowLatency)]
        ? @selector(liveLowLatency) : @selector(isLiveLowLatency);
    BOOL lowLatency = [player respondsToSelector:lowLatencySelector] &&
        ((BOOL (*)(id, SEL))objc_msgSend)(player, lowLatencySelector);
    NSString *name = tpk_playerObject(quality, @selector(name));
    if (![name isKindOfClass:NSString.class] || !name.length) name = kTPKMissingStat;

    NSString *resolution = width > 0 && height > 0 ? [NSString stringWithFormat:@"%lld×%lld", width, height] : kTPKMissingStat;
    NSString *framerate = fps > 0 ? [NSString stringWithFormat:@"%.2g fps", fps] : kTPKMissingStat;
    NSArray<NSString *> *lines = @[
        latencyLine,
        [NSString stringWithFormat:@"Low Latency Mode: %@", lowLatency ? @"Yes" : @"No"],
        [@"Resolution: " stringByAppendingString:resolution],
        [@"Framerate: " stringByAppendingString:framerate],
        [@"Bitrate: " stringByAppendingString:tpk_bitrateText(bitrate)],
        [@"Average Bitrate: " stringByAppendingString:tpk_bitrateText(tpk_playerInteger(player, @selector(averageBitrate)))],
        [@"Bandwidth: " stringByAppendingString:tpk_bitrateText(tpk_playerInteger(player, @selector(bandwidthEstimate)))],
        [NSString stringWithFormat:@"Dropped Frames: %lld", MAX(0LL, tpk_playerInteger(player, @selector(videoFramesDropped)))],
        [NSString stringWithFormat:@"Decoded Frames: %lld", MAX(0LL, tpk_playerInteger(player, @selector(videoFramesDecoded)))],
        [NSString stringWithFormat:@"Playback Rate: %.2fx", tpk_playerFloat(player, @selector(playbackRate))],
        [@"Buffer: " stringByAppendingString:tpk_secondsText(tpk_playerSeconds(player, @selector(buffered)))],
        [@"Position: " stringByAppendingString:tpk_secondsText(tpk_playerSeconds(player, @selector(position)))],
        [@"Quality: " stringByAppendingString:name],
    ];
    for (NSUInteger i = 0; i < _rows.count; i++)
        if (![_rows[i].text isEqualToString:lines[i]]) _rows[i].text = lines[i];
}
@end

@interface TPKPlayerControlsState : NSObject
@property (nonatomic, weak) UIView *view;
@property (nonatomic, readonly, getter=isReact) BOOL react;
@property (nonatomic, weak) UIView *viewerAnchor;
@property (nonatomic, weak) UIView *muteAnchor;
@property (nonatomic, strong) UIStackView *ownedStack;
- (instancetype)initWithView:(UIView *)view react:(BOOL)react;
- (void)refresh;
- (void)stopTimer;
- (void)sizeIconButton:(UIButton *)button;
- (void)refreshOrientation;
- (void)removeButtons;
@end

static TPKPlayerControlsState *tpk_controlsState(UIView *view) {
    return objc_getAssociatedObject(view, &kTPKControlsStateKey);
}

static UIView *tpk_findControl(UIView *view, NSString *identifier) {
    if ([view.accessibilityIdentifier isEqualToString:identifier]) return view;
    for (UIView *child in view.subviews) {
        UIView *found = tpk_findControl(child, identifier);
        if (found) return found;
    }
    return nil;
}

static id tpk_legacyOutlet(UIView *view, SEL selector) {
    Ivar ivar = class_getInstanceVariable(view.class, sel_getName(selector));
    const char *type = ivar ? ivar_getTypeEncoding(ivar) : NULL;
    id value = type && type[0] == '@' ? object_getIvar(view, ivar) : nil;
    return value ?: tpk_playerObject(view, selector);
}

static UIStackView *tpk_newButtonStack(UIView *view, UIView *leading, UIView *trailing, UIView *center, BOOL react) {
    UIStackView *stack = [UIStackView new];
    stack.translatesAutoresizingMaskIntoConstraints = NO;
    stack.alignment = UIStackViewAlignmentCenter;
    stack.spacing = 4;
    stack.accessibilityIdentifier = @"tpk_player_buttons_stack";
    [view addSubview:stack];
    CGFloat inset = react ? 4 : 8;
    NSLayoutXAxisAnchor *end = trailing ? trailing.leadingAnchor : view.trailingAnchor;
    [NSLayoutConstraint activateConstraints:@[
        [stack.leadingAnchor constraintEqualToAnchor:leading.trailingAnchor constant:inset],
        [stack.trailingAnchor constraintLessThanOrEqualToAnchor:end constant:-inset],
        [stack.centerYAnchor constraintEqualToAnchor:center.centerYAnchor],
        [stack.heightAnchor constraintEqualToConstant:react ? 40 : 24],
    ]];
    [view bringSubviewToFront:stack];
    return stack;
}

UIStackView *tpk_playerReactControlsButtonStack(UIView *view) {
    TPKPlayerControlsState *state = tpk_controlsState(view);
    if (!state.isReact) return nil;
    if (state.ownedStack.superview == view) return state.ownedStack;
    UIView *viewer = tpk_findControl(view, @"viewer-stats");
    UIView *mute = tpk_findControl(view, @"player-controls-mute");
    if (!viewer || !mute) return nil;
    state.viewerAnchor = viewer;
    state.muteAnchor = mute;
    state.ownedStack = tpk_newButtonStack(view, viewer, mute, mute, YES);
    return state.ownedStack;
}

static UIStackView *tpk_parentStack(UIView *view, UIView *controls) {
    UIView *parent = view.superview;
    return [parent isKindOfClass:UIStackView.class] && [parent isDescendantOfView:controls]
        ? (UIStackView *)parent : nil;
}

static UIStackView *tpk_legacyStack(UIView *view, SEL selector) {
    UIStackView *stack = tpk_legacyOutlet(view, selector);
    return [stack isKindOfClass:UIStackView.class] && [stack isDescendantOfView:view] ? stack : nil;
}

static UIStackView *tpk_toolsStack(TPKPlayerControlsState *state, UIView **anchor) {
    UIView *view = state.view;
    if (state.isReact) return tpk_playerReactControlsButtonStack(view);
    if (state.ownedStack.superview == view) return state.ownedStack;

    UIView *viewer = tpk_legacyOutlet(view, @selector(liveIndicatorView));
    UIStackView *stack = tpk_parentStack(viewer, view);
    if (stack) {
        *anchor = viewer;
        return stack;
    }
    if (viewer.superview == view) {
        state.ownedStack = tpk_newButtonStack(view, viewer, nil, viewer, NO);
        return state.ownedStack;
    }

    SEL buttonSelectors[] = { @selector(shareButton), @selector(rotateButton) };
    for (NSUInteger i = 0; i < sizeof(buttonSelectors) / sizeof(buttonSelectors[0]); i++) {
        UIView *button = tpk_legacyOutlet(view, buttonSelectors[i]);
        stack = tpk_parentStack(button, view);
        if (!stack) continue;
        *anchor = button;
        return stack;
    }
    return tpk_legacyStack(view, @selector(topRightStackView)) ?:
           tpk_legacyStack(view, @selector(bottomRightStackView)) ?:
           tpk_legacyStack(view, @selector(topLeftStackView));
}

static void tpk_registerHitTarget(UIView *view, UIButton *button, BOOL registered) {
    SEL setter = @selector(setAllButtons:);
    if (![view respondsToSelector:setter]) return;
    NSArray *current = tpk_legacyOutlet(view, @selector(allButtons));
    if (![current isKindOfClass:NSArray.class] || [current containsObject:button] == registered) return;
    NSMutableArray *buttons = [current mutableCopy];
    if (registered) [buttons addObject:button];
    else [buttons removeObjectIdenticalTo:button];
    ((void (*)(id, SEL, id))objc_msgSend)(view, setter, buttons);
}

@implementation TPKPlayerControlsState {
    UIButton *_delay;
    UIButton *_stats;
    UIButton *_rotation;
    NSTimer *_timer;
    __weak id _lastPlayer;
    double _lastLatency;
    BOOL _reloading;
}

- (instancetype)initWithView:(UIView *)view react:(BOOL)react {
    self = [super init];
    if (self) {
        _view = view;
        _react = react;
        _lastLatency = NAN;
    }
    return self;
}

- (void)dealloc {
    [_timer invalidate];
}

- (BOOL)liveToolsEnabled {
    UIView *host = tpk_playerTheaterHostForView(self.view);
    return self.view.window && tpk_playerToolsEnabled() &&
           ![objc_getAssociatedObject(host, &kTPKTheaterVODKey) boolValue];
}

- (UIButton *)attachButton:(NSString *)identifier action:(SEL)action inset:(CGFloat)inset
                   toStack:(UIStackView *)stack after:(UIView *)anchor {
    UIButton *button = [UIButton buttonWithType:UIButtonTypeSystem];
    button.translatesAutoresizingMaskIntoConstraints = NO;
    button.accessibilityIdentifier = identifier;
    button.tintColor = UIColor.whiteColor;
    button.contentEdgeInsets = UIEdgeInsetsMake(0, inset, 0, inset);
    [button addTarget:self action:action forControlEvents:UIControlEventTouchUpInside];
    NSUInteger index = anchor ? [stack.arrangedSubviews indexOfObjectIdenticalTo:anchor] : NSNotFound;
    if (index == NSNotFound) [stack addArrangedSubview:button];
    else [stack insertArrangedSubview:button atIndex:index + 1];
    if (!self.isReact) tpk_registerHitTarget(self.view, button, YES);
    return button;
}

- (void)removeButton:(UIButton *)button {
    if (!button) return;
    if (!self.isReact) tpk_registerHitTarget(self.view, button, NO);
    UIView *parent = button.superview;
    if ([parent isKindOfClass:UIStackView.class])
        [(UIStackView *)parent removeArrangedSubview:button];
    [button removeFromSuperview];
}

- (void)updateDelay {
    UIView *view = self.view;
    if (!view.window) {
        [self stopTimer];
        return;
    }
    if (!_delay || !tpk_playerViewIsVisible(view)) return;
    id player = tpk_playerActivePlayerForView(view);
    if (player && _lastPlayer != player) {
        _lastPlayer = player;
        _lastLatency = NAN;
    }
    double latency = tpk_playerSeconds(player, @selector(liveLatency));
    if (isfinite(latency)) _lastLatency = latency;
    NSString *title = isfinite(_lastLatency) ? [NSString stringWithFormat:@"%.1fs", _lastLatency] :
        (player ? @"LIVE" : kTPKMissingStat);
    if (![_delay.currentTitle isEqualToString:title]) [_delay setTitle:title forState:UIControlStateNormal];
    _delay.enabled = !_reloading;
    _delay.alpha = _reloading ? 0.55 : (player ? 1 : 0.65);
}

- (void)stopTimer {
    [_timer invalidate];
    _timer = nil;
}

- (void)startTimer {
    if (_timer || !_delay) return;
    __weak typeof(self) weakSelf = self;
    _timer = [NSTimer scheduledTimerWithTimeInterval:0.5 repeats:YES block:^(NSTimer *timer) {
        TPKPlayerControlsState *state = weakSelf;
        if (state) [state updateDelay];
        else [timer invalidate];
    }];
    _timer.tolerance = 0.1;
}

- (void)tpk_playerReloadButtonTapped:(UIButton *)sender {
    if (sender != _delay || _reloading || ![self liveToolsEnabled]) return;
    if (!tpk_reloadPlayerToLive(tpk_playerActivePlayerForView(self.view))) {
        [self updateDelay];
        return;
    }
    _reloading = YES;
    sender.enabled = NO;
    sender.alpha = 0.55;
    __weak typeof(self) weakSelf = self;
    __weak UIButton *button = sender;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.9 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        TPKPlayerControlsState *state = weakSelf;
        if (!state || !button || state->_delay != button) return;
        state->_reloading = NO;
        [state updateDelay];
    });
}

- (void)tpk_playerStatsButtonTapped:(UIButton *)sender {
    if (sender != _stats || ![self liveToolsEnabled] || !tpk_playerStatsEnabled()) return;
    UIView *view = self.view;
    UIView *host = tpk_playerTheaterHostForView(view);
    if (!host) return;
    TPKPlayerStatsPanel *panel = objc_getAssociatedObject(host, &kTPKStatsPanelKey);
    if (!panel) {
        CGRect controls = [view convertRect:view.bounds toView:host];
        CGRect frame = CGRectMake(CGRectGetMinX(controls) + 8, CGRectGetMinY(controls) + 8, 238, 200);
        panel = [[TPKPlayerStatsPanel alloc] initWithFrame:tpk_clampStatsFrame(frame, host.bounds)];
        [host addSubview:panel];
        objc_setAssociatedObject(host, &kTPKStatsPanelKey, panel, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    if (panel.hidden) {
        panel.frame = tpk_clampStatsFrame(panel.frame, host.bounds);
        [host bringSubviewToFront:panel];
    }
    [panel setOpen:panel.hidden];
}

- (void)tpk_orientationButtonTapped:(UIButton *)sender {
    tpk_togglePlayerOrientationLock(sender);
}

- (void)refreshOrientation {
    if (!tpk_orientationLockButtonEnabled()) {
        [self removeButton:_rotation];
        _rotation = nil;
        return;
    }
    if (!_rotation) {
        UIView *view = self.view;
        UIView *share = nil;
        UIStackView *stack;
        if (self.isReact) {
            stack = tpk_playerReactControlsButtonStack(view);
        } else {
            share = tpk_legacyOutlet(view, @selector(shareButton)) ?: tpk_findControl(view, @"share_button");
            stack = tpk_parentStack(share, view) ?: tpk_legacyStack(view, @selector(topRightStackView));
        }
        if (!stack) return;
        _rotation = [self attachButton:@"tpk_lock_button" action:@selector(tpk_orientationButtonTapped:) inset:2 toStack:stack after:share];
        if (self.isReact) [self sizeIconButton:_rotation];
    }
    BOOL locked = tpk_isOrientationLocked();
    UIImageSymbolConfiguration *configuration = [UIImageSymbolConfiguration configurationWithPointSize:18 weight:UIImageSymbolWeightMedium];
    NSString *symbol = locked ? @"lock.rotation" : @"lock.rotation.open";
    [_rotation setImage:[UIImage systemImageNamed:symbol withConfiguration:configuration] forState:UIControlStateNormal];
    _rotation.tintColor = locked ? [UIColor colorWithRed:0.55 green:0.25 blue:0.95 alpha:1] : UIColor.whiteColor;
    _rotation.accessibilityLabel = locked ? L(@"a11y_unlock_orientation") : L(@"a11y_lock_orientation");
}

- (void)sizeIconButton:(UIButton *)button {
    [NSLayoutConstraint activateConstraints:@[
        [button.widthAnchor constraintEqualToConstant:40],
        [button.heightAnchor constraintEqualToConstant:40],
    ]];
}

- (void)installDelay {
    UIView *anchor = nil;
    UIStackView *stack = tpk_toolsStack(self, &anchor);
    if (!stack) return;
    _delay = [self attachButton:@"tpk_player_reload_button" action:@selector(tpk_playerReloadButtonTapped:) inset:6 toStack:stack after:anchor];
    _delay.accessibilityLabel = @"Reset stream delay";
    _delay.accessibilityHint = @"Reload the live stream";
    _delay.titleLabel.font = [UIFont monospacedDigitSystemFontOfSize:13 weight:UIFontWeightSemibold];
    [_delay setTitle:@"LIVE" forState:UIControlStateNormal];
    [_delay setTitleColor:UIColor.whiteColor forState:UIControlStateNormal];
    [_delay setTitleColor:UIColor.whiteColor forState:UIControlStateDisabled];
    _delay.layer.cornerRadius = 12;
    _delay.layer.borderWidth = 1;
    _delay.layer.borderColor = [UIColor colorWithWhite:1 alpha:0.35].CGColor;
    [NSLayoutConstraint activateConstraints:@[
        [_delay.heightAnchor constraintEqualToConstant:24],
        [_delay.widthAnchor constraintGreaterThanOrEqualToConstant:54],
    ]];
}

- (void)installStats {
    _stats = [self attachButton:@"tpk_player_stats_button" action:@selector(tpk_playerStatsButtonTapped:) inset:3
                        toStack:(UIStackView *)_delay.superview after:_delay];
    _stats.accessibilityLabel = @"Video player statistics";
    _stats.accessibilityHint = @"Show stream statistics";
    UIImage *icon = [UIImage systemImageNamed:@"chart.bar"];
    if (icon) {
        [_stats setImage:icon forState:UIControlStateNormal];
    } else {
        [_stats setTitle:@"Stats" forState:UIControlStateNormal];
        _stats.titleLabel.font = [UIFont boldSystemFontOfSize:11];
    }
    if (self.isReact) [self sizeIconButton:_stats];
}

- (void)refresh {
    if ([self liveToolsEnabled]) {
        if (!_delay) [self installDelay];
        if (_delay && tpk_playerStatsEnabled()) {
            if (!_stats) [self installStats];
        } else if (_stats) {
            [self removeButton:_stats];
            _stats = nil;
        }
        [self updateDelay];
        [self startTimer];
    } else {
        [self removeButton:_stats];
        [self removeButton:_delay];
        _stats = nil;
        _delay = nil;
        _reloading = NO;
        _lastLatency = NAN;
        [self stopTimer];
    }
    [self refreshOrientation];
}

- (void)removeButtons {
    [self stopTimer];
    [self removeButton:_stats];
    [self removeButton:_delay];
    [self removeButton:_rotation];
    _stats = nil;
    _delay = nil;
    _rotation = nil;
    _reloading = NO;
    [self.ownedStack removeFromSuperview];
    self.ownedStack = nil;
    self.viewerAnchor = nil;
    self.muteAnchor = nil;
}

@end

static void tpk_detachControls(UIView *view, TPKPlayerControlsState *state) {
    if (!state) return;
    [tpk_controlsViews removeObject:view];
    [state removeButtons];
    objc_setAssociatedObject(view, &kTPKControlsStateKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

void tpk_handlePlayerReloadViewLifecycle(UIView *view) {
    TPKPlayerControlsState *state = tpk_controlsState(view);
    if (!view.window) {
        tpk_detachControls(view, state);
        return;
    }
    if (!state) {
        BOOL react = tpk_isReactPlayerControlsContainer(view);
        if (!react && view.class != tpk_legacyControlsClass()) return;
        state = [[TPKPlayerControlsState alloc] initWithView:view react:react];
        objc_setAssociatedObject(view, &kTPKControlsStateKey, state, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        if (!tpk_controlsViews) tpk_controlsViews = [NSHashTable weakObjectsHashTable];
        [tpk_controlsViews addObject:view];
    }
    [state refresh];
}

void tpk_refreshPlayerOrientationButtons(void) {
    for (UIView *view in tpk_controlsViews.allObjects)
        if (view.window) [tpk_controlsState(view) refreshOrientation];
}

UIView *tpk_playerOrientationGeometryView(UIView *host) {
    if (host.window.hidden) return nil;
    for (UIView *view in tpk_controlsViews) {
        if (!view.window || view.window.hidden) continue;
        if (!host || (view.window == host.window && [view isDescendantOfView:host]))
            return tpk_playerGestureGeometryViewForControls(view);
    }
    return host.window ? host : nil;
}

static void tpk_setPlayerOption(NSString *key, BOOL enabled) {
    [NSUserDefaults.standardUserDefaults setBool:enabled forKey:key];
    dispatch_async(dispatch_get_main_queue(), ^{
        for (UIView *view in tpk_controlsViews.allObjects)
            if (view.window) [tpk_controlsState(view) refresh];
    });
}

void tpk_setPlayerToolsEnabled(BOOL enabled) {
    tpk_setPlayerOption(kTPKToolsKey, enabled);
}

void tpk_setPlayerStatsEnabled(BOOL enabled) {
    tpk_setPlayerOption(kTPKStatsKey, enabled);
}

void tpk_setPlayerReloadVODState(UIView *view, BOOL isVOD) {
    UIView *host = tpk_playerTheaterHostForView(view);
    if (!host || [objc_getAssociatedObject(host, &kTPKTheaterVODKey) boolValue] == isVOD) return;
    objc_setAssociatedObject(host, &kTPKTheaterVODKey, isVOD ? @YES : nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    if (isVOD) [(TPKPlayerStatsPanel *)objc_getAssociatedObject(host, &kTPKStatsPanelKey) setOpen:NO];
    for (UIView *controls in tpk_controlsViews.allObjects)
        if (tpk_playerTheaterHostForView(controls) == host) [tpk_controlsState(controls) refresh];
}

static IMP tpk_originalIVSWindow, tpk_originalLegacyWindow, tpk_originalReactWindow;
static IMP tpk_originalMountChild, tpk_originalUnmountChild, tpk_originalRecycle;

static BOOL tpk_playerInstallReactHook(Class cls, SEL selector,
                                        IMP replacement, IMP *original) {
    if (*original) return YES;
    Method method = class_getInstanceMethod(cls, selector);
    if (!method) return NO;
    class_addMethod(cls, selector, method_getImplementation(method), method_getTypeEncoding(method));
    method = class_getInstanceMethod(cls, selector);
    *original = method_setImplementation(method, replacement);
    return *original != NULL;
}

static void tpk_playerReactControlsDidMountChild(UIView *view) {
    if (![view.accessibilityIdentifier isEqualToString:kTPKOverlayID]) return;
    if (tpk_controlsState(view).ownedStack.superview == view) return;
    tpk_handlePlayerReloadViewLifecycle(view);
}

static void tpk_playerMount(id view, SEL selector, UIView *child, NSInteger index) {
    ((void (*)(id, SEL, id, NSInteger))tpk_originalMountChild)(view, selector, child, index);
    tpk_playerReactControlsDidMountChild(view);
}

static void tpk_playerUnmount(id view, SEL selector, UIView *child, NSInteger index) {
    TPKPlayerControlsState *state = tpk_controlsState(view);
    if ([state.viewerAnchor isDescendantOfView:child] || [state.muteAnchor isDescendantOfView:child])
        [state removeButtons];
    ((void (*)(id, SEL, id, NSInteger))tpk_originalUnmountChild)(view, selector, child, index);
}

static void tpk_playerRecycle(UIView *view, SEL selector) {
    tpk_detachControls(view, tpk_controlsState(view));
    ((void (*)(id, SEL))tpk_originalRecycle)(view, selector);
}

static void tpk_playerReactWindow(UIView *view, SEL selector) {
    ((void (*)(id, SEL))tpk_originalReactWindow)(view, selector);
    if (tpk_controlsState(view) || [view.accessibilityIdentifier isEqualToString:kTPKOverlayID])
        tpk_handlePlayerReloadViewLifecycle(view);
}

static void tpk_playerLegacyWindow(UIView *view, SEL selector) {
    ((void (*)(id, SEL))tpk_originalLegacyWindow)(view, selector);
    tpk_handlePlayerReloadViewLifecycle(view);
}

static void tpk_playerIVSWindow(UIView *view, SEL selector) {
    ((void (*)(id, SEL))tpk_originalIVSWindow)(view, selector);
    if (view.window) {
        if (!tpk_playerViews) tpk_playerViews = [NSHashTable weakObjectsHashTable];
        [tpk_playerViews addObject:view];
        tpk_notePlayerGestureWindow(view.window);
    } else {
        [tpk_playerViews removeObject:view];
    }
}

void tpk_setupPlayerReloadRuntimeHooks(void) {
    tpk_playerInstallReactHook(NSClassFromString(@"IVSPlayerView"), @selector(didMoveToWindow),
        (IMP)tpk_playerIVSWindow, &tpk_originalIVSWindow);
    tpk_playerInstallReactHook(tpk_legacyControlsClass(), @selector(didMoveToWindow),
        (IMP)tpk_playerLegacyWindow, &tpk_originalLegacyWindow);

    Class react = NSClassFromString(@"RCTViewComponentView");
    if (!react) return;
    tpk_playerInstallReactHook(react, @selector(didMoveToWindow), (IMP)tpk_playerReactWindow, &tpk_originalReactWindow);
    tpk_playerInstallReactHook(react, NSSelectorFromString(@"mountChildComponentView:index:"),
        (IMP)tpk_playerMount, &tpk_originalMountChild);
    tpk_playerInstallReactHook(react, NSSelectorFromString(@"unmountChildComponentView:index:"),
        (IMP)tpk_playerUnmount, &tpk_originalUnmountChild);
    tpk_playerInstallReactHook(react, NSSelectorFromString(@"prepareForRecycle"),
        (IMP)tpk_playerRecycle, &tpk_originalRecycle);
}
