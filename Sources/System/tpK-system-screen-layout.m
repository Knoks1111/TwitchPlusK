#import "System/tpK-system-screen-layout.h"
#import <AVFoundation/AVFoundation.h>
#import <objc/runtime.h>
#import <math.h>
#import <string.h>

static NSString *const kTPKFullWidthKey = @"tpk_full_width_pages";
static BOOL s_tpkFullWidth = YES;
static IMP s_tpkOrigReadableGuide = NULL;

BOOL TPKFullWidthPagesEnabled(void) {
    NSNumber *stored = [NSUserDefaults.standardUserDefaults objectForKey:kTPKFullWidthKey];
    return stored ? stored.boolValue : YES;
}

void TPKSetFullWidthPages(BOOL enabled) {
    [NSUserDefaults.standardUserDefaults setBool:enabled forKey:kTPKFullWidthKey];
    s_tpkFullWidth = enabled;
}

static BOOL tpk_isTwitchScreen(UIResponder *responder) {
    if (![responder isKindOfClass:UIViewController.class]) return NO;
    const char *name = class_getName(object_getClass(responder));
    return strncmp(name, "Twitch.", 7) == 0 || strncmp(name, "_TtC6Twitch", 11) == 0 ||
           strncmp(name, "_TtGC6Twitch", 12) == 0 || strncmp(name, "_TtCC6Twitch", 12) == 0;
}

static UILayoutGuide *tpk_readableContentGuide(UIView *self, SEL _cmd) {
    if (s_tpkFullWidth && tpk_isTwitchScreen(self.nextResponder)) return self.layoutMarginsGuide;
    return ((UILayoutGuide *(*)(id, SEL))s_tpkOrigReadableGuide)(self, _cmd);
}

static void tpk_installFullWidthPages(void) {
    s_tpkFullWidth = TPKFullWidthPagesEnabled();
    Method method = class_getInstanceMethod(UIView.class, @selector(readableContentGuide));
    if (!method || s_tpkOrigReadableGuide) return;
    s_tpkOrigReadableGuide = method_setImplementation(method, (IMP)tpk_readableContentGuide);
}

static __weak UIView *s_tpkAdjustedVideo;
static CGAffineTransform s_tpkAppliedTransform;
static BOOL s_tpkKeyboardVisible;
static CGFloat s_tpkKBTop;
static BOOL s_tpkKBDocked;
static IMP s_tpkOrigVideoLayout;

static BOOL tpk_layerIsVideo(CALayer *layer) {
    if (!layer) return NO;
    if ([layer isKindOfClass:AVPlayerLayer.class]) return YES;
    return [NSStringFromClass(layer.class) containsString:@"PlayerLayer"];
}

static AVPlayerLayer *tpk_playerLayer(CALayer *layer, NSUInteger depth) {
    if ([layer isKindOfClass:AVPlayerLayer.class]) return (AVPlayerLayer *)layer;
    if (depth > 6) return nil;
    for (CALayer *sub in layer.sublayers) {
        AVPlayerLayer *found = tpk_playerLayer(sub, depth + 1);
        if (found) return found;
    }
    return nil;
}

static BOOL tpk_isVideoView(UIView *view) {
    if ([view isKindOfClass:NSClassFromString(@"IVSPlayerView")]) return YES;
    NSString *className = NSStringFromClass(view.class);
    if ([className containsString:@"IVSPlayerView"]) return YES;
    if ([view.accessibilityIdentifier isEqualToString:@"video_layer_view"]) return YES;
    if ([className hasSuffix:@"VideoPlayerView"]) return YES;
    if ([view isKindOfClass:UIWindow.class]) return NO;
    if (tpk_layerIsVideo(view.layer)) return YES;
    for (CALayer *sub in view.layer.sublayers) if (tpk_layerIsVideo(sub)) return YES;
    return NO;
}

static void tpk_findVideoViews(UIView *root, NSUInteger depth, UIView **best, CGFloat *bestArea) {
    if (depth > 100 || root.hidden || root.alpha < 0.01) return;
    if (tpk_isVideoView(root)) {
        CGFloat area = root.bounds.size.width * root.bounds.size.height;
        if (root.bounds.size.width > 200 && area > *bestArea) { *best = root; *bestArea = area; }
        return;
    }
    for (UIView *sub in root.subviews) tpk_findVideoViews(sub, depth + 1, best, bestArea);
}

