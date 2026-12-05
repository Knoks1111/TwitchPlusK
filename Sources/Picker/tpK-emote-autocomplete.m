#import "Picker/tpK-emote-autocomplete.h"
#import "Picker/tpK-picker-resolved-emote.h"
#import "Emote/tpK-emote-catalog.h"
#import "Emote/tpK-emote-image-cache.h"
#import "Core/tpK-core-manager.h"
#import "UI/tpK-oled-mode.h"
#import <UIKit/UIKit.h>
#import <objc/runtime.h>

BOOL TPKEmoteAutocompleteEnabled(void);

static const NSUInteger kTPKAutocompleteMinQuery = 2;
static const NSUInteger kTPKAutocompleteMaxResults = 40;
static const CGFloat kTPKAutocompleteStripH = 48.0;
static const CGFloat kTPKAutocompleteImageSide = 30.0;

@interface TPKAutocompleteCell : UICollectionViewCell
@property (nonatomic, strong) UIImageView *imageView;
@property (nonatomic, strong) UILabel *nameLabel;
@property (nonatomic, copy) NSString *emoteKey;
@property (nonatomic, assign) BOOL userMode;
@end

@implementation TPKAutocompleteCell
- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (!self) return nil;
    _imageView = [[UIImageView alloc] init];
    _imageView.contentMode = UIViewContentModeScaleAspectFit;
    [self.contentView addSubview:_imageView];
    _nameLabel = [[UILabel alloc] init];
    _nameLabel.font = [UIFont systemFontOfSize:13.0 weight:UIFontWeightSemibold];
    _nameLabel.textColor = [UIColor colorWithWhite:1.0 alpha:0.92];
    [self.contentView addSubview:_nameLabel];
    self.contentView.layer.cornerRadius = 8.0;
    self.contentView.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.08];
    return self;
}
- (void)layoutSubviews {
    [super layoutSubviews];
    CGFloat h = self.contentView.bounds.size.height;
    if (self.userMode) {
        self.imageView.frame = CGRectZero;
        self.nameLabel.frame = CGRectMake(10.0, 0, MAX(0, self.contentView.bounds.size.width - 20.0), h);
        return;
    }
    self.imageView.frame = CGRectMake(6.0, (h - kTPKAutocompleteImageSide) / 2.0,
                                      kTPKAutocompleteImageSide, kTPKAutocompleteImageSide);
    CGFloat x = CGRectGetMaxX(self.imageView.frame) + 6.0;
    self.nameLabel.frame = CGRectMake(x, 0, MAX(0, self.contentView.bounds.size.width - x - 8.0), h);
}
- (void)prepareForReuse {
    [super prepareForReuse];
    self.imageView.image = nil;
    self.emoteKey = nil;
}
@end

@interface TPKAutocompleteWindow : UIWindow
@end

@implementation TPKAutocompleteWindow
- (BOOL)canBecomeKeyWindow { return NO; }
- (void)makeKeyWindow {}
- (void)becomeKeyWindow {}
@end

@interface TPKAutocompleteRootController : UIViewController
@end

@implementation TPKAutocompleteRootController
- (BOOL)canBecomeFirstResponder { return NO; }
@end

@interface TPKEmoteAutocomplete : NSObject <UICollectionViewDataSource,
                                            UICollectionViewDelegateFlowLayout>
@property (nonatomic, strong) UIView *stripView;
@property (nonatomic, strong) UIWindow *stripWindow;
@property (nonatomic, strong) UICollectionView *collectionView;
@property (nonatomic, copy) NSArray *results;
@property (nonatomic, assign) BOOL userMode;
@property (nonatomic, copy) NSArray<TPKEmoteDescriptor *> *allEmotes;
@property (nonatomic, weak) UITextView *textView;
@property (nonatomic, assign) NSRange tokenRange;
@property (nonatomic, assign) CFAbsoluteTime stripShownAt;
@property (nonatomic, assign) BOOL focusRestoreAttempted;
@end

@implementation TPKEmoteAutocomplete

+ (instancetype)shared {
    static TPKEmoteAutocomplete *s = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ s = [[TPKEmoteAutocomplete alloc] init]; });
    return s;
}

