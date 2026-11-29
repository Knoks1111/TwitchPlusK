/* Theater player gestures: brightness on one side, volume on the other. */

#import <AVFoundation/AVFoundation.h>
#import <MediaPlayer/MediaPlayer.h>
#import <dispatch/dispatch.h>
#import <objc/runtime.h>
#import <UIKit/UIKit.h>
#import <UIKit/UIGestureRecognizerSubclass.h>
#import <math.h>
#import "System/tpK-system-player-gestures.h"
#import "System/tpK-system-player-controls.h"
#import "Localization/tpK-localization-manager.h"
#import "UI/tpK-oled-mode.h"

static NSString *const kTPKPlayerGesturesEnabledKey =
    @"tpk_player_gestures_enabled";
static NSString *const kTPKPlayerGesturesSensitivityKey =
    @"tpk_player_gestures_sensitivity";
static NSString *const kTPKPlayerGesturesDeadZoneKey =
    @"tpk_player_gestures_dead_zone";
static NSString *const kTPKPlayerGesturesLeftAssignmentKey =
    @"tpk_player_gestures_left_assignment";
static NSString *const kTPKPlayerGesturesRightAssignmentKey =
    @"tpk_player_gestures_right_assignment";
static NSString *const kTPKPlayerGesturesLegacyBrightnessEnabledKey =
    @"tpk_player_gestures_brightness_enabled";
static NSString *const kTPKPlayerGesturesLegacyVolumeEnabledKey =
    @"tpk_player_gestures_volume_enabled";
static NSString *const kTPKPlayerGesturesLegacyBrightnessSideKey =
    @"tpk_player_gestures_brightness_side";
static NSString *const kTPKPlayerGesturesLegacyVolumeSideKey =
    @"tpk_player_gestures_volume_side";

static const CGFloat kTPKPlayerGesturesDefaultSensitivity = 1.0;
static const NSInteger kTPKPlayerGesturesDefaultDeadZone = 20;
static const CGFloat kTPKPlayerGesturesMinimumSensitivity = 1.0;
static const CGFloat kTPKPlayerGesturesMaximumSensitivity = 5.0;
static const CGFloat kTPKPlayerGestureVerticalTolerance = 0.75;
static const CGFloat kTPKPlayerGestureMinimumFakeBrightness = -0.70;
static const NSInteger kTPKPlayerGesturesMinimumDeadZone = 0;
static const NSInteger kTPKPlayerGesturesMaximumDeadZone = 100;

static char kTPKPlayerGestureRecognizerKey;
static NSHashTable<UIWindow *> *s_playerGestureWindows;
static char kTPKPlayerGestureOverlayKey;
static CGFloat tpk_playerGestureFakeBrightness;
@class TPKPlayerHUD;
static __weak TPKPlayerHUD *s_dimmedHUD;

static UIImage *tpk_playerGestureCachedSystemImage(NSString *name) {
    if (!name.length) return nil;

    static NSCache<NSString *, UIImage *> *cache;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        cache = [[NSCache alloc] init];
    });

    UIImage *image = [cache objectForKey:name];
    if (!image) {
        image = [UIImage systemImageNamed:name];
        if (image) [cache setObject:image forKey:name];
    }
    return image;
}

static void tpk_playerGestureRefreshExistingViews(void);

@interface TPKPlayerBrightnessIcon : UIView
@property (nonatomic) CGFloat level;
@end

