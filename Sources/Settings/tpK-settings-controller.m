#import "Settings/tpK-settings-controller.h"

#import "Adblock/Combo/tpK-adblock-combo.h"
#import "Adblock/Emote/tpK-adblock-emote-proxy.h"
#import "Adblock/Proxy/tpK-adblock-proxy-status.h"
#import "Adblock/tpK-adblock-settings.h"
#import "Adblock/Vaft/TASDiagnostics.h"
#import "Chat/Appearance/tpK-7tv-cosmetics.h"
#import "Chat/Appearance/tpK-chat-event-appearance.h"
#import "Chat/tpK-chat-runtime.h"
#import "Core/tpK-channel-resolver.h"
#import "Core/tpK-core-manager.h"
#import "Emote/tpK-emote-catalog.h"
#import "Emote/tpK-emote-image-transport.h"
#import "Localization/tpK-localization-manager.h"
#import "Picker/tpK-emote-autocomplete.h"
#import "Picker/tpK-native-emote-picker.h"
#import "Settings/tpK-chat-appearance-config.h"
#import "Settings/tpK-hook-diagnostics.h"
#import "Settings/tpK-logs-controller.h"
#import "Settings/tpK-settings-transfer.h"
#import "System/tpK-system-chat-highlights.h"
#import "System/tpK-system-default-quality.h"
#import "System/tpK-system-home-features.h"
#import "System/tpK-system-player-controls.h"
#import "System/tpK-system-player-gestures.h"
#import "System/tpK-system-screen-layout.h"
#import "System/tpK-system-tab-and-launch.h"
#import "System/tpK-system-update-checker.h"
#import "UI/tpK-oled-mode.h"
#import "UI/tpK-ui-feedback.h"
#import "UI/tpK-ui-logo.h"

#import <objc/runtime.h>
#include <math.h>
#include <stdint.h>

#pragma mark - Shared TwitchPlusK accent

UIColor *TPKAccent(void) {
    return [UIColor colorWithRed:0.557 green:0.271 blue:0.878 alpha:1.0]; // #8E45E0
}

#pragma mark - Declarative settings model

NS_ASSUME_NONNULL_BEGIN

@class TPKSettingsTheme;

typedef NSString * _Nullable (^TPKSettingText)(void);
typedef BOOL (^TPKSettingCondition)(void);
typedef void (^TPKSettingAction)(TPKSettingsPage *page, UITableViewCell *anchor);
typedef UITableViewCell * _Nonnull (^TPKSettingCellBuilder)(TPKSettingsPage *page, UITableView *table, TPKSettingsTheme *theme);

typedef NS_ENUM(NSUInteger, TPKSettingRowKind) {
    TPKSettingRowKindValue,
    TPKSettingRowKindToggle,
    TPKSettingRowKindAction,
    TPKSettingRowKindLink,
    TPKSettingRowKindCustom,
};

@interface TPKSettingRow : NSObject
@property (nonatomic, copy, readonly) NSString *identifier;
@property (nonatomic, readonly) TPKSettingRowKind kind;
@property (nonatomic, copy, nullable) TPKSettingText title;
@property (nonatomic, copy, nullable) TPKSettingText detail;
@property (nonatomic, copy, nullable) TPKSettingCondition visible;
@property (nonatomic, copy, nullable) TPKSettingCondition enabled;
@property (nonatomic, copy, nullable) NSString *symbol;
@property (nonatomic, copy, nullable) TPKSettingCondition readToggle;
@property (nonatomic, copy, nullable) void (^writeToggle)(BOOL value);
@property (nonatomic, copy, nullable) TPKSettingAction action;
@property (nonatomic, copy, nullable) TPKSettingAction info;
@property (nonatomic, copy, nullable) NSString *infoKey;
@property (nonatomic, copy, nullable) NSString *choiceMessageKey;
@property (nonatomic, copy, nullable) TPKSettingAction afterWrite;
@property (nonatomic, copy, nullable) UIViewController * _Nullable (^destination)(void);
@property (nonatomic, copy, nullable) TPKSettingCellBuilder customCell;
@property (nonatomic, copy, nullable) UIView * _Nullable (^customAccessory)(TPKSettingsPage *page, UITableViewCell *anchor);
@property (nonatomic) CGFloat height;
@property (nonatomic) BOOL detailOnTrailingEdge;
@property (nonatomic) BOOL changesVisibility;
@property (nonatomic, copy, nullable) NSArray<NSString *> *dependentRowIDs;
+ (instancetype)toggle:(NSString *)identifier titleKey:(NSString *)key symbol:(nullable NSString *)symbol
                  read:(TPKSettingCondition)read write:(void (^)(BOOL value))write;
+ (instancetype)link:(NSString *)identifier titleKey:(NSString *)key symbol:(nullable NSString *)symbol
          destination:(UIViewController * _Nullable (^)(void))destination;
+ (instancetype)action:(NSString *)identifier titleKey:(NSString *)key symbol:(nullable NSString *)symbol
                perform:(TPKSettingAction)action;
+ (instancetype)value:(NSString *)identifier titleKey:(NSString *)key symbol:(nullable NSString *)symbol
                 detail:(nullable TPKSettingText)detail;
- (instancetype)initWithID:(NSString *)identifier kind:(TPKSettingRowKind)kind;
@end

@interface TPKSettingSection : NSObject
@property (nonatomic, copy, readonly) NSString *identifier;
@property (nonatomic, copy, readonly) NSArray<TPKSettingRow *> *rows;
@property (nonatomic, copy, nullable) TPKSettingText header;
@property (nonatomic, copy, nullable) TPKSettingText footer;
@property (nonatomic, copy, nullable) NSString *headerInfoKey;
@property (nonatomic, strong, nullable) UIImage *headerImage;
@property (nonatomic) CGFloat headerHeight;
@property (nonatomic) BOOL keepsEmptySection;
@property (nonatomic, copy, nullable) TPKSettingCondition visible;
+ (instancetype)section:(NSString *)identifier headerKey:(nullable NSString *)key rows:(NSArray<TPKSettingRow *> *)rows;
- (instancetype)initWithID:(NSString *)identifier rows:(NSArray<TPKSettingRow *> *)rows;
@end

@interface TPKSettingsTheme : NSObject
@property (nonatomic, readonly) UIColor *background;
@property (nonatomic, readonly) UIColor *card;
@property (nonatomic, readonly) UIColor *separator;
@property (nonatomic, readonly) UIColor *primaryText;
@property (nonatomic, readonly) UIColor *secondaryText;
@property (nonatomic, readonly) UIColor *selectionFill;
@property (nonatomic, readonly) UIColor *switchOnTrack;
@property (nonatomic, readonly) UIColor *switchOffTrack;
@property (nonatomic, readonly) CGFloat separatorInset;
@property (nonatomic, readonly) CGFloat cardRadius;
@property (nonatomic, readonly) CGFloat controlSpacing;
@property (nonatomic, readonly) CGFloat estimatedRowHeight;
@property (nonatomic, readonly) BOOL usesNativeCards;
- (nullable UIImage *)imageForSymbol:(NSString *)symbol;
@end

typedef NSArray<TPKSettingSection *> * _Nonnull (^TPKSettingsSections)(void);

@interface TPKSettingsPage ()
@property (nonatomic, strong, readonly) TPKSettingsTheme *theme;
- (instancetype)initWithTitle:(TPKSettingText)title sections:(TPKSettingsSections)sections;
- (void)refresh;
- (void)refreshRowsWithIDs:(NSArray<NSString *> *)identifiers;
// Empty row IDs refresh the entire page, including visibility and section headers.
- (void)observeChange:(NSNotificationName)name refreshingRows:(NSArray<NSString *> *)identifiers;
- (void)openPage:(UIViewController *)page;
@end

NS_ASSUME_NONNULL_END

static TPKSettingsPage *TPKNewSettingsAppearance(void);
static TPKSettingsPage *TPKNewSettingsContent(void);
static TPKSettingsPage *TPKNewSettingsAdblock(void);
static TPKSettingsPage *TPKNewSettingsAdvanced(void);
static UIViewController *TPKNewSettingsTabs(void);
static TPKSettingsPage *TPKDefaultQualityPage(void);
static UIViewController *TPKNewSettingsFavorites(void);
static void TPKPickSettingsFile(TPKSettingsPage *page, NSArray<NSString *> *types, void (^consume)(TPKSettingsPage *, NSData *));
static void TPKImportPCFavorites(TPKSettingsPage *page, NSData *data);

@implementation TPKSettingRow
+ (instancetype)row:(NSString *)identifier kind:(TPKSettingRowKind)kind key:(NSString *)key symbol:(NSString *)symbol {
    TPKSettingRow *row = [[self alloc] initWithID:identifier kind:kind];
    NSString *titleKey = [key copy];
    row.title = ^{ return L(titleKey); };
    row.symbol = symbol;
    return row;
}
+ (instancetype)toggle:(NSString *)identifier titleKey:(NSString *)key symbol:(NSString *)symbol
                  read:(TPKSettingCondition)read write:(void (^)(BOOL))write {
    TPKSettingRow *row = [self row:identifier kind:TPKSettingRowKindToggle key:key symbol:symbol];
    row.readToggle = read;
    row.writeToggle = write;
    return row;
}
+ (instancetype)link:(NSString *)identifier titleKey:(NSString *)key symbol:(NSString *)symbol
          destination:(UIViewController *(^)(void))destination {
    TPKSettingRow *row = [self row:identifier kind:TPKSettingRowKindLink key:key symbol:symbol];
    row.destination = destination;
    return row;
}
+ (instancetype)action:(NSString *)identifier titleKey:(NSString *)key symbol:(NSString *)symbol perform:(TPKSettingAction)action {
    TPKSettingRow *row = [self row:identifier kind:TPKSettingRowKindAction key:key symbol:symbol];
    row.action = action;
    return row;
}
+ (instancetype)value:(NSString *)identifier titleKey:(NSString *)key symbol:(NSString *)symbol detail:(TPKSettingText)detail {
    TPKSettingRow *row = [self row:identifier kind:TPKSettingRowKindValue key:key symbol:symbol];
    row.detail = detail;
    return row;
}
- (instancetype)initWithID:(NSString *)identifier kind:(TPKSettingRowKind)kind {
    self = [super init];
    if (self) {
        _identifier = [identifier copy];
        _kind = kind;
        _height = UITableViewAutomaticDimension;
    }
    return self;
}
@end

@implementation TPKSettingSection
+ (instancetype)section:(NSString *)identifier headerKey:(NSString *)key rows:(NSArray<TPKSettingRow *> *)rows {
    TPKSettingSection *section = [[self alloc] initWithID:identifier rows:rows];
    NSString *headerKey = [key copy];
    if (headerKey) section.header = ^{ return L(headerKey); };
    return section;
}
- (instancetype)initWithID:(NSString *)identifier rows:(NSArray<TPKSettingRow *> *)rows {
    self = [super init];
    if (self) {
        _identifier = [identifier copy];
        _rows = [rows copy];
        _headerHeight = 44;
    }
    return self;
}
@end

#pragma mark - Adaptive palette

static UIColor *TPKSettingsAdaptiveColor(UIColor *light, UIColor *dark) {
    return [UIColor colorWithDynamicProvider:^UIColor *(UITraitCollection *traits) {
        UIColor *color = traits.userInterfaceStyle == UIUserInterfaceStyleDark ? dark : light;
        return [color resolvedColorWithTraitCollection:traits];
    }];
}

static UIColor *TPKSettingsColor(uint32_t rgb) {
    return [UIColor colorWithRed:((rgb >> 16) & 255) / 255.0
        green:((rgb >> 8) & 255) / 255.0 blue:(rgb & 255) / 255.0 alpha:1];
}

@implementation TPKSettingsTheme
- (UIColor *)background {
    return TPKSettingsAdaptiveColor(UIColor.systemGroupedBackgroundColor,
        TPKSettingsColor(TPKOLEDModeEnabled() ? 0x000000 : 0x0E0E0E));
}
- (UIColor *)card {
    return TPKSettingsAdaptiveColor(UIColor.secondarySystemGroupedBackgroundColor, TPKSettingsColor(0x101010));
}
- (UIColor *)separator {
    return TPKSettingsAdaptiveColor(UIColor.separatorColor,
        TPKSettingsColor(TPKOLEDModeEnabled() ? 0x1F1F1F : 0x2A2A2A));
}
- (UIColor *)primaryText { return TPKSettingsAdaptiveColor(UIColor.labelColor, TPKSettingsColor(0xFFFFFF)); }
- (UIColor *)secondaryText { return TPKSettingsAdaptiveColor(UIColor.secondaryLabelColor, TPKSettingsColor(0x8E8E93)); }
- (UIColor *)selectionFill { return TPKSettingsAdaptiveColor(UIColor.systemGray4Color, self.switchOffTrack); }
- (UIColor *)switchOnTrack { return TPKSettingsColor(0x737378); }
- (UIColor *)switchOffTrack { return TPKSettingsColor(0x39393D); }
- (CGFloat)separatorInset { return 52; }
- (CGFloat)cardRadius { return 26; }
- (BOOL)usesNativeCards { return tpk_usesNativeLiquidGlass(); }
- (CGFloat)controlSpacing { return 12; }
- (CGFloat)estimatedRowHeight { return 60; }
- (UIImage *)imageForSymbol:(NSString *)symbol {
    return [UIImage systemImageNamed:symbol withConfiguration:
        [UIImageSymbolConfiguration configurationWithPointSize:16 weight:UIImageSymbolWeightMedium]];
}
@end

#pragma mark - Reusable UIKit components

@interface TPKFoundationSwitch : UISwitch
@property (nonatomic, strong) TPKSettingsTheme *theme;
@end

@implementation TPKFoundationSwitch {
    UIView *_face;
    UIView *_track;
    UIView *_thumb;
}
- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        _face = [UIView new];
        _face.userInteractionEnabled = NO;
        _face.accessibilityElementsHidden = YES;
        _track = [UIView new];
        _thumb = [UIView new];
        _thumb.backgroundColor = UIColor.whiteColor;
        _track.layer.cornerCurve = _thumb.layer.cornerCurve = kCACornerCurveContinuous;
        _track.layer.cornerRadius = 14;
        _thumb.layer.cornerRadius = 12;
        [_track addSubview:_thumb];
        [_face addSubview:_track];
        [self addSubview:_face];
        [self addTarget:self action:@selector(updateThumb) forControlEvents:UIControlEventValueChanged];
    }
    return self;
}
- (CGSize)intrinsicContentSize { return CGSizeMake(63, 44); }
- (void)layoutSubviews {
    [super layoutSubviews];
    [self bringSubviewToFront:_face];
    _face.frame = self.bounds;
    _face.backgroundColor = self.theme.card;
    _track.frame = CGRectMake((CGRectGetWidth(self.bounds) - 63) / 2, (CGRectGetHeight(self.bounds) - 28) / 2, 63, 28);
    [self drawState];
}
- (void)setOn:(BOOL)on animated:(BOOL)animated {
    [super setOn:on animated:animated];
    if (animated) [self updateThumb];
    else [self drawState];
}
- (void)drawState {
    BOOL rtl = self.effectiveUserInterfaceLayoutDirection == UIUserInterfaceLayoutDirectionRightToLeft;
    _track.backgroundColor = self.isOn ? self.theme.switchOnTrack : self.theme.switchOffTrack;
    _track.alpha = self.enabled ? 1 : .5;
    _thumb.frame = CGRectMake(self.isOn != rtl ? 24 : 2, 2, 37, 24);
}
- (void)updateThumb {
    if (UIAccessibilityIsReduceMotionEnabled()) [self drawState];
    else [UIView animateWithDuration:.18 delay:0
        options:UIViewAnimationOptionBeginFromCurrentState | UIViewAnimationOptionAllowUserInteraction
        animations:^{ [self drawState]; } completion:nil];
}
@end

@interface TPKFoundationCardBackground : UIView
@property (nonatomic, strong) UIView *divider;
- (instancetype)initWithInset:(CGFloat)inset;
@end

@implementation TPKFoundationCardBackground
- (instancetype)initWithInset:(CGFloat)inset {
    self = [super initWithFrame:CGRectZero];
    if (self) {
        _divider = [UIView new];
        _divider.translatesAutoresizingMaskIntoConstraints = NO;
        [self addSubview:_divider];
        [NSLayoutConstraint activateConstraints:@[
            [_divider.leadingAnchor constraintEqualToAnchor:self.leadingAnchor constant:inset],
            [_divider.trailingAnchor constraintEqualToAnchor:self.trailingAnchor],
            [_divider.bottomAnchor constraintEqualToAnchor:self.bottomAnchor],
            [_divider.heightAnchor constraintEqualToConstant:1],
        ]];
    }
    return self;
}
@end

static UIView *TPKSettingsAccessoryView(UIStackView *controls) {
    // UIKit positions accessoryView by frame. Give the stack a measured container.
    CGSize size = [controls systemLayoutSizeFittingSize:UILayoutFittingCompressedSize];
    UIView *accessory = [[UIView alloc] initWithFrame:CGRectMake(0, 0, ceil(size.width), ceil(size.height))];
    controls.translatesAutoresizingMaskIntoConstraints = NO;
    [accessory addSubview:controls];
    [NSLayoutConstraint activateConstraints:@[
        [controls.leadingAnchor constraintEqualToAnchor:accessory.leadingAnchor],
        [controls.trailingAnchor constraintEqualToAnchor:accessory.trailingAnchor],
        [controls.topAnchor constraintEqualToAnchor:accessory.topAnchor],
        [controls.bottomAnchor constraintEqualToAnchor:accessory.bottomAnchor],
    ]];
    return accessory;
}

static UITableViewCell *TPKSettingStackCell(UIStackView *stack, TPKSettingsTheme *theme, CGFloat x, CGFloat y) {
    UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:nil];
    cell.backgroundColor = theme.card;
    stack.translatesAutoresizingMaskIntoConstraints = NO;
    [cell.contentView addSubview:stack];
    [NSLayoutConstraint activateConstraints:@[
        [stack.leadingAnchor constraintEqualToAnchor:cell.contentView.leadingAnchor constant:x],
        [stack.trailingAnchor constraintEqualToAnchor:cell.contentView.trailingAnchor constant:-x],
        [stack.topAnchor constraintEqualToAnchor:cell.contentView.topAnchor constant:y],
        [stack.bottomAnchor constraintEqualToAnchor:cell.contentView.bottomAnchor constant:-y],
    ]];
    return cell;
}

static CGFloat TPKSettingRowTextHeight(NSString *text, UIFont *font, CGFloat width, BOOL *wrapped) {
    if (!text.length) return 0;
    NSDictionary *attributes = @{NSFontAttributeName: font};
    CGFloat single = [text sizeWithAttributes:attributes].width;
    CGRect rect = [text boundingRectWithSize:CGSizeMake(width, CGFLOAT_MAX)
        options:NSStringDrawingUsesLineFragmentOrigin | NSStringDrawingUsesFontLeading attributes:attributes context:nil];
    if (wrapped) *wrapped = single > width + 1 || [text rangeOfString:@"\n"].location != NSNotFound;
    return ceil(CGRectGetHeight(rect));
}