- (void)start {
    NSNotificationCenter *c = NSNotificationCenter.defaultCenter;
    [c addObserver:self selector:@selector(_textDidChange:)
              name:UITextViewTextDidChangeNotification object:nil];
    [c addObserver:self selector:@selector(_textDidEnd:)
              name:UITextViewTextDidEndEditingNotification object:nil];
    [c addObserver:self selector:@selector(_catalogDidUpdate:)
              name:TPKProviderCatalogDidUpdateNotification object:nil];
    [c addObserver:self selector:@selector(_layoutDidChange:)
              name:UIKeyboardDidChangeFrameNotification object:nil];
    [c addObserver:self selector:@selector(_reportKeyboardLayout:)
              name:UIKeyboardDidShowNotification object:nil];
    [c addObserver:self selector:@selector(_layoutDidChange:)
              name:UIDeviceOrientationDidChangeNotification object:nil];
    [c addObserver:self selector:@selector(_layoutDidChange:)
              name:UISceneDidActivateNotification object:nil];
}

// One-time layout report when the keyboard first opens on the chat box (for the iPad gap above it).
- (void)_reportKeyboardLayout:(NSNotification *)note {
    static NSUInteger reports;
    if (reports >= 2) return;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.8 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        UIResponder *first = nil;
        for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
            if (![scene isKindOfClass:UIWindowScene.class]) continue;
            for (UIWindow *w in ((UIWindowScene *)scene).windows) {
                UITextView *tv = (UITextView *)[self _firstResponderTextViewIn:w];
                if (tv) first = tv;
            }
        }
        UITextView *tv = (UITextView *)first;
        if (!tv || !tpk_acIsChatTextView(tv) || reports >= 2) return;
        reports++;
        CGRect kb = [note.userInfo[UIKeyboardFrameEndUserInfoKey] CGRectValue];
        NSMutableString *chain = [NSMutableString string];
        UIView *v = tv;
        for (NSUInteger depth = 0; v && depth < 18; depth++, v = v.superview) {
            [chain appendFormat:@"\n  %@ %@", NSStringFromClass(v.class),
                NSStringFromCGRect([v convertRect:v.bounds toView:tv.window])];
        }
        [[TPKManager sharedManager] log:@"[Chat] ⌨️ keyboard %@ in window %@, chat box parents:%@",
            NSStringFromCGRect(kb), NSStringFromCGRect(tv.window.bounds), chain];
    });
}

- (UIView *)_firstResponderTextViewIn:(UIView *)root {
    if ([root isKindOfClass:UITextView.class] && root.isFirstResponder) return root;
    for (UIView *sub in root.subviews) {
        UIView *found = [self _firstResponderTextViewIn:sub];
        if (found) return found;
    }
    return nil;
}

- (void)_layoutDidChange:(NSNotification *)note {
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.15 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        UITextView *tv = self.textView;
        if (!tv || self.stripWindow.hidden) return;
        if (!tv.window || !tv.isFirstResponder) { [self hideWithReason:@"text field lost focus"]; return; }
        [self _showAboveTextView:tv];
    });
}

- (void)_catalogDidUpdate:(NSNotification *)note {
    dispatch_async(dispatch_get_main_queue(), ^{ self.allEmotes = nil; });
}

- (NSArray<TPKEmoteDescriptor *> *)_emotes {
    if (self.allEmotes) return self.allEmotes;
    TPKEmoteCatalog *catalog = [TPKEmoteCatalog sharedCatalog];
    NSMutableArray *list = [NSMutableArray array];
    NSMutableSet<NSString *> *seen = [NSMutableSet set];
    for (NSNumber *provider in catalog.providerPriority) {
        for (TPKEmoteDescriptor *d in [catalog allEmotesForProvider:
                                       (TPKEmoteProviderID)provider.integerValue]) {
            if (!d.name.length || [seen containsObject:d.name]) continue;
            [seen addObject:d.name];
            [list addObject:d];
        }
    }
    if (list.count > 0) self.allEmotes = list;
    return list;
}

static const char kTPKAcChatBar = 0;