@implementation TPKPlayerBrightnessIcon
- (void)drawRect:(CGRect)rect {
    CGContextRef context = UIGraphicsGetCurrentContext();
    if (!context) return;

    CGRect bounds = self.bounds;
    CGFloat size = MIN(CGRectGetWidth(bounds), CGRectGetHeight(bounds));
    CGFloat x = CGRectGetMidX(bounds), y = CGRectGetMidY(bounds);
    CGFloat core = size * 0.19, level = self.level;
    CGContextSetFillColorWithColor(context, UIColor.whiteColor.CGColor);
    CGContextFillEllipseInRect(context, CGRectMake(x - core, y - core, core * 2, core * 2));

    if (level < 0) {
        CGFloat progress = level / kTPKPlayerGestureMinimumFakeBrightness;
        CGFloat radius = core * progress;
        CGContextSetBlendMode(context, kCGBlendModeClear);
        CGContextFillEllipseInRect(context, CGRectMake(x + core * 0.78 * progress - radius,
            y - radius, radius * 2, radius * 2));
        return;
    }
    if (level <= 0) return;

    CGContextSetStrokeColorWithColor(context, UIColor.whiteColor.CGColor);
    CGContextSetAlpha(context, 0.25 + 0.75 * level);
    CGContextSetLineWidth(context, MAX(1, size * 0.075));
    CGContextSetLineCap(context, kCGLineCapRound);
    CGFloat start = core + size * 0.13, end = start + size * 0.16 * level;
    for (NSUInteger index = 0; index < 8; index++) {
        CGFloat angle = index * M_PI / 4;
        CGFloat dx = cos(angle), dy = sin(angle);
        CGContextMoveToPoint(context, x + dx * start, y + dy * start);
        CGContextAddLineToPoint(context, x + dx * end, y + dy * end);
    }
    CGContextStrokePath(context);
}
@end

@interface TPKPlayerHUD : UIView
- (void)showText:(NSString *)text icon:(NSString *)icon level:(CGFloat)level
            tint:(UIColor *)tint video:(UIView *)video;
- (void)setDimming:(CGFloat)opacity;
@end

@implementation TPKPlayerHUD {
    UIView *_pill, *_dimmer;
    UIImageView *_icon;
    TPKPlayerBrightnessIcon *_brightness;
    UILabel *_label;
    __weak UIView *_video;
    dispatch_source_t _hideTimer;
    BOOL _oled;
}

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (!self) return nil;
    self.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    self.layer.zPosition = 1000;
    self.userInteractionEnabled = NO;
    self.accessibilityElementsHidden = YES;

    _pill = [[UIView alloc] initWithFrame:CGRectMake(0, 0, 156, 32)];
    _pill.layer.cornerRadius = 16;
    _pill.clipsToBounds = YES;
    _pill.layer.borderWidth = 1;
    _pill.layer.borderColor = [UIColor colorWithRed:0.569 green:0.278 blue:1 alpha:1].CGColor;
    _pill.alpha = 0;
    [self addSubview:_pill];

    CGRect iconFrame = CGRectMake(11, 9, 14, 14);
    _icon = [[UIImageView alloc] initWithFrame:iconFrame];
    _icon.contentMode = UIViewContentModeScaleAspectFit;
    _brightness = [[TPKPlayerBrightnessIcon alloc] initWithFrame:iconFrame];
    _brightness.opaque = NO;
    _label = [[UILabel alloc] initWithFrame:CGRectMake(31, 0, 115, 32)];
    _label.textColor = UIColor.whiteColor;
    _label.font = [UIFont boldSystemFontOfSize:13];
    _label.textAlignment = NSTextAlignmentCenter;
    _label.adjustsFontSizeToFitWidth = YES;
    _label.minimumScaleFactor = 0.85;
    for (UIView *view in @[_icon, _brightness, _label]) [_pill addSubview:view];
    return self;
}

- (void)dealloc {
    if (_hideTimer) dispatch_source_cancel(_hideTimer);
}

