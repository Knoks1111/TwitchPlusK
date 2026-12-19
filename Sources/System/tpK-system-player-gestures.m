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
#import "UI/tpK-ui-feedback.h"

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

static CGFloat tpk_playerGestureFakeBrightness;
static void tpk_playerGestureRefreshExistingViews(void);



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

static void tpk_playerGestureShowOverlay(UIView *video, TPKPlayerGestureAssignment assignment, CGFloat value) {
    TPKInfoTooltipSetDimming(video.window, -tpk_playerGestureFakeBrightness);
    BOOL brightness = assignment == TPKPlayerGestureAssignmentBrightness;
    if (brightness && tpk_playerGestureFakeBrightness < -0.001)
        value = tpk_playerGestureFakeBrightness;
    NSString *format = brightness ? L(@"player_gestures_brightness_format") : L(@"player_gestures_volume_format");
    NSString *icon = brightness ? nil : value <= 0.001 ? @"speaker.slash.fill" :
        value < 0.34 ? @"speaker.wave.1.fill" : value < 0.67 ? @"speaker.wave.2.fill" : @"speaker.wave.3.fill";
    TPKInfoTooltipShow(video, [NSString stringWithFormat:format, (double)(value * 100)], icon, value);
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
        TPKInfoTooltipSetDimming(nil, 0);

    }
}

UIView *tpk_playerGestureGeometryViewForControls(UIView *controlsView) {
    if (!CGRectIsEmpty(controlsView.bounds)) return controlsView;
    return tpk_playerTheaterHostForView(controlsView) ?: controlsView;
}

void tpk_playerGesturesSetup(void) {
    (void)tpk_playerGestureDefaults();
}