static BOOL tpk_acIsChatTrayButton(UIView *view) {
    NSString *identifier = view.accessibilityIdentifier;
    return [identifier isEqualToString:@"chat-tray-button-bits"] ||
           [identifier isEqualToString:@"chat-tray-button-emote"] ||
           [identifier isEqualToString:@"tpk_emote_picker_button"] ||
           [identifier isEqualToString:@"chat_input_bits_button"];
}

static BOOL tpk_acContainsChatTrayButton(UIView *root) {
    NSMutableArray<UIView *> *queue = [NSMutableArray arrayWithObject:root];
    for (NSUInteger head = 0; head < queue.count && head < 400; head++) {
        UIView *v = queue[head];
        if (tpk_acIsChatTrayButton(v)) return YES;
        [queue addObjectsFromArray:v.subviews];
    }
    return NO;
}

// The chat bar: the closest parent of the text box that also holds the chat's Bits / emote / TK button.
// Twitch's chat box is a React Native text view now, so there is no class name to go by.
static UIView *tpk_acChatInputAncestor(UIView *view) {
    UIView *cached = objc_getAssociatedObject(view, &kTPKAcChatBar);
    if (cached.window) return cached;
    UIView *v = view.superview;
    for (NSUInteger depth = 0; v && depth < 8; depth++, v = v.superview) {
        if ([NSStringFromClass(v.class) isEqualToString:@"Twitch.ChatInputView"] || tpk_acContainsChatTrayButton(v)) {
            objc_setAssociatedObject(view, &kTPKAcChatBar, v, OBJC_ASSOCIATION_ASSIGN);
            return v;
        }
    }
    return nil;
}

static BOOL tpk_acIsChatTextView(UITextView *tv) {
    if (!tv.window || !tv.editable) return NO;
    if ([NSStringFromClass(tv.class) containsString:@"TextEntryView"]) return YES;
    return tpk_acChatInputAncestor(tv) != nil;
}

static NSRange tpk_acTokenRange(UITextView *tv) {
    NSString *text = tv.text ?: @"";
    NSRange sel = tv.selectedRange;
    if (sel.location == NSNotFound || sel.length > 0 || sel.location > text.length) {
        return NSMakeRange(NSNotFound, 0);
    }
    NSUInteger cursor = sel.location;
    NSCharacterSet *ws = NSCharacterSet.whitespaceAndNewlineCharacterSet;
    NSUInteger i = cursor;
    while (i > 0) {
        unichar ch = [text characterAtIndex:i - 1];
        if ([ws characterIsMember:ch]) return NSMakeRange(NSNotFound, 0);
        if (ch == ':') {
            if (i - 1 > 0 && ![ws characterIsMember:[text characterAtIndex:i - 2]]) {
                return NSMakeRange(NSNotFound, 0);
            }
            return NSMakeRange(i - 1, cursor - (i - 1));
        }
        i--;
    }
    return NSMakeRange(NSNotFound, 0);
}

- (void)_textDidChange:(NSNotification *)note {
    UITextView *tv = note.object;
    if (![tv isKindOfClass:UITextView.class] || !tpk_acIsChatTextView(tv)) return;
    if (tv.inputView != nil || !TPKEmoteAutocompleteEnabled()) { [self hideWithReason:@"emote picker open"]; return; }

    NSRange token = tpk_acTokenRange(tv);
    if (token.location == NSNotFound || token.length < kTPKAutocompleteMinQuery + 1) {
        NSRange sel = tv.selectedRange;
        [self hideWithReason:[NSString stringWithFormat:
            @"no :word before cursor (text length %lu, cursor %lu, selection %lu)",
            (unsigned long)tv.text.length, (unsigned long)sel.location,
            (unsigned long)sel.length]];
        return;
    }
    NSString *query = [tv.text substringWithRange:
                       NSMakeRange(token.location + 1, token.length - 1)];
    NSArray *matches = [self _matchesForQuery:query];
    [[TPKManager sharedManager] log:@"[Chat] 🔎 autocomplete :%@ → %lu match(es) / %lu emotes",
        query, (unsigned long)matches.count, (unsigned long)[self _emotes].count];
    if (matches.count == 0) { [self hideWithReason:@"no match"]; return; }

    self.textView = tv;
    self.tokenRange = token;
    self.userMode = NO;
    self.results = matches;
    [self _showAboveTextView:tv];
    [self.collectionView reloadData];
    [self.collectionView setContentOffset:CGPointZero animated:NO];
}