static CGFloat TPKSettingMeasuredRowHeight(TPKSettingRow *row, UITableView *tableView, TPKSettingsTheme *theme) {
    if (row.height > 0) return row.height;
    if (row.detailOnTrailingEdge) return UITableViewAutomaticDimension;
    NSString *title = row.title ? row.title() : nil;
    NSString *detail = row.detail ? row.detail() : nil;
    if (!title.length && !detail.length) return UITableViewAutomaticDimension;
    CGFloat tableWidth = CGRectGetWidth(tableView.bounds);
    if (tableWidth <= 1) return UITableViewAutomaticDimension;
    CGFloat leading = row.symbol.length ? 58 : 16;
    BOOL hasControls = row.infoKey.length || row.info || row.customAccessory || row.kind == TPKSettingRowKindToggle;
    CGFloat trailing = 16;
    if (hasControls) {
        NSInteger count = 0;
        CGFloat width = 0;
        if (row.infoKey.length || row.info) { count++; width += 34; }
        if (row.customAccessory) { count++; width += 32; }
        if (row.kind == TPKSettingRowKindToggle) { count++; width += theme.usesNativeCards ? 51 : 63; }
        if (count > 1) width += theme.controlSpacing * (count - 1);
        if (count) trailing += width + 8;
    } else if (row.kind == TPKSettingRowKindLink || row.kind == TPKSettingRowKindAction || row.action || row.destination) {
        trailing += 28;
    }
    CGFloat textWidth = MAX(80, tableWidth - 40 - leading - trailing);
    UIFont *titleFont = [UIFont systemFontOfSize:17 weight:UIFontWeightRegular];
    UIFont *detailFont = [UIFont systemFontOfSize:12];
    BOOL wrapped = NO;
    CGFloat content = 0;
    if (title.length) content += TPKSettingRowTextHeight(title, titleFont, textWidth, &wrapped);
    if (detail.length) {
        BOOL detailWrapped = NO;
        CGFloat detailHeight = TPKSettingRowTextHeight(detail, detailFont, textWidth, &detailWrapped);
        if (title.length) content += 2;
        content += detailHeight;
        wrapped = wrapped || detailWrapped;
    }
    if (!wrapped) return UITableViewAutomaticDimension;
    return MAX(44, ceil(content) + 30);
}

#pragma mark - Settings page and row rendering

@implementation TPKSettingsPage {
    TPKSettingText _pageTitle;
    TPKSettingsSections _sections;
    NSArray<TPKSettingSection *> *_visibleSections;
    NSMutableArray<id> *_observers;
    NSMutableOrderedSet<NSString *> *_pendingRows;
    BOOL _pendingPageRefresh;
    BOOL _refreshScheduled;
}

- (instancetype)initWithTitle:(TPKSettingText)title sections:(TPKSettingsSections)sections {
    self = [super initWithStyle:UITableViewStyleInsetGrouped];
    if (self) {
        _pageTitle = [title copy];
        _sections = [sections copy];
        _theme = [TPKSettingsTheme new];
        _observers = [NSMutableArray array];
        _pendingRows = [NSMutableOrderedSet orderedSet];
    }
    return self;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.navigationItem.backButtonDisplayMode = UINavigationItemBackButtonDisplayModeMinimal;
    self.tableView.estimatedRowHeight = self.theme.estimatedRowHeight;
    self.tableView.rowHeight = UITableViewAutomaticDimension;
    [self observeChange:TPKLanguageDidChangeNotification refreshingRows:@[]];
    [self observeChange:TPKOLEDModeDidChangeNotification refreshingRows:@[]];
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    [self refresh];
}

- (void)viewWillDisappear:(BOOL)animated {
    [super viewWillDisappear:animated];
    [TPKInfoTooltip dismiss];
}

- (void)scrollViewWillBeginDragging:(UIScrollView *)scrollView {
    [TPKInfoTooltip dismiss];
}

- (void)updateNavigation {
    if (self.theme.usesNativeCards) return;
    UINavigationBarAppearance *appearance = [self.navigationController.navigationBar.standardAppearance copy];
    appearance.backgroundEffect = nil;
    appearance.backgroundColor = self.theme.background;
    appearance.shadowColor = UIColor.clearColor;
    NSMutableDictionary *titleAttributes = [appearance.titleTextAttributes mutableCopy];
    titleAttributes[NSForegroundColorAttributeName] = self.theme.primaryText;
    appearance.titleTextAttributes = titleAttributes;
    self.navigationItem.standardAppearance = appearance;
    self.navigationItem.scrollEdgeAppearance = appearance;
    self.navigationItem.compactAppearance = appearance;
    if (NSProcessInfo.processInfo.operatingSystemVersion.majorVersion >= 26 ||
        self.navigationController.viewControllers.firstObject == self ||
        self.navigationItem.leftBarButtonItem) return;
    UIButton *back = [UIButton buttonWithType:UIButtonTypeCustom];
    back.frame = CGRectMake(0, 0, 44, 44);
    back.backgroundColor = TPKSettingsAdaptiveColor(UIColor.secondarySystemFillColor, [UIColor colorWithWhite:.17 alpha:1]);
    back.layer.cornerRadius = 22;
    back.tintColor = self.theme.primaryText;
    [back setImage:[UIImage systemImageNamed:@"chevron.backward" withConfiguration:
        [UIImageSymbolConfiguration configurationWithPointSize:20 weight:UIImageSymbolWeightSemibold]]
        forState:UIControlStateNormal];
    back.accessibilityLabel = L(@"common_back");
    __weak TPKSettingsPage *weakPage = self;
    [back addAction:[UIAction actionWithHandler:^(__kindof UIAction *action) {
        [weakPage.navigationController popViewControllerAnimated:YES];
    }] forControlEvents:UIControlEventTouchUpInside];
    self.navigationItem.leftBarButtonItem = [[UIBarButtonItem alloc] initWithCustomView:back];
}

- (void)dealloc {
    for (id observer in _observers) [NSNotificationCenter.defaultCenter removeObserver:observer];
}

- (void)observeChange:(NSNotificationName)name refreshingRows:(NSArray<NSString *> *)identifiers {
    NSArray<NSString *> *rowIDs = [identifiers copy];
    __weak TPKSettingsPage *weakPage = self;
    id observer = [NSNotificationCenter.defaultCenter addObserverForName:name object:nil
        queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *notification) {
            TPKSettingsPage *page = weakPage;
            if (!page.viewIfLoaded.window) return;
            [page enqueueNotificationRefresh:rowIDs];
        }];
    [_observers addObject:observer];
}

- (void)enqueueNotificationRefresh:(NSArray<NSString *> *)rowIDs {
    if (rowIDs.count) [_pendingRows addObjectsFromArray:rowIDs];
    else _pendingPageRefresh = YES;
    if (_refreshScheduled) return;
    _refreshScheduled = YES;
    __weak TPKSettingsPage *weakPage = self;
    dispatch_async(dispatch_get_main_queue(), ^{ [weakPage flushNotificationRefresh]; });
}

- (void)flushNotificationRefresh {
    _refreshScheduled = NO;
    BOOL wholePage = _pendingPageRefresh;
    _pendingPageRefresh = NO;
    NSArray<NSString *> *rowIDs = _pendingRows.array;
    [_pendingRows removeAllObjects];
    if (!self.viewIfLoaded.window) return;
    if (wholePage) [self refresh];
    else [self refreshRowsWithIDs:rowIDs];
}

- (void)refresh {
    if (!self.isViewLoaded) return;
    _pendingPageRefresh = NO;
    [_pendingRows removeAllObjects];
    NSMutableArray<TPKSettingSection *> *sections = [NSMutableArray array];
    for (TPKSettingSection *section in _sections ? _sections() : @[]) {
        if (section.visible && !section.visible()) continue;
        NSMutableArray<TPKSettingRow *> *rows = [NSMutableArray array];
        for (TPKSettingRow *row in section.rows) {
            if (!row.visible || row.visible()) [rows addObject:row];
        }
        if (!rows.count && !section.keepsEmptySection) continue;
        TPKSettingSection *visible = [[TPKSettingSection alloc] initWithID:section.identifier rows:rows];
        visible.header = section.header;
        visible.footer = section.footer;
        visible.headerInfoKey = section.headerInfoKey;
        visible.headerImage = section.headerImage;
        visible.headerHeight = section.headerHeight;
        [sections addObject:visible];
    }
    _visibleSections = [sections copy];
    self.title = _pageTitle ? _pageTitle() : nil;
    [self updateNavigation];
    self.tableView.backgroundColor = self.theme.background;
    self.view.tintColor = self.theme.primaryText;
    self.tableView.separatorColor = self.theme.separator;
    self.tableView.separatorStyle = self.theme.usesNativeCards
        ? UITableViewCellSeparatorStyleSingleLine : UITableViewCellSeparatorStyleNone;
    self.tableView.separatorInset = UIEdgeInsetsMake(0, self.theme.separatorInset, 0, 0);
    CGPoint offset = self.tableView.contentOffset;
    BOOL onscreen = self.tableView.window != nil;
    [self.tableView reloadData];
    if (onscreen) {
        [self.tableView layoutIfNeeded];
        UIEdgeInsets inset = self.tableView.adjustedContentInset;
        CGFloat limit = self.tableView.contentSize.height - CGRectGetHeight(self.tableView.bounds) + inset.bottom;
        offset.y = MAX(-inset.top, MIN(offset.y, limit));
        [self.tableView setContentOffset:offset animated:NO];
    }
}

- (void)refreshRowsWithIDs:(NSArray<NSString *> *)identifiers {
    if (!self.isViewLoaded || !identifiers.count) return;
    NSSet<NSString *> *wanted = [NSSet setWithArray:identifiers];
    NSMutableArray<NSIndexPath *> *paths = [NSMutableArray array];
    for (NSIndexPath *path in self.tableView.indexPathsForVisibleRows) {
        if ([wanted containsObject:[self rowAtPath:path].identifier]) [paths addObject:path];
    }
    if (paths.count) [self.tableView reloadRowsAtIndexPaths:paths withRowAnimation:UITableViewRowAnimationNone];
}

- (void)openPage:(UIViewController *)page {
    if (self.navigationController) [self.navigationController pushViewController:page animated:YES];
    else {
        __weak UIViewController *weakDestination = page;
        if (!page.navigationItem.leftBarButtonItem) {
            page.navigationItem.leftBarButtonItem = [[UIBarButtonItem alloc]
                initWithBarButtonSystemItem:UIBarButtonSystemItemDone primaryAction:
                [UIAction actionWithHandler:^(__kindof UIAction *action) {
                    [weakDestination dismissViewControllerAnimated:YES completion:nil];
                }]];
        }
        UINavigationController *navigation = [[UINavigationController alloc] initWithRootViewController:page];
        navigation.navigationBar.tintColor = self.theme.primaryText;
        [self presentViewController:navigation animated:YES completion:nil];
    }
}

- (TPKSettingRow *)rowAtPath:(NSIndexPath *)path {
    return _visibleSections[path.section].rows[path.row];
}

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView { return _visibleSections.count; }
- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    return _visibleSections[section].rows.count;
}
- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section {
    TPKSettingText header = _visibleSections[section].header;
    return header ? header() : nil;
}
- (CGFloat)tableView:(UITableView *)tableView heightForHeaderInSection:(NSInteger)section {
    TPKSettingSection *item = _visibleSections[section];
    return item.header ? item.headerHeight : CGFLOAT_MIN;
}
- (CGFloat)tableView:(UITableView *)tableView heightForFooterInSection:(NSInteger)section {
    return _visibleSections[section].footer ? UITableViewAutomaticDimension : 8;
}
- (UIView *)tableView:(UITableView *)tableView viewForHeaderInSection:(NSInteger)section {
    TPKSettingSection *item = _visibleSections[section];
    if (!item.header) return nil;
    UIView *container = [UIView new];
    UILabel *label = [UILabel new];
    label.text = item.header().uppercaseString;
    label.font = [UIFont systemFontOfSize:13];
    label.textColor = self.theme.secondaryText;
    label.accessibilityTraits |= UIAccessibilityTraitHeader;
    UIStackView *title = [UIStackView new];
    title.spacing = 6;
    title.alignment = UIStackViewAlignmentCenter;
    title.translatesAutoresizingMaskIntoConstraints = NO;
    if (item.headerImage) {
        UIImageView *logo = [[UIImageView alloc] initWithImage:item.headerImage];
        logo.contentMode = UIViewContentModeScaleAspectFit;
        logo.tintColor = self.theme.primaryText;
        [title addArrangedSubview:logo];
        [logo.widthAnchor constraintEqualToConstant:18].active = YES;
        [logo.heightAnchor constraintEqualToConstant:14].active = YES;
    }
    [title addArrangedSubview:label];
    [container addSubview:title];
    [title.leadingAnchor constraintEqualToAnchor:container.leadingAnchor constant:16].active = YES;
    [title.bottomAnchor constraintEqualToAnchor:container.bottomAnchor constant:-8].active = YES;
    if (item.headerInfoKey.length) {
        UIButton *info = [TPKInfoTooltip infoButtonWithKey:item.headerInfoKey];
        info.tintColor = self.theme.primaryText;
        info.translatesAutoresizingMaskIntoConstraints = NO;
        [container addSubview:info];
        [info.trailingAnchor constraintEqualToAnchor:container.trailingAnchor constant:-8].active = YES;
        [info.centerYAnchor constraintEqualToAnchor:title.centerYAnchor].active = YES;
        [title.trailingAnchor constraintLessThanOrEqualToAnchor:info.leadingAnchor constant:-4].active = YES;
    } else [title.trailingAnchor constraintLessThanOrEqualToAnchor:container.trailingAnchor constant:-16].active = YES;
    return container;
}
- (NSString *)tableView:(UITableView *)tableView titleForFooterInSection:(NSInteger)section {
    TPKSettingText footer = _visibleSections[section].footer;
    return footer ? footer() : nil;
}
- (CGFloat)tableView:(UITableView *)tableView heightForRowAtIndexPath:(NSIndexPath *)path {
    TPKSettingRow *row = [self rowAtPath:path];
    if (row.height > 0) return row.height;
    return TPKSettingMeasuredRowHeight(row, tableView, self.theme);
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)path {
    TPKSettingRow *row = [self rowAtPath:path];
    if (row.kind == TPKSettingRowKindCustom && row.customCell) return row.customCell(self, tableView, self.theme);
    NSString *reuseID = row.detailOnTrailingEdge ? @"TPKSettingsFoundationTrailingRow" : @"TPKSettingsFoundationRow";
    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:reuseID];
    if (!cell) cell = [[UITableViewCell alloc] initWithStyle:row.detailOnTrailingEdge
        ? UITableViewCellStyleValue1 : UITableViewCellStyleSubtitle reuseIdentifier:reuseID];

    BOOL enabled = !row.enabled || row.enabled();
    BOOL selectable = enabled && (row.action || row.destination);
    cell.backgroundColor = self.theme.card;
    cell.textLabel.text = row.title ? row.title() : nil;
    cell.detailTextLabel.text = row.detail ? row.detail() : nil;
    cell.textLabel.textColor = enabled ? self.theme.primaryText : self.theme.secondaryText;
    cell.detailTextLabel.textColor = self.theme.secondaryText;
    cell.textLabel.font = [UIFont systemFontOfSize:17 weight:UIFontWeightRegular];
    cell.detailTextLabel.font = [UIFont systemFontOfSize:12];
    cell.textLabel.numberOfLines = row.detailOnTrailingEdge ? 1 : 0;
    cell.detailTextLabel.numberOfLines = row.detailOnTrailingEdge ? 1 : 0;
    cell.imageView.image = row.symbol ? [self.theme imageForSymbol:row.symbol] : nil;
    cell.accessoryView = nil;
    BOOL showsDisclosure = selectable && (row.kind == TPKSettingRowKindLink || row.destination);
    cell.accessoryType = showsDisclosure
        ? UITableViewCellAccessoryDisclosureIndicator : UITableViewCellAccessoryNone;
    cell.editingAccessoryType = cell.accessoryType;
    cell.selectionStyle = selectable ? UITableViewCellSelectionStyleDefault : UITableViewCellSelectionStyleNone;
    cell.accessibilityTraits = enabled ? UIAccessibilityTraitNone : UIAccessibilityTraitNotEnabled;

    BOOL hasControls = row.infoKey.length || row.info || row.customAccessory || row.kind == TPKSettingRowKindToggle;
    cell.imageView.tintColor = self.theme.primaryText;
    if (!hasControls) return cell;
    UIStackView *controls = [[UIStackView alloc] init];
    controls.alignment = UIStackViewAlignmentCenter;
    controls.spacing = self.theme.controlSpacing;
    __weak TPKSettingsPage *weakPage = self;
    __weak UITableViewCell *weakCell = cell;
    if (row.infoKey.length) {
        UIButton *info = [TPKInfoTooltip infoButtonWithKey:row.infoKey];
        info.tintColor = self.theme.primaryText;
        [controls addArrangedSubview:info];
    } else if (row.info) {
        UIButton *info = [UIButton buttonWithType:UIButtonTypeInfoLight];
        [info addAction:[UIAction actionWithHandler:^(__kindof UIAction *action) {
            TPKSettingsPage *page = weakPage;
            UITableViewCell *anchor = weakCell;
            if (page && anchor) row.info(page, anchor);
        }] forControlEvents:UIControlEventTouchUpInside];
        [controls addArrangedSubview:info];
    }
    if (row.customAccessory) {
        UIView *accessory = row.customAccessory(self, cell);
        if (accessory) {
            [controls addArrangedSubview:accessory];
            if ([accessory isKindOfClass:UIColorWell.class]) {
                accessory.accessibilityLabel = [NSString stringWithFormat:@"%@ — %@", cell.textLabel.text ?: @"", L(@"appearance_color")];
                [NSLayoutConstraint activateConstraints:@[
                    [accessory.widthAnchor constraintEqualToConstant:32],
                    [accessory.heightAnchor constraintEqualToConstant:32],
                ]];
            }
        }
    }
    if (row.kind == TPKSettingRowKindToggle) {
        UISwitch *toggle;
        if (self.theme.usesNativeCards) {
            toggle = [UISwitch new];
            toggle.tintColor = self.theme.switchOffTrack;
        } else {
            TPKFoundationSwitch *classic = [[TPKFoundationSwitch alloc] initWithFrame:CGRectZero];
            classic.theme = self.theme;
            toggle = classic;
        }
        toggle.on = row.readToggle && row.readToggle();
        toggle.onTintColor = self.theme.switchOnTrack;
        toggle.accessibilityLabel = cell.textLabel.text;
        toggle.enabled = enabled && row.writeToggle != nil;
        [toggle addAction:[UIAction actionWithHandler:^(__kindof UIAction *action) {
            UISwitch *sender = (UISwitch *)action.sender;
            UITableViewCell *anchor = weakCell;
            if (row.writeToggle) row.writeToggle(sender.isOn);
            TPKSettingsPage *page = weakPage;
            if (row.readToggle) [sender setOn:row.readToggle() animated:YES];
            if (row.changesVisibility) [page refresh];
            else [page refreshRowsWithIDs:row.dependentRowIDs ?: @[]];
            if (page && anchor && row.afterWrite) row.afterWrite(page, anchor);
        }] forControlEvents:UIControlEventValueChanged];
        [controls addArrangedSubview:toggle];
        if ([toggle isKindOfClass:TPKFoundationSwitch.class]) {
            [toggle.widthAnchor constraintEqualToConstant:63].active = YES;
            [toggle.heightAnchor constraintEqualToConstant:44].active = YES;
        }
    }
    if (controls.arrangedSubviews.count) {
        if (showsDisclosure) {
            UIImage *image = [UIImage systemImageNamed:@"chevron.forward" withConfiguration:
                [UIImageSymbolConfiguration configurationWithPointSize:12 weight:UIImageSymbolWeightSemibold]];
            if (row.kind == TPKSettingRowKindToggle && row.destination) {
                UIButton *chevron = [UIButton buttonWithType:UIButtonTypeSystem];
                [chevron setImage:image forState:UIControlStateNormal];
                chevron.tintColor = self.theme.primaryText;
                chevron.accessibilityLabel = cell.textLabel.text;
                [chevron addAction:[UIAction actionWithHandler:^(__kindof UIAction *action) {
                    UIViewController *destination = row.destination();
                    if (destination) [weakPage openPage:destination];
                }] forControlEvents:UIControlEventTouchUpInside];
                [controls addArrangedSubview:chevron];
            } else {
                UIImageView *chevron = [[UIImageView alloc] initWithImage:image];
                chevron.tintColor = self.theme.primaryText;
                chevron.contentMode = UIViewContentModeScaleAspectFit;
                chevron.isAccessibilityElement = NO;
                [controls addArrangedSubview:chevron];
            }
        }
        cell.accessoryView = TPKSettingsAccessoryView(controls);
    }
    return cell;
}