- (void)layoutSubviews {
    [super layoutSubviews];
    _dimmer.frame = self.bounds;
    UIView *video = _video;
    CGRect area = video && video.window == self.window ? [video convertRect:video.bounds toView:self] : CGRectZero;
    if (CGRectIsEmpty(area)) area = self.bounds;
    CGFloat x = MIN(MAX(8, CGRectGetMidX(area) - 78), MAX(8, CGRectGetWidth(self.bounds) - 164));
    CGFloat top = CGRectGetMinY(area) + 8;
    if (!_video) top = self.safeAreaInsets.top + 8;
    CGFloat y = MIN(MAX(8, top), MAX(8, CGRectGetHeight(self.bounds) - 40));
    CGRect frame = CGRectMake(x, y, 156, 32);
    if (!CGRectEqualToRect(_pill.frame, frame)) _pill.frame = frame;
}

- (void)safeAreaInsetsDidChange {
    [super safeAreaInsetsDidChange];
    [self setNeedsLayout];
}

- (void)setDimming:(CGFloat)opacity {
    if (!_dimmer && opacity > 0) {
        _dimmer = [[UIView alloc] initWithFrame:self.bounds];
        _dimmer.backgroundColor = UIColor.blackColor;
        [self insertSubview:_dimmer belowSubview:_pill];
    }
    if (fabs(_dimmer.alpha - opacity) >= 0.001) _dimmer.alpha = opacity;
}

- (void)showText:(NSString *)text icon:(NSString *)icon level:(CGFloat)level
            tint:(UIColor *)tint video:(UIView *)video {
    _video = video;
    [self setNeedsLayout];
    [self layoutIfNeeded];

    BOOL oled = TPKOLEDModeEnabled();
    if (!_pill.backgroundColor || _oled != oled) {
        _oled = oled;
        _pill.backgroundColor = oled ? UIColor.blackColor : [UIColor colorWithWhite:0.08 alpha:1];
    }
    if (![_label.text isEqualToString:text]) _label.text = text;
    _brightness.hidden = icon != nil;
    _icon.hidden = !icon;
    if (icon) {
        UIColor *color = tint ?: UIColor.whiteColor;
        if (![_icon.tintColor isEqual:color]) _icon.tintColor = color;
        UIImage *image = tpk_playerGestureCachedSystemImage(icon);
        if (_icon.image != image) _icon.image = image;
    } else if (fabs(_brightness.level - level) >= 0.001) {
        _brightness.level = level;
        [_brightness setNeedsDisplay];
    }
    if (_pill.alpha < 1)
        [UIView animateWithDuration:0.12 delay:0 options:UIViewAnimationOptionBeginFromCurrentState
            animations:^{ self->_pill.alpha = 1; } completion:nil];

    if (!_hideTimer) {
        _hideTimer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, dispatch_get_main_queue());
        __weak UIView *pill = _pill;
        dispatch_source_set_event_handler(_hideTimer, ^{
            [UIView animateWithDuration:0.18 animations:^{ pill.alpha = 0; }];
        });
        dispatch_resume(_hideTimer);
    }
    dispatch_source_set_timer(_hideTimer, dispatch_time(DISPATCH_TIME_NOW, 850 * NSEC_PER_MSEC),
        DISPATCH_TIME_FOREVER, 50 * NSEC_PER_MSEC);
}

@end

static TPKPlayerGestureAssignment tpk_legacyGestureAssignment(NSInteger side, NSInteger brightness, NSInteger volume) {
    if (side == brightness) return TPKPlayerGestureAssignmentBrightness;
    return side == volume ? TPKPlayerGestureAssignmentVolume : TPKPlayerGestureAssignmentDisabled;
}

