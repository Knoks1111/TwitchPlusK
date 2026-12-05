#import "System/tpK-system-update-prompt.h"
#import <UIKit/UIKit.h>
#import <objc/runtime.h>
#import "Core/tpK-twitch-names.h"
#import "Core/tpK-core-manager.h"

static Class tpk_updatePromptClass(void) {
    static Class cls;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        cls = NSClassFromString(TPK_TWITCH_UPDATE_PROMPT);
        if (!cls) cls = NSClassFromString(TPK_TWITCH_UPDATE_PROMPT_ALT);
    });
    return cls;
}

static BOOL tpk_isUpdatePrompt(UIViewController *controller) {
    Class cls = tpk_updatePromptClass();
    if (!cls || !controller) return NO;
    if ([controller isKindOfClass:cls]) return YES;
    if ([controller isKindOfClass:UINavigationController.class]) {
        for (UIViewController *child in ((UINavigationController *)controller).viewControllers) {
            if ([child isKindOfClass:cls]) return YES;
        }
    }
    for (UIViewController *child in controller.childViewControllers) {
        if ([child isKindOfClass:cls]) return YES;
    }
    return NO;
}

@interface UIViewController (TPKUpdatePrompt)
- (void)tpk_updatePrompt_presentViewController:(UIViewController *)controller
                                      animated:(BOOL)animated
                                    completion:(void (^)(void))completion;
@end

@implementation UIViewController (TPKUpdatePrompt)

- (void)tpk_updatePrompt_presentViewController:(UIViewController *)controller
                                      animated:(BOOL)animated
                                    completion:(void (^)(void))completion {
    if (tpk_isUpdatePrompt(controller)) {
        [[TPKManager sharedManager] log:@"[Chat] ⚠️ Twitch update prompt blocked (%@)",
            NSStringFromClass(controller.class)];
        if (completion) dispatch_async(dispatch_get_main_queue(), completion);
        return;
    }
    [self tpk_updatePrompt_presentViewController:controller animated:animated completion:completion];
}

@end

static void tpk_hookUpdatePromptAppearance(void) {
    Class cls = tpk_updatePromptClass();
    if (!cls) return;
    SEL sel = @selector(viewDidAppear:);
    Method inherited = class_getInstanceMethod(cls, sel);
    if (!inherited) return;
    typedef void (*TPKViewDidAppearIMP)(id, SEL, BOOL);
    __block TPKViewDidAppearIMP original =
        (TPKViewDidAppearIMP)method_getImplementation(inherited);
    IMP replacement = imp_implementationWithBlock(^(UIViewController *vc, BOOL animated) {
        original(vc, sel, animated);
        [[TPKManager sharedManager] log:@"[Chat] ⚠️ Twitch update prompt appeared — removing"];
        if (vc.presentingViewController) {
            [vc dismissViewControllerAnimated:NO completion:nil];
        } else if (vc.navigationController.presentingViewController) {
            [vc.navigationController dismissViewControllerAnimated:NO completion:nil];
        } else if (vc.parentViewController) {
            [vc willMoveToParentViewController:nil];
            [vc.view removeFromSuperview];
            [vc removeFromParentViewController];
        } else if (vc.view.window && vc.view.window.rootViewController == vc) {
            vc.view.window.hidden = YES;
        }
    });
    if (!class_addMethod(cls, sel, replacement, method_getTypeEncoding(inherited))) {
        original = (TPKViewDidAppearIMP)method_setImplementation(
            class_getInstanceMethod(cls, sel), replacement);
    }
}

void TPKUpdatePromptBlockerSetup(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        Method original = class_getInstanceMethod(UIViewController.class,
            @selector(presentViewController:animated:completion:));
        Method replacement = class_getInstanceMethod(UIViewController.class,
            @selector(tpk_updatePrompt_presentViewController:animated:completion:));
        if (original && replacement) method_exchangeImplementations(original, replacement);
        tpk_hookUpdatePromptAppearance();
    });
}