- (void)tableView:(UITableView *)tableView willDisplayCell:(UITableViewCell *)cell forRowAtIndexPath:(NSIndexPath *)path {
    if (self.theme.usesNativeCards) return;
    CACornerMask corners = 0;
    BOOL last = path.row == [self tableView:tableView numberOfRowsInSection:path.section] - 1;
    if (path.row == 0) corners |= kCALayerMinXMinYCorner | kCALayerMaxXMinYCorner;
    if (last) corners |= kCALayerMinXMaxYCorner | kCALayerMaxXMaxYCorner;
    cell.layer.cornerCurve = kCACornerCurveContinuous;
    cell.layer.maskedCorners = corners;
    cell.layer.cornerRadius = corners ? self.theme.cardRadius : 0;
    TPKFoundationCardBackground *background = (TPKFoundationCardBackground *)cell.backgroundView;
    if (![background isKindOfClass:TPKFoundationCardBackground.class])
        background = [[TPKFoundationCardBackground alloc] initWithInset:self.theme.separatorInset];
    background.backgroundColor = self.theme.card;
    background.divider.backgroundColor = self.theme.separator;
    background.divider.hidden = last;
    cell.layer.masksToBounds = corners != 0;
    cell.backgroundColor = UIColor.clearColor;
    cell.backgroundView = background;
    if (cell.selectionStyle != UITableViewCellSelectionStyleNone) {
        UIView *selected = cell.selectedBackgroundView ?: [UIView new];
        selected.backgroundColor = [self.theme.primaryText colorWithAlphaComponent:.06];
        cell.selectedBackgroundView = selected;
    }
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)path {
    [tableView deselectRowAtIndexPath:path animated:YES];
    TPKSettingRow *row = [self rowAtPath:path];
    if (row.enabled && !row.enabled()) return;
    UITableViewCell *anchor = [tableView cellForRowAtIndexPath:path];
    if (row.action && anchor) row.action(self, anchor);
    else if (row.destination) {
        UIViewController *destination = row.destination();
        if (destination) [self openPage:destination];
    }
}
@end

#pragma mark - Shared alerts and selection menus

static TPKSettingsPage *TPKNewPage(NSString *titleKey, TPKSettingsSections sections) {
    return [[TPKSettingsPage alloc] initWithTitle:^{ return L(titleKey); } sections:sections];
}

static void TPKSettingAlert(TPKSettingsPage *page, NSString *title, NSString *message) {
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:title message:message
        preferredStyle:UIAlertControllerStyleAlert];
    alert.view.tintColor = page.theme.primaryText;
    [alert addAction:[UIAlertAction actionWithTitle:L(@"common_ok") style:UIAlertActionStyleDefault handler:nil]];
    [page presentViewController:alert animated:YES completion:nil];
}

static void TPKSettingSheetWithMessage(TPKSettingsPage *page, UIView *anchor, NSString *title, NSString *message,
    NSArray<NSString *> *titles, NSUInteger selection, void (^choose)(NSUInteger)) {
    UIAlertController *sheet = [UIAlertController alertControllerWithTitle:title message:message preferredStyle:UIAlertControllerStyleActionSheet];
    sheet.view.tintColor = page.theme.primaryText;
    [titles enumerateObjectsUsingBlock:^(NSString *label, NSUInteger index, BOOL *stop) {
        NSString *text = selection == index ? [@"✓  " stringByAppendingString:label] : label;
        [sheet addAction:[UIAlertAction actionWithTitle:text style:UIAlertActionStyleDefault handler:^(UIAlertAction *action) {
            choose(index);
        }]];
    }];
    [sheet addAction:[UIAlertAction actionWithTitle:L(@"common_cancel") style:UIAlertActionStyleCancel handler:nil]];
    sheet.popoverPresentationController.sourceView = anchor;
    sheet.popoverPresentationController.sourceRect = anchor.bounds;
    [page presentViewController:sheet animated:YES completion:nil];
}

static void TPKSettingSheet(TPKSettingsPage *page, UIView *anchor, NSString *title, NSArray<NSString *> *titles,
                            NSUInteger selection, void (^choose)(NSUInteger)) {
    TPKSettingSheetWithMessage(page, anchor, title, nil, titles, selection, choose);
}

static NSArray<NSString *> *LocalizedKeys(NSArray<NSString *> *keys) {
    NSMutableArray *titles = [NSMutableArray arrayWithCapacity:keys.count];
    for (NSString *key in keys) [titles addObject:L(key)];
    return titles;
}

static TPKSettingRow *TPKSettingChoice(NSString *key, NSString *symbol, NSArray<NSString *> *(^titles)(void),
    NSUInteger (^read)(void), void (^write)(NSUInteger), BOOL changesStructure) {
    TPKSettingRow *row = [[TPKSettingRow alloc] initWithID:key kind:TPKSettingRowKindLink];
    row.title = ^{ return L(key); };
    row.detail = ^{
        NSArray *labels = titles();
        NSUInteger index = read();
        return index < labels.count ? labels[index] : nil;
    };
    row.symbol = symbol;
    __weak TPKSettingRow *weakRow = row;
    row.action = ^(TPKSettingsPage *page, UITableViewCell *anchor) {
        __weak TPKSettingsPage *weakPage = page;
        NSString *messageKey = weakRow.choiceMessageKey;
        TPKSettingSheetWithMessage(page, anchor, L(key), messageKey.length ? L(messageKey) : nil, titles(), read(), ^(NSUInteger index) {
            write(index);
            if (changesStructure) [weakPage refresh];
            else [weakPage refreshRowsWithIDs:@[key]];
        });
    };
    return row;
}

static void TPKSettingInfo(TPKSettingRow *row, NSString *key) {
    row.infoKey = key;
}

#pragma mark - Native Twitch settings integration

static NSInteger tpk_settingsOriginalSection(NSInteger section) {
    return section - 1;
}

static NSInteger tpk_settingsNumberOfSections(id self, SEL cmd, UITableView *tableView) {
    SEL original = NSSelectorFromString(@"tpk_numberOfSectionsInTableView:");
    NSInteger (*implementation)(id, SEL, UITableView *) =
        (NSInteger (*)(id, SEL, UITableView *))[self methodForSelector:original];
    return implementation(self, original, tableView) + 1;
}

static NSInteger tpk_settingsNumberOfRows(id self, SEL cmd, UITableView *tableView,
                                            NSInteger section) {
    if (section == 0) return 1;
    SEL original = NSSelectorFromString(@"tpk_tableView:numberOfRowsInSection:");
    NSInteger (*implementation)(id, SEL, UITableView *, NSInteger) =
        (NSInteger (*)(id, SEL, UITableView *, NSInteger))[self methodForSelector:original];
    return implementation(self, original, tableView, tpk_settingsOriginalSection(section));
}

static NSString *tpk_settingsHeaderTitle(id self, SEL cmd, UITableView *tableView,
                                           NSInteger section) {
    if (section == 0) return nil;
    SEL original = NSSelectorFromString(@"tpk_tableView:titleForHeaderInSection:");
    NSString *(*implementation)(id, SEL, UITableView *, NSInteger) =
        (NSString *(*)(id, SEL, UITableView *, NSInteger))[self methodForSelector:original];
    return implementation(self, original, tableView, tpk_settingsOriginalSection(section));
}

static UIView *tpk_settingsHeaderView(id self, SEL cmd, UITableView *tableView,
                                        NSInteger section) {
    if (section != 0) {
        SEL original = NSSelectorFromString(@"tpk_tableView:viewForHeaderInSection:");
        UIView *(*implementation)(id, SEL, UITableView *, NSInteger) =
            (UIView *(*)(id, SEL, UITableView *, NSInteger))[self methodForSelector:original];
        return implementation(self, original, tableView, tpk_settingsOriginalSection(section));
    }

    // The cell title and logo identify the tweak; no duplicate section header.
    return [UIView new];
}

static CGFloat tpk_settingsHeaderHeight(id self, SEL cmd, UITableView *tableView,
                                          NSInteger section) {
    if (section == 0) return 8.0;
    SEL original = NSSelectorFromString(@"tpk_tableView:heightForHeaderInSection:");
    CGFloat (*implementation)(id, SEL, UITableView *, NSInteger) =
        (CGFloat (*)(id, SEL, UITableView *, NSInteger))[self methodForSelector:original];
    return implementation(self, original, tableView, tpk_settingsOriginalSection(section));
}

static UIImage *tpk_settingsNativeLogo(void) {
    static UIImage *logo;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSData *data = [[NSData alloc]
            initWithBase64EncodedString:kTPKTwitchPlusKLogoBase64
                                options:NSDataBase64DecodingIgnoreUnknownCharacters];
        UIImage *source = [UIImage imageWithData:data scale:UIScreen.mainScreen.scale];
        if (!source) return;

        CGFloat side = 24.0;
        CGFloat scale = MIN(22.0 / MAX(source.size.width, 1.0),
                            22.0 / MAX(source.size.height, 1.0));
        CGSize size = CGSizeMake(source.size.width * scale, source.size.height * scale);
        UIGraphicsImageRendererFormat *format = [UIGraphicsImageRendererFormat preferredFormat];
        format.opaque = NO;
        format.scale = UIScreen.mainScreen.scale;
        UIGraphicsImageRenderer *renderer = [[UIGraphicsImageRenderer alloc]
            initWithSize:CGSizeMake(side, side) format:format];
        UIImage *centered = [renderer imageWithActions:^(UIGraphicsImageRendererContext *context) {
            [source drawInRect:CGRectMake((side - size.width) / 2.0,
                                         (side - size.height) / 2.0,
                                         size.width, size.height)];
        }];
        logo = [centered imageWithRenderingMode:UIImageRenderingModeAlwaysOriginal];
    });
    return logo;
}

static UITableViewCell *tpk_settingsCell(id self, SEL cmd, UITableView *tableView,
                                          NSIndexPath *indexPath) {
    if (indexPath.section != 0) {
        NSIndexPath *originalIndexPath = [NSIndexPath indexPathForRow:indexPath.row
            inSection:tpk_settingsOriginalSection(indexPath.section)];
        SEL original = NSSelectorFromString(@"tpk_tableView:cellForRowAtIndexPath:");
        UITableViewCell *(*implementation)(id, SEL, UITableView *, NSIndexPath *) =
            (UITableViewCell *(*)(id, SEL, UITableView *, NSIndexPath *))
                [self methodForSelector:original];
        return implementation(self, original, tableView, originalIndexPath);
    }

    static NSString *reuseIdentifier = @"TPKSettingsCell";
    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:reuseIdentifier];
    if (!cell) {
        Class cellClass = NSClassFromString(@"Twitch.SettingsDisclosureCell")
            ?: NSClassFromString(@"_TtC6Twitch22SettingsDisclosureCell");
        if (cellClass) {
            cell = [[cellClass alloc] initWithStyle:UITableViewCellStyleDefault
                                    reuseIdentifier:reuseIdentifier];
        }
        if (!cell) {
            cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault
                                           reuseIdentifier:reuseIdentifier];
        }
        cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
    }
    cell.textLabel.text = L(@"title_7tv_settings");
    cell.textLabel.numberOfLines = 0;
    cell.imageView.image = tpk_settingsNativeLogo();
    return cell;
}

static void tpk_settingsDidSelect(id self, SEL cmd, UITableView *tableView,
                                    NSIndexPath *indexPath) {
    if (indexPath.section != 0) {
        NSIndexPath *originalIndexPath = [NSIndexPath indexPathForRow:indexPath.row
            inSection:tpk_settingsOriginalSection(indexPath.section)];
        SEL original = NSSelectorFromString(@"tpk_tableView:didSelectRowAtIndexPath:");
        void (*implementation)(id, SEL, UITableView *, NSIndexPath *) =
            (void (*)(id, SEL, UITableView *, NSIndexPath *))[self methodForSelector:original];
        implementation(self, original, tableView, originalIndexPath);
        return;
    }
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    TPKSettingsController *controller = [TPKSettingsController new];
    [((UIViewController *)self).navigationController pushViewController:controller animated:YES];
}

// Section 0 is ours: native delegate methods that use section indexes must
// receive remapped values, otherwise the native model array goes out of
// bounds (Swift trap in willDisplayCell on recent Twitch versions).
static void tpk_settingsWillDisplay(id self, SEL cmd, UITableView *tableView,
                                     UITableViewCell *cell, NSIndexPath *indexPath) {
    if (indexPath.section == 0) return;
    NSIndexPath *originalIndexPath = [NSIndexPath indexPathForRow:indexPath.row
        inSection:tpk_settingsOriginalSection(indexPath.section)];
    SEL original = NSSelectorFromString(@"tpk_tableView:willDisplayCell:forRowAtIndexPath:");
    void (*implementation)(id, SEL, UITableView *, UITableViewCell *, NSIndexPath *) =
        (void (*)(id, SEL, UITableView *, UITableViewCell *, NSIndexPath *))
            [self methodForSelector:original];
    implementation(self, original, tableView, cell, originalIndexPath);
}

static CGFloat tpk_settingsFooterHeight(id self, SEL cmd, UITableView *tableView,
                                         NSInteger section) {
    if (section == 0) return 0.0;
    SEL original = NSSelectorFromString(@"tpk_tableView:heightForFooterInSection:");
    CGFloat (*implementation)(id, SEL, UITableView *, NSInteger) =
        (CGFloat (*)(id, SEL, UITableView *, NSInteger))[self methodForSelector:original];
    return implementation(self, original, tableView, tpk_settingsOriginalSection(section));
}

static UIView *tpk_settingsFooterView(id self, SEL cmd, UITableView *tableView,
                                       NSInteger section) {
    if (section == 0) return nil;
    SEL original = NSSelectorFromString(@"tpk_tableView:viewForFooterInSection:");
    UIView *(*implementation)(id, SEL, UITableView *, NSInteger) =
        (UIView *(*)(id, SEL, UITableView *, NSInteger))[self methodForSelector:original];
    return implementation(self, original, tableView, tpk_settingsOriginalSection(section));
}

static void tpk_settingsExchangeMethod(Class target, SEL originalSelector,
                                         SEL replacementSelector, IMP replacement,
                                         const char *types) {
    Method inheritedMethod = class_getInstanceMethod(target, originalSelector);
    if (!inheritedMethod) return;
    class_addMethod(target, originalSelector, method_getImplementation(inheritedMethod),
                    method_getTypeEncoding(inheritedMethod));
    class_addMethod(target, replacementSelector, replacement, types);
    Method originalMethod = class_getInstanceMethod(target, originalSelector);
    Method replacementMethod = class_getInstanceMethod(target, replacementSelector);
    if (originalMethod && replacementMethod) {
        method_exchangeImplementations(originalMethod, replacementMethod);
    }
}

#pragma mark - Settings home

static void OpenURL(NSString *url) {
    [UIApplication.sharedApplication openURL:[NSURL URLWithString:url] options:@{} completionHandler:nil];
}

static UIImage *SettingsLogo(void) {
    static UIImage *logo;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSData *data = [[NSData alloc] initWithBase64EncodedString:kTPKTwitchPlusKLogoBase64
            options:NSDataBase64DecodingIgnoreUnknownCharacters];
        logo = [[UIImage imageWithData:data scale:2] imageWithRenderingMode:UIImageRenderingModeAlwaysTemplate];
    });
    return logo;
}

static UILabel *HubLabel(NSString *text, UIColor *color, CGFloat size) {
    UILabel *label = [UILabel new];
    label.text = text;
    label.textColor = color;
    label.font = [UIFont systemFontOfSize:size];
    label.numberOfLines = 0;
    return label;
}

@implementation TPKSettingsController {
    __weak UINavigationBar *_settingsBar;
    UIColor *_previousBarTint;
}
- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    UINavigationBar *bar = self.navigationController.navigationBar;
    if (!bar || _settingsBar == bar) return;
    _settingsBar = bar;
    _previousBarTint = bar.tintColor;
    bar.tintColor = self.theme.primaryText;
}
- (void)didMoveToParentViewController:(UIViewController *)parent {
    [super didMoveToParentViewController:parent];
    if (parent) return;
    _settingsBar.tintColor = _previousBarTint;
    _settingsBar = nil;
    _previousBarTint = nil;
}
- (void)refresh {
    [super refresh];
    if (!self.isViewLoaded) return;
    UIImageView *logo = [[UIImageView alloc] initWithImage:SettingsLogo()];
    logo.contentMode = UIViewContentModeScaleAspectFit;
    logo.tintColor = self.theme.primaryText;
    UILabel *label = [UILabel new];
    label.text = L(@"label_twitchplusk_badge");
    label.font = [UIFont boldSystemFontOfSize:17];
    label.textColor = self.theme.primaryText;
    UIStackView *title = [[UIStackView alloc] initWithArrangedSubviews:@[logo, label]];
    title.spacing = 6;
    title.alignment = UIStackViewAlignmentCenter;
    [logo.widthAnchor constraintEqualToConstant:24].active = YES;
    [logo.heightAnchor constraintEqualToConstant:18].active = YES;
    self.navigationItem.titleView = title;
}

+ (void)installTwitchSettingsIntegration {
    Class target = NSClassFromString(@"_TtC6Twitch25AccountMenuViewController");
    if (!target) {
        [[TPKManager sharedManager]
            log:@"⚠️ _TtC6Twitch25AccountMenuViewController introuvable — swizzle ignoré"];
        return;
    }
    tpk_settingsExchangeMethod(target, @selector(numberOfSectionsInTableView:),
        NSSelectorFromString(@"tpk_numberOfSectionsInTableView:"),
        (IMP)tpk_settingsNumberOfSections, "q@:@");
    tpk_settingsExchangeMethod(target, @selector(tableView:numberOfRowsInSection:),
        NSSelectorFromString(@"tpk_tableView:numberOfRowsInSection:"),
        (IMP)tpk_settingsNumberOfRows, "q@:@q");
    tpk_settingsExchangeMethod(target, @selector(tableView:titleForHeaderInSection:),
        NSSelectorFromString(@"tpk_tableView:titleForHeaderInSection:"),
        (IMP)tpk_settingsHeaderTitle, "@@:@q");
    tpk_settingsExchangeMethod(target, @selector(tableView:viewForHeaderInSection:),
        NSSelectorFromString(@"tpk_tableView:viewForHeaderInSection:"),
        (IMP)tpk_settingsHeaderView, "@@:@q");
    tpk_settingsExchangeMethod(target, @selector(tableView:heightForHeaderInSection:),
        NSSelectorFromString(@"tpk_tableView:heightForHeaderInSection:"),
        (IMP)tpk_settingsHeaderHeight, "d@:@q");
    tpk_settingsExchangeMethod(target, @selector(tableView:cellForRowAtIndexPath:),
        NSSelectorFromString(@"tpk_tableView:cellForRowAtIndexPath:"),
        (IMP)tpk_settingsCell, "@@:@@");
    tpk_settingsExchangeMethod(target, @selector(tableView:willDisplayCell:forRowAtIndexPath:),
        NSSelectorFromString(@"tpk_tableView:willDisplayCell:forRowAtIndexPath:"),
        (IMP)tpk_settingsWillDisplay, "v@:@@@");
    tpk_settingsExchangeMethod(target, @selector(tableView:didSelectRowAtIndexPath:),
        NSSelectorFromString(@"tpk_tableView:didSelectRowAtIndexPath:"),
        (IMP)tpk_settingsDidSelect, "v@:@@");
    tpk_settingsExchangeMethod(target, @selector(tableView:heightForFooterInSection:),
        NSSelectorFromString(@"tpk_tableView:heightForFooterInSection:"),
        (IMP)tpk_settingsFooterHeight, "d@:@q");
    tpk_settingsExchangeMethod(target, @selector(tableView:viewForFooterInSection:),
        NSSelectorFromString(@"tpk_tableView:viewForFooterInSection:"),
        (IMP)tpk_settingsFooterView, "@@:@q");
}