static void tpk_migrateGestureAssignments(NSUserDefaults *defaults) {
    if ([defaults objectForKey:kTPKPlayerGesturesLeftAssignmentKey] ||
        [defaults objectForKey:kTPKPlayerGesturesRightAssignmentKey]) return;

    id brightnessEnabled = [defaults objectForKey:kTPKPlayerGesturesLegacyBrightnessEnabledKey];
    id volumeEnabled = [defaults objectForKey:kTPKPlayerGesturesLegacyVolumeEnabledKey];
    id brightnessSide = [defaults objectForKey:kTPKPlayerGesturesLegacyBrightnessSideKey];
    id volumeSide = [defaults objectForKey:kTPKPlayerGesturesLegacyVolumeSideKey];
    if (!brightnessEnabled && !volumeEnabled && !brightnessSide && !volumeSide) return;

    NSInteger brightness = brightnessEnabled && ![defaults boolForKey:kTPKPlayerGesturesLegacyBrightnessEnabledKey]
        ? -1 : [defaults integerForKey:kTPKPlayerGesturesLegacyBrightnessSideKey];
    NSInteger volume = volumeEnabled && ![defaults boolForKey:kTPKPlayerGesturesLegacyVolumeEnabledKey]
        ? -1 : (volumeSide ? [defaults integerForKey:kTPKPlayerGesturesLegacyVolumeSideKey] : 1);
    [defaults setInteger:tpk_legacyGestureAssignment(0, brightness, volume)
                  forKey:kTPKPlayerGesturesLeftAssignmentKey];
    [defaults setInteger:tpk_legacyGestureAssignment(1, brightness, volume)
                  forKey:kTPKPlayerGesturesRightAssignmentKey];
}

static NSUserDefaults *tpk_playerGestureDefaults(void) {
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        tpk_migrateGestureAssignments(defaults);
        [defaults registerDefaults:@{
            kTPKPlayerGesturesEnabledKey: @NO,
            kTPKPlayerGesturesLeftAssignmentKey: @(TPKPlayerGestureAssignmentBrightness),
            kTPKPlayerGesturesRightAssignmentKey: @(TPKPlayerGestureAssignmentVolume),
            kTPKPlayerGesturesSensitivityKey: @(kTPKPlayerGesturesDefaultSensitivity),
            kTPKPlayerGesturesDeadZoneKey: @(kTPKPlayerGesturesDefaultDeadZone),
        }];
    });
    return defaults;
}

static TPKPlayerGestureAssignment tpk_normalizeGestureAssignment(NSInteger assignment) {
    return assignment == TPKPlayerGestureAssignmentBrightness || assignment == TPKPlayerGestureAssignmentVolume
        ? (TPKPlayerGestureAssignment)assignment : TPKPlayerGestureAssignmentDisabled;
}

static CGFloat tpk_limitGestureSensitivity(CGFloat value) {
    return MIN(kTPKPlayerGesturesMaximumSensitivity, MAX(kTPKPlayerGesturesMinimumSensitivity, value));
}

static NSInteger tpk_limitGestureDeadZone(NSInteger value) {
    return MIN(kTPKPlayerGesturesMaximumDeadZone, MAX(kTPKPlayerGesturesMinimumDeadZone, value));
}

BOOL tpk_playerGesturesEnabled(void) {
    return [tpk_playerGestureDefaults() boolForKey:kTPKPlayerGesturesEnabledKey];
}

void tpk_setPlayerGesturesEnabled(BOOL enabled) {
    [tpk_playerGestureDefaults() setBool:enabled forKey:kTPKPlayerGesturesEnabledKey];
    tpk_playerGestureRefreshExistingViews();
}

TPKPlayerGestureAssignment tpk_playerGesturesLeftAssignment(void) {
    return tpk_normalizeGestureAssignment([tpk_playerGestureDefaults() integerForKey:kTPKPlayerGesturesLeftAssignmentKey]);
}

void tpk_setPlayerGesturesLeftAssignment(TPKPlayerGestureAssignment assignment) {
    [tpk_playerGestureDefaults() setInteger:tpk_normalizeGestureAssignment(assignment)
                                      forKey:kTPKPlayerGesturesLeftAssignmentKey];
}

TPKPlayerGestureAssignment tpk_playerGesturesRightAssignment(void) {
    return tpk_normalizeGestureAssignment([tpk_playerGestureDefaults() integerForKey:kTPKPlayerGesturesRightAssignmentKey]);
}