- (void)_textDidEnd:(NSNotification *)note {
    UITextView *tv = note.object;
    if (tv == self.textView && self.stripShownAt > 0 &&
        CFAbsoluteTimeGetCurrent() - self.stripShownAt < 0.5 && tv.window &&
        !self.focusRestoreAttempted) {
        self.focusRestoreAttempted = YES;
        [[TPKManager sharedManager] log:@"[Chat] 🔎 autocomplete: focus stolen, restoring"];
        dispatch_async(dispatch_get_main_queue(), ^{ [tv becomeFirstResponder]; });
        return;
    }
    if (note.object == self.textView) {
        [[TPKManager sharedManager] log:@"[Chat] 🔎 autocomplete hidden: editing ended"];
        [self hide];
    }
}

- (NSArray<TPKEmoteDescriptor *> *)_matchesForQuery:(NSString *)query {
    NSMutableArray *prefix = [NSMutableArray array];
    NSMutableArray *contains = [NSMutableArray array];
    for (TPKEmoteDescriptor *d in [self _emotes]) {
        NSRange r = [d.name rangeOfString:query options:NSCaseInsensitiveSearch];
        if (r.location == NSNotFound) continue;
        if (r.location == 0) [prefix addObject:d]; else [contains addObject:d];
    }
    NSComparator byLength = ^NSComparisonResult(TPKEmoteDescriptor *a, TPKEmoteDescriptor *b) {
        if (a.name.length != b.name.length) return a.name.length < b.name.length ? NSOrderedAscending : NSOrderedDescending;
        return [a.name caseInsensitiveCompare:b.name];
    };
    [prefix sortUsingComparator:byLength];
    [contains sortUsingComparator:byLength];
    [prefix addObjectsFromArray:contains];
    if (prefix.count > kTPKAutocompleteMaxResults) {
        return [prefix subarrayWithRange:NSMakeRange(0, kTPKAutocompleteMaxResults)];
    }
    return prefix;
}

- (void)_ensureStrip {
    if (self.stripView) return;
    UIView *strip = [[UIView alloc] initWithFrame:CGRectZero];
    strip.layer.cornerRadius = 12.0;
    strip.clipsToBounds = YES;
    UICollectionViewFlowLayout *layout = [[UICollectionViewFlowLayout alloc] init];
    layout.scrollDirection = UICollectionViewScrollDirectionHorizontal;
    layout.minimumInteritemSpacing = 6.0;
    layout.minimumLineSpacing = 6.0;
    layout.sectionInset = UIEdgeInsetsMake(5.0, 6.0, 5.0, 6.0);
    UICollectionView *cv = [[UICollectionView alloc] initWithFrame:CGRectZero
                                              collectionViewLayout:layout];
    cv.backgroundColor = UIColor.clearColor;
    cv.showsHorizontalScrollIndicator = NO;
    cv.dataSource = self;
    cv.delegate = self;
    [cv registerClass:TPKAutocompleteCell.class forCellWithReuseIdentifier:@"ac"];
    cv.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    [strip addSubview:cv];
    self.stripView = strip;
    self.collectionView = cv;
}

static BOOL tpk_acIsSystemWindow(UIWindow *w) {
    NSString *name = NSStringFromClass(w.class);
    return [name containsString:@"Keyboard"] || [name containsString:@"TextEffects"];
}

