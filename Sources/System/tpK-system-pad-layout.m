#import "Core/tpK-twitch-names.h"
#import "Core/tpK-core-manager.h"
#import <AVFoundation/AVFoundation.h>
#import "System/tpK-system-pad-layout.h"
#import <objc/runtime.h>

static BOOL tpk_isPad(void) {
    return UIDevice.currentDevice.userInterfaceIdiom == UIUserInterfaceIdiomPad;
}

// ── Full-width pages ────────────────────────────────────────

static NSString *const kTPKPadFullWidthKey = @"tpk_pad_full_width_pages";
static BOOL s_tpkPadFullWidth = YES;
static IMP s_tpkOrigReadableGuide = NULL;

BOOL TPKPadFullWidthPagesEnabled(void) {
    NSNumber *stored = [NSUserDefaults.standardUserDefaults objectForKey:kTPKPadFullWidthKey];
    return stored ? stored.boolValue : YES;
}

void TPKPadSetFullWidthPages(BOOL enabled) {
    [NSUserDefaults.standardUserDefaults setBool:enabled forKey:kTPKPadFullWidthKey];
    s_tpkPadFullWidth = enabled;
}

// Screens of the Twitch app itself (not UIKit's or other libraries').
static BOOL tpk_isTwitchScreen(UIResponder *responder) {
    if (![responder isKindOfClass:UIViewController.class]) return NO;
    const char *name = class_getName(object_getClass(responder));
    return strncmp(name, "Twitch.", 7) == 0 || strncmp(name, "_TtC6Twitch", 11) == 0 ||
           strncmp(name, "_TtGC6Twitch", 12) == 0 || strncmp(name, "_TtCC6Twitch", 12) == 0;
}

// Twitch pins those screens' content to the view's readable content guide on iPad (a column about
// 900 pt wide in the middle). For Twitch's own screens hand out the layout margins guide instead,
// which spans the whole width less the usual side margins.
static UILayoutGuide *tpk_readableContentGuide(UIView *self, SEL _cmd) {
    if (s_tpkPadFullWidth && tpk_isTwitchScreen(self.nextResponder)) return self.layoutMarginsGuide;
    return ((UILayoutGuide *(*)(id, SEL))s_tpkOrigReadableGuide)(self, _cmd);
}

static void tpk_installFullWidthPages(void) {
    s_tpkPadFullWidth = TPKPadFullWidthPagesEnabled();
    Method method = class_getInstanceMethod(UIView.class, @selector(readableContentGuide));
    if (!method || s_tpkOrigReadableGuide) return;
    s_tpkOrigReadableGuide = method_setImplementation(method, (IMP)tpk_readableContentGuide);
}

// ── Video above the keyboard ────────────────────────────────
// On the stream screen the video sits beside the chat; the keyboard covers its lower part. Lift the
// video (the largest view sized like it, so its overlays come along) just enough to clear the keyboard,
// and put it back when the keyboard goes away.

static __weak UIView *s_tpkLiftedVideo;

static BOOL tpk_hasPlayerLayer(CALayer *layer, NSUInteger depth) {
    if ([layer isKindOfClass:AVPlayerLayer.class]) return YES;
    if (depth > 3) return NO;
    for (CALayer *sub in layer.sublayers) if (tpk_hasPlayerLayer(sub, depth + 1)) return YES;
    return NO;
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

// The stream's video view: IVS player view, a view drawing an AVPlayerLayer, or Twitch's own player view.
static BOOL tpk_isVideoView(UIView *view) {
    static Class ivs;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ ivs = NSClassFromString(TPK_TWITCH_PLAYER_VIEW_CLASS); });
    if (ivs && [view isKindOfClass:ivs]) return YES;
    if ([view.accessibilityIdentifier isEqualToString:@"video_layer_view"]) return YES;
    if ([NSStringFromClass(view.class) hasSuffix:@"VideoPlayerView"]) return YES;
    return tpk_hasPlayerLayer(view.layer, 0);
}

// Largest visible video view on screen (the main stream, not a small preview).
static void tpk_findVideoViews(UIView *root, NSUInteger depth, UIView **best, CGFloat *bestArea) {
    if (depth > 45 || root.hidden || root.alpha < 0.01) return;
    if (tpk_isVideoView(root)) {
        CGFloat area = root.bounds.size.width * root.bounds.size.height;
        if (root.bounds.size.width > 200 && area > *bestArea) { *best = root; *bestArea = area; }
        return;
    }
    for (UIView *sub in root.subviews) tpk_findVideoViews(sub, depth + 1, best, bestArea);
}
static UIView *tpk_findVideoView(UIView *root, NSUInteger depth) {
    UIView *best = nil;
    CGFloat area = 0;
    tpk_findVideoViews(root, depth, &best, &area);
    return best;
}