void tpk_setPlayerGesturesRightAssignment(TPKPlayerGestureAssignment assignment) {
    [tpk_playerGestureDefaults() setInteger:tpk_normalizeGestureAssignment(assignment)
                                      forKey:kTPKPlayerGesturesRightAssignmentKey];
}

CGFloat tpk_playerGesturesSensitivity(void) {
    return tpk_limitGestureSensitivity([tpk_playerGestureDefaults() floatForKey:kTPKPlayerGesturesSensitivityKey]);
}

void tpk_setPlayerGesturesSensitivity(CGFloat sensitivity) {
    [tpk_playerGestureDefaults() setFloat:(float)tpk_limitGestureSensitivity(sensitivity)
                                    forKey:kTPKPlayerGesturesSensitivityKey];
}

NSInteger tpk_playerGesturesDeadZone(void) {
    return tpk_limitGestureDeadZone([tpk_playerGestureDefaults() integerForKey:kTPKPlayerGesturesDeadZoneKey]);
}

void tpk_setPlayerGesturesDeadZone(NSInteger deadZone) {
    [tpk_playerGestureDefaults() setInteger:tpk_limitGestureDeadZone(deadZone) forKey:kTPKPlayerGesturesDeadZoneKey];
}

static TPKPlayerHUD *tpk_playerHUD(UIWindow *window) {
    if (!window) return nil;
    TPKPlayerHUD *hud = objc_getAssociatedObject(window, &kTPKPlayerGestureOverlayKey);
    if (!hud) {
        hud = [[TPKPlayerHUD alloc] initWithFrame:window.bounds];
        objc_setAssociatedObject(window, &kTPKPlayerGestureOverlayKey, hud, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        [window addSubview:hud];
    }
    return hud;
}

static void tpk_updatePlayerDimming(TPKPlayerHUD *hud) {
    if (s_dimmedHUD != hud) [s_dimmedHUD setDimming:0];
    [hud setDimming:-tpk_playerGestureFakeBrightness];
    s_dimmedHUD = tpk_playerGestureFakeBrightness < 0 ? hud : nil;
}

static void tpk_playerGestureShowOverlay(UIView *video, TPKPlayerGestureAssignment assignment, CGFloat value) {
    TPKPlayerHUD *hud = tpk_playerHUD(video.window);
    tpk_updatePlayerDimming(hud);
    BOOL brightness = assignment == TPKPlayerGestureAssignmentBrightness;
    if (brightness && tpk_playerGestureFakeBrightness < -0.001)
        value = tpk_playerGestureFakeBrightness;
    NSString *format = brightness ? L(@"player_gestures_brightness_format") : L(@"player_gestures_volume_format");
    NSString *icon = brightness ? nil : value <= 0.001 ? @"speaker.slash.fill" :
        value < 0.34 ? @"speaker.wave.1.fill" : value < 0.67 ? @"speaker.wave.2.fill" : @"speaker.wave.3.fill";
    [hud showText:[NSString stringWithFormat:format, (double)(value * 100)]
        icon:icon level:value tint:UIColor.whiteColor video:video];
}

void tpk_showPlayerGestureOverlayWithTint(UIView *geometryView, NSString *text, NSString *icon, UIColor *tint) {
    if (!text.length || !icon.length) return;
    TPKPlayerHUD *hud = tpk_playerHUD(geometryView.window);
    tpk_updatePlayerDimming(hud);
    [hud showText:text icon:icon level:0 tint:tint video:nil];
}

static UISlider *tpk_volumeSliderInView(UIView *view) {
    if ([view isKindOfClass:UISlider.class]) return (UISlider *)view;
    for (UIView *child in view.subviews) {
        UISlider *slider = tpk_volumeSliderInView(child);
        if (slider) return slider;
    }
    return nil;
}

static UIWindow *tpk_volumeWindow(UIWindow *playerWindow) {
    UIWindowScene *scene = playerWindow.windowScene;
    if (@available(iOS 15.0, *)) {
        if (scene.keyWindow) return scene.keyWindow;
    }
    for (UIWindow *window in scene.windows)
        if (window.isKeyWindow) return window;
    return playerWindow;
}

static MPVolumeView *s_volumeView;
static __weak UISlider *s_volumeSlider;
static NSUInteger s_volumeSession;
static BOOL s_volumeRetryQueued;
static CGFloat s_pendingVolume;

static CGFloat tpk_beginVolumeGesture(UIWindow *playerWindow) {
    s_volumeSession++;
    s_volumeRetryQueued = NO;
    if (!s_volumeView) {
        s_volumeView = [[MPVolumeView alloc] initWithFrame:CGRectMake(-120, -32, 120, 32)];
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
        s_volumeView.showsRouteButton = NO;
#pragma clang diagnostic pop
        s_volumeView.showsVolumeSlider = YES;
        s_volumeView.alpha = 0.01;
        s_volumeView.userInteractionEnabled = NO;
        s_volumeView.accessibilityElementsHidden = YES;
    }
    UIWindow *window = tpk_volumeWindow(playerWindow);
    if (s_volumeView.superview != window) {
        [window addSubview:s_volumeView];
        [s_volumeView setNeedsLayout];
    }
    [s_volumeView layoutIfNeeded];
    s_volumeSlider = tpk_volumeSliderInView(s_volumeView);
    return s_volumeSlider ? s_volumeSlider.value : AVAudioSession.sharedInstance.outputVolume;
}

static void tpk_writeVolume(UISlider *slider, CGFloat value) {
    [slider setValue:(float)value animated:NO];
    [slider sendActionsForControlEvents:UIControlEventValueChanged];
    [slider sendActionsForControlEvents:UIControlEventTouchUpInside];
}

static void tpk_applyGestureVolume(CGFloat value) {
    UISlider *slider = s_volumeSlider;
    if (slider) {
        tpk_writeVolume(slider, value);
        return;
    }
    s_pendingVolume = value;
    if (s_volumeRetryQueued) return;
    s_volumeRetryQueued = YES;
    NSUInteger session = s_volumeSession;
    dispatch_async(dispatch_get_main_queue(), ^{
        if (session != s_volumeSession || !s_volumeView.superview) return;
        s_volumeRetryQueued = NO;
        s_volumeSlider = tpk_volumeSliderInView(s_volumeView);
        tpk_writeVolume(s_volumeSlider, s_pendingVolume);
    });
}

static void tpk_endVolumeGesture(BOOL immediately) {
    NSUInteger session = s_volumeSession;
    if (!immediately) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 350 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
            if (session == s_volumeSession) tpk_endVolumeGesture(YES);
        });
        return;
    }
    s_volumeSession++;
    s_volumeRetryQueued = NO;
    [s_volumeView removeFromSuperview];
    s_volumeSlider = nil;
}