- (instancetype)init {
    self = [super initWithTitle:^{ return L(@"title_7tv_settings"); } sections:^{
        NSArray *keys = @[@"title_apparence", @"title_contenu", @"title_adblock", @"title_avance"];
        NSArray *subtitles = @[@"menu_apparence_subtitle", @"menu_contenu_subtitle", @"menu_adblock_subtitle", @"menu_avance_subtitle"];
        NSArray *icons = @[@"paintbrush.fill", @"folder.fill", @"shield.slash.fill", @"wrench.and.screwdriver.fill"];
        TPKSettingsPage *(*destinations[])(void) = {TPKNewSettingsAppearance, TPKNewSettingsContent, TPKNewSettingsAdblock, TPKNewSettingsAdvanced};
        NSMutableArray *rows = [NSMutableArray array];
        for (NSUInteger i = 0; i < keys.count; i++) {
            TPKSettingsPage *(*destination)(void) = destinations[i];
            NSString *subtitle = subtitles[i];
            TPKSettingRow *row = [TPKSettingRow link:keys[i] titleKey:keys[i] symbol:icons[i] destination:^{ return destination(); }];
            row.detail = ^{ return L(subtitle); };
            row.height = 60;
            [rows addObject:row];
        }
        TPKSettingSection *main = [TPKSettingSection section:@"main" headerKey:@"title_7tv_settings" rows:rows];
        main.headerImage = SettingsLogo();
        main.footer = ^{
            NSUInteger count = 0;
            for (NSInteger provider = TPKEmoteProviderIDTPK; provider <= TPKEmoteProviderIDFFZ; provider++)
                count += [TPKEmoteCatalog.sharedCatalog allEmotesForProvider:provider].count;
            TPKChannelContext *context = TPKCurrentChannelContext();
            NSString *channel = TPKManager.sharedManager.currentChannelName;
            if (!channel.length) channel = context.channelName;
            if (!channel.length && context.channelID) channel = [NSString stringWithFormat:@"ID %u", context.channelID];
            return [NSString stringWithFormat:L(@"summary_emotes_channel_format"), (unsigned long)count,
                channel.length ? channel : L(@"stats_no_channel")];
        };
        TPKSettingRow *language = [[TPKSettingRow alloc] initWithID:@"language" kind:TPKSettingRowKindCustom];
        language.height = 60;
        language.customCell = ^UITableViewCell *(TPKSettingsPage *host, UITableView *table, TPKSettingsTheme *theme) {
            UISegmentedControl *control = [[UISegmentedControl alloc] initWithItems:@[@"Français", @"English"]];
            control.selectedSegmentIndex = TPKLocalization.shared.currentLanguage;
            control.selectedSegmentTintColor = theme.selectionFill;
            [control addAction:[UIAction actionWithHandler:^(__kindof UIAction *action) {
                TPKLocalization.shared.currentLanguage = ((UISegmentedControl *)action.sender).selectedSegmentIndex;
            }] forControlEvents:UIControlEventValueChanged];
            UIImageView *icon = [[UIImageView alloc] initWithImage:[theme imageForSymbol:@"globe"]];
            icon.tintColor = theme.primaryText;
            UIStackView *stack = [[UIStackView alloc] initWithArrangedSubviews:@[icon, control]];
            stack.spacing = 14;
            stack.alignment = UIStackViewAlignmentCenter;
            [icon.widthAnchor constraintEqualToConstant:22].active = YES;
            UITableViewCell *cell = TPKSettingStackCell(stack, theme, 16, 8);
            cell.selectionStyle = UITableViewCellSelectionStyleNone;
            return cell;
        };
        TPKSettingRow *repository = [[TPKSettingRow alloc] initWithID:@"repository" kind:TPKSettingRowKindCustom];
        repository.customCell = ^UITableViewCell *(TPKSettingsPage *host, UITableView *table, TPKSettingsTheme *theme) {
            UIImageView *avatar = [[UIImageView alloc] init];
            avatar.contentMode = UIViewContentModeScaleAspectFill;
            avatar.layer.cornerRadius = 19;
            avatar.clipsToBounds = YES;
            [avatar.widthAnchor constraintEqualToConstant:38].active = YES;
            [avatar.heightAnchor constraintEqualToConstant:38].active = YES;
            __weak UIImageView *weakAvatar = avatar;
            NSURL *url = [NSURL URLWithString:@"https://github.com/Knoks1111.png?size=96"];
            [[NSURLSession.sharedSession dataTaskWithURL:url completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
                UIImage *image = data.length ? [UIImage imageWithData:data] : nil;
                if (image) dispatch_async(dispatch_get_main_queue(), ^{ weakAvatar.image = image; });
            }] resume];
            UIStackView *labels = [[UIStackView alloc] initWithArrangedSubviews:@[
                HubLabel(L(@"settings_github_title"), theme.primaryText, 17),
                HubLabel(L(@"settings_github_subtitle"), theme.secondaryText, 12)]];
            labels.axis = UILayoutConstraintAxisVertical;
            labels.spacing = 2;
            UIImage *starImage = [UIImage systemImageNamed:@"star" withConfiguration:
                [UIImageSymbolConfiguration configurationWithPointSize:17 weight:UIImageSymbolWeightMedium]];
            UIImageView *star = [[UIImageView alloc] initWithImage:starImage];
            star.tintColor = theme.primaryText;
            star.contentMode = UIViewContentModeScaleAspectFit;
            star.frame = CGRectMake(0, 0, 22, 22);
            UIStackView *stack = [[UIStackView alloc] initWithArrangedSubviews:@[avatar, labels]];
            stack.alignment = UIStackViewAlignmentCenter;
            stack.spacing = 6;
            UITableViewCell *cell = TPKSettingStackCell(stack, theme, 8, 8);
            cell.accessoryView = star;
            return cell;
        };
        repository.action = ^(TPKSettingsPage *host, UITableViewCell *cell) { OpenURL(@"https://github.com/Knoks1111/TwitchPlusK"); };
        TPKSettingRow *versions = [[TPKSettingRow alloc] initWithID:@"versions" kind:TPKSettingRowKindCustom];
        versions.customCell = ^UITableViewCell *(TPKSettingsPage *host, UITableView *table, TPKSettingsTheme *theme) {
            NSString *twitch = [NSBundle.mainBundle objectForInfoDictionaryKey:@"TPKOriginalTwitchVersion"] ?:
                [NSBundle.mainBundle objectForInfoDictionaryKey:@"CFBundleShortVersionString"];
            UILabel *app = HubLabel([NSString stringWithFormat:@"Twitch %@", twitch ?: @"—"], theme.secondaryText, 15);
            app.textAlignment = NSTextAlignmentRight;
            UIStackView *installed = [[UIStackView alloc] initWithArrangedSubviews:@[
                HubLabel([NSString stringWithFormat:@"TwitchPlusK %s", TPK_BUILD_VERSION], theme.secondaryText, 15), app]];
            UIStackView *stack = [[UIStackView alloc] initWithArrangedSubviews:@[installed]];
            stack.axis = UILayoutConstraintAxisVertical;
            stack.spacing = 6;
            NSString *update = TPKUpdateCheckerAvailableVersion();
            if (update.length) {
                UILabel *available = HubLabel([NSString stringWithFormat:L(@"settings_version_update"), update], theme.primaryText, 17);
                available.textAlignment = NSTextAlignmentCenter;
                [stack addArrangedSubview:available];
            }
            UITableViewCell *cell = TPKSettingStackCell(stack, theme, 16, 12);
            cell.selectionStyle = UITableViewCellSelectionStyleNone;
            return cell;
        };
        versions.action = ^(TPKSettingsPage *host, UITableViewCell *cell) {
            if (TPKUpdateCheckerAvailableVersion()) OpenURL(@"https://github.com/Knoks1111/TwitchPlusK/releases/latest");
        };
        TPKSettingSection *links = [TPKSettingSection section:@"language" headerKey:@"section_langue" rows:@[language, repository, versions]];
        links.headerHeight = 36;
        return @[main, links];
    }];
    if (self) {
        [self observeChange:TPKChannelResolverDidChangeNotification refreshingRows:@[]];
        [self observeChange:TPKProviderCatalogDidUpdateNotification refreshingRows:@[]];
    }
    return self;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    if (self.openedAsModal) {
        self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc]
            initWithBarButtonSystemItem:UIBarButtonSystemItemClose target:self action:@selector(closeTapped)];
    }
}

- (void)closeTapped {
    [self dismissViewControllerAnimated:YES completion:^{
        [[NSNotificationCenter defaultCenter]
            postNotificationName:@"TPKMenuDidDismiss" object:nil];
    }];
}
@end

#pragma mark - Appearance and chat

static TPKSettingRow *ConfigSwitch(NSString *key, NSString *title, NSString *icon) {
    return [TPKSettingRow toggle:key titleKey:title symbol:icon
        read:^{ return [[TPKChatAppearanceConfig.sharedConfig valueForKey:key] boolValue]; }
        write:^(BOOL value) {
            [TPKChatAppearanceConfig.sharedConfig setValue:@(value) forKey:key];
            [TPKChatAppearanceConfig.sharedConfig save];
        }];
}

static UIView *ColorControl(UIColor *color, void (^setColor)(UIColor *)) {
    UIColorWell *well = [UIColorWell new];
    well.supportsAlpha = NO;
    well.selectedColor = color;
    [well addAction:[UIAction actionWithHandler:^(__kindof UIAction *action) {
        UIColor *selected = ((UIColorWell *)action.sender).selectedColor;
        if (selected) setColor(selected);
    }] forControlEvents:UIControlEventValueChanged];
    return well;
}

static TPKSettingRow *NumericRow(NSString *key, NSString *title) {
    BOOL opacity = [key isEqualToString:@"deletedMessageTextOpacity"];
    BOOL native = [key isEqualToString:@"nativeEmoteHeight"];
    double (^read)(void) = ^double{
        if (native) return TPKNativeEmoteHeight();
        return [[TPKChatAppearanceConfig.sharedConfig valueForKey:key] doubleValue] * (opacity ? 100 : 1);
    };
    TPKSettingRow *row = [[TPKSettingRow alloc] initWithID:key kind:TPKSettingRowKindLink];
    row.title = ^{ return L(title); };
    row.symbol = native ? @"textformat.size" : @"arrow.up.and.down";
    row.detail = ^{ return [NSString stringWithFormat:opacity ? @"%.0f%%" : @"%.0f pt", read()]; };
    row.action = ^(TPKSettingsPage *page, UITableViewCell *anchor) {
        double low = native ? 14 : 25;
        double high = native ? 56 : 100;
        UIAlertController *alert = [UIAlertController alertControllerWithTitle:L(title)
            message:[NSString stringWithFormat:@"%g–%g", low, high] preferredStyle:UIAlertControllerStyleAlert];
        alert.view.tintColor = page.theme.primaryText;
        [alert addTextFieldWithConfigurationHandler:^(UITextField *field) {
            field.keyboardType = UIKeyboardTypeDecimalPad;
            field.text = [NSString stringWithFormat:@"%g", read()];
        }];
        __weak UIAlertController *weakAlert = alert;
        __weak TPKSettingsPage *weakPage = page;
        [alert addAction:[UIAlertAction actionWithTitle:L(@"common_cancel") style:UIAlertActionStyleCancel handler:nil]];
        [alert addAction:[UIAlertAction actionWithTitle:L(@"common_ok") style:UIAlertActionStyleDefault handler:^(UIAlertAction *action) {
            NSString *text = [weakAlert.textFields.firstObject.text stringByReplacingOccurrencesOfString:@"," withString:@"."];
            NSScanner *scanner = [NSScanner scannerWithString:text ?: @""];
            double number;
            if (![scanner scanDouble:&number] || !scanner.isAtEnd || !isfinite(number) || number < low || number > high) return;
            if (native) TPKNativeSetEmoteHeight(number);
            else if (opacity) {
                TPKChatAppearanceConfig.sharedConfig.deletedMessageTextOpacity = number / 100;
                [TPKChatAppearanceConfig.sharedConfig save];
            }
            [weakPage refreshRowsWithIDs:@[key]];
        }]];
        [page presentViewController:alert animated:YES completion:nil];
    };
    return row;
}

static TPKSettingsPage *ChatBanners(void) {
    return TPKNewPage(@"chat_highlights_title", ^{
        NSArray *labels = @[@"chat_highlights_pinned", @"chat_highlights_hype_train", @"chat_highlights_prediction",
            @"chat_highlights_poll", @"chat_highlights_goal", @"chat_highlights_drops"];
        NSArray *icons = @[@"pin", @"flame", @"chart.line.uptrend.xyaxis", @"chart.bar", @"target", @"shippingbox"];
        NSMutableArray *rows = [NSMutableArray array];
        for (TPKChatHighlight option = 0; option < TPKChatHighlightCount; option++)
            [rows addObject:[TPKSettingRow toggle:labels[option] titleKey:labels[option] symbol:icons[option]
                read:^{ return TPKChatHighlightSetting(option); }
                write:^(BOOL value) { TPKSetChatHighlightSetting(option, value); }]];
        return @[[TPKSettingSection section:@"banners" headerKey:nil rows:rows]];
    });
}

static NSArray<TPKSettingRow *> *EventRows(void) {
    TPKSettingRow *first = ConfigSwitch(@"showFirstMessageBadge", @"sizes_first_message_row_label", @"person.badge.plus");
    first.customAccessory = ^UIView *(TPKSettingsPage *page, UITableViewCell *cell) {
        return ColorControl(TPKChatAppearanceConfig.sharedConfig.firstMessageHighlightColor, ^(UIColor *color) {
            [TPKChatAppearanceConfig.sharedConfig setColor:color forColorKey:@"firstMessageHighlightColor"];
        });
    };
    NSMutableArray *rows = [NSMutableArray arrayWithObject:first];
    for (NSInteger i = -1; i < TPKChatEventGroupDeleted; i++) {
        TPKChatEventGroup group = i < 0 ? TPKChatEventGroupDeleted : (TPKChatEventGroup)i;
        NSString *identifier = [NSString stringWithFormat:@"event.%ld", (long)group];
        TPKSettingRow *row = [[TPKSettingRow alloc] initWithID:identifier kind:TPKSettingRowKindToggle];
        row.title = ^{ return [TPKChatEventAppearance titleForGroup:group]; };
        row.symbol = [TPKChatEventAppearance iconForGroup:group];
        row.readToggle = ^{ return [TPKChatEventAppearance enabledForGroup:group]; };
        row.writeToggle = ^(BOOL value) {
            [TPKChatEventAppearance saveGroup:group color:[TPKChatEventAppearance colorForGroup:group] enabled:value];
        };
        row.customAccessory = ^UIView *(TPKSettingsPage *page, UITableViewCell *cell) {
            return ColorControl([TPKChatEventAppearance colorForGroup:group], ^(UIColor *color) {
                [TPKChatEventAppearance saveGroup:group color:color enabled:[TPKChatEventAppearance enabledForGroup:group]];
            });
        };
        [rows addObject:row];
    }
    return rows;
}

static TPKSettingsPage *TPKNewSettingsAppearance(void) {
    TPKSettingsPage *page = TPKNewPage(@"title_apparence", ^{
        TPKSettingRow *oled = [TPKSettingRow toggle:@"oled" titleKey:@"switch_oled_mode" symbol:@"circle.lefthalf.filled"
            read:^BOOL{ return TPKOLEDModeEnabled(); } write:^(BOOL value) { TPKOLEDModeSetEnabled(value); }];
        oled.afterWrite = ^(TPKSettingsPage *host, UITableViewCell *cell) {
            TPKSettingAlert(host, L(@"oled_restart_title"), L(@"oled_restart_message"));
        };
        TPKSettingRow *fullWidth = [TPKSettingRow toggle:@"full-width-pages" titleKey:@"switch_full_width_pages" symbol:@"arrow.left.and.right"
            read:^BOOL{ return TPKFullWidthPagesEnabled(); }
            write:^(BOOL value) { TPKSetFullWidthPages(value); }];
        TPKSettingInfo(fullWidth, @"desc_full_width_pages");
        TPKSettingRow *banners = [TPKSettingRow link:@"banners" titleKey:@"chat_highlights_title" symbol:@"text.bubble"
            destination:^{ return ChatBanners(); }];
        TPKSettingRow *resolution = TPKSettingChoice(@"setting_emote_resolution", @"photo.stack.fill",
            ^{ return @[@"1x", @"2x", @"3x", @"4x"]; },
            ^NSUInteger{ return MAX(1, MIN(4, TPKChatAppearanceConfig.sharedConfig.emoteImageResolution)) - 1; },
            ^(NSUInteger index) {
                if (TPKChatAppearanceConfig.sharedConfig.emoteImageResolution == index + 1) return;
                [TPKChatAppearanceConfig.sharedConfig setValue:index + 1 forSizeKey:@"emoteImageResolution"];
                [TPKManager.sharedManager clearAllCachesWithCompletion:nil];
            }, NO);
        TPKSettingInfo(resolution, @"setting_resolution_clears_cache");
        resolution.detail = ^{
            NSInteger value = MAX(1, MIN(4, TPKChatAppearanceConfig.sharedConfig.emoteImageResolution));
            return [NSString stringWithFormat:@"%ldx%@", (long)value, value == 2 ? L(@"common_default_suffix") : @""];
        };
        TPKSettingRow *mode = TPKSettingChoice(@"sizes_moderation_section_title", @"text.bubble",
            ^{ return LocalizedKeys(@[@"sizes_deleted_preview_disabled", @"sizes_deleted_preview_tap", @"sizes_deleted_preview_revealed"]); },
            ^NSUInteger{ return TPKChatAppearanceConfig.sharedConfig.deletedMessageRevealMode; },
            ^(NSUInteger index) {
                TPKChatAppearanceConfig.sharedConfig.deletedMessageRevealMode = index;
                [TPKChatAppearanceConfig.sharedConfig save];
            }, NO);
        TPKSettingRow *style = TPKSettingChoice(@"sizes_deleted_style_label", @"textformat",
            ^{ return LocalizedKeys(@[@"sizes_deleted_style_dimmed", @"sizes_deleted_style_struck", @"sizes_deleted_style_both"]); },
            ^NSUInteger{ return TPKChatAppearanceConfig.sharedConfig.deletedMessageStyle; },
            ^(NSUInteger index) {
                TPKChatAppearanceConfig.sharedConfig.deletedMessageStyle = index;
                [TPKChatAppearanceConfig.sharedConfig save];
            }, NO);
        TPKSettingRow *mixed = [TPKSettingRow toggle:@"mixed" titleKey:@"setting_emote_picker_mixed" symbol:@"square.stack.3d.up.fill"
            read:^BOOL{ return TPKEmoteProviderSettings.mixedPickerEnabled; }
            write:^(BOOL value) { [TPKEmoteProviderSettings setMixedPickerEnabled:value]; }];
        TPKSettingRow *moveRecents = [TPKSettingRow toggle:@"move-native-recents" titleKey:@"native_picker_move_recents"
            symbol:@"clock" read:^BOOL{ return TPKEmoteProviderSettings.moveNativeRecents; }
            write:^(BOOL value) { [TPKEmoteProviderSettings setMoveNativeRecents:value]; }];
        TPKSettingRow *autocomplete = TPKSettingChoice(@"setting_emote_autocomplete", @"magnifyingglass",
            ^{ return LocalizedKeys(@[@"setting_emote_autocomplete_off", @"setting_emote_autocomplete_colon",
                                      @"setting_emote_autocomplete_always"]); },
            ^NSUInteger{ return (NSUInteger)TPKEmoteAutocompleteCurrentMode(); },
            ^(NSUInteger index) { TPKEmoteAutocompleteSetMode((TPKEmoteAutocompleteMode)index); }, NO);
        TPKSettingInfo(autocomplete, @"desc_emote_autocomplete");
        TPKSettingRow *sevenTVBadges = [TPKSettingRow toggle:@"7tv-badges" titleKey:@"stv_badges_label" symbol:@"checkmark.seal.fill"
            read:^BOOL{ return TPKSevenTVBadgesEnabled(); }
            write:^(BOOL value) { TPKSevenTVBadgesSetEnabled(value); }];
        TPKSettingRow *sevenTVPaints = TPKSettingChoice(@"stv_paint_style", @"paintbrush.fill",
            ^{ return LocalizedKeys(@[@"stv_paint_style_full", @"stv_paint_style_noglow", @"stv_paint_style_off"]); },
            ^NSUInteger{ return (NSUInteger)TPKSevenTVCosmeticsPaintStyle(); },
            ^(NSUInteger index) { TPKSevenTVCosmeticsSetPaintStyle((TPKSevenTVPaintStyle)index); }, NO);
        return @[
            [TPKSettingSection section:@"interface" headerKey:@"section_interface" rows:@[oled, fullWidth, banners]],
            [TPKSettingSection section:@"emotes" headerKey:@"section_emotes" rows:@[
                ConfigSwitch(@"nativeEmotesEnabled", @"native_chat_emotes_toggle", @"face.smiling"),
                NumericRow(@"nativeEmoteHeight", @"native_emote_size"), resolution, mixed, moveRecents, autocomplete,
                sevenTVBadges, sevenTVPaints]],
            [TPKSettingSection section:@"deleted" headerKey:@"sizes_moderation_section_title" rows:@[
                mode, style, NumericRow(@"deletedMessageTextOpacity", @"sizes_deleted_opacity_label")]],
            [TPKSettingSection section:@"events" headerKey:@"event_backgrounds_section" rows:EventRows()],
        ];
    });
    return page;
}