// Where the picture itself is (in the window, without our lift). In landscape the player fills the
// column beside the chat with the picture centred in it, so the view's own frame is much taller.
static CGRect tpk_pictureRect(UIView *video, UIWindow *window, CGFloat currentLift) {
    AVPlayerLayer *player = tpk_playerLayer(video.layer, 0);
    CGRect rect = CGRectNull;
    if (player && !CGRectIsEmpty(player.videoRect)) rect = [player convertRect:player.videoRect toLayer:window.layer];
    if (CGRectIsNull(rect) || CGRectIsEmpty(rect)) {
        CGRect box = [video convertRect:video.bounds toView:window];
        CGFloat height = MIN(box.size.height, box.size.width * 9.0 / 16.0);
        rect = CGRectMake(box.origin.x, CGRectGetMidY(box) - height / 2, box.size.width, height);
    }
    rect.origin.y += currentLift;
    return rect;
}

// Highest parent that still covers (about) the same area as the video.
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

static void tpk_liftVideo(NSNotification *note, BOOL showing) {
    UIView *previous = s_tpkLiftedVideo;
    CGRect keyboard = [note.userInfo[UIKeyboardFrameEndUserInfoKey] CGRectValue];
    double duration = [note.userInfo[UIKeyboardAnimationDurationUserInfoKey] doubleValue] ?: 0.25;
    UIWindow *window = nil;
    for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
        if (![scene isKindOfClass:UIWindowScene.class]) continue;
        for (UIWindow *w in ((UIWindowScene *)scene).windows) if (w.isKeyWindow) window = w;
    }
    UIView *video = window ? tpk_findVideoView(window, 0) : nil;
    UIView *container = video ? tpk_videoContainer(video, window) : nil;
    CGFloat lift = 0;
    if (showing && container && window.bounds.size.width > window.bounds.size.height) {
        CGRect kb = [window convertRect:keyboard fromWindow:nil];
        CGRect frame = [container convertRect:container.bounds toView:window];
        frame.origin.y -= container.transform.ty;   // where it is without our lift
        CGRect picture = tpk_pictureRect(video, window, -container.transform.ty);
        BOOL docked = CGRectGetHeight(kb) > 120 && CGRectGetMaxY(kb) >= CGRectGetMaxY(window.bounds) - 1;
        BOOL beside = CGRectGetWidth(frame) < CGRectGetWidth(window.bounds) * 0.9;
        CGFloat overlap = CGRectGetMaxY(picture) - (CGRectGetMinY(kb) - 6);
        if (docked && beside && overlap > 0)
            lift = MIN(overlap, MAX(0, CGRectGetMinY(picture) - window.safeAreaInsets.top));
        TPKManager *manager = TPKManager.sharedManager;
        if (manager.logsEnabled)
            [manager log:@"[Chat] ⌨️ video lift %.0f pt (video %@, picture y %.0f–%.0f, keyboard top %.0f, docked %d, beside %d)",
                         lift, NSStringFromClass(video.class), CGRectGetMinY(picture), CGRectGetMaxY(picture),
                         CGRectGetMinY(kb), docked, beside];
    } else if (showing && !video && TPKManager.sharedManager.logsEnabled) {
        [TPKManager.sharedManager log:@"[Chat] ⌨️ video lift: no video view found"];
    }
    if (previous && previous != container) previous.transform = CGAffineTransformIdentity;
    if (!container) return;
    s_tpkLiftedVideo = lift > 0 ? container : nil;
    CGAffineTransform target = lift > 0 ? CGAffineTransformMakeTranslation(0, -lift) : CGAffineTransformIdentity;
    if (CGAffineTransformEqualToTransform(container.transform, target)) return;
    [UIView animateWithDuration:duration delay:0 options:UIViewAnimationOptionBeginFromCurrentState | (7 << 16)
                     animations:^{ container.transform = target; } completion:nil];
}

static void tpk_installVideoLift(void) {
    NSNotificationCenter *center = NSNotificationCenter.defaultCenter;
    [center addObserverForName:UIKeyboardWillShowNotification object:nil queue:NSOperationQueue.mainQueue
                    usingBlock:^(NSNotification *note) { tpk_liftVideo(note, YES); }];
    [center addObserverForName:UIKeyboardWillChangeFrameNotification object:nil queue:NSOperationQueue.mainQueue
                    usingBlock:^(NSNotification *note) {
        CGRect kb = [note.userInfo[UIKeyboardFrameEndUserInfoKey] CGRectValue];
        tpk_liftVideo(note, CGRectGetMinY(kb) < UIScreen.mainScreen.bounds.size.height - 1);
    }];
    [center addObserverForName:UIKeyboardWillHideNotification object:nil queue:NSOperationQueue.mainQueue
                    usingBlock:^(NSNotification *note) { tpk_liftVideo(note, NO); }];
}

void TPKPadLayoutSetup(void) {
    if (!tpk_isPad()) return;
    tpk_installFullWidthPages();
    static dispatch_once_t once;
    dispatch_once(&once, ^{ tpk_installVideoLift(); });
}