// Sensitivity is also the visible percentage step.
static CGFloat tpk_playerGestureValueForDistance(CGFloat initialValue,
                                                  CGFloat signedDistance,
                                                  CGFloat playerHeight,
                                                  CGFloat sensitivity) {
    CGFloat rawValue = initialValue +
        ((signedDistance / MAX(1.0, playerHeight)) * sensitivity);
    CGFloat step = sensitivity / 100.0;
    CGFloat steppedValue = initialValue +
        (round((rawValue - initialValue) / step) * step);
    return MIN(1.0, MAX(0.0, steppedValue));
}

static BOOL tpk_isVerticalPlayerGesture(CGPoint velocity) {
    return fabs(velocity.y) > 0 && fabs(velocity.y) >= fabs(velocity.x) * kTPKPlayerGestureVerticalTolerance;
}

static CGFloat tpk_playerGestureDistance(CGFloat translation, CGFloat deadZone) {
    CGFloat distance = MAX(0, fabs(translation) - deadZone);
    return translation < 0 ? distance : -distance;
}

static BOOL tpk_playerGestureTouchesControls(UIView *view, UIWindow *window) {
    for (; view && view != window; view = view.superview) {
        NSString *identifier = view.accessibilityIdentifier;
        if ([view isKindOfClass:UIControl.class] ||
            [identifier isEqualToString:@"tpk_player_stats_panel"] ||
            [identifier isEqualToString:@"tpk_fake_chat_preview"] ||
            [NSStringFromClass(view.class) isEqualToString:@"Twitch.TheaterVideoPositionView"]) return YES;
    }
    return NO;
}