- (void)_showAboveTextView:(UITextView *)tv {
    [self _ensureStrip];
    UIWindow *host = tv.window;
    UIWindowScene *scene = host.windowScene;
    if (!host || !scene) return;

    UIView *anchor = tpk_acChatInputAncestor(tv) ?: tv;
    CGRect r = [anchor convertRect:anchor.bounds toView:host];
    CGFloat width = MIN(r.size.width - 16.0, host.bounds.size.width - 16.0);
    CGRect frame = CGRectMake(CGRectGetMinX(r) + 8.0,
                              CGRectGetMinY(r) - kTPKAutocompleteStripH - 6.0,
                              MAX(120.0, width), kTPKAutocompleteStripH);
    CGRect inScene = [host convertRect:frame toCoordinateSpace:scene.coordinateSpace];

    if (!self.stripWindow || self.stripWindow.windowScene != scene) {
        self.stripWindow.hidden = YES;
        UIWindow *w = [[TPKAutocompleteWindow alloc] initWithWindowScene:scene];
        w.backgroundColor = UIColor.clearColor;
        UIViewController *root = [[TPKAutocompleteRootController alloc] init];
        root.view.backgroundColor = UIColor.clearColor;
        w.rootViewController = root;
        self.stripWindow = w;
    }
    [self _raiseStripWindowInScene:scene];

    self.stripView.backgroundColor = TPKOLEDModeEnabled()
        ? [UIColor colorWithWhite:0.06 alpha:0.97]
        : [UIColor colorWithRed:0.10 green:0.10 blue:0.11 alpha:0.97];
    UIView *container = self.stripWindow.rootViewController.view;
    self.stripWindow.frame = inScene;
    if (self.stripView.superview != container) {
        [self.stripView removeFromSuperview];
        [container addSubview:self.stripView];
    }
    self.stripView.frame = container.bounds;
    self.stripView.autoresizingMask = UIViewAutoresizingFlexibleWidth |
        UIViewAutoresizingFlexibleHeight;
    self.collectionView.frame = self.stripView.bounds;
    self.stripView.hidden = NO;
    if (self.stripWindow.hidden) {
        self.stripShownAt = CFAbsoluteTimeGetCurrent();
        self.focusRestoreAttempted = NO;
    }
    self.stripWindow.hidden = NO;
    for (NSNumber *delay in @[@0.15, @0.5, @1.0]) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
                                     (int64_t)(delay.doubleValue * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{ [self _recheckStripOnTop]; });
    }
}

- (void)hideWithReason:(NSString *)reason {
    if (self.stripWindow && !self.stripWindow.hidden) {
        [[TPKManager sharedManager] log:@"[Chat] 🔎 autocomplete hidden: %@", reason];
    }
    [self hide];
}

- (void)_raiseStripWindowInScene:(UIWindowScene *)scene {
    UIWindowLevel level = UIWindowLevelAlert + 1;
    for (UIWindow *w in scene.windows) {
        if (w == self.stripWindow || tpk_acIsSystemWindow(w)) continue;
        level = MAX(level, w.windowLevel + 1);
    }
    self.stripWindow.windowLevel = level;
}

- (void)_recheckStripOnTop {
    UIWindow *strip = self.stripWindow;
    UIWindowScene *scene = strip.windowScene;
    if (!strip || strip.hidden || !scene) return;
    NSMutableArray<NSString *> *above = [NSMutableArray array];
    for (UIWindow *w in scene.windows) {
        if (w == strip || w.hidden || tpk_acIsSystemWindow(w)) continue;
        if (w.windowLevel >= strip.windowLevel) {
            [above addObject:[NSString stringWithFormat:@"%@(%.0f)",
                              NSStringFromClass(w.class), w.windowLevel]];
        }
    }
    if (above.count) {
        [[TPKManager sharedManager] log:@"[Chat] 🔎 autocomplete: raised above %@",
            [above componentsJoinedByString:@", "]];
        [self _raiseStripWindowInScene:scene];
    }
}

- (void)hide {
    self.stripWindow.hidden = YES;
    self.stripView.hidden = YES;
    self.results = @[];
    self.textView = nil;
    [self.collectionView reloadData];
}

- (NSInteger)collectionView:(UICollectionView *)cv numberOfItemsInSection:(NSInteger)section {
    return (NSInteger)self.results.count;
}

- (CGSize)collectionView:(UICollectionView *)cv layout:(UICollectionViewLayout *)layout
  sizeForItemAtIndexPath:(NSIndexPath *)indexPath {
    if (indexPath.item < 0 || indexPath.item >= (NSInteger)self.results.count) {
        return CGSizeMake(1.0, 1.0);
    }
    TPKEmoteDescriptor *d = self.results[(NSUInteger)indexPath.item];
    CGFloat textW = ceil([d.name sizeWithAttributes:@{
        NSFontAttributeName: [UIFont systemFontOfSize:13.0 weight:UIFontWeightSemibold]
    }].width);
    return CGSizeMake(MIN(220.0, 6.0 + kTPKAutocompleteImageSide + 6.0 + textW + 8.0),
                      kTPKAutocompleteStripH - 10.0);
}