#pragma mark - Content and player

static TPKSettingRow *GestureSide(BOOL left) {
    TPKSettingRow *row = TPKSettingChoice(left ? @"player_gestures_left_side" : @"player_gestures_right_side",
        left ? @"arrow.left.circle.fill" : @"arrow.right.circle.fill",
        ^{ return LocalizedKeys(@[@"player_gestures_assignment_disabled", @"player_gestures_assignment_volume",
            @"player_gestures_assignment_brightness"]); },
        ^NSUInteger{ return left ? tpk_playerGesturesLeftAssignment() : tpk_playerGesturesRightAssignment(); },
        ^(NSUInteger index) {
            if (left) tpk_setPlayerGesturesLeftAssignment(index);
            else tpk_setPlayerGesturesRightAssignment(index);
        }, NO);
    row.detailOnTrailingEdge = YES;
    return row;
}

static UIView *FavoriteThumbnails(NSArray<NSString *> *keys) {
    TPKEmoteCatalog *catalog = TPKEmoteCatalog.sharedCatalog;
    NSMutableDictionary *descriptors = [NSMutableDictionary dictionary];
    for (TPKEmoteDescriptor *entry in [catalog favoriteDescriptorsSnapshot])
        descriptors[TPKEmoteFavoriteKey(entry.provider, entry.emoteID)] = entry;
    UIView *preview = [UIView new];
    NSUInteger count = MIN(3, keys.count);
    [preview.widthAnchor constraintEqualToConstant:count ? 26 + (count - 1) * 13 : 22].active = YES;
    [preview.heightAnchor constraintEqualToConstant:30].active = YES;
    for (NSUInteger i = 0; i < count; i++) {
        NSString *key = keys[i];
        NSURL *url = [descriptors[key] imageURLForResolution:1];
        if (!url && [key.lowercaseString hasPrefix:@"7tv:"]) {
            NSString *identifier = [[key substringFromIndex:4]
                stringByAddingPercentEncodingWithAllowedCharacters:NSCharacterSet.alphanumericCharacterSet];
            if (identifier.length)
                url = [NSURL URLWithString:[NSString stringWithFormat:@"https://cdn.7tv.app/emote/%@/1x.webp", identifier]];
        }
        UIImageView *image = [[UIImageView alloc] initWithFrame:CGRectMake(i * 13, 2, 26, 26)];
        image.contentMode = UIViewContentModeScaleAspectFit;
        [preview addSubview:image];
        __weak UIImageView *weakImage = image;
        if (url) TPKLoadEmotePreview(url, ^(UIImage *result) { weakImage.image = result; });
    }
    return preview;
}

static NSArray<NSNumber *> *DefaultQualityValues(BOOL cellular) {
    NSArray<NSNumber *> *fixed = @[@(TPKDefaultQualityValueSource), @1080, @720, @480, @360, @160];
    NSArray<NSNumber *> *general = cellular
        ? @[@(TPKDefaultQualityValueTwitch), @(TPKDefaultQualityValueCellularTwitch)]
        : @[@(TPKDefaultQualityValueTwitch)];
    return [general arrayByAddingObjectsFromArray:fixed];
}

static NSArray<NSString *> *DefaultQualityLabels(BOOL cellular) {
    NSMutableArray *labels = [NSMutableArray arrayWithObject:L(cellular ? @"quality_same_as_wifi" : @"quality_twitch_default")];
    if (cellular) [labels addObject:L(@"quality_twitch_default")];
    [labels addObjectsFromArray:LocalizedKeys(@[@"quality_source", @"quality_1080p", @"quality_720p",
        @"quality_480p", @"quality_360p", @"quality_160p"])];
    return labels;
}

static NSUInteger DefaultQualityIndex(NSInteger value, BOOL cellular) {
    NSUInteger index = [DefaultQualityValues(cellular) indexOfObject:@(value)];
    return index == NSNotFound ? 0 : index;
}

static NSString *DefaultQualityLabel(NSInteger value, BOOL cellular) {
    NSArray<NSString *> *labels = DefaultQualityLabels(cellular);
    NSUInteger index = DefaultQualityIndex(value, cellular);
    return index < labels.count ? labels[index] : labels.firstObject;
}

static TPKSettingsPage *TPKDefaultQualityPage(void) {
    return TPKNewPage(@"quality_page_title", ^{
        TPKSettingRow *wifi = TPKSettingChoice(@"quality_wifi", @"wifi",
            ^{ return DefaultQualityLabels(NO); },
            ^{ return DefaultQualityIndex(TPKDefaultQuality(), NO); },
            ^(NSUInteger index) {
                TPKSetDefaultQuality(DefaultQualityValues(NO)[index].integerValue);
            }, NO);
        wifi.choiceMessageKey = @"quality_wifi_message";
        TPKSettingRow *cellular = TPKSettingChoice(@"quality_cellular", @"antenna.radiowaves.left.and.right",
            ^{ return DefaultQualityLabels(YES); },
            ^{ return DefaultQualityIndex(TPKDefaultQualityCellular(), YES); },
            ^(NSUInteger index) {
                TPKSetDefaultQualityCellular(DefaultQualityValues(YES)[index].integerValue);
            }, NO);
        cellular.choiceMessageKey = @"quality_cellular_message";
        return @[[TPKSettingSection section:@"quality" headerKey:@"quality_section_title" rows:@[wifi, cellular]]];
    });
}

static TPKSettingsPage *TPKNewSettingsContent(void) {
    TPKSettingsPage *page = TPKNewPage(@"title_contenu", ^{
        TPKSettingRow *favorites = [[TPKSettingRow alloc] initWithID:@"favorites" kind:TPKSettingRowKindCustom];
        favorites.destination = ^{ return TPKNewSettingsFavorites(); };
        favorites.height = 60;
        favorites.customCell = ^UITableViewCell *(TPKSettingsPage *page, UITableView *table, TPKSettingsTheme *theme) {
            NSArray *keys = [TPKEmoteCatalog.sharedCatalog favoriteKeysSnapshot];
            UILabel *title = [UILabel new];
            title.text = L(@"section_favoris");
            title.textColor = theme.primaryText;
            title.font = [UIFont systemFontOfSize:15];
            UILabel *subtitle = [UILabel new];
            subtitle.text = L(@"subtitle_import_from_pc");
            subtitle.textColor = theme.secondaryText;
            subtitle.font = [UIFont systemFontOfSize:11];
            UIStackView *labels = [[UIStackView alloc] initWithArrangedSubviews:@[title, subtitle]];
            labels.axis = UILayoutConstraintAxisVertical;
            labels.spacing = 2;
            UILabel *count = [UILabel new];
            count.text = [NSString stringWithFormat:@"%lu", (unsigned long)keys.count];
            count.font = [UIFont monospacedDigitSystemFontOfSize:15 weight:UIFontWeightRegular];
            count.textColor = theme.secondaryText;
            [count setContentCompressionResistancePriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
            UIButton *import = [UIButton buttonWithType:UIButtonTypeSystem];
            import.tintColor = theme.primaryText;
            [import setImage:[page.theme imageForSymbol:@"square.and.arrow.down"] forState:UIControlStateNormal];
            import.accessibilityLabel = L(@"action_import_from_pc");
            __weak TPKSettingsPage *weakPage = page;
            [import addAction:[UIAction actionWithHandler:^(__kindof UIAction *action) {
                if (weakPage) TPKPickSettingsFile(weakPage, @[@"public.json", @"public.text", @"public.data"],
                    ^(TPKSettingsPage *host, NSData *data) { TPKImportPCFavorites(host, data); });
            }] forControlEvents:UIControlEventTouchUpInside];
            [import.widthAnchor constraintEqualToConstant:30].active = YES;
            [import.heightAnchor constraintEqualToConstant:30].active = YES;
            UIStackView *stack = [[UIStackView alloc] initWithArrangedSubviews:@[FavoriteThumbnails(keys), labels, count, import]];
            stack.alignment = UIStackViewAlignmentCenter;
            stack.spacing = 10;
            UITableViewCell *cell = TPKSettingStackCell(stack, theme, 16, 8);
            cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
            return cell;
        };
        TPKSettingRow *recaps = [TPKSettingRow toggle:@"recaps" titleKey:@"switch_hide_followed_recaps" symbol:@"rectangle.stack"
            read:^BOOL{ return tpk_hideFollowedRecapsEnabled(); } write:^(BOOL value) { tpk_setHideFollowedRecapsEnabled(value); }];
        TPKSettingRow *playback = [TPKSettingRow toggle:@"feed" titleKey:@"switch_keep_live_feed_playing" symbol:@"play.rectangle"
            read:^BOOL{ return tpk_keepLiveFeedPlayingEnabled(); } write:^(BOOL value) { tpk_setKeepLiveFeedPlayingEnabled(value); }];
        NSString *pointsKey = @"TCDBGLiveAutoCollectChannelPoints";
        TPKSettingRow *points = [TPKSettingRow toggle:@"points" titleKey:@"switch_auto_collect_title" symbol:@"gift"
            read:^BOOL{ return ![NSUserDefaults.standardUserDefaults objectForKey:pointsKey] ||
                [NSUserDefaults.standardUserDefaults boolForKey:pointsKey]; }
            write:^(BOOL value) { [NSUserDefaults.standardUserDefaults setBool:value forKey:pointsKey]; }];
        playback.symbol = @"play.circle.fill";
        points.symbol = @"giftcard.fill";
        TPKSettingRow *quality = [TPKSettingRow link:@"default-quality" titleKey:@"quality_page_title" symbol:@"4k.tv"
            destination:^{ return TPKDefaultQualityPage(); }];
        quality.detail = ^{ return DefaultQualityLabel(TPKDefaultQuality(), NO); };
        TPKSettingRow *tools = [TPKSettingRow toggle:@"tools" titleKey:@"player_tools_enable" symbol:@"timer"
            read:^BOOL{ return tpk_playerToolsEnabled(); } write:^(BOOL value) { tpk_setPlayerToolsEnabled(value); }];
        tools.changesVisibility = YES;
        tools.symbol = @"clock.arrow.circlepath";
        TPKSettingRow *stats = [TPKSettingRow toggle:@"stats" titleKey:@"player_stats_enable" symbol:@"chart.bar"
            read:^BOOL{ return tpk_playerStatsEnabled(); } write:^(BOOL value) { tpk_setPlayerStatsEnabled(value); }];
        stats.visible = ^BOOL{ return tpk_playerToolsEnabled(); };
        stats.symbol = @"chart.bar.xaxis";
        TPKSettingRow *rotation = TPKSettingChoice(@"switch_orientation_lock_button", @"lock.rotation",
            ^{ return LocalizedKeys(@[@"orientation_mode_disabled", @"orientation_mode_manual", @"orientation_mode_auto_left",
                @"orientation_mode_auto_right", @"orientation_mode_auto_both"]); },
            ^NSUInteger{ return tpk_orientationLockButtonEnabled() ? tpk_autoOrientationLockMode() + 1 : 0; },
            ^(NSUInteger index) {
                tpk_setAutoOrientationLockMode(index >= 2 ? index - 1 : TPKAutoOrientationLockModeDisabled);
                tpk_setOrientationLockButtonEnabled(index != 0);
            }, NO);
        TPKSettingRow *gestures = [TPKSettingRow toggle:@"gestures" titleKey:@"player_gestures_enable" symbol:@"hand.draw"
            read:^BOOL{ return tpk_playerGesturesEnabled(); } write:^(BOOL value) { tpk_setPlayerGesturesEnabled(value); }];
        gestures.changesVisibility = YES;
        gestures.symbol = @"hand.tap.fill";
        TPKSettingRow *sensitivity = [TPKSettingRow value:@"sensitivity" titleKey:@"player_gestures_sensitivity" symbol:@"slider.horizontal.3" detail:nil];
        sensitivity.customAccessory = ^UIView *(TPKSettingsPage *page, UITableViewCell *cell) {
            UILabel *label = [UILabel new];
            label.textColor = page.theme.secondaryText;
            label.font = [UIFont monospacedDigitSystemFontOfSize:14 weight:UIFontWeightMedium];
            label.text = [NSString stringWithFormat:@"%.0f%%", tpk_playerGesturesSensitivity()];
            NSMutableArray *items = [NSMutableArray array];
            for (NSNumber *delta in @[@(-1), @1]) {
                UIButton *button = [UIButton buttonWithType:UIButtonTypeSystem];
                button.tintColor = page.theme.primaryText;
                [button setImage:[page.theme imageForSymbol:delta.intValue < 0 ? @"minus" : @"plus"]
                        forState:UIControlStateNormal];
                [button.widthAnchor constraintEqualToConstant:30].active = YES;
                [button.heightAnchor constraintEqualToConstant:34].active = YES;
                [button addAction:[UIAction actionWithHandler:^(__kindof UIAction *action) {
                    CGFloat value = MIN(5, MAX(1, tpk_playerGesturesSensitivity() + delta.intValue));
                    tpk_setPlayerGesturesSensitivity(value);
                    label.text = [NSString stringWithFormat:@"%.0f%%", value];
                }] forControlEvents:UIControlEventTouchUpInside];
                [items addObject:button];
            }
            UIStackView *stack = [[UIStackView alloc] initWithArrangedSubviews:@[items[0], label, items[1]]];
            stack.spacing = 6;
            return stack;
        };
        TPKSettingRow *zone = TPKSettingChoice(@"player_gestures_dead_zone", @"rectangle.dashed",
            ^{
                NSMutableArray *labels = [NSMutableArray array];
                for (NSInteger i = 0; i <= 100; i += 10) [labels addObject:[NSString stringWithFormat:@"%ld%%", (long)i]];
                return labels;
            }, ^NSUInteger{ return tpk_playerGesturesDeadZone() / 10; },
            ^(NSUInteger index) { tpk_setPlayerGesturesDeadZone(index * 10); }, NO);
        zone.choiceMessageKey = @"player_gestures_dead_zone_message";
        zone.symbol = @"circle";
        zone.detail = ^{
            NSInteger value = tpk_playerGesturesDeadZone();
            return [NSString stringWithFormat:@"%ld%%%@", (long)value, value == 20 ? L(@"common_default_suffix") : @""];
        };
        NSArray<TPKSettingRow *> *gestureRows = @[GestureSide(YES), GestureSide(NO), sensitivity, zone];
        for (TPKSettingRow *row in gestureRows) row.visible = ^BOOL{ return tpk_playerGesturesEnabled(); };
        NSArray *player = [@[quality, tools, stats, rotation, gestures] arrayByAddingObjectsFromArray:gestureRows];
        TPKSettingRow *tabs = [TPKSettingRow link:@"tabs" titleKey:@"section_tab_bar" symbol:@"rectangle.split.3x1.fill"
            destination:^{ return TPKNewSettingsTabs(); }];
        TPKSettingInfo(tabs, @"desc_tab_bar");
        TPKSettingSection *home = [TPKSettingSection section:@"home" headerKey:@"section_home_playback" rows:@[tabs, recaps, playback, points]];
        return @[
            [TPKSettingSection section:@"favorites" headerKey:@"section_favoris" rows:@[favorites]],
            home,
            [TPKSettingSection section:@"player" headerKey:@"section_player_controls" rows:player],
        ];
    });
    [page observeChange:TPKFavoritesDidChangeNotification refreshingRows:@[@"favorites"]];
    return page;
}

#pragma mark - Tabs and launch

static NSString *TabName(NSInteger item) {
    return L(@[@"tab_name_home", @"tab_name_explore", @"tab_name_create", @"tab_name_activity", @"tab_name_profile"][item]);
}
static NSString *TabIcon(NSInteger item) {
    return @[@"house.fill", @"safari.fill", @"plus.circle.fill", @"bell.fill", @"person.crop.circle.fill"][item];
}
static TPKLaunchDestination DefaultDestination(NSInteger item) {
    static const TPKLaunchDestination values[] = {TPKLaunchDestinationHomeLive, TPKLaunchDestinationBrowseCategories,
        TPKLaunchDestinationDefault, TPKLaunchDestinationActivity, TPKLaunchDestinationProfile};
    return values[item];
}
static NSArray<NSNumber *> *Tabs(BOOL hidden) {
    NSMutableArray *items = [NSMutableArray array];
    for (NSNumber *item in tpk_tabItemOrder())
        if (tpk_tabItemHidden(item.integerValue) == hidden) [items addObject:item];
    return items;
}

@interface TPKTabsPage : TPKSettingsPage
@end
@implementation TPKTabsPage
- (void)viewDidLoad {
    [super viewDidLoad];
    [self.tableView setEditing:YES animated:NO];
    self.tableView.allowsSelectionDuringEditing = YES;
}
- (BOOL)tableView:(UITableView *)table canEditRowAtIndexPath:(NSIndexPath *)path {
    return path.section == 2 || (path.section == 1 && tpk_tabVisibleCount() > 1);
}
- (UITableViewCellEditingStyle)tableView:(UITableView *)table editingStyleForRowAtIndexPath:(NSIndexPath *)path {
    return path.section == 1 ? UITableViewCellEditingStyleDelete :
        path.section == 2 ? UITableViewCellEditingStyleInsert : UITableViewCellEditingStyleNone;
}
- (BOOL)tableView:(UITableView *)table shouldIndentWhileEditingRowAtIndexPath:(NSIndexPath *)path { return path.section != 0; }
- (NSString *)tableView:(UITableView *)table titleForDeleteConfirmationButtonForRowAtIndexPath:(NSIndexPath *)path {
    return L(@"tab_bar_hide");
}
- (void)tableView:(UITableView *)table commitEditingStyle:(UITableViewCellEditingStyle)style forRowAtIndexPath:(NSIndexPath *)path {
    if (path.section == 0) return;
    BOOL hide = style == UITableViewCellEditingStyleDelete;
    if (hide && tpk_tabVisibleCount() <= 1) return;
    NSNumber *item = Tabs(!hide)[path.row];
    tpk_setTabItemHidden(item.integerValue, hide);
    if (hide && tpk_launchDestinationTab(tpk_launchDestination()) == item.integerValue) {
        NSArray *order = tpk_tabItemOrder();
        NSInteger origin = [order indexOfObject:item];
        TPKLaunchDestination destination = TPKLaunchDestinationDefault;
        for (NSInteger distance = 1; distance < (NSInteger)order.count && !destination; distance++) {
            for (NSNumber *direction in @[@(-1), @1]) {
                NSInteger index = origin + distance * direction.integerValue;
                if (index < 0 || index >= (NSInteger)order.count) continue;
                NSInteger candidate = [order[index] integerValue];
                if (!tpk_tabItemHidden(candidate)) destination = DefaultDestination(candidate);
                if (destination) break;
            }
        }
        tpk_setLaunchDestination(destination);
    }
    tpk_tabVisibilityApplyNow();
    [self refresh];
}
- (BOOL)tableView:(UITableView *)table canMoveRowAtIndexPath:(NSIndexPath *)path { return path.section == 1; }
- (NSIndexPath *)tableView:(UITableView *)table targetIndexPathForMoveFromRowAtIndexPath:(NSIndexPath *)source
      toProposedIndexPath:(NSIndexPath *)proposed {
    if (proposed.section == 1) return proposed;
    return [NSIndexPath indexPathForRow:proposed.section == 0 ? 0 : tpk_tabVisibleCount() - 1 inSection:1];
}
- (void)tableView:(UITableView *)table moveRowAtIndexPath:(NSIndexPath *)source toIndexPath:(NSIndexPath *)destination {
    NSMutableArray *visible = [Tabs(NO) mutableCopy];
    NSNumber *item = visible[source.row];
    [visible removeObjectAtIndex:source.row];
    [visible insertObject:item atIndex:destination.row];
    NSMutableArray *order = [tpk_tabItemOrder() mutableCopy];
    NSUInteger index = 0;
    for (NSUInteger i = 0; i < order.count; i++)
        if (!tpk_tabItemHidden([order[i] integerValue])) order[i] = visible[index++];
    tpk_setTabItemOrder(order);
    tpk_tabVisibilityApplyNow();
    __weak TPKTabsPage *weakPage = self;
    dispatch_async(dispatch_get_main_queue(), ^{ [weakPage refresh]; });
}
@end

static UIViewController *TPKNewSettingsTabs(void) {
    return [[TPKTabsPage alloc] initWithTitle:^{ return L(@"section_tab_bar"); } sections:^{
        TPKSettingRow *preview = [[TPKSettingRow alloc] initWithID:@"preview" kind:TPKSettingRowKindCustom];
        preview.height = 52;
        preview.customCell = ^UITableViewCell *(TPKSettingsPage *page, UITableView *table, TPKSettingsTheme *theme) {
            UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:nil];
            cell.backgroundColor = theme.card;
            cell.selectionStyle = UITableViewCellSelectionStyleNone;
            UIStackView *bar = [UIStackView new];
            bar.translatesAutoresizingMaskIntoConstraints = NO;
            bar.distribution = UIStackViewDistributionFillEqually;
            bar.spacing = 4;
            __weak TPKSettingsPage *weakPage = page;
            for (NSNumber *number in Tabs(NO)) {
                NSInteger item = number.integerValue;
                BOOL selected = tpk_launchDestinationTab(tpk_launchDestination()) == item;
                UIButton *button = [UIButton buttonWithType:UIButtonTypeCustom];
                button.backgroundColor = selected ? theme.selectionFill : UIColor.clearColor;
                button.layer.cornerRadius = 12;
                UIImageView *icon = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:TabIcon(item)
                    withConfiguration:[UIImageSymbolConfiguration configurationWithPointSize:20 weight:UIImageSymbolWeightMedium]]];
                icon.tintColor = theme.primaryText;
                icon.contentMode = UIViewContentModeScaleAspectFit;
                UILabel *label = [UILabel new];
                label.text = TabName(item);
                label.textColor = selected ? theme.primaryText : theme.secondaryText;
                label.font = [UIFont preferredFontForTextStyle:UIFontTextStyleCaption2];
                label.textAlignment = NSTextAlignmentCenter;
                label.minimumScaleFactor = .75;
                label.adjustsFontSizeToFitWidth = YES;
                UIStackView *content = [[UIStackView alloc] initWithArrangedSubviews:@[icon, label]];
                content.axis = UILayoutConstraintAxisVertical;
                content.spacing = 2;
                content.userInteractionEnabled = NO;
                content.accessibilityElementsHidden = YES;
                content.translatesAutoresizingMaskIntoConstraints = NO;
                [button addSubview:content];
                [NSLayoutConstraint activateConstraints:@[
                    [content.leadingAnchor constraintEqualToAnchor:button.leadingAnchor constant:2],
                    [content.trailingAnchor constraintEqualToAnchor:button.trailingAnchor constant:-2],
                    [content.centerYAnchor constraintEqualToAnchor:button.centerYAnchor],
                    [icon.heightAnchor constraintEqualToConstant:20],
                ]];
                [button addAction:[UIAction actionWithHandler:^(__kindof UIAction *action) {
                    if (tpk_launchDestinationTab(tpk_launchDestination()) != item)
                        tpk_setLaunchDestination(DefaultDestination(item));
                    [weakPage refresh];
                }] forControlEvents:UIControlEventTouchUpInside];
                button.enabled = item != TPKTabItemCreate;
                button.accessibilityLabel = TabName(item);
                button.accessibilityHint = L(item == TPKTabItemCreate ? @"tab_bar_create_hint" : @"tab_bar_choose_launch");
                if (selected) button.accessibilityTraits |= UIAccessibilityTraitSelected;
                [bar addArrangedSubview:button];
            }
            [cell.contentView addSubview:bar];
            [NSLayoutConstraint activateConstraints:@[
                [bar.leadingAnchor constraintEqualToAnchor:cell.contentView.leadingAnchor constant:6],
                [bar.trailingAnchor constraintEqualToAnchor:cell.contentView.trailingAnchor constant:-6],
                [bar.topAnchor constraintEqualToAnchor:cell.contentView.topAnchor constant:4],
                [bar.bottomAnchor constraintEqualToAnchor:cell.contentView.bottomAnchor constant:-4],
            ]];
            return cell;
        };
        NSInteger tab = tpk_launchDestinationTab(tpk_launchDestination());
        BOOL home = tab == TPKTabItemHome;
        NSArray *labels = home ? @[@"tab_page_following", @"tab_page_live_default", @"tab_page_clips"] :
            @[@"tab_page_categories", @"tab_page_live_channels"];
        NSUInteger start = home ? TPKLaunchDestinationHomeFollowing : TPKLaunchDestinationBrowseCategories;
        TPKSettingRow *subpage = TPKSettingChoice(@"tab_bar_subpage", @"rectangle.on.rectangle",
            ^{ return LocalizedKeys(labels); }, ^NSUInteger{
                NSUInteger destination = tpk_launchDestination();
                return !destination && home ? 1 : destination - start;
            }, ^(NSUInteger index) { tpk_setLaunchDestination(start + index); }, NO);
        subpage.detailOnTrailingEdge = YES;
        NSMutableArray *sections = [NSMutableArray arrayWithObject:
            [TPKSettingSection section:@"launch" headerKey:@"tab_bar_header_launch"
                rows:home || tab == TPKTabItemExplore ? @[preview, subpage] : @[preview]]];
        for (NSNumber *hidden in @[@NO, @YES]) {
            NSMutableArray *rows = [NSMutableArray array];
            for (NSNumber *number in Tabs(hidden.boolValue)) {
                NSInteger item = number.integerValue;
                TPKSettingRow *row = [[TPKSettingRow alloc] initWithID:number.stringValue kind:TPKSettingRowKindCustom];
                row.height = 44;
                row.customCell = ^UITableViewCell *(TPKSettingsPage *page, UITableView *table, TPKSettingsTheme *theme) {
                    UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:nil];
                    cell.backgroundColor = theme.card;
                    cell.textLabel.text = TabName(item);
                    cell.textLabel.textColor = theme.primaryText;
                    cell.imageView.image = [theme imageForSymbol:TabIcon(item)];
                    cell.imageView.tintColor = theme.primaryText;
                    cell.selectionStyle = UITableViewCellSelectionStyleNone;
                    cell.showsReorderControl = !hidden.boolValue;
                    return cell;
                };
                [rows addObject:row];
            }
            TPKSettingSection *section = [TPKSettingSection section:hidden.boolValue ? @"hidden" : @"visible"
                headerKey:hidden.boolValue ? @"tab_bar_header_hidden" : @"tab_bar_header_visible" rows:rows];
            section.headerHeight = 38;
            section.keepsEmptySection = YES;
            [sections addObject:section];
        }
        [sections.firstObject setHeaderHeight:38];
        return sections;
    }];
}

