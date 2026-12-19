#import "Chat/Emote/tpK-chat-emotes.h"
#import "Settings/tpK-chat-appearance-config.h"
#import "Core/tpK-core-manager.h"
#import "Emote/tpK-emote-catalog.h"
#import "Localization/tpK-localization-manager.h"
#import <objc/runtime.h>
#import <UIKit/UIKit.h>
#include <stdatomic.h>
#include <stdint.h>

static NSString *const kCardMarker = @"\u2063\u2063\u2063";
static const unichar kCardZero = 0x2060;
static const unichar kCardOne = 0x2062;
static char kCardButton;
static _Atomic(uint32_t) cardSequence = 0;

@interface UIView (TPKEmoteCardText)
@property(nonatomic, readonly) NSAttributedString *attributedText;
@end

static NSCache<NSString *, TPKEmoteDescriptor *> *CardEntries(void) {
    static NSCache *entries;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        entries = [NSCache new];
        entries.countLimit = 256;
    });
    return entries;
}

static NSString *CardIdentifier(id operation) {
    if (![operation isKindOfClass:NSDictionary.class] || ![operation[@"operationName"] isEqual:@"EmoteCard"]) return nil;
    id variables = operation[@"variables"];
    id identifier = [variables isKindOfClass:NSDictionary.class] ? variables[@"emoteID"] : nil;
    if (![identifier isKindOfClass:NSString.class] || ![identifier hasPrefix:@"tpk_r"] || [identifier length] > 1400) return nil;
    return identifier;
}

BOOL TPKChatEmoteCardMatches(id operation) {
    return CardIdentifier(operation) != nil && TPKChatAppearanceConfig.sharedConfig.nativeEmotesEnabled;
}

BOOL TPKChatEmoteCardFill(NSMutableDictionary *result, id operation) {
    if (!TPKChatEmoteCardMatches(operation)) return NO;
    NSString *identifier = CardIdentifier(operation);
    TPKEmoteCatalog *catalog = TPKEmoteCatalog.sharedCatalog;
    TPKEmoteDescriptor *entry = [CardEntries() objectForKey:identifier];
    if (!entry) {
        for (NSNumber *provider in catalog.providerPriority) {
            for (TPKEmoteDescriptor *emote in [catalog allEmotesForProvider:(TPKEmoteProviderID)provider.integerValue]) {
                for (NSString *image in emote.imageURLs.objectEnumerator) {
                    if ([identifier isEqualToString:TPKChatEmoteIdentifier([NSURL URLWithString:image], emote.nativeSize)]) {
                        entry = emote;
                        break;
                    }
                }
                if (entry) break;
            }
            if (entry) break;
        }
    }
    if (!entry.emoteID.length || !entry.name.length) return NO;

    NSMutableString *token = [entry.name mutableCopy];
    [token appendString:kCardMarker];
    uint32_t sequence = atomic_fetch_add_explicit(&cardSequence, 1, memory_order_relaxed) + 1;
    for (NSUInteger bit = 0; bit < 32; bit++) {
        unichar value = (sequence & (1u << bit)) ? kCardOne : kCardZero;
        [token appendFormat:@"%C", value];
    }
    [token appendString:@"\u00A0\u00A0\u00A0\u00A0\u00A0\u00A0"];
    [CardEntries() setObject:entry forKey:identifier];
    [CardEntries() setObject:entry forKey:[NSString stringWithFormat:@"%u", sequence]];
    NSNull *none = NSNull.null;
    result[@"data"] = @{@"emote": @{
        @"__typename": @"Emote", @"id": identifier, @"token": token, @"type": @"GLOBALS",
        @"subscriptionTier": none, @"setID": @"0", @"owner": none, @"subscriptionProduct": none,
        @"subscriptionSummaries": none, @"bitsBadgeTierSummary": none
    }};
    [result removeObjectForKey:@"errors"];
    return YES;
}

static TPKEmoteDescriptor *CardEntryForText(UIView *view) {
    if (!atomic_load_explicit(&cardSequence, memory_order_relaxed)) return nil;
    NSString *text = view.attributedText.string;
    if (!text.length) return nil;
    NSRange marker = [text rangeOfString:kCardMarker];
    if (marker.location == NSNotFound) return nil;
    NSUInteger offset = NSMaxRange(marker);
    if (text.length - offset < 32) return nil;
    uint32_t sequence = 0;
    for (NSUInteger bit = 0; bit < 32; bit++) {
        unichar value = [text characterAtIndex:offset + bit];
        if (value != kCardZero && value != kCardOne) return nil;
        if (value == kCardOne) sequence |= 1u << bit;
    }
    return [CardEntries() objectForKey:[NSString stringWithFormat:@"%u", sequence]];
}