static UIView *tpk_findVideoView(UIWindow **outWindow) {
    UIView *best = nil;
    CGFloat bestArea = 0;
    for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
        if (![scene isKindOfClass:UIWindowScene.class]) continue;
        for (UIWindow *window in ((UIWindowScene *)scene).windows) {
            if (window.hidden) continue;
            UIView *candidate = nil;
            CGFloat area = 0;
            tpk_findVideoViews(window, 0, &candidate, &area);
            if (candidate && area > bestArea) {
                best = candidate;
                bestArea = area;
                if (outWindow) *outWindow = window;
            }
        }
    }
    return best;
}

static CGRect tpk_pictureRectInContainer(UIView *video, UIView *container) {
    AVPlayerLayer *player = tpk_playerLayer(video.layer, 0);
    CGRect rect = CGRectNull;
    if (player && !CGRectIsEmpty(player.videoRect)) rect = [player convertRect:player.videoRect toLayer:container.layer];
    if (CGRectIsNull(rect) || CGRectIsEmpty(rect)) {
        CGRect box = [video convertRect:video.bounds toView:container];
        CGFloat height = MIN(box.size.height, box.size.width * 9.0 / 16.0);
        rect = CGRectMake(box.origin.x, CGRectGetMidY(box) - height / 2, box.size.width, height);
    }
    return rect;
}

static CGRect tpk_untransformedFrame(UIView *view, UIView *reference) {
    CALayer *layer = view.layer;
    CGPoint anchor = layer.anchorPoint;
    CGRect bounds = layer.bounds;
    CGRect frameInSuperview = CGRectMake(layer.position.x - anchor.x * bounds.size.width,
                                         layer.position.y - anchor.y * bounds.size.height,
                                         bounds.size.width, bounds.size.height);
    return view.superview ? [view.superview convertRect:frameInSuperview toView:reference] : frameInSuperview;
}

static UIView *tpk_videoContainer(UIView *video, UIWindow *window) {
    CGRect base = [video convertRect:video.bounds toView:window];
    UIView *best = video;
    for (UIView *v = video.superview; v && v != window; v = v.superview) {
        CGRect r = [v convertRect:v.bounds toView:window];
        if (fabs(r.size.width - base.size.width) > 4 || fabs(r.size.height - base.size.height) > 4) break;
        best = v;
    }
    return best;
}

static CGAffineTransform tpk_landscapeTarget(UIView *container, UIView *video, UIWindow *window) {
    CGRect base = tpk_untransformedFrame(container, window);
    CGRect picture = CGRectOffset(tpk_pictureRectInContainer(video, container), base.origin.x, base.origin.y);
    CGFloat winW = window.bounds.size.width, winH = window.bounds.size.height;
    if (winW <= winH || picture.size.width < 1 || picture.size.height < 1) return CGAffineTransformIdentity;
    CGFloat regionRight = MAX(CGRectGetMaxX(base), 1);
    CGFloat scale = 1.0, centerX = regionRight / 2, centerY = winH / 2;
    CGFloat safeTop = window.safeAreaInsets.top;
    CGFloat margin = 6.0;
    if (s_tpkKeyboardVisible && s_tpkKBDocked) {
        CGFloat available = MAX(s_tpkKBTop - safeTop - margin * 2, 44);
        scale = MIN(1.0, available / picture.size.height);
        centerY = scale < 0.999 ? safeTop + margin + scale * picture.size.height / 2
                                : s_tpkKBTop - margin - scale * picture.size.height / 2;
    } else {
        scale = MIN(regionRight / picture.size.width, winH / picture.size.height);
    }
    CGPoint cc = CGPointMake(CGRectGetMidX(base), CGRectGetMidY(base));
    CGPoint pc = CGPointMake(CGRectGetMidX(picture), CGRectGetMidY(picture));
    CGFloat tx = centerX - cc.x - scale * (pc.x - cc.x);
    CGFloat ty = centerY - cc.y - scale * (pc.y - cc.y);
    return CGAffineTransformMake(scale, 0, 0, scale, tx, ty);
}