- (UICollectionViewCell *)collectionView:(UICollectionView *)cv
                  cellForItemAtIndexPath:(NSIndexPath *)indexPath {
    TPKAutocompleteCell *cell = [cv dequeueReusableCellWithReuseIdentifier:@"ac"
                                                              forIndexPath:indexPath];
    if (indexPath.item < 0 || indexPath.item >= (NSInteger)self.results.count) {
        cell.nameLabel.text = nil;
        cell.imageView.image = nil;
        return cell;
    }
    id item = self.results[(NSUInteger)indexPath.item];
    cell.userMode = NO;
    cell.nameLabel.textColor = [UIColor colorWithWhite:1.0 alpha:0.92];
    TPKEmoteDescriptor *d = item;
    cell.nameLabel.text = d.name;
    NSString *key = [NSString stringWithFormat:@"%ld:%@", (long)d.provider, d.emoteID];
    cell.emoteKey = key;
    TPKPickerCatalogEmote *emote = [[TPKPickerCatalogEmote alloc] initWithDescriptor:d];
    NSURL *url = TPKPickerImageURLForEmote(emote);
    TPKEmoteImageCache *cache = [TPKEmoteImageCache sharedCache];
    UIImage *cached = [cache cachedImageForURL:url];
    if (cached) {
        cell.imageView.image = cached;
    } else if (url) {
        __weak TPKAutocompleteCell *weakCell = cell;
        [cache imageForURL:url completion:^(UIImage *image) {
            TPKAutocompleteCell *c = weakCell;
            if (c && [c.emoteKey isEqualToString:key]) c.imageView.image = image;
        }];
    }
    return cell;
}

- (void)collectionView:(UICollectionView *)cv didSelectItemAtIndexPath:(NSIndexPath *)indexPath {
    UITextView *tv = self.textView;
    NSRange token = self.tokenRange;
    if (!tv || indexPath.item >= (NSInteger)self.results.count) { [self hide]; return; }
    NSString *text = tv.text ?: @"";
    unichar trigger = ':';
    if (NSMaxRange(token) > text.length ||
        [text characterAtIndex:token.location] != trigger) { [self hide]; return; }

    id item = self.results[(NSUInteger)indexPath.item];
    NSString *replacement = [((TPKEmoteDescriptor *)item).name stringByAppendingString:@" "];
    UITextPosition *start = [tv positionFromPosition:tv.beginningOfDocument
                                              offset:(NSInteger)token.location];
    UITextPosition *end = start ? [tv positionFromPosition:start
                                                    offset:(NSInteger)token.length] : nil;
    UITextRange *range = (start && end) ? [tv textRangeFromPosition:start toPosition:end] : nil;
    [self hide];
    if (!range) return;
    [tv replaceRange:range withText:replacement];
    dispatch_async(dispatch_get_main_queue(), ^{
        [[NSNotificationCenter defaultCenter]
            postNotificationName:UITextViewTextDidChangeNotification object:tv];
        if ([tv.delegate respondsToSelector:@selector(textViewDidChange:)]) {
            [tv.delegate textViewDidChange:tv];
        }
    });
    UIImpactFeedbackGenerator *haptic = [[UIImpactFeedbackGenerator alloc]
        initWithStyle:UIImpactFeedbackStyleLight];
    [haptic impactOccurred];
}

@end

static NSString *const kTPKAutocompleteKey = @"tpk_emote_autocomplete_enabled";

BOOL TPKEmoteAutocompleteEnabled(void) {
    NSNumber *stored = [NSUserDefaults.standardUserDefaults objectForKey:kTPKAutocompleteKey];
    return stored ? stored.boolValue : YES;
}

void TPKEmoteAutocompleteSetEnabled(BOOL enabled) {
    [NSUserDefaults.standardUserDefaults setBool:enabled forKey:kTPKAutocompleteKey];
    if (!enabled) [[TPKEmoteAutocomplete shared] hide];
}

void TPKEmoteAutocompleteSetup(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        dispatch_async(dispatch_get_main_queue(), ^{
            [[TPKEmoteAutocomplete shared] start];
        });
    });
}