static void UpdateCardStar(UIButton *button, TPKEmoteDescriptor *emote) {
    BOOL favorite = [TPKEmoteCatalog.sharedCatalog isEmoteFavorited:emote];
    UIImageSymbolConfiguration *size = [UIImageSymbolConfiguration configurationWithPointSize:16 weight:UIImageSymbolWeightMedium];
    [button setImage:[UIImage systemImageNamed:favorite ? @"star.fill" : @"star" withConfiguration:size]
            forState:UIControlStateNormal];
    button.accessibilityLabel = favorite ? L(@"emote_card_favorite_remove") : L(@"emote_card_favorite_add");
}

static void RemoveCardStar(UIView *view) {
    UIButton *button = objc_getAssociatedObject(view, &kCardButton);
    [button removeFromSuperview];
    objc_setAssociatedObject(view, &kCardButton, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

static void LayoutCardStar(UIView *view) {
    UIView *container = view.superview;
    TPKEmoteDescriptor *emote = CardEntryForText(view);
    UIButton *button = objc_getAssociatedObject(view, &kCardButton);
    if (!emote || !view.window || !container || CGRectIsEmpty(view.bounds)) {
        if (button) RemoveCardStar(view);
        return;
    }
    if (![button.accessibilityIdentifier isEqualToString:emote.emoteID]) {
        RemoveCardStar(view);
        button = [UIButton buttonWithType:UIButtonTypeSystem];
        button.tintColor = UIColor.labelColor;
        button.contentHorizontalAlignment = UIControlContentHorizontalAlignmentCenter;
        button.contentVerticalAlignment = UIControlContentVerticalAlignmentCenter;
        button.imageView.contentMode = UIViewContentModeScaleAspectFit;
        button.accessibilityIdentifier = emote.emoteID;
        [button addAction:[UIAction actionWithHandler:^(__kindof UIAction *action) {
            UIButton *sender = (UIButton *)action.sender;
            BOOL favorite = ![TPKEmoteCatalog.sharedCatalog isEmoteFavorited:emote];
            [TPKEmoteCatalog.sharedCatalog setEmote:emote favorited:favorite];
            UpdateCardStar(sender, emote);
        }] forControlEvents:UIControlEventTouchUpInside];
        objc_setAssociatedObject(view, &kCardButton, button, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    if (button.superview != container) [container addSubview:button];
    CGRect textFrame = [view convertRect:view.bounds toView:container];
    CGFloat side = 28;
    button.frame = CGRectMake(CGRectGetMaxX(textFrame) - side, CGRectGetMidY(textFrame) - side / 2, side, side);
    UpdateCardStar(button, emote);
}

void TPKChatEmoteCardSetup(void) {
    static BOOL installed;
    if (installed) return;
    Class cls = NSClassFromString(@"RCTParagraphComponentView");
    SEL layout = @selector(layoutSubviews);
    SEL move = @selector(didMoveToWindow);
    SEL update = NSSelectorFromString(@"updateState:oldState:");
    SEL recycle = NSSelectorFromString(@"prepareForRecycle");
    Method layoutMethod = class_getInstanceMethod(cls, layout);
    Method moveMethod = class_getInstanceMethod(cls, move);
    Method recycleMethod = class_getInstanceMethod(cls, recycle);
    Method updateMethod = class_getInstanceMethod(cls, update);
    if (!layoutMethod || !recycleMethod || !class_getInstanceMethod(cls, @selector(attributedText))) return;
    installed = YES;
    IMP priorLayout = method_getImplementation(layoutMethod);
    IMP priorRecycle = method_getImplementation(recycleMethod);
    class_replaceMethod(cls, layout, imp_implementationWithBlock(^(UIView *view) {
        ((void (*)(id, SEL))priorLayout)(view, layout);
        LayoutCardStar(view);
    }), method_getTypeEncoding(layoutMethod));
    if (moveMethod) {
        IMP priorMove = method_getImplementation(moveMethod);
        class_replaceMethod(cls, move, imp_implementationWithBlock(^(UIView *view) {
            ((void (*)(id, SEL))priorMove)(view, move);
            LayoutCardStar(view);
        }), method_getTypeEncoding(moveMethod));
    }
    class_replaceMethod(cls, recycle, imp_implementationWithBlock(^(UIView *view) {
        RemoveCardStar(view);
        ((void (*)(id, SEL))priorRecycle)(view, recycle);
    }), method_getTypeEncoding(recycleMethod));
    if (updateMethod) {
        IMP priorUpdate = method_getImplementation(updateMethod);
        class_replaceMethod(cls, update, imp_implementationWithBlock(^(UIView *view, const void *state, const void *oldState) {
            ((void (*)(id, SEL, const void *, const void *))priorUpdate)(view, update, state, oldState);
            if (objc_getAssociatedObject(view, &kCardButton) || CardEntryForText(view)) {
                [view setNeedsLayout];
            }
        }), method_getTypeEncoding(updateMethod));
    }
}