@interface TPKPlayerPan : UIPanGestureRecognizer <UIGestureRecognizerDelegate>
@end

@implementation TPKPlayerPan {
    __weak UIView *_video;
    TPKPlayerGestureAssignment _assignment;
    CGFloat _height, _deadZone, _sensitivity;
    CGFloat _initialVolume, _value, _lastAdjustment;
    BOOL _adjustingVolume;
}

- (instancetype)initWithPlayerTarget {
    self = [super initWithTarget:nil action:NULL];
    if (self) {
        self.delegate = self;
        self.maximumNumberOfTouches = 1;
        self.cancelsTouchesInView = YES;
        [self addTarget:self action:@selector(updatePlayerValue)];
    }
    return self;
}

- (BOOL)gestureRecognizer:(__unused UIGestureRecognizer *)recognizer shouldReceiveTouch:(UITouch *)touch {
    UIWindow *window = (UIWindow *)self.view;
    if (tpk_playerGestureTouchesControls(touch.view, window)) return NO;
    UIView *video = tpk_playerGestureVideoView(touch.view);
    if (!video || CGRectIsEmpty(video.bounds)) return NO;

    CGPoint point = [touch locationInView:video];
    if (!CGRectContainsPoint(video.bounds, point)) return NO;
    _assignment = point.x < CGRectGetMidX(video.bounds)
        ? tpk_playerGesturesLeftAssignment() : tpk_playerGesturesRightAssignment();
    if (_assignment == TPKPlayerGestureAssignmentDisabled) return NO;
    _video = video;
    return YES;
}

- (BOOL)gestureRecognizerShouldBegin:(__unused UIGestureRecognizer *)recognizer {
    if (_video.window != self.view) return NO;
    CGPoint velocity = [self velocityInView:_video];
    if (CGPointEqualToPoint(velocity, CGPointZero)) velocity = [self translationInView:_video];
    return tpk_isVerticalPlayerGesture(velocity);
}

- (BOOL)gestureRecognizer:(__unused UIGestureRecognizer *)recognizer
    shouldBeRequiredToFailByGestureRecognizer:(UIGestureRecognizer *)other {
    if ([other isKindOfClass:TPKPlayerPan.class] || other.view.window != self.view) return NO;
    if (![other isKindOfClass:UIPanGestureRecognizer.class] &&
        ![other isKindOfClass:UITapGestureRecognizer.class]) return NO;
    return tpk_playerTheaterHostForView(other.view) != nil ||
        [NSStringFromClass(self.view.class) isEqualToString:@"Twitch.PictureInPictureWindow"] ||
        [NSStringFromClass(other.class) hasSuffix:@"DirectionalPanGestureRecognizer"];
}

