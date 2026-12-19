#import "Picker/tpK-emote-autocomplete.h"
#import "Emote/tpK-emote-catalog.h"
#import "Emote/tpK-emote-image-transport.h"
#import "Settings/tpK-chat-appearance-config.h"
#import "Core/tpK-core-manager.h"
#import "UI/tpK-oled-mode.h"
#import <UIKit/UIKit.h>
#import <objc/runtime.h>

static const NSUInteger kTPKAutocompleteMinQuery = 2;
static const NSUInteger kTPKAutocompleteMaxResults = 40;
static const CGFloat kTPKAutocompleteStripH = 48.0;
static const CGFloat kTPKAutocompleteImageSide = 30.0;
static NSString *const kTPKAutocompleteModeKey = @"tpk_emote_autocomplete_mode";

static BOOL tpk_acIsChatTextView(UITextView *tv);

static UIColor *tpk_acColor(uint32_t rgb) {
    return [UIColor colorWithRed:((rgb >> 16) & 0xFF) / 255.0
                           green:((rgb >> 8) & 0xFF) / 255.0
                            blue:(rgb & 0xFF) / 255.0 alpha:1.0];
}

@interface TPKAutocompleteCell : UICollectionViewCell
@property (nonatomic, strong) UIImageView *imageView;
@property (nonatomic, strong) UILabel *nameLabel;
@property (nonatomic, copy) NSString *imageKey;
- (void)applyOLEDStyle:(BOOL)oled;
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
    [self applyOLEDStyle:NO];
    return self;
}
- (void)applyOLEDStyle:(BOOL)oled {
    if (oled) {
        self.nameLabel.textColor = tpk_acColor(0xFFFFFF);
        self.contentView.backgroundColor = tpk_acColor(0x101010);
        self.contentView.layer.borderWidth = 1.0;
        self.contentView.layer.borderColor = tpk_acColor(0x1F1F1F).CGColor;
    } else {
        self.nameLabel.textColor = [UIColor colorWithWhite:1.0 alpha:0.92];
        self.contentView.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.08];
        self.contentView.layer.borderWidth = 0.0;
        self.contentView.layer.borderColor = UIColor.clearColor.CGColor;
    }
}
- (void)layoutSubviews {
    [super layoutSubviews];
    CGFloat h = self.contentView.bounds.size.height;
    self.imageView.frame = CGRectMake(6.0, (h - kTPKAutocompleteImageSide) / 2.0,
                                      kTPKAutocompleteImageSide, kTPKAutocompleteImageSide);
    CGFloat x = CGRectGetMaxX(self.imageView.frame) + 6.0;
    self.nameLabel.frame = CGRectMake(x, 0, MAX(0, self.contentView.bounds.size.width - x - 8.0), h);
}
- (void)prepareForReuse {
    [super prepareForReuse];
    self.imageView.image = nil;
    self.imageKey = nil;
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

@interface TPKEmoteAutocomplete : NSObject <UICollectionViewDataSource, UICollectionViewDelegateFlowLayout>
@property (nonatomic, strong) UIView *stripView;
@property (nonatomic, strong) UIWindow *stripWindow;
@property (nonatomic, strong) UICollectionView *collectionView;
@property (nonatomic, copy) NSArray<TPKEmoteDescriptor *> *results;
@property (nonatomic, copy) NSArray<TPKEmoteDescriptor *> *allEmotes;
@property (nonatomic, weak) UITextView *textView;
@property (nonatomic, weak) UIView *chatBar;
@property (nonatomic, weak) UITextView *anchorTextView;
@property (nonatomic, assign) NSRange tokenRange;
@property (nonatomic, assign) CFAbsoluteTime stripShownAt;
@property (nonatomic, assign) BOOL focusRestoreAttempted;
@property (nonatomic, assign) BOOL keepOpenAfterInsert;
@property (nonatomic, assign) BOOL insertionInProgress;
@property (nonatomic, copy) NSString *insertedText;
@end

@interface TPKEmoteAutocomplete ()
- (void)_applyAppearance;
@end

@implementation TPKEmoteAutocomplete

+ (instancetype)shared {
    static TPKEmoteAutocomplete *s = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ s = [[TPKEmoteAutocomplete alloc] init]; });
    return s;
}