static void tpk_updateLandscape(BOOL animated, double duration) {
    UIWindow *window = nil;
    UIView *video = TPKFullWidthPagesEnabled() ? tpk_findVideoView(&window) : nil;
    UIView *previous = s_tpkAdjustedVideo;
    UIView *container = (video && window) ? tpk_videoContainer(video, window) : nil;
    if (previous && previous != container) previous.transform = CGAffineTransformIdentity;
    if (!container) {
        s_tpkAdjustedVideo = nil;
        return;
    }
    if (s_tpkAdjustedVideo == container && !CGAffineTransformEqualToTransform(container.transform, s_tpkAppliedTransform)) {
        if (!CGAffineTransformIsIdentity(container.transform)) return;
        s_tpkAdjustedVideo = nil;
    }
    BOOL landscape = window.bounds.size.width > window.bounds.size.height;
    if (landscape && !s_tpkKeyboardVisible) {
        CGRect base = tpk_untransformedFrame(container, window);
        if (CGRectGetHeight(base) < window.bounds.size.height - 4 || CGRectGetMinY(base) > 4) {
            if (s_tpkAdjustedVideo == container) {
                container.transform = CGAffineTransformIdentity;
                s_tpkAdjustedVideo = nil;
            }
            return;
        }
    }
    CGAffineTransform target = tpk_landscapeTarget(container, video, window);
    s_tpkAdjustedVideo = CGAffineTransformIsIdentity(target) ? nil : container;
    s_tpkAppliedTransform = target;
    if (CGAffineTransformEqualToTransform(container.transform, target)) return;
    void (^apply)(void) = ^{ container.transform = target; };
    if (animated && duration > 0) {
        [UIView animateWithDuration:duration delay:0 options:UIViewAnimationOptionBeginFromCurrentState | (7 << 16)
                         animations:apply completion:nil];
    } else {
        apply();
    }
}

static void tpk_videoLayoutSubviews(UIView *self, SEL _cmd) {
    ((void (*)(id, SEL))s_tpkOrigVideoLayout)(self, _cmd);
    tpk_updateLandscape(NO, 0);
}

static void tpk_hookVideoClass(Class cls) {
    if (!cls) return;
    SEL sel = @selector(layoutSubviews);
    Method method = class_getInstanceMethod(cls, sel);
    if (!method) return;
    IMP current = method_getImplementation(method);
    if (current == (IMP)tpk_videoLayoutSubviews) return;
    const char *types = method_getTypeEncoding(method);
    if (class_addMethod(cls, sel, (IMP)tpk_videoLayoutSubviews, types)) {
        s_tpkOrigVideoLayout = current;
    } else {
        s_tpkOrigVideoLayout = method_setImplementation(method, (IMP)tpk_videoLayoutSubviews);
    }
}

static void tpk_liftVideo(NSNotification *note, BOOL showing) {
    s_tpkKeyboardVisible = showing;
    double duration = [note.userInfo[UIKeyboardAnimationDurationUserInfoKey] doubleValue] ?: 0.25;
    UIWindow *window = nil;
    UIView *video = tpk_findVideoView(&window);
    if (video) tpk_hookVideoClass(video.class);
    if (video && window) {
        CGRect keyboard = [note.userInfo[UIKeyboardFrameEndUserInfoKey] CGRectValue];
        CGRect kb = [window convertRect:keyboard fromWindow:nil];
        s_tpkKBTop = CGRectGetMinY(kb);
        s_tpkKBDocked = CGRectGetHeight(kb) > 120 && CGRectGetMaxY(kb) >= CGRectGetMaxY(window.bounds) - 1;
    }
    tpk_updateLandscape(YES, duration);
}

static void tpk_installVideoLift(void) {
    NSNotificationCenter *center = NSNotificationCenter.defaultCenter;
    [center addObserverForName:UIKeyboardWillShowNotification object:nil queue:NSOperationQueue.mainQueue
                    usingBlock:^(NSNotification *note) { tpk_liftVideo(note, YES); }];
    [center addObserverForName:UIKeyboardWillChangeFrameNotification object:nil queue:NSOperationQueue.mainQueue
                    usingBlock:^(NSNotification *note) { tpk_liftVideo(note, YES); }];
    [center addObserverForName:UIKeyboardWillHideNotification object:nil queue:NSOperationQueue.mainQueue
                    usingBlock:^(NSNotification *note) { tpk_liftVideo(note, NO); }];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        UIWindow *window = nil;
        UIView *video = tpk_findVideoView(&window);
        tpk_hookVideoClass(video.class ?: NSClassFromString(@"TwitchIVSPlayerView"));
        tpk_updateLandscape(NO, 0);
    });
}

void TPKScreenLayoutSetup(void) {
    tpk_installFullWidthPages();
    static dispatch_once_t once;
    dispatch_once(&once, ^{ tpk_installVideoLift(); });
}