- (void)updatePlayerValue {
    UIView *video = _video;
    UIWindow *window = video.window;
    if (!video || window != self.view) return;

    if (self.state == UIGestureRecognizerStateBegan) {
        _height = MAX(1, CGRectGetHeight(video.bounds));
        _deadZone = _height * tpk_playerGesturesDeadZone() / 100.0;
        _sensitivity = tpk_playerGesturesSensitivity();
        _lastAdjustment = 0;
        _adjustingVolume = _assignment == TPKPlayerGestureAssignmentVolume;
        if (_adjustingVolume) {
            _value = _initialVolume = tpk_beginVolumeGesture(window);
        } else {
            _value = UIScreen.mainScreen.brightness + tpk_playerGestureFakeBrightness;
        }
    }
    if (self.state != UIGestureRecognizerStateBegan && self.state != UIGestureRecognizerStateChanged) return;

    CGFloat distance = tpk_playerGestureDistance([self translationInView:video].y, _deadZone);
    if (distance == 0) return;
    if (_adjustingVolume) {
        CGFloat volume = tpk_playerGestureValueForDistance(_initialVolume, distance, _height, _sensitivity);
        if (fabs(_value - volume) < 0.001) return;
        _value = volume;
        tpk_applyGestureVolume(volume);
        tpk_playerGestureShowOverlay(video, _assignment, volume);
    } else {
        CGFloat adjustment = distance * _sensitivity / _height;
        CGFloat brightness = MIN(1, MAX(kTPKPlayerGestureMinimumFakeBrightness, _value + adjustment - _lastAdjustment));
        _lastAdjustment = adjustment;
        if (fabs(_value - brightness) < 0.001) return;
        _value = brightness;
        CGFloat screen = MAX(0, brightness);
        if (fabs(UIScreen.mainScreen.brightness - screen) >= 0.001) UIScreen.mainScreen.brightness = screen;
        tpk_playerGestureFakeBrightness = MIN(0, brightness);
        tpk_playerGestureShowOverlay(video, _assignment, screen);
    }
}

- (void)reset {
    if (_adjustingVolume) tpk_endVolumeGesture(NO);
    _adjustingVolume = NO;
    _video = nil;
    _assignment = TPKPlayerGestureAssignmentDisabled;
    [super reset];
}

@end

static void tpk_updatePlayerGestureWindow(UIWindow *window, BOOL enabled) {
    TPKPlayerPan *pan = objc_getAssociatedObject(window, &kTPKPlayerGestureRecognizerKey);
    if (enabled && !pan) {
        pan = [[TPKPlayerPan alloc] initWithPlayerTarget];
        [window addGestureRecognizer:pan];
        objc_setAssociatedObject(window, &kTPKPlayerGestureRecognizerKey, pan, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    } else if (!enabled && pan) {
        pan.enabled = NO;
        [window removeGestureRecognizer:pan];
        objc_setAssociatedObject(window, &kTPKPlayerGestureRecognizerKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
}

void tpk_notePlayerGestureWindow(UIWindow *window) {
    if (!window || [s_playerGestureWindows containsObject:window]) return;
    if (!s_playerGestureWindows) s_playerGestureWindows = [NSHashTable weakObjectsHashTable];
    [s_playerGestureWindows addObject:window];
    tpk_updatePlayerGestureWindow(window, tpk_playerGesturesEnabled());
}

static void tpk_playerGestureRefreshExistingViews(void) {
    if (!NSThread.isMainThread) {
        dispatch_async(dispatch_get_main_queue(), ^{ tpk_playerGestureRefreshExistingViews(); });
        return;
    }
    BOOL enabled = tpk_playerGesturesEnabled();
    for (UIWindow *window in s_playerGestureWindows.allObjects)
        tpk_updatePlayerGestureWindow(window, enabled);
    if (!enabled) {
        tpk_endVolumeGesture(YES);
        tpk_playerGestureFakeBrightness = 0;
        [s_dimmedHUD setDimming:0];
        s_dimmedHUD = nil;
    }
}

UIView *tpk_playerGestureGeometryViewForControls(UIView *controlsView) {
    if (!CGRectIsEmpty(controlsView.bounds)) return controlsView;
    return tpk_playerTheaterHostForView(controlsView) ?: controlsView;
}

void tpk_playerGesturesSetup(void) {
    (void)tpk_playerGestureDefaults();
}