- (void)start {
    NSNotificationCenter *center = NSNotificationCenter.defaultCenter;
    [center addObserver:self selector:@selector(_textDidChange:)
                   name:UITextViewTextDidChangeNotification object:nil];
    [center addObserver:self selector:@selector(_textDidEnd:)
                   name:UITextViewTextDidEndEditingNotification object:nil];
    [center addObserver:self selector:@selector(_catalogDidUpdate:)
                   name:TPKProviderCatalogDidUpdateNotification object:nil];
    [center addObserver:self selector:@selector(_oledModeDidChange:)
                   name:TPKOLEDModeDidChangeNotification object:nil];
}

- (void)_catalogDidUpdate:(NSNotification *)note {
    dispatch_async(dispatch_get_main_queue(), ^{ self.allEmotes = nil; });
}

- (void)_oledModeDidChange:(NSNotification *)note {
    dispatch_async(dispatch_get_main_queue(), ^{ [self _applyAppearance]; });
}

- (NSArray<TPKEmoteDescriptor *> *)_emotes {
    if (self.allEmotes) return self.allEmotes;
    TPKEmoteCatalog *catalog = [TPKEmoteCatalog sharedCatalog];
    NSMutableArray *list = [NSMutableArray array];
    NSMutableSet<NSString *> *seen = [NSMutableSet set];
    for (NSNumber *provider in catalog.providerPriority) {
        for (TPKEmoteDescriptor *d in [catalog allEmotesForProvider:(TPKEmoteProviderID)provider.integerValue]) {
            if (!d.name.length || [seen containsObject:d.name]) continue;
            [seen addObject:d.name];
            [list addObject:d];
        }
    }
    if (list.count > 0) self.allEmotes = list;
    return list;
}

