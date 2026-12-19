#import "UI/tpK-ui-feedback.h"
#import "UI/tpK-oled-mode.h"
#import "Localization/tpK-localization-manager.h"
#import <objc/runtime.h>
#import <objc/message.h>
#import <math.h>

@interface TPKInfoButton ()
@property (nonatomic, copy, readwrite) NSString *tpk_localizationKey;
@end

@implementation TPKInfoButton
@end

static __weak TPKInfoButton *visibleButton;
static __weak UIScrollView *hostScroll;
static UIView *infoOverlay;

@implementation TPKInfoTooltip

+ (void)initialize {
    if (self != TPKInfoTooltip.class) return;
    NSNotificationCenter *center = NSNotificationCenter.defaultCenter;
    [center addObserver:self selector:@selector(dismiss) name:TPKLanguageDidChangeNotification object:nil];
    [center addObserver:self selector:@selector(dismiss) name:UIDeviceOrientationDidChangeNotification object:nil];
}

+ (UIButton *)infoButtonWithKey:(NSString *)key {
    TPKInfoButton *button = [TPKInfoButton buttonWithType:UIButtonTypeSystem];
    button.tpk_localizationKey = key;
    UIImageSymbolConfiguration *config = [UIImageSymbolConfiguration configurationWithPointSize:13 weight:UIImageSymbolWeightRegular];
    [button setImage:[UIImage systemImageNamed:@"info.circle" withConfiguration:config] forState:UIControlStateNormal];
    button.tintColor = [UIColor colorWithWhite:0.55 alpha:1];
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
    button.contentEdgeInsets = UIEdgeInsetsMake(8, 8, 8, 8);
#pragma clang diagnostic pop
    [button addTarget:self action:@selector(buttonTapped:) forControlEvents:UIControlEventTouchUpInside];
    return button;
}

+ (UIButton *)warningButtonWithKey:(NSString *)key {
    UIButton *button = [self infoButtonWithKey:key];
    UIImageSymbolConfiguration *config = [UIImageSymbolConfiguration configurationWithPointSize:13 weight:UIImageSymbolWeightRegular];
    [button setImage:[UIImage systemImageNamed:@"exclamationmark.circle" withConfiguration:config] forState:UIControlStateNormal];
    button.tintColor = UIColor.systemRedColor;
    return button;
}

+ (void)dismiss {
    [hostScroll.panGestureRecognizer removeTarget:self action:@selector(dismiss)];
    hostScroll = nil;
    visibleButton = nil;
    UIView *overlay = infoOverlay;
    infoOverlay = nil;
    if (!overlay) return;
    [UIView animateWithDuration:0.15 animations:^{ overlay.alpha = 0; }
                     completion:^(__unused BOOL finished) { [overlay removeFromSuperview]; }];
}