#pragma mark - AdBlock and proxies

typedef struct {
    BOOL (*custom)(void);
    void (*setCustom)(BOOL);
    NSArray<NSString *> *(*addresses)(void);
    void (*save)(NSArray<NSString *> *);
    NSString *(*selected)(void);
    void (*select)(NSString *);
    NSArray<NSString *> *(*defaults)(void);
} TPKProxyBindings;

static const TPKProxyBindings kProxies[] = {
    {TPKAdblockCustomProxyIsEnabled, TPKAdblockSetCustomProxyEnabled, TPKAdblockCustomProxyAddresses,
     TPKAdblockSetCustomProxyAddresses, TPKAdblockDefaultProxyAddress, TPKAdblockSetDefaultProxyAddress, TPKAdblockDefaultProxyAddresses},
    {TPKAdblockComboProxyCustomIsEnabled, TPKAdblockComboProxySetCustomEnabled, TPKAdblockComboProxyCustomAddresses,
     TPKAdblockComboProxySetCustomAddresses, TPKAdblockComboProxyDefaultAddress, TPKAdblockComboProxySetDefaultAddress, TPKAdblockComboProxyAddresses},
    {TPKEmoteProxyCustomIsEnabled, TPKEmoteProxySetCustomEnabled, TPKEmoteProxyCustomAddresses,
     TPKEmoteProxySetCustomAddresses, TPKEmoteProxyDefaultAddress, TPKEmoteProxySetDefaultAddress, TPKAdblockComboProxyAddresses},
};

static NSString *StatusID(NSUInteger group) {
    return [NSString stringWithFormat:@"proxy-status.%lu", (unsigned long)group];
}

static BOOL GroupVisible(NSUInteger group) {
    if (group == 2) return TPKEmoteProxyIsEnabled();
    return TPKAdblockConfiguredMethod() == (group == 0 ? TPKAdblockMethodProxy : TPKAdblockMethodProxyPlusLocal);
}

@interface TPKAdblockPage : TPKSettingsPage
@property (nonatomic, copy) NSArray<NSMutableArray<NSString *> *> *drafts;
- (void)probeGroup:(NSUInteger)group;
- (TPKAdblockProxyStatus)statusForGroup:(NSUInteger)group;
@end
@implementation TPKAdblockPage {
    NSUInteger _generation[3];
    TPKAdblockProxyStatus _statuses[3];
}
- (NSArray<NSString *> *)proxyCoordinatesAtPath:(NSIndexPath *)path {
    NSString *identifier = [self.tableView cellForRowAtIndexPath:path].accessibilityIdentifier;
    return [identifier hasPrefix:@"proxy."] ? [identifier componentsSeparatedByString:@"."] : nil;
}
- (UISwipeActionsConfiguration *)tableView:(UITableView *)table trailingSwipeActionsConfigurationForRowAtIndexPath:(NSIndexPath *)path {
    NSArray<NSString *> *parts = [self proxyCoordinatesAtPath:path];
    if (parts.count != 3) return nil;
    NSUInteger group = parts[1].integerValue, index = parts[2].integerValue;
    __weak TPKAdblockPage *weakPage = self;
    UIContextualAction *remove = [UIContextualAction contextualActionWithStyle:UIContextualActionStyleDestructive
        title:L(@"adblock_proxy_delete") handler:^(UIContextualAction *action, UIView *view, void (^done)(BOOL)) {
            TPKAdblockPage *page = weakPage;
            NSMutableArray *draft = page.drafts[group];
            if (!draft || index >= draft.count) { done(NO); return; }
            [draft removeObjectAtIndex:index];
            kProxies[group].save(draft);
            done(YES);
            [page refresh];
            [page probeGroup:group];
        }];
    return [UISwipeActionsConfiguration configurationWithActions:@[remove]];
}
- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    for (NSUInteger group = 0; group < 3; group++) if (GroupVisible(group)) [self probeGroup:group];
}
- (void)viewDidLoad {
    [super viewDidLoad];
    self.tableView.keyboardDismissMode = UIScrollViewKeyboardDismissModeOnDrag;
}
- (TPKAdblockProxyStatus)statusForGroup:(NSUInteger)group { return _statuses[group]; }
- (void)probeGroup:(NSUInteger)group {
    NSUInteger generation = ++_generation[group];
    if (!GroupVisible(group) || (group != 2 && !TPKAdblockProxyIsEnabled())) return;
    TPKProxyBindings proxy = kProxies[group];
    NSString *address = proxy.selected();
    if (proxy.custom()) {
        address = nil;
        for (NSString *candidate in proxy.addresses()) {
            NSString *clean = [candidate stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
            if (clean.length) { address = clean; break; }
        }
    }
    _statuses[group] = address.length ? TPKAdblockProxyStatusChecking : TPKAdblockProxyStatusOffline;
    [self refreshRowsWithIDs:@[StatusID(group)]];
    if (!address.length) return;
    __weak TPKAdblockPage *weakPage = self;
    TPKAdblockCheckProxyStatus(address, ^(TPKAdblockProxyStatus status) {
        TPKAdblockPage *page = weakPage;
        if (!page || generation != page->_generation[group] || !GroupVisible(group)) return;
        page->_statuses[group] = status;
        [page refreshRowsWithIDs:@[StatusID(group)]];
    });
}
@end

static NSString *ProxyName(NSString *address, NSUInteger group) {
    if (group == 0) {
        NSUInteger index = [TPKAdblockDefaultProxyAddresses() indexOfObject:address];
        NSArray *labels = @[@"adblock_proxy_eu", @"adblock_proxy_eu2", @"adblock_proxy_builtin"];
        if (index < labels.count) return L(labels[index]);
    }
    for (NSUInteger i = 4; i <= 7; i++) {
        NSString *host = [NSString stringWithFormat:@"proxy%lu.rte.net.ru", (unsigned long)i];
        if ([address containsString:host]) return L([NSString stringWithFormat:@"adblock_proxy_rte%lu", (unsigned long)i]);
    }
    return address.length ? address : L(@"adblock_proxy_eu");
}

static TPKSettingRow *ProxyAddressRow(NSUInteger group, NSUInteger index, NSMutableArray<NSString *> *addresses) {
    NSString *identifier = [NSString stringWithFormat:@"proxy.%lu.%lu", (unsigned long)group, (unsigned long)index];
    TPKSettingRow *row = [[TPKSettingRow alloc] initWithID:identifier kind:TPKSettingRowKindCustom];
    row.height = 44;
    row.customCell = ^UITableViewCell *(TPKSettingsPage *page, UITableView *table, TPKSettingsTheme *theme) {
        UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:nil];
        cell.accessibilityIdentifier = identifier;
        cell.backgroundColor = theme.card;
        cell.selectionStyle = UITableViewCellSelectionStyleNone;
        UITextField *field = [UITextField new];
        field.text = addresses[index];
        field.placeholder = @"user:pass@host:port";
        field.keyboardType = UIKeyboardTypeURL;
        field.returnKeyType = UIReturnKeyDone;
        field.clearButtonMode = UITextFieldViewModeWhileEditing;
        field.autocapitalizationType = UITextAutocapitalizationTypeNone;
        field.autocorrectionType = UITextAutocorrectionTypeNo;
        field.font = [UIFont systemFontOfSize:15];
        field.textColor = theme.primaryText;
        [field setContentHuggingPriority:UILayoutPriorityDefaultLow forAxis:UILayoutConstraintAxisHorizontal];
        [field setContentCompressionResistancePriority:UILayoutPriorityDefaultLow forAxis:UILayoutConstraintAxisHorizontal];
        UIStackView *controls = [UIStackView new];
        controls.spacing = 4;
        controls.alignment = UIStackViewAlignmentCenter;
        controls.translatesAutoresizingMaskIntoConstraints = NO;
        __weak TPKAdblockPage *weakPage = (TPKAdblockPage *)page;
        NSArray *icons = @[@"chevron.up", @"chevron.down", @"xmark.circle.fill"];
        for (NSUInteger actionIndex = 0; actionIndex < icons.count; actionIndex++) {
            UIButton *button = [UIButton buttonWithType:UIButtonTypeSystem];
            [button setImage:[page.theme imageForSymbol:icons[actionIndex]] forState:UIControlStateNormal];
            button.enabled = actionIndex == 2 || (actionIndex == 0 ? index > 0 : index + 1 < addresses.count);
            button.tintColor = actionIndex == 2 ? UIColor.systemRedColor : theme.primaryText;
            [button addAction:[UIAction actionWithHandler:^(__kindof UIAction *action) {
                TPKProxyBindings proxy = kProxies[group];
                NSMutableArray *items = addresses;
                if (index >= items.count) return;
                if (actionIndex == 2) [items removeObjectAtIndex:index];
                else {
                    if ((actionIndex == 0 && !index) || (actionIndex == 1 && index + 1 >= items.count)) return;
                    [items exchangeObjectAtIndex:index withObjectAtIndex:actionIndex == 0 ? index - 1 : index + 1];
                }
                proxy.save(items);
                [weakPage refresh];
                [weakPage probeGroup:group];
            }] forControlEvents:UIControlEventTouchUpInside];
            if (actionIndex == 2) [controls addArrangedSubview:field];
            [controls addArrangedSubview:button];
            [button.widthAnchor constraintEqualToConstant:30].active = YES;
        }
        void (^saveField)(UITextField *) = ^(UITextField *sender) {
            if (index >= addresses.count) return;
            addresses[index] = sender.text ?: @"";
            kProxies[group].save(addresses);
        };
        [field addAction:[UIAction actionWithHandler:^(__kindof UIAction *action) {
            saveField((UITextField *)action.sender);
        }] forControlEvents:UIControlEventEditingChanged];
        [field addAction:[UIAction actionWithHandler:^(__kindof UIAction *action) {
            [(UITextField *)action.sender resignFirstResponder];
        }] forControlEvents:UIControlEventEditingDidEndOnExit];
        [field addAction:[UIAction actionWithHandler:^(__kindof UIAction *action) {
            [weakPage probeGroup:group];
        }] forControlEvents:UIControlEventEditingDidEnd];
        [cell.contentView addSubview:controls];
        [NSLayoutConstraint activateConstraints:@[
            [controls.leadingAnchor constraintEqualToAnchor:cell.contentView.leadingAnchor constant:12],
            [controls.trailingAnchor constraintEqualToAnchor:cell.contentView.trailingAnchor constant:-12],
            [controls.centerYAnchor constraintEqualToAnchor:cell.contentView.centerYAnchor],
        ]];
        return cell;
    };
    return row;
}