static BOOL tpk_acIsChatTrayButton(UIView *view) {
    NSString *identifier = view.accessibilityIdentifier;
    return [identifier isEqualToString:@"chat-tray-button-bits"] ||
           [identifier isEqualToString:@"chat-tray-button-emote"] ||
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

static UIView *tpk_acChatInputAncestor(UIView *view) {
    UIView *v = view.superview;
    for (NSUInteger depth = 0; v && depth < 8; depth++, v = v.superview) {
        if ([NSStringFromClass(v.class) isEqualToString:@"Twitch.ChatInputView"] || tpk_acContainsChatTrayButton(v)) {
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

static NSRange tpk_acTokenRange(UITextView *tv, TPKEmoteAutocompleteMode mode, NSString **queryOut) {
    NSString *text = tv.text ?: @"";
    NSRange sel = tv.selectedRange;
    if (sel.location == NSNotFound || sel.length > 0 || sel.location > text.length) {
        return NSMakeRange(NSNotFound, 0);
    }
    NSUInteger cursor = sel.location;
    NSCharacterSet *ws = NSCharacterSet.whitespaceAndNewlineCharacterSet;
    NSUInteger i = cursor;
    while (i > 0 && ![ws characterIsMember:[text characterAtIndex:i - 1]]) i--;
    if (i == cursor) return NSMakeRange(NSNotFound, 0);
    NSString *word = [text substringWithRange:NSMakeRange(i, cursor - i)];
    if ([word hasPrefix:@":"]) {
        if (word.length < kTPKAutocompleteMinQuery + 1) return NSMakeRange(NSNotFound, 0);
        if (queryOut) *queryOut = [word substringFromIndex:1];
        return NSMakeRange(i, cursor - i);
    }
    if (mode != TPKEmoteAutocompleteModeAlways || word.length < kTPKAutocompleteMinQuery) {
        return NSMakeRange(NSNotFound, 0);
    }
    if ([word rangeOfString:@":"].location != NSNotFound) return NSMakeRange(NSNotFound, 0);
    if (queryOut) *queryOut = word;
    return NSMakeRange(i, cursor - i);
}

static NSURL *tpk_acImageURL(TPKEmoteDescriptor *descriptor) {
    NSInteger resolution = MIN(4, MAX(1, TPKChatAppearanceConfig.sharedConfig.emoteImageResolution));
    return [descriptor imageURLForResolution:resolution];
}

- (void)_textDidChange:(NSNotification *)note {
    UITextView *tv = note.object;
    BOOL isTV = [tv isKindOfClass:UITextView.class];
    if (!isTV) return;
    if (self.insertionInProgress) return;
    if (self.keepOpenAfterInsert && tv == self.textView &&
        [tv.text isEqualToString:self.insertedText]) {
        return;
    }
    self.keepOpenAfterInsert = NO;
    TPKEmoteAutocompleteMode mode = TPKEmoteAutocompleteCurrentMode();
    BOOL chat = tpk_acIsChatTextView(tv);
    if (!chat) return;
    if (tv.inputView != nil || mode == TPKEmoteAutocompleteModeOff) {
        [self hideWithReason:@"picker open or disabled"];
        return;
    }
    if (tv.markedTextRange) return;
    NSString *query = nil;
    NSRange token = tpk_acTokenRange(tv, mode, &query);
    if (token.location == NSNotFound || query.length < kTPKAutocompleteMinQuery) {
        [self hideWithReason:@"no token"];
        return;
    }
    NSArray<TPKEmoteDescriptor *> *matches = [self _matchesForQuery:query];
    if (!matches.count) {
        [self hideWithReason:@"no match"];
        return;
    }
    BOOL wasHidden = self.stripView.hidden || !self.stripView.superview;
    self.textView = tv;
    self.tokenRange = token;
    self.results = matches;
    [self _showForTextView:tv];
    if (wasHidden) {
        [[TPKManager sharedManager] log:@"[Chat] autocomplete %@ -> %lu match(es)",
            query, (unsigned long)matches.count];
    }
}

- (void)_textDidEnd:(NSNotification *)note {
    UITextView *tv = note.object;
    if (tv == self.textView && self.stripShownAt > 0 &&
        CFAbsoluteTimeGetCurrent() - self.stripShownAt < 0.5 && tv.window &&
        !self.focusRestoreAttempted) {
        self.focusRestoreAttempted = YES;
        dispatch_async(dispatch_get_main_queue(), ^{ [tv becomeFirstResponder]; });
        return;
    }
    if (note.object == self.textView) [self hide];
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
    strip.hidden = YES;
    UICollectionViewFlowLayout *layout = [[UICollectionViewFlowLayout alloc] init];
    layout.scrollDirection = UICollectionViewScrollDirectionHorizontal;
    layout.minimumInteritemSpacing = 6.0;
    layout.minimumLineSpacing = 6.0;
    layout.sectionInset = UIEdgeInsetsMake(5.0, 6.0, 5.0, 6.0);
    UICollectionView *cv = [[UICollectionView alloc] initWithFrame:CGRectZero collectionViewLayout:layout];
    cv.backgroundColor = UIColor.clearColor;
    cv.showsHorizontalScrollIndicator = NO;
    cv.dataSource = self;
    cv.delegate = self;
    [cv registerClass:TPKAutocompleteCell.class forCellWithReuseIdentifier:@"ac"];
    cv.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    [strip addSubview:cv];
    self.stripView = strip;
    self.collectionView = cv;
    [self _applyAppearance];
}

- (void)_applyAppearance {
    if (!self.stripView) return;
    BOOL oled = TPKOLEDModeEnabled();
    self.stripView.backgroundColor = oled
        ? tpk_acColor(0x000000)
        : [UIColor colorWithRed:0.10 green:0.10 blue:0.11 alpha:0.97];
    self.stripView.layer.borderWidth = 1.0;
    self.stripView.layer.borderColor = oled
        ? tpk_acColor(0x1F1F1F).CGColor
        : [UIColor colorWithWhite:1.0 alpha:0.08].CGColor;
    for (TPKAutocompleteCell *cell in self.collectionView.visibleCells) {
        if ([cell isKindOfClass:TPKAutocompleteCell.class]) [cell applyOLEDStyle:oled];
    }
}

static BOOL tpk_acIsSystemWindow(UIWindow *window) {
    NSString *name = NSStringFromClass(window.class);
    return [name containsString:@"Keyboard"] || [name containsString:@"TextEffects"];
}

- (void)_raiseStripWindowInScene:(UIWindowScene *)scene {
    UIWindowLevel level = UIWindowLevelAlert + 1;
    for (UIWindow *w in scene.windows) {
        if (w == self.stripWindow || tpk_acIsSystemWindow(w)) continue;
        level = MAX(level, w.windowLevel + 1);
    }
    self.stripWindow.windowLevel = level;
}

- (void)_detachStrip {
    [self.stripView removeFromSuperview];
    self.chatBar = nil;
    self.anchorTextView = nil;
}

- (void)_showForTextView:(UITextView *)tv {
    [self _ensureStrip];
    UIWindow *appWindow = tv.window;
    UIWindowScene *scene = appWindow.windowScene;
    UIView *chatBar = tpk_acChatInputAncestor(tv) ?: tv.superview;
    if (!appWindow || !scene || !chatBar) return;
    CGRect barRect = [chatBar convertRect:chatBar.bounds toView:appWindow];
    CGRect tvRect = [tv convertRect:tv.bounds toView:appWindow];
    CGFloat width = MIN(barRect.size.width - 16.0, appWindow.bounds.size.width - 16.0);
    CGRect frame = CGRectMake(CGRectGetMinX(barRect) + 8.0,
                              CGRectGetMinY(tvRect) - kTPKAutocompleteStripH - 6.0,
                              MAX(120.0, width), kTPKAutocompleteStripH);
    CGRect sceneFrame = [appWindow convertRect:frame toCoordinateSpace:scene.coordinateSpace];
    BOOL wasHidden = !self.stripWindow || self.stripWindow.hidden;
    if (!self.stripWindow || self.stripWindow.windowScene != scene) {
        self.stripWindow.hidden = YES;
        UIWindow *w = [[TPKAutocompleteWindow alloc] initWithWindowScene:scene];
        w.backgroundColor = UIColor.clearColor;
        w.hidden = YES;
        UIViewController *root = [[TPKAutocompleteRootController alloc] init];
        root.view.backgroundColor = UIColor.clearColor;
        w.rootViewController = root;
        self.stripWindow = w;
        wasHidden = YES;
    }
    [self _raiseStripWindowInScene:scene];
    self.stripWindow.frame = sceneFrame;
    [self.stripWindow layoutIfNeeded];
    [self _applyAppearance];
    UIView *container = self.stripWindow.rootViewController.view;
    if (self.stripView.superview != container) {
        [self.stripView removeFromSuperview];
        [container addSubview:self.stripView];
    }
    self.stripView.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    self.stripView.frame = container.bounds;
    self.collectionView.frame = self.stripView.bounds;
    self.stripView.hidden = NO;
    if (wasHidden) self.stripShownAt = CFAbsoluteTimeGetCurrent();
    self.focusRestoreAttempted = NO;
    self.chatBar = chatBar;
    self.anchorTextView = tv;
    self.stripWindow.hidden = NO;
    [self.collectionView reloadData];
    [self.collectionView setContentOffset:CGPointZero animated:NO];
}

- (void)hideWithReason:(NSString *)reason {
    if (self.stripView && !self.stripView.hidden) {
        [[TPKManager sharedManager] log:@"[Chat] autocomplete hidden: %@", reason];
    }
    [self hide];
}

- (void)hide {
    self.stripWindow.hidden = YES;
    self.stripView.hidden = YES;
    self.results = @[];
    self.textView = nil;
    self.keepOpenAfterInsert = NO;
    self.insertionInProgress = NO;
    self.insertedText = nil;
    [self.collectionView reloadData];
    [self _detachStrip];
}

- (NSInteger)collectionView:(UICollectionView *)cv numberOfItemsInSection:(NSInteger)section {
    return (NSInteger)self.results.count;
}

- (CGSize)collectionView:(UICollectionView *)cv layout:(UICollectionViewLayout *)layout
  sizeForItemAtIndexPath:(NSIndexPath *)indexPath {
    if (indexPath.item < 0 || indexPath.item >= (NSInteger)self.results.count) return CGSizeMake(1.0, 1.0);
    TPKEmoteDescriptor *d = self.results[(NSUInteger)indexPath.item];
    CGFloat textW = ceil([d.name sizeWithAttributes:@{
        NSFontAttributeName: [UIFont systemFontOfSize:13.0 weight:UIFontWeightSemibold]
    }].width);
    return CGSizeMake(MIN(220.0, 6.0 + kTPKAutocompleteImageSide + 6.0 + textW + 8.0),
                      kTPKAutocompleteStripH - 10.0);
}

- (UICollectionViewCell *)collectionView:(UICollectionView *)cv
                  cellForItemAtIndexPath:(NSIndexPath *)indexPath {
    TPKAutocompleteCell *cell = [cv dequeueReusableCellWithReuseIdentifier:@"ac" forIndexPath:indexPath];
    if (indexPath.item < 0 || indexPath.item >= (NSInteger)self.results.count) return cell;
    TPKEmoteDescriptor *d = self.results[(NSUInteger)indexPath.item];
    [cell applyOLEDStyle:TPKOLEDModeEnabled()];
    cell.nameLabel.text = d.name;
    NSURL *url = tpk_acImageURL(d);
    NSString *key = url.absoluteString;
    cell.imageKey = key;
    if (!url) return cell;
    __weak TPKAutocompleteCell *weakCell = cell;
    TPKLoadEmotePreview(url, ^(UIImage *image) {
        TPKAutocompleteCell *c = weakCell;
        if (c && [c.imageKey isEqualToString:key]) c.imageView.image = image;
    });
    return cell;
}

- (void)collectionView:(UICollectionView *)cv didSelectItemAtIndexPath:(NSIndexPath *)indexPath {
    [cv deselectItemAtIndexPath:indexPath animated:NO];
    UITextView *tv = self.textView;
    NSRange token = self.tokenRange;
    if (!tv || indexPath.item < 0 || indexPath.item >= (NSInteger)self.results.count) { [self hide]; return; }
    NSString *text = tv.text ?: @"";
    if (NSMaxRange(token) > text.length) { [self hide]; return; }
    TPKEmoteDescriptor *d = self.results[(NSUInteger)indexPath.item];
    NSString *replacement = [d.name stringByAppendingString:@" "];
    UITextPosition *start = [tv positionFromPosition:tv.beginningOfDocument offset:(NSInteger)token.location];
    UITextPosition *end = start ? [tv positionFromPosition:start offset:(NSInteger)token.length] : nil;
    UITextRange *range = (start && end) ? [tv textRangeFromPosition:start toPosition:end] : nil;
    if (!range) { [self hide]; return; }
    self.insertionInProgress = YES;
    [tv replaceRange:range withText:replacement];
    NSRange selection = tv.selectedRange;
    NSString *updated = tv.text ?: @"";
    if (selection.location > updated.length) selection.location = updated.length;
    self.tokenRange = NSMakeRange(selection.location, 0);
    self.insertedText = updated;
    self.keepOpenAfterInsert = YES;
    dispatch_async(dispatch_get_main_queue(), ^{
        [[NSNotificationCenter defaultCenter] postNotificationName:UITextViewTextDidChangeNotification object:tv];
        if ([tv.delegate respondsToSelector:@selector(textViewDidChange:)]) {
            [tv.delegate textViewDidChange:tv];
        }
        self.insertionInProgress = NO;
    });
    UIImpactFeedbackGenerator *haptic = [[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleLight];
    [haptic impactOccurred];
}

@end

TPKEmoteAutocompleteMode TPKEmoteAutocompleteCurrentMode(void) {
    NSNumber *stored = [NSUserDefaults.standardUserDefaults objectForKey:kTPKAutocompleteModeKey];
    if (!stored) return TPKEmoteAutocompleteModeOff;
    NSInteger value = stored.integerValue;
    return (value >= TPKEmoteAutocompleteModeOff && value <= TPKEmoteAutocompleteModeAlways)
        ? (TPKEmoteAutocompleteMode)value : TPKEmoteAutocompleteModeOff;
}

void TPKEmoteAutocompleteSetMode(TPKEmoteAutocompleteMode mode) {
    if (mode < TPKEmoteAutocompleteModeOff || mode > TPKEmoteAutocompleteModeAlways) mode = TPKEmoteAutocompleteModeOff;
    [NSUserDefaults.standardUserDefaults setInteger:mode forKey:kTPKAutocompleteModeKey];
    [[TPKEmoteAutocomplete shared] hide];
}

void TPKEmoteAutocompleteSetup(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        dispatch_async(dispatch_get_main_queue(), ^{ [[TPKEmoteAutocomplete shared] start]; });
    });
}