+ (void)buttonTapped:(TPKInfoButton *)button {
    BOOL same = visibleButton == button;
    [self dismiss];
    if (same || !button.window) return;
    NSString *text = L(button.tpk_localizationKey);
    if (!text.length) return;

    UIWindow *window = button.window;
    UIView *overlay = [[UIView alloc] initWithFrame:window.bounds];
    overlay.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    [overlay addGestureRecognizer:[[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(dismiss)]];

    UILabel *label = [UILabel new];
    label.text = text;
    label.font = [UIFont systemFontOfSize:13];
    label.textColor = [UIColor colorWithWhite:0.92 alpha:1];
    label.numberOfLines = 0;
    CGFloat maxWidth = MAX(0, MIN(280, CGRectGetWidth(window.bounds) - 24));
    CGSize measured = [label sizeThatFits:CGSizeMake(MAX(0, maxWidth - 24), CGFLOAT_MAX)];
    CGSize size = CGSizeMake(MIN(maxWidth, ceil(measured.width) + 24),
                             MIN(ceil(measured.height) + 20, CGRectGetHeight(window.bounds) * 0.6));
    UIView *bubble = [[UIView alloc] initWithFrame:(CGRect){CGPointZero, size}];
    bubble.backgroundColor = TPKOLEDModeEnabled() ? UIColor.blackColor :
        [UIColor colorWithRed:0.122 green:0.122 blue:0.137 alpha:1];
    bubble.layer.cornerRadius = 12;
    bubble.layer.borderWidth = 1;
    bubble.layer.borderColor = [UIColor colorWithWhite:1 alpha:0.12].CGColor;
    bubble.layer.shadowColor = UIColor.blackColor.CGColor;
    bubble.layer.shadowOpacity = 0.4;
    bubble.layer.shadowRadius = 12;
    bubble.layer.shadowOffset = CGSizeMake(0, 4);
    label.frame = CGRectInset(bubble.bounds, 12, 10);
    label.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    [bubble addSubview:label];
    [bubble addGestureRecognizer:[[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(ignoreTap)]];

    CGRect anchor = [button convertRect:button.bounds toView:window];
    CGFloat safeTop = window.safeAreaInsets.top + 4;
    CGFloat safeBottom = CGRectGetHeight(window.bounds) - MAX(window.safeAreaInsets.bottom, 4);
    CGFloat x = MIN(MAX(CGRectGetMidX(anchor) - size.width / 2, 12), CGRectGetWidth(window.bounds) - 12 - size.width);
    CGFloat above = CGRectGetMinY(anchor) - 8 - size.height;
    CGFloat below = CGRectGetMaxY(anchor) + 8;
    CGFloat y = above >= safeTop ? above : below + size.height <= safeBottom ? below :
        MIN(MAX(CGRectGetMidY(anchor) - size.height / 2, safeTop), safeBottom - size.height);
    bubble.frame = CGRectMake(x, y, size.width, size.height);
    [overlay addSubview:bubble];

    for (UIView *view = button; view; view = view.superview) {
        if ([view isKindOfClass:UIScrollView.class]) {
            hostScroll = (UIScrollView *)view;
            [hostScroll.panGestureRecognizer addTarget:self action:@selector(dismiss)];
            break;
        }
    }
    visibleButton = button;
    infoOverlay = overlay;
    [window addSubview:overlay];
    overlay.alpha = 0;
    bubble.transform = CGAffineTransformMakeScale(0.96, 0.96);
    [UIView animateWithDuration:0.18 delay:0 options:UIViewAnimationOptionCurveEaseOut | UIViewAnimationOptionAllowUserInteraction | UIViewAnimationOptionBeginFromCurrentState animations:^{
        overlay.alpha = 1;
        bubble.transform = CGAffineTransformIdentity;
    } completion:nil];
}

+ (void)ignoreTap {}
@end

@interface TPKFeedbackBrightnessIcon : UIView
@property (nonatomic) CGFloat level;
@end

@implementation TPKFeedbackBrightnessIcon
- (void)drawRect:(CGRect)rect {
    CGContextRef context = UIGraphicsGetCurrentContext();
    if (!context) return;
    CGFloat size = MIN(CGRectGetWidth(self.bounds), CGRectGetHeight(self.bounds));
    CGFloat x = CGRectGetMidX(self.bounds), y = CGRectGetMidY(self.bounds), core = size * 0.19;
    UIColor *color = self.tintColor;
    CGContextSetFillColorWithColor(context, color.CGColor);
    CGContextFillEllipseInRect(context, CGRectMake(x - core, y - core, core * 2, core * 2));
    if (self.level < 0) {
        CGFloat progress = self.level / -0.70, radius = core * progress;
        CGContextSetBlendMode(context, kCGBlendModeClear);
        CGContextFillEllipseInRect(context, CGRectMake(x + core * 0.78 * progress - radius, y - radius, radius * 2, radius * 2));
    } else if (self.level > 0) {
        CGContextSetStrokeColorWithColor(context, color.CGColor);
        CGContextSetAlpha(context, 0.25 + 0.75 * self.level);
        CGContextSetLineWidth(context, MAX(1, size * 0.075));
        CGContextSetLineCap(context, kCGLineCapRound);
        CGFloat start = core + size * 0.13, end = start + size * 0.16 * self.level;
        for (NSUInteger i = 0; i < 8; i++) {
            CGFloat angle = i * M_PI / 4;
            CGContextMoveToPoint(context, x + cos(angle) * start, y + sin(angle) * start);
            CGContextAddLineToPoint(context, x + cos(angle) * end, y + sin(angle) * end);
        }
        CGContextStrokePath(context);
    }
}
@end

@interface TPKFeedbackView : UIView
- (void)showText:(NSString *)text icon:(NSString *)icon brightness:(CGFloat)brightness anchor:(UIView *)anchor;
- (void)setDimming:(CGFloat)opacity;
@end

@implementation TPKFeedbackView {
    UIView *_pill, *_dimmer;
    UIImageView *_icon;
    TPKFeedbackBrightnessIcon *_brightness;
    UILabel *_label;
    __weak UIView *_anchor;
    NSString *_iconName;
    dispatch_source_t _hideTimer;
    BOOL _glass;
}

- (instancetype)initWithFrame:(CGRect)frame {
    if (!(self = [super initWithFrame:frame])) return nil;
    self.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    self.layer.zPosition = 1000;
    self.userInteractionEnabled = NO;
    self.accessibilityElementsHidden = YES;
    _pill = [UIView new];
    _pill.layer.cornerRadius = 16;
    _pill.clipsToBounds = YES;
    Class glassClass = NSClassFromString(@"UIGlassEffect");
    SEL glassSelector = NSSelectorFromString(@"effectWithStyle:");
    if (NSProcessInfo.processInfo.operatingSystemVersion.majorVersion >= 26 &&
        [glassClass respondsToSelector:glassSelector]) {
        UIVisualEffect *effect = ((id (*)(id, SEL, NSInteger))objc_msgSend)(glassClass, glassSelector, 0);
        if (effect) {
            UIVisualEffectView *glass = [[UIVisualEffectView alloc] initWithEffect:effect];
            glass.frame = _pill.bounds;
            glass.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
            glass.overrideUserInterfaceStyle = UIUserInterfaceStyleDark;
            [_pill addSubview:glass];
            _glass = YES;
        }
    }
    _pill.hidden = _glass;
    _pill.alpha = _glass ? 1 : 0;
    [self addSubview:_pill];
    _icon = [UIImageView new];
    _icon.contentMode = UIViewContentModeScaleAspectFit;
    _icon.tintColor = _glass ? UIColor.whiteColor : [UIColor colorWithWhite:0.84 alpha:1];
    _brightness = [TPKFeedbackBrightnessIcon new];
    _brightness.opaque = NO;
    _brightness.tintColor = _icon.tintColor;
    _label = [UILabel new];
    _label.textColor = _icon.tintColor;
    _label.font = [UIFont systemFontOfSize:13 weight:UIFontWeightSemibold];
    _label.adjustsFontSizeToFitWidth = YES;
    _label.minimumScaleFactor = 0.85;
    [_pill addSubview:_icon];
    [_pill addSubview:_brightness];
    [_pill addSubview:_label];
    return self;
}

- (void)dealloc {
    if (_hideTimer) dispatch_source_cancel(_hideTimer);
}

- (void)layoutSubviews {
    [super layoutSubviews];
    _dimmer.frame = self.bounds;
    CGRect area = _anchor.window == self.window ? [_anchor convertRect:_anchor.bounds toView:self] : CGRectZero;
    if (CGRectIsEmpty(area)) area = self.bounds;
    CGFloat textWidth = ceil([_label.text sizeWithAttributes:@{NSFontAttributeName: _label.font}].width);
    CGFloat width = MIN(MAX(_brightness.hidden ? 0 : 156, textWidth + 42), MAX(0, CGRectGetWidth(self.bounds) - 16));
    CGFloat x = MIN(MAX(8, CGRectGetMidX(area) - width / 2), MAX(8, CGRectGetWidth(self.bounds) - width - 8));
    CGFloat y = MIN(MAX(8, CGRectGetMinY(area) + 8), MAX(8, CGRectGetHeight(self.bounds) - 40));
    _pill.frame = CGRectMake(x, y, width, 32);
    CGFloat labelWidth = MIN(textWidth, MAX(0, width - 42));
    CGFloat iconX = floor((width - labelWidth - 20) / 2);
    _icon.frame = CGRectMake(iconX, 9, 14, 14);
    _brightness.frame = _icon.frame;
    _label.frame = CGRectMake(iconX + 20, 0, labelWidth, 32);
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
    _dimmer.alpha = opacity;
}

- (void)showText:(NSString *)text icon:(NSString *)icon brightness:(CGFloat)brightness anchor:(UIView *)anchor {
    _anchor = anchor;
    _label.text = text;
    _icon.hidden = !icon;
    _brightness.hidden = icon != nil;
    if (icon) {
        if (![_iconName isEqualToString:icon]) {
            _iconName = [icon copy];
            _icon.image = [UIImage systemImageNamed:icon];
        }
    } else if (fabs(_brightness.level - brightness) >= 0.001) {
        _brightness.level = brightness;
        [_brightness setNeedsDisplay];
    }
    _pill.backgroundColor = _glass ? UIColor.clearColor :
        [UIColor colorWithWhite:TPKOLEDModeEnabled() ? 0 : 0.08 alpha:0.92];
    [self setNeedsLayout];
    [self layoutIfNeeded];
    if (_glass) _pill.hidden = NO;
    else if (_pill.alpha < 1)
        [UIView animateWithDuration:0.12 delay:0 options:UIViewAnimationOptionBeginFromCurrentState animations:^{ self->_pill.alpha = 1; } completion:nil];
    if (!_hideTimer) {
        _hideTimer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, dispatch_get_main_queue());
        __weak UIView *pill = _pill;
        BOOL glass = _glass;
        dispatch_source_set_event_handler(_hideTimer, ^{
            if (glass) pill.hidden = YES;
            else [UIView animateWithDuration:0.18 delay:0 options:UIViewAnimationOptionBeginFromCurrentState animations:^{ pill.alpha = 0; } completion:nil];
        });
        dispatch_resume(_hideTimer);
    }
    dispatch_source_set_timer(_hideTimer, dispatch_time(DISPATCH_TIME_NOW, 850 * NSEC_PER_MSEC), DISPATCH_TIME_FOREVER, 50 * NSEC_PER_MSEC);
}
@end

static char feedbackKey;
static __weak TPKFeedbackView *dimmedFeedback;

static TPKFeedbackView *feedbackInWindow(UIWindow *window) {
    if (!window) return nil;
    TPKFeedbackView *view = objc_getAssociatedObject(window, &feedbackKey);
    if (!view) {
        view = [[TPKFeedbackView alloc] initWithFrame:window.bounds];
        objc_setAssociatedObject(window, &feedbackKey, view, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        [window addSubview:view];
    }
    return view;
}

void TPKInfoTooltipSetDimming(UIWindow *window, CGFloat opacity) {
    TPKFeedbackView *view = opacity > 0 ? feedbackInWindow(window) : nil;
    if (dimmedFeedback != view) [dimmedFeedback setDimming:0];
    [view setDimming:opacity];
    dimmedFeedback = view;
}

void TPKInfoTooltipShow(UIView *anchor, NSString *text, NSString *icon, CGFloat brightness) {
    if (!anchor.window || !text.length) return;
    [feedbackInWindow(anchor.window) showText:text icon:icon brightness:brightness anchor:anchor];
}