static TPKSettingSection *ProxySection(NSUInteger group, NSMutableArray<NSString *> *addresses) {
    TPKProxyBindings proxy = kProxies[group];
    NSString *key = group == 2 ? @"adblock_emote_default_proxy" : @"adblock_default_proxy";
    TPKSettingRow *defaultRow = [TPKSettingRow action:@"proxy-default" titleKey:key symbol:@"globe"
        perform:^(TPKSettingsPage *page, UITableViewCell *cell) {
            NSArray *addresses = proxy.defaults();
            NSMutableArray *titles = [NSMutableArray array];
            for (NSString *address in addresses) [titles addObject:ProxyName(address, group)];
            __weak TPKAdblockPage *weakPage = (TPKAdblockPage *)page;
            TPKSettingSheetWithMessage(page, cell, L(key), group == 0 ? L(@"adblock_default_proxy_footer") : nil, titles,
                [addresses indexOfObject:proxy.selected()], ^(NSUInteger index) {
                proxy.select(addresses[index]);
                [weakPage refreshRowsWithIDs:@[@"proxy-default"]];
                [weakPage probeGroup:group];
            });
        }];
    defaultRow.detail = ^{ return ProxyName(proxy.selected(), group); };
    NSString *customID = [NSString stringWithFormat:@"proxy-custom.%lu", (unsigned long)group];
    TPKSettingRow *custom = [TPKSettingRow toggle:customID titleKey:@"adblock_custom_proxy" symbol:@"server.rack"
        read:^BOOL{ return proxy.custom(); } write:^(BOOL value) { proxy.setCustom(value); }];
    custom.changesVisibility = YES;
    custom.afterWrite = ^(TPKSettingsPage *page, UITableViewCell *cell) { [(TPKAdblockPage *)page probeGroup:group]; };
    NSMutableArray *rows = [NSMutableArray arrayWithArray:@[defaultRow, custom]];
    if (proxy.custom()) {
        [addresses enumerateObjectsUsingBlock:^(NSString *address, NSUInteger index, BOOL *stop) {
            [rows addObject:ProxyAddressRow(group, index, addresses)];
        }];
        [rows addObject:[TPKSettingRow action:@"add-proxy" titleKey:@"adblock_proxy_add" symbol:nil
            perform:^(TPKSettingsPage *page, UITableViewCell *cell) { [addresses addObject:@""]; [page refresh]; }]];
    }
    TPKSettingRow *status = [[TPKSettingRow alloc] initWithID:StatusID(group) kind:TPKSettingRowKindCustom];
    status.customCell = ^UITableViewCell *(TPKSettingsPage *host, UITableView *table, TPKSettingsTheme *theme) {
        TPKAdblockPage *page = (TPKAdblockPage *)host;
        TPKAdblockProxyStatus value = [page statusForGroup:group];
        NSArray *keys = @[@"adblock_proxy_status_unknown", @"adblock_proxy_status_checking",
            @"adblock_proxy_status_online", @"adblock_proxy_status_offline"];
        NSArray *colors = @[theme.secondaryText, UIColor.systemOrangeColor, UIColor.systemGreenColor, UIColor.systemRedColor];
        UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleValue1 reuseIdentifier:nil];
        cell.backgroundColor = theme.card;
        cell.selectionStyle = UITableViewCellSelectionStyleNone;
        cell.textLabel.text = L(proxy.custom() ? @"adblock_proxy_custom_status" : @"adblock_proxy_default_status");
        cell.textLabel.textColor = theme.primaryText;
        cell.detailTextLabel.text = L(keys[value]);
        cell.detailTextLabel.textColor = colors[value];
        UIButton *ping = [UIButton buttonWithType:UIButtonTypeSystem];
        ping.tintColor = theme.primaryText;
        [ping setImage:[theme imageForSymbol:@"arrow.clockwise"] forState:UIControlStateNormal];
        ping.accessibilityLabel = L(@"adblock_proxy_status_ping");
        ping.enabled = value != TPKAdblockProxyStatusChecking && (group == 2 || TPKAdblockProxyIsEnabled());
        ping.frame = CGRectMake(0, 0, 36, 32);
        __weak TPKAdblockPage *weakPage = page;
        [ping addAction:[UIAction actionWithHandler:^(__kindof UIAction *action) { [weakPage probeGroup:group]; }]
            forControlEvents:UIControlEventTouchUpInside];
        cell.accessoryView = ping;
        return cell;
    };
    [rows addObject:status];
    if (group == 1) {
        TPKSettingRow *note = [[TPKSettingRow alloc] initWithID:@"combo-note" kind:TPKSettingRowKindCustom];
        note.customCell = ^UITableViewCell *(TPKSettingsPage *host, UITableView *table, TPKSettingsTheme *theme) {
            UILabel *label = [UILabel new];
            label.text = L(@"adblock_combo_footer");
            label.textColor = UIColor.systemRedColor;
            label.font = [UIFont systemFontOfSize:15];
            label.numberOfLines = 0;
            UITableViewCell *cell = TPKSettingStackCell([[UIStackView alloc] initWithArrangedSubviews:@[label]], theme, 16, 12);
            cell.selectionStyle = UITableViewCellSelectionStyleNone;
            return cell;
        };
        [rows addObject:note];
    }
    NSArray *headers = @[@"adblock_section_proxy", @"adblock_combo_section", @"adblock_emote_section"];
    TPKSettingSection *section = [TPKSettingSection section:headers[group] headerKey:headers[group] rows:rows];
    NSArray *footers = @[@"adblock_proxy_privacy_footer", @"adblock_combo_footer", @"adblock_emote_proxy_footer"];
    if (group != 1) section.headerInfoKey = footers[group];
    return section;
}

static void ConfigureMethod(TPKAdblockPage *page, TPKAdblockMethod method) {
    TPKAdblockSetConfiguredMethod(method);
    if (method == TPKAdblockMethodProxy || method == TPKAdblockMethodProxyPlusLocal) TPKAdblockSetProxyEnabled(YES);
    TPKAdblockMethod active = TPKAdblockActiveMethod();
    if (method == TPKAdblockMethodDisabled || method == active) TPKAdblockSetEnabled(method != TPKAdblockMethodDisabled);
    else TPKAdblockSetEnabledForNextLaunch(YES);
    [page refresh];
    for (NSUInteger group = 0; group < 2; group++) if (GroupVisible(group)) [page probeGroup:group];
    if (method != active) {
        NSArray *messages = @[@"adblock_restart_disabled_msg", @"adblock_restart_proxy_msg",
            @"adblock_restart_local_msg", @"adblock_restart_combo_msg"];
        TPKSettingAlert(page, L(@"adblock_restart_title"), L(messages[method]));
    }
}

static TPKSettingsPage *TPKNewSettingsAdblock(void) {
    NSArray *drafts = @[[kProxies[0].addresses() mutableCopy], [kProxies[1].addresses() mutableCopy], [kProxies[2].addresses() mutableCopy]];
    TPKAdblockPage *page = [[TPKAdblockPage alloc] initWithTitle:^{ return L(@"title_adblock"); } sections:^{
        NSArray *methodKeys = @[@"adblock_method_value_disabled", @"adblock_method_value_proxy",
            @"adblock_method_value_local", @"adblock_method_value_combo"];
        TPKSettingRow *method = [[TPKSettingRow alloc] initWithID:@"method" kind:TPKSettingRowKindLink];
        method.title = ^{ return L(@"adblock_cell_title"); };
        method.symbol = @"shield.slash";
        method.action = ^(TPKSettingsPage *page, UITableViewCell *cell) {
            NSUInteger order[] = {0, 2, 1, 3};
            NSArray *choices = @[L(methodKeys[order[0]]), L(methodKeys[order[1]]), L(methodKeys[order[2]]), L(methodKeys[order[3]])];
            NSUInteger current = TPKAdblockConfiguredMethod();
            __weak TPKAdblockPage *weakPage = (TPKAdblockPage *)page;
            TPKSettingSheet(page, cell, L(@"adblock_method_title"), choices,
                current == 1 ? 2 : current == 2 ? 1 : current, ^(NSUInteger i) {
                    ConfigureMethod(weakPage, i == 1 ? 2 : i == 2 ? 1 : i);
                });
        };
        method.detail = ^{ return L(methodKeys[TPKAdblockConfiguredMethod()]); };
        TPKSettingRow *turbo = [TPKSettingRow toggle:@"hide-turbo" titleKey:@"adblock_hide_go_ad_free" symbol:@"rectangle.slash"
            read:^BOOL{ return TPKAdblockHideAdFreeButtonIsEnabled(); }
            write:^(BOOL value) { TPKAdblockSetHideAdFreeButtonEnabled(value); }];
        TPKSettingRow *emote = [TPKSettingRow toggle:@"emote-proxy" titleKey:@"adblock_emote_proxy" symbol:@"globe"
            read:^BOOL{ return TPKEmoteProxyIsEnabled(); } write:^(BOOL value) {
                TPKEmoteProxySetEnabled(value);
                [TPKManager.sharedManager clearAllCaches];
            }];
        emote.changesVisibility = YES;
        emote.afterWrite = ^(TPKSettingsPage *page, UITableViewCell *cell) { [(TPKAdblockPage *)page probeGroup:2]; };
        NSMutableArray *sections = [NSMutableArray arrayWithObject:
            [TPKSettingSection section:@"general" headerKey:@"section_general" rows:@[method, turbo, emote]]];
        if (TPKAdblockConfiguredMethod() == TPKAdblockMethodLocalVaft) {
            TPKSettingRow *note = [[TPKSettingRow alloc] initWithID:@"local-note" kind:TPKSettingRowKindCustom];
            note.customCell = ^UITableViewCell *(TPKSettingsPage *host, UITableView *table, TPKSettingsTheme *theme) {
                UILabel *label = [UILabel new];
                label.text = L(@"adblock_local_no_proxy");
                label.textColor = theme.primaryText;
                label.font = [UIFont systemFontOfSize:15];
                label.numberOfLines = 0;
                UIStackView *stack = [[UIStackView alloc] initWithArrangedSubviews:@[label]];
                stack.axis = UILayoutConstraintAxisVertical;
                UITableViewCell *cell = TPKSettingStackCell(stack, theme, 16, 12);
                cell.selectionStyle = UITableViewCellSelectionStyleNone;
                return cell;
            };
            [sections addObject:[TPKSettingSection section:@"local" headerKey:nil rows:@[note]]];
        }
        for (NSUInteger group = 0; group < 3; group++) if (GroupVisible(group)) [sections addObject:ProxySection(group, drafts[group])];
        return sections;
    }];
    page.drafts = drafts;
    return page;
}

#pragma mark - Settings and favorites import and export

@interface TPKFileReader : NSObject <UIDocumentPickerDelegate>
@property (nonatomic, weak) TPKSettingsPage *page;
@property (nonatomic, copy) void (^consume)(TPKSettingsPage *, NSData *);
@end
@implementation TPKFileReader
- (void)documentPicker:(UIDocumentPickerViewController *)controller didPickDocumentsAtURLs:(NSArray<NSURL *> *)urls {
    NSURL *url = urls.firstObject;
    TPKSettingsPage *page = self.page;
    if (!url || !page) return;
    NSData *data = [NSData dataWithContentsOfURL:url];
    if (data) self.consume(page, data);
    else TPKSettingAlert(page, L(@"alert_error_title"), L(@"error_cant_read_file"));
}
@end

static void TPKPickSettingsFile(TPKSettingsPage *page, NSArray<NSString *> *types, void (^consume)(TPKSettingsPage *, NSData *)) {
    static char readerKey;
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
    UIDocumentPickerViewController *picker = [[UIDocumentPickerViewController alloc]
        initWithDocumentTypes:types inMode:UIDocumentPickerModeImport];
#pragma clang diagnostic pop
    TPKFileReader *reader = [TPKFileReader new];
    reader.page = page;
    reader.consume = consume;
    picker.delegate = reader;
    picker.modalPresentationStyle = UIModalPresentationFormSheet;
    picker.view.tintColor = page.theme.primaryText;
    objc_setAssociatedObject(picker, &readerKey, reader, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    [page presentViewController:picker animated:YES completion:nil];
}

static NSArray *FindFavorites(id node, NSUInteger depth) {
    if (!depth) return nil;
    NSArray *children;
    if ([node isKindOfClass:NSDictionary.class]) {
        id value = node[@"ui.emote_menu.favorites"];
        if ([value isKindOfClass:NSArray.class]) return value;
        children = [node allValues];
    } else if ([node isKindOfClass:NSArray.class]) children = node;
    for (id child in children) {
        NSArray *result = FindFavorites(child, depth - 1);
        if (result) return result;
    }
    return nil;
}

static void TPKImportPCFavorites(TPKSettingsPage *page, NSData *data) {
    id json = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
    if (!json) {
        TPKSettingAlert(page, L(@"alert_invalid_format_title"), L(@"error_invalid_json"));
        return;
    }
    NSArray *raw = [json isKindOfClass:NSArray.class] ? json : FindFavorites(json, 25);
    if (!raw) {
        TPKSettingAlert(page, L(@"alert_unknown_format_title"), L(@"error_missing_favorites_key"));
        return;
    }
    NSMutableOrderedSet *imported = [NSMutableOrderedSet orderedSet];
    NSCharacterSet *whitespace = NSCharacterSet.whitespaceAndNewlineCharacterSet;
    for (id entry in raw) {
        if (![entry isKindOfClass:NSString.class]) continue;
        NSString *text = [entry stringByTrimmingCharactersInSet:whitespace];
        if (text.length <= 4 || ![text.lowercaseString hasPrefix:@"7tv:"]) continue;
        NSString *identifier = [[text substringFromIndex:4] stringByTrimmingCharactersInSet:whitespace];
        if (identifier.length) [imported addObject:identifier];
    }
    if (!imported.count) {
        TPKSettingAlert(page, L(@"alert_no_7tv_favorites_title"), L(@"error_no_favorites_in_file"));
        return;
    }
    TPKEmoteCatalog *catalog = TPKEmoteCatalog.sharedCatalog;
    NSMutableOrderedSet *merged = [NSMutableOrderedSet orderedSetWithArray:catalog.legacyTPKFavoriteIDsSnapshot];
    NSUInteger before = merged.count;
    [merged addObjectsFromArray:imported.array];
    [catalog replaceLegacyTPKFavoriteIDs:merged.array];
    NSUInteger added = merged.count - before;
    TPKSettingAlert(page, [NSString stringWithFormat:L(@"alert_import_success_title_format"), (unsigned long)added],
        [NSString stringWithFormat:L(@"alert_import_success_message_format"), (unsigned long)added, (unsigned long)(imported.count - added)]);
}

static void ExportSettings(TPKSettingsPage *page, UITableViewCell *anchor) {
    NSData *data = TPKSettingsExportData(nil);
    NSURL *url = [[NSURL fileURLWithPath:NSTemporaryDirectory() isDirectory:YES]
        URLByAppendingPathComponent:TPKSettingsExportFileName()];
    if (![data writeToURL:url options:NSDataWritingAtomic error:nil]) {
        TPKSettingAlert(page, L(@"settings_export_failed_title"), L(@"settings_export_failed_message"));
        return;
    }
    UIActivityViewController *activity = [[UIActivityViewController alloc] initWithActivityItems:@[url] applicationActivities:nil];
    activity.view.tintColor = page.theme.primaryText;
    activity.popoverPresentationController.sourceView = anchor;
    activity.popoverPresentationController.sourceRect = anchor.bounds;
    [page presentViewController:activity animated:YES completion:nil];
}

static void ImportSettings(TPKSettingsPage *page, NSData *data) {
    id archive = [NSPropertyListSerialization propertyListWithData:data options:NSPropertyListImmutable format:nil error:nil];
    id values = [archive isKindOfClass:NSDictionary.class] ? archive[@"values"] : nil;
    BOOL legacyOnly = [values isKindOfClass:NSDictionary.class] &&
        (values[@"tpk_favorites"] || values[@"s7tv_favorites"]) &&
        !(values[@"tpk_favorites_v2"] || values[@"s7tv_favorites_v2"]);
    NSUInteger count = TPKSettingsImportData(data, nil);
    if (count == NSNotFound) {
        TPKSettingAlert(page, L(@"settings_import_failed_title"), L(@"settings_import_invalid_file"));
        return;
    }
    TPKManager *manager = TPKManager.sharedManager;
    [manager reloadPreferencesFromDefaults];
    TPKEmoteCatalog *catalog = TPKEmoteCatalog.sharedCatalog;
    if (legacyOnly) {
        NSArray *imported = [NSUserDefaults.standardUserDefaults arrayForKey:@"tpk_favorites"];
        if (imported) [catalog replaceLegacyTPKFavoriteIDs:imported];
    }
    [catalog reloadFavoritesFromDefaults];
    NSNotificationCenter *center = NSNotificationCenter.defaultCenter;
    [center postNotificationName:TPKProviderCatalogDidUpdateNotification object:catalog userInfo:@{@"favorites": @YES}];
    [center postNotificationName:TPKEmoteProviderSettingsDidChangeNotification object:nil];
    TPKChatAppearanceConfig *appearance = TPKChatAppearanceConfig.sharedConfig;
    [appearance reloadFromDefaults];
    [TPKChatEventAppearance reload];
    [center postNotificationName:TPKChatAppearanceConfigDidChangeNotification object:appearance];
    TPKOLEDModeReloadFromDefaults();
    TPKLocalization.shared.currentLanguage = [NSUserDefaults.standardUserDefaults integerForKey:@"tpk_language"] == TPKLanguageFrench
        ? TPKLanguageFrench : TPKLanguageEnglish;
    tpk_setOrientationLockButtonEnabled(tpk_orientationLockButtonEnabled());
    tpk_setAutoOrientationLockMode(tpk_autoOrientationLockMode());
    TPKAdblockRefreshRuntimeSnapshots();
    [page refresh];
    NSString *message = [NSString stringWithFormat:L(@"settings_import_success_message_format"), (unsigned long)count];
    TPKAdblockMethod configured = TPKAdblockConfiguredMethod();
    if (configured != TPKAdblockActiveMethod() && configured <= TPKAdblockMethodProxyPlusLocal) {
        NSArray *restart = @[@"adblock_restart_disabled_msg", @"adblock_restart_proxy_msg",
            @"adblock_restart_local_msg", @"adblock_restart_combo_msg"];
        message = [NSString stringWithFormat:@"%@\n\n%@", message, L(restart[configured])];
    }
    TPKSettingAlert(page, L(@"settings_import_success_title"), message);
}

#pragma mark - Hook diagnostics

static TPKSettingRow *DiagnosticRow(NSString *identifier, NSString *name, NSString *status, UIColor *color, BOOL provider) {
    TPKSettingRow *row = [[TPKSettingRow alloc] initWithID:identifier kind:TPKSettingRowKindCustom];
    row.customCell = ^UITableViewCell *(TPKSettingsPage *page, UITableView *table, TPKSettingsTheme *theme) {
        UITableViewCell *cell = [table dequeueReusableCellWithIdentifier:@"TPKDiagnostic"];
        if (!cell) cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:@"TPKDiagnostic"];
        cell.backgroundColor = theme.card;
        cell.selectionStyle = UITableViewCellSelectionStyleNone;
        cell.textLabel.font = provider ? [UIFont systemFontOfSize:14] : [UIFont monospacedSystemFontOfSize:11 weight:UIFontWeightRegular];
        cell.textLabel.textColor = theme.primaryText;
        cell.textLabel.text = name;
        cell.textLabel.numberOfLines = provider ? 1 : 0;
        cell.detailTextLabel.font = [UIFont systemFontOfSize:13 weight:UIFontWeightMedium];
        cell.detailTextLabel.textColor = color;
        cell.detailTextLabel.text = status;
        cell.detailTextLabel.numberOfLines = 0;
        cell.accessibilityValue = status;
        return cell;
    };
    return row;
}

static UIViewController *Diagnostics(void) {
    TPKSettingsPage *page = TPKNewPage(@"diagnostics_title", ^{
        NSMutableArray *providerRows = [NSMutableArray array];
        for (NSDictionary *item in TPKEmoteProviderDiagnosticItems()) {
            NSString *status = L(@"diagnostics_inactive");
            UIColor *color = UIColor.systemGrayColor;
            NSUInteger count = [item[@"count"] unsignedIntegerValue];
            if ([item[@"enabled"] boolValue]) {
                NSInteger state = [item[@"state"] integerValue];
                if ([item[@"partial"] boolValue]) {
                    status = [NSString stringWithFormat:L(@"diagnostics_api_partial_count"), (long)count];
                    color = UIColor.systemOrangeColor;
                } else if (state == TPKEmoteProviderStateLoaded) {
                    status = [NSString stringWithFormat:L(@"diagnostics_api_ok_count"), (long)count];
                    color = UIColor.systemGreenColor;
                } else if (state == TPKEmoteProviderStateLoading) {
                    status = L(@"diagnostics_api_loading");
                    color = UIColor.systemOrangeColor;
                } else if (state == TPKEmoteProviderStateError) {
                    status = L(@"diagnostics_api_error");
                    id error = item[@"errorMessage"];
                    if ([error isKindOfClass:NSString.class] && [error length])
                        status = [status stringByAppendingFormat:@" · %@", [error substringToIndex:MIN(96, [error length])]];
                    color = UIColor.systemRedColor;
                } else status = L(@"diagnostics_api_not_loaded");
            }
            [providerRows addObject:DiagnosticRow([item[@"provider"] stringValue], item[@"name"], status, color, YES)];
        }
        NSMutableArray *sections = [NSMutableArray arrayWithObject:
            [TPKSettingSection section:@"providers" headerKey:@"diagnostics_group_emote_providers" rows:providerRows]];
        NSArray *items = TPKHookDiagnosticItems();
        NSArray *headers = @[@"diagnostics_group_proxy", @"diagnostics_group_vaft", @"diagnostics_group_twitchplusk"];
        for (NSUInteger group = 0; group < headers.count; group++) {
            NSMutableArray *rows = [NSMutableArray array];
            for (NSDictionary *item in items) {
                if ([item[@"group"] unsignedIntegerValue] != group) continue;
                BOOL applicable = [item[@"applicable"] boolValue], present = [item[@"present"] boolValue];
                NSString *state = L(!applicable ? @"diagnostics_inactive" : present ? @"diagnostics_ok" : @"diagnostics_missing");
                UIColor *color = !applicable ? UIColor.systemGrayColor : present ? UIColor.systemGreenColor : UIColor.systemRedColor;
                [rows addObject:DiagnosticRow(item[@"name"], item[@"name"], state, color, NO)];
            }
            TPKSettingSection *section = [TPKSettingSection section:headers[group] headerKey:headers[group] rows:rows];
            if (group == headers.count - 1) section.footer = ^{ return L(@"diagnostics_footer"); };
            [sections addObject:section];
        }
        return sections;
    });
    [page observeChange:TPKProviderCatalogDidUpdateNotification refreshingRows:@[]];
    [page observeChange:TPKEmoteProviderSettingsDidChangeNotification refreshingRows:@[]];
    return page;
}

#pragma mark - Advanced settings and logs

static TPKSettingRow *ManagerSwitch(NSString *key, NSString *title, NSString *icon) {
    return [TPKSettingRow toggle:key titleKey:title symbol:icon
        read:^{ return [[TPKManager.sharedManager valueForKey:key] boolValue]; }
        write:^(BOOL value) { [TPKManager.sharedManager setValue:@(value) forKey:key]; }];
}

static TPKSettingsPage *TPKNewSettingsAdvanced(void) {
    return [[TPKSettingsPage alloc] initWithTitle:^{ return L(@"title_avance"); } sections:^{
        UIColor *actionTint = [TPKSettingsTheme new].primaryText;
        TPKSettingRow *cache = [TPKSettingRow action:@"cache" titleKey:@"action_clear_cache" symbol:@"trash.circle"
            perform:^(TPKSettingsPage *host, UITableViewCell *cell) {
                __weak TPKSettingsPage *weakPage = host;
                [TPKManager.sharedManager clearAllCachesWithCompletion:^(NSUInteger bytes) {
                    [weakPage refreshRowsWithIDs:@[@"cache"]];
                    NSString *size = [NSByteCountFormatter stringFromByteCount:(long long)bytes
                        countStyle:NSByteCountFormatterCountStyleFile];
                    TPKSettingAlert(weakPage, L(@"alert_cache_cleared_title"),
                        [NSString stringWithFormat:L(@"alert_cache_cleared_message_format"), size]);
                }];
            }];
        cache.detail = ^{
            NSString *size = [NSByteCountFormatter stringFromByteCount:(long long)[TPKURLProtocol sharedEmoteCache].currentDiskUsage
                countStyle:NSByteCountFormatterCountStyleFile];
            NSInteger resolution = MIN(4, MAX(1, TPKChatAppearanceConfig.sharedConfig.emoteImageResolution));
            return [NSString stringWithFormat:L(@"cache_emote_size_format"), size, (long)resolution];
        };
        cache.detailOnTrailingEdge = YES;
        TPKSettingRow *diagnostics = [TPKSettingRow link:@"diagnostics" titleKey:@"diagnostics_title" symbol:@"stethoscope"
            destination:^{ return Diagnostics(); }];
        diagnostics.detail = ^{ return L(@"diagnostics_subtitle"); };
        TPKSettingRow *exportRow = [TPKSettingRow action:@"export" titleKey:@"settings_export" symbol:@"square.and.arrow.up"
            perform:^(TPKSettingsPage *host, UITableViewCell *cell) { ExportSettings(host, cell); }];
        exportRow.detail = ^{ return L(@"settings_export_subtitle"); };
        TPKSettingRow *importRow = [TPKSettingRow action:@"import" titleKey:@"settings_import" symbol:@"square.and.arrow.down"
            perform:^(TPKSettingsPage *host, UITableViewCell *cell) {
                TPKPickSettingsFile(host, @[@"com.apple.property-list", @"public.data"],
                    ^(TPKSettingsPage *presenter, NSData *data) { ImportSettings(presenter, data); });
            }];
        importRow.detail = ^{ return L(@"settings_import_subtitle"); };
        TPKSettingRow *logSwitch = ManagerSwitch(@"logsEnabled", @"switch_enable_logs", @"bolt.fill");
        logSwitch.changesVisibility = YES;
        TPKSettingRow *viewer = [TPKSettingRow link:@"view_logs" titleKey:@"view_logs" symbol:@"doc.text.magnifyingglass"
            destination:^{
                TPKLogsController *page = [TPKLogsController new];
                page.actionTintColor = actionTint;
                return page;
            }];
        viewer.customAccessory = ^UIView *(TPKSettingsPage *host, UITableViewCell *cell) {
            UILabel *count = [UILabel new];
            count.text = [NSString stringWithFormat:@"%lu", (unsigned long)[TPKManager.sharedManager allLogs].count];
            count.font = [UIFont monospacedDigitSystemFontOfSize:13 weight:UIFontWeightRegular];
            count.textColor = host.theme.secondaryText;
            return count;
        };
        TPKSettingRow *console = ManagerSwitch(@"debugLogging", @"switch_logs_console", @"terminal.fill");
        NSMutableArray<TPKSettingRow *> *logRows = [NSMutableArray arrayWithArray:@[viewer, console]];
        NSArray *keys = @[@"logErrors", @"logChat", @"logChannelPoints", @"logTap", @"logChannelResolver", @"logEmoteProxy"];
        NSArray *labels = @[@"log_cat_errors", @"log_cat_chat_custom", @"log_cat_channel_points", @"log_cat_tap",
            @"log_cat_channel_resolver", @"log_cat_emote_proxy"];
        NSArray *symbols = @[@"exclamationmark.triangle.fill", @"hammer.fill", @"gift.fill", @"hand.tap.fill",
            @"arrow.triangle.branch", @"network"];
        for (NSUInteger i = 0; i < keys.count; i++)
            [logRows addObject:ManagerSwitch(keys[i], labels[i], symbols[i])];
        for (TPKSettingRow *row in logRows) row.visible = ^BOOL{ return TPKManager.sharedManager.logsEnabled; };
        [logRows insertObject:logSwitch atIndex:0];
        TPKSettingRow *vaft = [TPKSettingRow toggle:@"vaft-log" titleKey:@"vaft_diag_logging" symbol:@"record.circle"
            read:^BOOL{ return tas_diagnostics_logging_enabled(); }
            write:^(BOOL value) { tas_diagnostics_set_logging_enabled(value); }];
        vaft.destination = ^{ return tas_create_diagnostic_log_viewer_with_tint(actionTint); };
        [logRows addObject:vaft];
        TPKSettingRow *floating = ManagerSwitch(@"showFloatingButton", @"switch_floating_button", @"circle.grid.2x1.fill");
        return @[
            [TPKSettingSection section:@"tools" headerKey:@"section_tools" rows:@[cache, diagnostics]],
            [TPKSettingSection section:@"transfer" headerKey:@"section_settings_backup" rows:@[exportRow, importRow]],
            [TPKSettingSection section:@"options" headerKey:@"section_options" rows:@[floating]],
            [TPKSettingSection section:@"logs" headerKey:@"section_logs" rows:logRows],
        ];
    }];
}

#pragma mark - Favorites

static NSString *const TPKFavoritesAPIBase = @"https://7tv.io/v3";

static NSString *FavoriteID(NSString *key) {
    NSRange separator = [key rangeOfString:@":"];
    return separator.location == NSNotFound ? key : [key substringFromIndex:NSMaxRange(separator)];
}

@interface TPKFavoritesPage : TPKSettingsPage
- (void)resolveNameForKey:(NSString *)key identifier:(NSString *)identifier;
@end
@implementation TPKFavoritesPage {
    NSMutableSet<NSString *> *_requestedNames;
    NSURLSession *_nameSession;
}
- (void)viewDidLoad {
    [super viewDidLoad];
    _requestedNames = [NSMutableSet set];
    NSURLSessionConfiguration *configuration = NSURLSessionConfiguration.ephemeralSessionConfiguration;
    configuration.HTTPMaximumConnectionsPerHost = 4;
    _nameSession = [NSURLSession sessionWithConfiguration:configuration];
    self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc] initWithImage:[UIImage systemImageNamed:@"trash"]
        style:UIBarButtonItemStylePlain target:self action:@selector(clearFavorites:)];
}
- (void)dealloc { [_nameSession invalidateAndCancel]; }
- (void)resolveNameForKey:(NSString *)key identifier:(NSString *)identifier {
    if ([_requestedNames containsObject:key]) return;
    NSString *encoded = [identifier stringByAddingPercentEncodingWithAllowedCharacters:NSCharacterSet.alphanumericCharacterSet];
    if (!encoded.length) return;
    NSURL *url = [NSURL URLWithString:[NSString stringWithFormat:@"%@/emotes/%@", TPKFavoritesAPIBase, encoded]];
    if (!url) return;
    [_requestedNames addObject:key];
    __weak TPKFavoritesPage *weakPage = self;
    [[_nameSession dataTaskWithURL:url completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
        NSInteger status = [response isKindOfClass:NSHTTPURLResponse.class] ? ((NSHTTPURLResponse *)response).statusCode : 0;
        id json = !error && status >= 200 && status < 300 && data.length
            ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
        id name = [json isKindOfClass:NSDictionary.class] ? json[@"name"] : nil;
        if (![name isKindOfClass:NSString.class] || ![name length]) return;
        dispatch_async(dispatch_get_main_queue(), ^{
            TPKFavoritesPage *page = weakPage;
            if (!page || ![[TPKEmoteCatalog.sharedCatalog favoriteKeysSnapshot] containsObject:key]) return;
            NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
            NSMutableDictionary *cache = [[defaults dictionaryForKey:@"tpk_favorite_emote_names"] mutableCopy] ?: [NSMutableDictionary dictionary];
            cache[identifier] = name;
            [defaults setObject:cache forKey:@"tpk_favorite_emote_names"];
            [page refreshRowsWithIDs:@[key]];
        });
    }] resume];
}
- (void)clearFavorites:(UIBarButtonItem *)anchor {
    NSArray *keys = [TPKEmoteCatalog.sharedCatalog favoriteKeysSnapshot];
    if (!keys.count) return;
    UIAlertController *sheet = [UIAlertController alertControllerWithTitle:L(@"alert_clear_favorites_title")
        message:[NSString stringWithFormat:L(@"alert_clear_favorites_message"), (unsigned long)keys.count]
        preferredStyle:UIAlertControllerStyleActionSheet];
    sheet.view.tintColor = self.theme.primaryText;
    __weak TPKFavoritesPage *weakPage = self;
    [sheet addAction:[UIAlertAction actionWithTitle:L(@"common_empty_action") style:UIAlertActionStyleDestructive
        handler:^(UIAlertAction *action) {
            for (NSString *key in keys) [TPKEmoteCatalog.sharedCatalog setFavoriteKey:key favorited:NO];
            [weakPage refresh];
        }]];
    [sheet addAction:[UIAlertAction actionWithTitle:L(@"common_cancel") style:UIAlertActionStyleCancel handler:nil]];
    sheet.popoverPresentationController.barButtonItem = anchor;
    [self presentViewController:sheet animated:YES completion:nil];
}
- (BOOL)tableView:(UITableView *)tableView canEditRowAtIndexPath:(NSIndexPath *)indexPath { return YES; }
- (void)tableView:(UITableView *)tableView commitEditingStyle:(UITableViewCellEditingStyle)style forRowAtIndexPath:(NSIndexPath *)path {
    if (style != UITableViewCellEditingStyleDelete) return;
    NSString *key = [tableView cellForRowAtIndexPath:path].accessibilityIdentifier;
    if (key.length) [TPKEmoteCatalog.sharedCatalog setFavoriteKey:key favorited:NO];
    [self refresh];
}
@end

static UIViewController *TPKNewSettingsFavorites(void) {
    TPKFavoritesPage *page = [[TPKFavoritesPage alloc] initWithTitle:^{ return L(@"title_mes_favoris"); } sections:^{
        TPKEmoteCatalog *catalog = TPKEmoteCatalog.sharedCatalog;
        NSArray *keys = [catalog favoriteKeysSnapshot];
        NSSet *wanted = [NSSet setWithArray:keys];
        NSMutableDictionary *descriptors = [NSMutableDictionary dictionary];
        for (NSInteger provider = TPKEmoteProviderIDTPK; provider <= TPKEmoteProviderIDFFZ; provider++) {
            for (TPKEmoteDescriptor *entry in [catalog allEmotesForProvider:provider]) {
                NSString *key = TPKEmoteFavoriteKey(entry.provider, entry.emoteID);
                if ([wanted containsObject:key]) descriptors[key] = entry;
            }
        }
        for (TPKEmoteDescriptor *entry in [catalog favoriteDescriptorsSnapshot])
            descriptors[TPKEmoteFavoriteKey(entry.provider, entry.emoteID)] = entry;
        NSMutableArray *rows = [NSMutableArray array];
        for (NSString *key in keys) {
            TPKEmoteDescriptor *entry = descriptors[key];
            NSString *identifier = FavoriteID(key);
            NSString *provider = entry.providerName ?: [[key componentsSeparatedByString:@":"].firstObject uppercaseString];
            NSString *shortID = identifier.length > 14 ? [[identifier substringToIndex:14] stringByAppendingString:@"…"] : identifier;
            TPKSettingRow *row = [[TPKSettingRow alloc] initWithID:key kind:TPKSettingRowKindCustom];
            row.height = 52;
            row.customCell = ^UITableViewCell *(TPKSettingsPage *host, UITableView *table, TPKSettingsTheme *theme) {
                UITableViewCell *cell = [table dequeueReusableCellWithIdentifier:@"TPKFavorite"];
                if (!cell) cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:@"TPKFavorite"];
                cell.accessibilityIdentifier = key;
                cell.backgroundColor = theme.card;
                NSDictionary *names = [NSUserDefaults.standardUserDefaults dictionaryForKey:@"tpk_favorite_emote_names"];
                NSString *name = entry.name ?: names[identifier] ?: names[key];
                cell.textLabel.text = name ?: provider;
                BOOL sevenTV = [provider caseInsensitiveCompare:@"7TV"] == NSOrderedSame;
                if (!name.length && sevenTV) [(TPKFavoritesPage *)host resolveNameForKey:key identifier:identifier];
                cell.textLabel.textColor = theme.primaryText;
                cell.textLabel.font = [UIFont systemFontOfSize:15];
                cell.detailTextLabel.text = [NSString stringWithFormat:@"%@ · %@", provider, shortID];
                cell.detailTextLabel.font = [UIFont monospacedSystemFontOfSize:10 weight:UIFontWeightRegular];
                cell.detailTextLabel.textColor = theme.secondaryText;
                cell.imageView.image = nil;
                NSURL *url = [entry imageURLForResolution:1];
                if (!url && sevenTV)
                    url = [NSURL URLWithString:[NSString stringWithFormat:@"https://cdn.7tv.app/emote/%@/1x.webp", identifier]];
                __weak UITableViewCell *weakCell = cell;
                if (url) TPKLoadEmotePreview(url, ^(UIImage *image) {
                    if (!image || ![weakCell.accessibilityIdentifier isEqualToString:key]) return;
                    CGSize size = image.size;
                    CGFloat scale = 32 / MAX(1, MAX(size.width, size.height));
                    CGRect frame = CGRectMake((32 - size.width * scale) / 2, (32 - size.height * scale) / 2,
                        size.width * scale, size.height * scale);
                    UIGraphicsImageRenderer *renderer = [[UIGraphicsImageRenderer alloc] initWithSize:CGSizeMake(32, 32)];
                    weakCell.imageView.image = [renderer imageWithActions:^(UIGraphicsImageRendererContext *context) {
                        [image drawInRect:frame];
                    }];
                    [weakCell setNeedsLayout];
                });
                return cell;
            };
            [rows addObject:row];
        }
        return @[[TPKSettingSection section:@"favorites" headerKey:nil rows:rows]];
    }];
    [page observeChange:TPKFavoritesDidChangeNotification refreshingRows:@[]];
    [page observeChange:TPKProviderCatalogDidUpdateNotification refreshingRows:@[]];
    return page;
}
