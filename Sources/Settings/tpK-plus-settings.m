#import "System/tpK-system-drops-claim.h"
#import "System/tpK-system-channel-player-memory.h"
#import "Core/tpK-self-tests.h"
#import "Settings/tpK-plus-settings.h"
#import "Chat/SevenTV/tpK-7tv-native.h"
#import "Picker/tpK-emote-autocomplete.h"
#import "Chat/PointsShop/tpK-native-points-shop.h"
#import "Core/tpK-health.h"
#import "Core/tpK-feature-flags.h"
#import "System/tpK-system-pad-layout.h"
#import "Localization/tpK-localization-manager.h"
#import "Settings/tpK-settings-autobackup.h"
#import "System/tpK-system-autoclaim.h"
#import "System/tpK-system-account-switcher.h"

static NSString *const kTPKAutoCollectKey = @"TCDBGLiveAutoCollectChannelPoints";

@interface TPKHealthViewController : UITableViewController
@end

@implementation TPKHealthViewController

- (instancetype)init {
    return [super initWithStyle:UITableViewStyleInsetGrouped];
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = L(@"health_title");
    TPKSettingsStyleTable(self.tableView);
    self.tableView.rowHeight = UITableViewAutomaticDimension;
    self.tableView.estimatedRowHeight = 64;
    self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc]
        initWithImage:[UIImage systemImageNamed:@"doc.on.doc"] style:UIBarButtonItemStylePlain
               target:self action:@selector(tpk_copyReport:)];
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(tpk_healthChanged)
                                               name:TPKHealthDidChangeNotification object:nil];
}

- (void)dealloc {
    [NSNotificationCenter.defaultCenter removeObserver:self];
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    [self.tableView reloadData];
}

- (void)tpk_healthChanged {
    if (self.isViewLoaded && self.view.window) [self.tableView reloadData];
}

- (void)tpk_copyReport:(UIBarButtonItem *)sender {
    UIPasteboard.generalPasteboard.string = TPKHealthReportText();
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:L(@"health_copied")
                                                                    message:nil
                                                             preferredStyle:UIAlertControllerStyleAlert];
    [self presentViewController:alert animated:YES completion:^{
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.8 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            [alert dismissViewControllerAnimated:YES completion:nil];
        });
    }];
}

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView { return 2; }

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    return section == 0 ? (NSInteger)TPKHealthSnapshot().count : 1;
}

- (UIView *)tableView:(UITableView *)tableView viewForHeaderInSection:(NSInteger)section {
    return TPKSettingsSectionHeader(section == 0 ? L(@"health_section_checks") : L(@"health_section_tools"));
}

- (CGFloat)tableView:(UITableView *)tableView heightForHeaderInSection:(NSInteger)section { return 36; }

- (NSString *)tableView:(UITableView *)tableView titleForFooterInSection:(NSInteger)section {
    return section == 0 ? L(@"health_footer") : nil;
}

static NSString *tpk_healthAge(NSDate *date) {
    if (!date) return nil;
    NSTimeInterval age = -date.timeIntervalSinceNow;
    if (age < 60) return L(@"health_age_now");
    if (age < 3600) return [NSString stringWithFormat:L(@"health_age_minutes_format"), (long)(age / 60)];
    return [NSString stringWithFormat:L(@"health_age_hours_format"), (long)(age / 3600)];
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    if (indexPath.section == 1) {
        return TPKSettingsNavCell(L(@"health_run_tests"), L(@"health_run_tests_subtitle"),
                                  @"checkmark.seal.fill", UIColor.systemGreenColor);
    }
    NSDictionary *row = TPKHealthSnapshot()[indexPath.row];
    UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:nil];
    cell.backgroundColor = TPKSettingsCellBackground();
    cell.selectionStyle = UITableViewCellSelectionStyleNone;
    cell.textLabel.text = [NSString stringWithFormat:@"%@  %@",
                           TPKHealthSymbol([row[@"status"] integerValue]), row[@"title"]];
    cell.textLabel.textColor = UIColor.whiteColor;
    cell.textLabel.font = [UIFont systemFontOfSize:16 weight:UIFontWeightMedium];
    NSString *age = tpk_healthAge(row[@"date"]);
    cell.detailTextLabel.text = age ? [NSString stringWithFormat:@"%@ · %@", row[@"detail"], age] : row[@"detail"];
    cell.detailTextLabel.textColor = [UIColor colorWithWhite:1.0 alpha:0.55];
    cell.detailTextLabel.numberOfLines = 0;
    return cell;
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    if (indexPath.section == 1) {
        NSString *result = TPKRunSelfTests();
        TPKHealthRefreshSwitches();
        [tableView reloadData];
        UIAlertController *alert = [UIAlertController alertControllerWithTitle:L(@"health_tests_done_title")
                                                                        message:result
                                                                 preferredStyle:UIAlertControllerStyleAlert];
        [alert addAction:[UIAlertAction actionWithTitle:L(@"common_ok") style:UIAlertActionStyleDefault handler:nil]];
        [self presentViewController:alert animated:YES completion:nil];
    }
}

@end

@interface TPKPlusSettingsController ()
@property (nonatomic, copy) NSArray<NSDictionary *> *accounts;
@property (nonatomic, strong) NSCache<NSString *, UIImage *> *avatars;
@property (nonatomic, weak) UITableViewController *host;
@property (nonatomic) NSInteger firstSection;
@property (nonatomic, copy) NSArray<NSNumber *> *shownSections;   // TPKPlusSection values, in host order
@end

@implementation TPKPlusSettingsController

- (instancetype)init {
    return [super initWithStyle:UITableViewStyleInsetGrouped];
}

// Shown inside the main settings page: these sections start at `firstSection` of the host's table.
- (instancetype)initEmbeddedInHost:(UITableViewController *)host firstSection:(NSInteger)firstSection
                          sections:(NSArray<NSNumber *> *)sections {
    if ((self = [super initWithStyle:UITableViewStyleInsetGrouped])) {
        _host = host;
        _firstSection = firstSection;
        _shownSections = [sections copy];
        [self tpk_commonSetup];
    }
    return self;
}

- (void)tpk_commonSetup {
    if (self.avatars) return;
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(tpk_healthChanged)
                                               name:TPKHealthDidChangeNotification object:nil];
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(tpk_accountsChanged)
                                               name:TPKAccountsDidChangeNotification object:nil];
    self.avatars = [NSCache new];
    self.accounts = TPKSavedAccounts();
}

- (NSInteger)sectionCount { return self.host ? (NSInteger)self.shownSections.count : TPKPlusSectionCount; }
- (UITableView *)tpk_table { return self.host ? self.host.tableView : self.tableView; }
- (UIViewController *)tpk_presenter { return self.host ?: self; }
// TPKPlusSection → section of the table on screen (-1 when that section isn't shown there).
- (NSInteger)tpk_tableSection:(NSInteger)section {
    if (!self.host) return section;
    NSUInteger index = [self.shownSections indexOfObject:@(section)];
    return index == NSNotFound ? -1 : self.firstSection + (NSInteger)index;
}
- (NSIndexSet *)tpk_section:(NSInteger)section {
    NSInteger shown = [self tpk_tableSection:section];
    return shown < 0 ? [NSIndexSet indexSet] : [NSIndexSet indexSetWithIndex:(NSUInteger)shown];
}
- (nullable UITableViewCell *)tpk_cellAt:(NSIndexPath *)indexPath {
    NSInteger shown = [self tpk_tableSection:indexPath.section];
    if (shown < 0) return nil;
    return [self.tpk_table cellForRowAtIndexPath:[NSIndexPath indexPathForRow:indexPath.row inSection:shown]];
}

// ── Host side: index paths of the host's table ──
- (BOOL)ownsSection:(NSInteger)hostSection {
    return self.host && hostSection >= self.firstSection && hostSection < self.firstSection + (NSInteger)self.shownSections.count;
}
- (NSInteger)tpk_plusSection:(NSInteger)hostSection { return self.shownSections[(NSUInteger)(hostSection - self.firstSection)].integerValue; }
- (NSIndexPath *)tpk_plusPath:(NSIndexPath *)ip { return [NSIndexPath indexPathForRow:ip.row inSection:[self tpk_plusSection:ip.section]]; }
- (NSInteger)rowsInHostSection:(NSInteger)s { return [self tableView:self.tpk_table numberOfRowsInSection:[self tpk_plusSection:s]]; }
- (UITableViewCell *)cellAtHostPath:(NSIndexPath *)ip { return [self tableView:self.tpk_table cellForRowAtIndexPath:[self tpk_plusPath:ip]]; }
- (UIView *)headerForHostSection:(NSInteger)s { return [self tableView:self.tpk_table viewForHeaderInSection:[self tpk_plusSection:s]]; }
- (nullable NSString *)footerForHostSection:(NSInteger)s { return [self tableView:self.tpk_table titleForFooterInSection:[self tpk_plusSection:s]]; }
- (void)selectHostPath:(NSIndexPath *)ip { [self tableView:self.tpk_table didSelectRowAtIndexPath:[self tpk_plusPath:ip]]; }
- (nullable UISwipeActionsConfiguration *)swipeForHostPath:(NSIndexPath *)ip {
    return [self tableView:self.tpk_table trailingSwipeActionsConfigurationForRowAtIndexPath:[self tpk_plusPath:ip]];
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = L(@"plus_settings_title");
    TPKSettingsStyleTable(self.tableView);
    self.tableView.rowHeight = UITableViewAutomaticDimension;
    self.tableView.estimatedRowHeight = 56;
    if (self.navigationController.viewControllers.firstObject == self) {
        self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc]
            initWithBarButtonSystemItem:UIBarButtonSystemItemClose target:self action:@selector(tpk_close)];
    }
    [self tpk_commonSetup];
}

- (void)hostWillAppear {
    if (![self tpk_currentAccountSaved]) TPKAccountsRefresh();
    self.accounts = TPKSavedAccounts();
}

- (void)dealloc {
    [NSNotificationCenter.defaultCenter removeObserver:self];
}

- (void)tpk_accountsChanged {
    self.accounts = TPKSavedAccounts();
    UITableView *table = self.host ? (self.host.isViewLoaded ? self.host.tableView : nil) : (self.isViewLoaded ? self.tableView : nil);
    [table reloadSections:[self tpk_section:TPKPlusSectionAccounts] withRowAnimation:UITableViewRowAnimationNone];
}

- (void)tpk_close {
    [self dismissViewControllerAnimated:YES completion:nil];
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    if (![self tpk_currentAccountSaved]) TPKAccountsRefresh();
    self.accounts = TPKSavedAccounts();
    [self.tableView reloadData];
}

- (void)tpk_healthChanged {
    UIViewController *shown = self.tpk_presenter;
    if (!shown.isViewLoaded || !shown.view.window) return;
    [self.tpk_table reloadSections:[self tpk_section:TPKPlusSectionHealth] withRowAnimation:UITableViewRowAnimationNone];
}

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView { return TPKPlusSectionCount; }

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    switch (section) {
        case TPKPlusSectionAccounts: return (NSInteger)[self tpk_accountRowCount] + 1;
        case TPKPlusSectionChat: return UIDevice.currentDevice.userInterfaceIdiom == UIUserInterfaceIdiomPad ? 4 : 3;
        case TPKPlusSectionPlayer: return 2;
        case TPKPlusSectionAutoClaim: return 2;
        case TPKPlusSectionBackup: return 1;
        case TPKPlusSectionHealth: return 1;
        default: return 0;
    }
}

- (UIView *)tableView:(UITableView *)tableView viewForHeaderInSection:(NSInteger)section {
    NSString *key = @[@"plus_section_accounts", @"plus_section_chat", @"plus_section_player", @"plus_section_autoclaim",
                      @"plus_section_backup", @"plus_section_health"][section];
    return TPKSettingsSectionHeader(L(key));
}

- (CGFloat)tableView:(UITableView *)tableView heightForHeaderInSection:(NSInteger)section { return 36; }

- (NSString *)tableView:(UITableView *)tableView titleForFooterInSection:(NSInteger)section {
    switch (section) {
        case TPKPlusSectionAccounts: return L(@"plus_footer_accounts");
        case TPKPlusSectionPlayer: return L(@"plus_footer_player");
        case TPKPlusSectionAutoClaim: return L(@"plus_footer_autoclaim");
        case TPKPlusSectionBackup: return L(@"plus_footer_backup");
        case TPKPlusSectionHealth: return [NSString stringWithFormat:L(@"plus_footer_build"), @TPK_BUILD_VERSION];
        default: return nil;
    }
}

static NSString *tpk_plusHealthSummary(void) {
    NSUInteger ok = 0, warn = 0, failed = 0;
    for (NSDictionary *row in TPKHealthSnapshot()) {
        switch ([row[@"status"] integerValue]) {
            case TPKHealthStatusOK: ok++; break;
            case TPKHealthStatusWarning: warn++; break;
            case TPKHealthStatusFailed: failed++; break;
            default: break;
        }
    }
    return [NSString stringWithFormat:L(@"health_summary_format"), (unsigned long)ok,
            (unsigned long)warn, (unsigned long)failed];
}

// ── Accounts ────────────────────────────────────────────────

- (BOOL)tpk_currentAccountSaved {
    for (NSDictionary *account in self.accounts) {
        if ([account[@"current"] boolValue]) return YES;
    }
    return NO;
}

// Saved accounts, plus a "reading…" row while the logged-in one isn't saved yet.
- (NSUInteger)tpk_accountRowCount {
    BOOL pending = TPKAccountIsLoggedIn() && ![self tpk_currentAccountSaved];
    return self.accounts.count + (pending ? 1 : 0);
}

- (nullable NSDictionary *)tpk_accountAtRow:(NSInteger)row {
    return row < (NSInteger)self.accounts.count ? self.accounts[(NSUInteger)row] : nil;
}

- (UIImage *)tpk_avatarForAccount:(NSDictionary *)account {
    NSString *url = account[@"avatar"];
    UIImage *cached = url.length ? [self.avatars objectForKey:url] : nil;
    if (cached) return cached;
    NSURL *link = url.length ? [NSURL URLWithString:url] : nil;
    if (link) {
        __weak typeof(self) weakSelf = self;
        [[NSURLSession.sharedSession dataTaskWithURL:link
                                   completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
            UIImage *image = data ? [UIImage imageWithData:data] : nil;
            if (!image) return;
            UIGraphicsImageRenderer *renderer = [[UIGraphicsImageRenderer alloc] initWithSize:CGSizeMake(30, 30)];
            UIImage *round = [renderer imageWithActions:^(__unused UIGraphicsImageRendererContext *ctx) {
                [[UIBezierPath bezierPathWithOvalInRect:CGRectMake(0, 0, 30, 30)] addClip];
                [image drawInRect:CGRectMake(0, 0, 30, 30)];
            }];
            dispatch_async(dispatch_get_main_queue(), ^{
                typeof(self) strongSelf = weakSelf;
                if (!strongSelf) return;
                [strongSelf.avatars setObject:round forKey:url];
                UIViewController *shown = strongSelf.tpk_presenter;
                if (shown.isViewLoaded)
                    [strongSelf.tpk_table reloadSections:[strongSelf tpk_section:TPKPlusSectionAccounts]
                                        withRowAnimation:UITableViewRowAnimationNone];
            });
        }] resume];
    }
    return [UIImage systemImageNamed:@"person.crop.circle.fill"];
}

// Same layout as the other rows here (icon centred 27 pt in, text from 52 pt, 17 pt title, 12 pt grey
// subtitle), with a round avatar in place of the icon, so names line up with "Add another account".
static UITableViewCell *tpk_accountRow(NSString *title, NSString *subtitle, UIImage *image, BOOL avatar) {
    UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:nil];
    cell.backgroundColor = TPKSettingsCellBackground();
    cell.selectedBackgroundView = [UIView new];
    cell.selectedBackgroundView.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.06];
    cell.tintColor = UIColor.systemPurpleColor;
    UIView *content = cell.contentView;

    CGFloat side = avatar ? 30.0 : 22.0;
    UIImageView *icon = [[UIImageView alloc] initWithImage:image];
    icon.tintColor = UIColor.grayColor;
    icon.contentMode = avatar ? UIViewContentModeScaleAspectFill : UIViewContentModeScaleAspectFit;
    icon.clipsToBounds = YES;
    icon.layer.cornerRadius = avatar ? side / 2.0 : 0.0;
    icon.translatesAutoresizingMaskIntoConstraints = NO;
    [content addSubview:icon];

    UILabel *titleLabel = [UILabel new];
    titleLabel.text = title;
    titleLabel.font = [UIFont systemFontOfSize:17 weight:UIFontWeightRegular];
    titleLabel.textColor = UIColor.whiteColor;
    UILabel *subtitleLabel = [UILabel new];
    subtitleLabel.text = subtitle;
    subtitleLabel.font = [UIFont systemFontOfSize:12 weight:UIFontWeightRegular];
    subtitleLabel.textColor = [UIColor colorWithWhite:0.55 alpha:1.0];
    subtitleLabel.numberOfLines = 0;
    UIStackView *stack = [[UIStackView alloc] initWithArrangedSubviews:@[titleLabel, subtitleLabel]];
    stack.axis = UILayoutConstraintAxisVertical;
    stack.spacing = 2.0;
    stack.alignment = UIStackViewAlignmentLeading;
    stack.translatesAutoresizingMaskIntoConstraints = NO;
    [content addSubview:stack];

    [NSLayoutConstraint activateConstraints:@[
        [icon.centerXAnchor constraintEqualToAnchor:content.leadingAnchor constant:27.0],
        [icon.centerYAnchor constraintEqualToAnchor:content.centerYAnchor],
        [icon.widthAnchor constraintEqualToConstant:side],
        [icon.heightAnchor constraintEqualToConstant:side],
        [icon.topAnchor constraintGreaterThanOrEqualToAnchor:content.topAnchor constant:6.0],
        [stack.leadingAnchor constraintEqualToAnchor:content.leadingAnchor constant:52.0],
        [stack.trailingAnchor constraintLessThanOrEqualToAnchor:content.trailingAnchor constant:-8.0],
        [stack.centerYAnchor constraintEqualToAnchor:content.centerYAnchor],
        [stack.topAnchor constraintGreaterThanOrEqualToAnchor:content.topAnchor constant:8.0],
        [stack.bottomAnchor constraintLessThanOrEqualToAnchor:content.bottomAnchor constant:-8.0],
    ]];
    return cell;
}

- (UITableViewCell *)tpk_accountCellForRow:(NSInteger)row {
    if (row == (NSInteger)[self tpk_accountRowCount]) {
        return TPKSettingsNavCell(L(@"accounts_add"), L(@"accounts_add_subtitle"), @"person.badge.plus",
                                  UIColor.systemPurpleColor);
    }
    NSDictionary *account = [self tpk_accountAtRow:row];
    if (!account) {
        UITableViewCell *cell = tpk_accountRow(L(@"accounts_current"), TPKAccountProblem() ?: L(@"accounts_loading"),
                                               [UIImage systemImageNamed:@"person.crop.circle"], NO);
        cell.selectionStyle = UITableViewCellSelectionStyleNone;
        return cell;
    }
    BOOL current = [account[@"current"] boolValue];
    NSString *saved = [NSDateFormatter localizedStringFromDate:account[@"savedAt"]
                                                     dateStyle:NSDateFormatterShortStyle
                                                     timeStyle:NSDateFormatterNoStyle];
    BOOL notify = [account[@"notify"] boolValue];
    NSString *subtitle = current ? L(@"accounts_current")
        : [NSString stringWithFormat:@"%@ · %@", [NSString stringWithFormat:L(@"accounts_saved_format"), saved],
           L(notify ? @"accounts_notify_on" : @"accounts_notify_off")];
    UITableViewCell *cell = tpk_accountRow(account[@"name"], subtitle, [self tpk_avatarForAccount:account], YES);
    cell.accessoryType = current ? UITableViewCellAccessoryCheckmark : UITableViewCellAccessoryNone;
    if (!current) {
        // Notifications for an account that isn't in use: off by default, so only the active one rings.
        UISwitch *toggle = [UISwitch new];
        toggle.on = notify;
        toggle.onTintColor = UIColor.systemPurpleColor;
        toggle.accessibilityLabel = L(@"accounts_notify_label");
        toggle.accessibilityIdentifier = account[@"id"];
        [toggle addTarget:self action:@selector(tpk_toggleAccountNotifications:)
         forControlEvents:UIControlEventValueChanged];
        cell.accessoryView = toggle;
    }
    cell.selectionStyle = current ? UITableViewCellSelectionStyleNone : UITableViewCellSelectionStyleDefault;
    return cell;
}

- (void)tpk_toggleAccountNotifications:(UISwitch *)toggle {
    if (toggle.accessibilityIdentifier.length) TPKAccountSetNotifications(toggle.accessibilityIdentifier, toggle.on);
}

- (void)tpk_showAccountError:(nullable NSString *)reason {
    NSString *key = [@"accounts_error_" stringByAppendingString:reason ?: @"not_found"];
    NSString *message = L(key);
    if ([message isEqualToString:key]) message = L(@"accounts_error_not_found");
    // When the current account couldn't be looked up, the reason is more useful than "still reading".
    if (([reason isEqualToString:@"loading"] || [reason isEqualToString:@"mixed"]) && TPKAccountProblem().length) {
        message = TPKAccountProblem();
    }
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:L(@"accounts_error_title")
                                                                    message:message
                                                             preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:L(@"common_ok") style:UIAlertActionStyleDefault handler:nil]];
    [self.tpk_presenter presentViewController:alert animated:YES completion:nil];
}

- (void)tpk_confirmTitle:(NSString *)title message:(NSString *)message button:(NSString *)button
                  action:(BOOL (^)(NSString *_Nullable *_Nullable reason))action {
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:title message:message
                                                             preferredStyle:UIAlertControllerStyleAlert];
    __weak typeof(self) weakSelf = self;
    [alert addAction:[UIAlertAction actionWithTitle:L(@"common_cancel") style:UIAlertActionStyleCancel handler:nil]];
    [alert addAction:[UIAlertAction actionWithTitle:button style:UIAlertActionStyleDefault
                                            handler:^(__unused UIAlertAction *a) {
        NSString *reason = nil;
        if (action(&reason)) {
            TPKAccountsCloseTwitch();
        } else if (![reason isEqualToString:@"already"]) {
            [weakSelf tpk_showAccountError:reason];
        }
    }]];
    [self.tpk_presenter presentViewController:alert animated:YES completion:nil];
}

- (void)tpk_didSelectAccountRow:(NSInteger)row {
    if (row == (NSInteger)[self tpk_accountRowCount]) {
        [self tpk_confirmTitle:L(@"accounts_add_title") message:L(@"accounts_add_message")
                        button:L(@"accounts_add_button")
                        action:^BOOL(NSString **reason) { return TPKPrepareAddAccount(reason); }];
        return;
    }
    NSDictionary *account = [self tpk_accountAtRow:row];
    if (!account || [account[@"current"] boolValue]) return;
    NSString *accountID = account[@"id"];
    [self tpk_confirmTitle:[NSString stringWithFormat:L(@"accounts_switch_title_format"), account[@"name"]]
                   message:L(@"accounts_switch_message")
                    button:L(@"accounts_switch_button")
                    action:^BOOL(NSString **reason) { return TPKSwitchToAccount(accountID, reason); }];
}

- (UISwipeActionsConfiguration *)tableView:(UITableView *)tableView
    trailingSwipeActionsConfigurationForRowAtIndexPath:(NSIndexPath *)indexPath {
    if (indexPath.section != TPKPlusSectionAccounts) return nil;
    NSDictionary *account = [self tpk_accountAtRow:indexPath.row];
    if (!account || [account[@"current"] boolValue]) return nil;
    NSString *accountID = account[@"id"];
    UIContextualAction *forget = [UIContextualAction
        contextualActionWithStyle:UIContextualActionStyleDestructive title:L(@"accounts_forget")
                          handler:^(__unused UIContextualAction *a, __unused UIView *v, void (^done)(BOOL)) {
        TPKForgetAccount(accountID);
        done(YES);
    }];
    return [UISwipeActionsConfiguration configurationWithActions:@[forget]];
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    switch (indexPath.section) {
        case TPKPlusSectionAccounts:
            return [self tpk_accountCellForRow:indexPath.row];
        case TPKPlusSectionChat:
            if (indexPath.row == 3)
                return TPKSettingsNavCell(L(@"points_shop_layout"), TPKPointsShopLayoutName(TPKPointsShopCurrentLayout()),
                                          @"square.grid.3x2.fill", UIColor.systemOrangeColor);
            if (indexPath.row == 1)
                return TPKSettingsNavCell(L(@"stv_paint_style"), TPKSevenTVNativePaintStyleName(TPKSevenTVNativePaintStyle()),
                                          @"wand.and.stars", UIColor.systemPinkColor);
            if (indexPath.row == 2)
                return TPKSettingsSwitchCell(L(@"plus_emote_autocomplete"), @"text.magnifyingglass", UIColor.systemPurpleColor,
                                             TPKEmoteAutocompleteEnabled(), self, @selector(tpk_toggleAutocomplete:));
            return TPKSettingsSwitchCell(L(@"stv_cosmetics_label"), @"paintpalette.fill", UIColor.systemTealColor,
                                         TPKSevenTVNativeEnabled(), self, @selector(tpk_toggleSevenTV:));
        case TPKPlusSectionPlayer:
            if (indexPath.row == 1) {
                return TPKSettingsSwitchCell(L(@"pad_full_width_label"), @"arrow.left.and.right.square",
                                             UIColor.systemTealColor, TPKPadFullWidthPagesEnabled(), self,
                                             @selector(tpk_toggleFullWidthPages:));
            }
            return TPKSettingsSwitchCell(L(@"channel_player_memory_label"), @"slider.horizontal.3",
                                         UIColor.systemOrangeColor, TPKChannelPlayerMemoryEnabled(), self,
                                         @selector(tpk_togglePlayerMemory:));
        case TPKPlusSectionAutoClaim:
            if (indexPath.row == 0) {
                return TPKSettingsSwitchCell(L(@"plus_autoclaim_points_label"), @"gift.fill", UIColor.systemPurpleColor,
                                             TPKFlag(kTPKAutoCollectKey, YES), self, @selector(tpk_togglePoints:));
            }
            return TPKSettingsSwitchCell(L(@"autoclaim_drops_label"), @"shippingbox.fill", UIColor.systemGreenColor,
                                         TPKDropsAutoClaimEnabled(), self, @selector(tpk_toggleDrops:));
        case TPKPlusSectionBackup:
            return TPKSettingsSwitchCell(L(@"settings_autobackup_label"), @"externaldrive.fill.badge.icloud",
                                         UIColor.systemBlueColor, TPKSettingsAutoBackupEnabled(), self,
                                         @selector(tpk_toggleBackup:));
        case TPKPlusSectionHealth:
        default:
            return TPKSettingsNavCell(L(@"health_title"), tpk_plusHealthSummary(), @"stethoscope",
                                      UIColor.systemRedColor);
    }
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    if (!self.host) [tableView deselectRowAtIndexPath:indexPath animated:YES];   // the host deselects its own row
    if (indexPath.section == TPKPlusSectionAccounts) {
        [self tpk_didSelectAccountRow:indexPath.row];
    } else if (indexPath.section == TPKPlusSectionHealth) {
        [self.tpk_presenter.navigationController pushViewController:[TPKHealthViewController new] animated:YES];
    } else if (indexPath.section == TPKPlusSectionChat && indexPath.row == 3) {
        [self tpk_pickPointsShopLayoutFrom:[self tpk_cellAt:indexPath]];
    } else if (indexPath.section == TPKPlusSectionChat && indexPath.row == 1) {
        [self tpk_pickPaintStyleFrom:[self tpk_cellAt:indexPath]];
    }
}

- (void)tpk_pickPaintStyleFrom:(UITableViewCell *)cell {
    UIAlertController *sheet = [UIAlertController alertControllerWithTitle:L(@"stv_paint_style")
                                                                   message:L(@"stv_paint_style_hint")
                                                            preferredStyle:UIAlertControllerStyleActionSheet];
    TPKSevenTVPaintStyle current = TPKSevenTVNativePaintStyle();
    __weak typeof(self) weakSelf = self;
    for (NSNumber *value in @[@(TPKSevenTVPaintStyleFull), @(TPKSevenTVPaintStyleNoGlow), @(TPKSevenTVPaintStyleOff)]) {
        TPKSevenTVPaintStyle style = (TPKSevenTVPaintStyle)value.integerValue;
        NSString *title = TPKSevenTVNativePaintStyleName(style);
        if (style == current) title = [@"✓ " stringByAppendingString:title];
        [sheet addAction:[UIAlertAction actionWithTitle:title style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
            TPKSevenTVNativeSetPaintStyle(style);
            [weakSelf.tpk_table reloadData];
        }]];
    }
    [sheet addAction:[UIAlertAction actionWithTitle:L(@"common_cancel") style:UIAlertActionStyleCancel handler:nil]];
    sheet.popoverPresentationController.sourceView = cell ?: self.tpk_presenter.view;
    sheet.popoverPresentationController.sourceRect = cell ? cell.bounds : self.tpk_presenter.view.bounds;
    [self.tpk_presenter presentViewController:sheet animated:YES completion:nil];
}

- (void)tpk_pickPointsShopLayoutFrom:(UITableViewCell *)cell {
    UIAlertController *sheet = [UIAlertController alertControllerWithTitle:L(@"points_shop_layout")
                                                                   message:L(@"points_shop_layout_hint")
                                                            preferredStyle:UIAlertControllerStyleActionSheet];
    TPKPointsShopLayout current = TPKPointsShopCurrentLayout();
    __weak typeof(self) weakSelf = self;
    for (NSNumber *value in @[@(TPKPointsShopLayoutTwitch), @(TPKPointsShopLayoutChatWidth)]) {
        TPKPointsShopLayout layout = (TPKPointsShopLayout)value.integerValue;
        NSString *title = TPKPointsShopLayoutName(layout);
        if (layout == current) title = [@"✓ " stringByAppendingString:title];
        [sheet addAction:[UIAlertAction actionWithTitle:title style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
            TPKPointsShopSetLayout(layout);
            [weakSelf.tpk_table reloadData];
        }]];
    }
    [sheet addAction:[UIAlertAction actionWithTitle:L(@"common_cancel") style:UIAlertActionStyleCancel handler:nil]];
    sheet.popoverPresentationController.sourceView = cell ?: self.tpk_presenter.view;
    sheet.popoverPresentationController.sourceRect = cell ? cell.bounds : self.tpk_presenter.view.bounds;
    [self.tpk_presenter presentViewController:sheet animated:YES completion:nil];
}

- (void)tpk_toggleSevenTV:(UISwitch *)sw { TPKSevenTVNativeSetEnabled(sw.on); }
- (void)tpk_toggleAutocomplete:(UISwitch *)sw { TPKEmoteAutocompleteSetEnabled(sw.on); }
- (void)tpk_togglePlayerMemory:(UISwitch *)sw { TPKChannelPlayerMemorySetEnabled(sw.on); TPKHealthRefreshSwitches(); }
- (void)tpk_toggleFullWidthPages:(UISwitch *)sw { TPKPadSetFullWidthPages(sw.on); }
- (void)tpk_toggleDrops:(UISwitch *)sw { TPKDropsAutoClaimSetEnabled(sw.on); TPKHealthRefreshSwitches(); }
- (void)tpk_toggleBackup:(UISwitch *)sw { TPKSettingsAutoBackupSetEnabled(sw.on); }
- (void)tpk_togglePoints:(UISwitch *)sw {
    TPKSetFlag(kTPKAutoCollectKey, sw.on);
    TPKHealthRefreshSwitches();
}

@end

UIViewController *TPKMakePlusSettingsController(void) {
    return [TPKPlusSettingsController new];
}

void TPKPresentPlusSettings(UIViewController *presenter) {
    UINavigationController *nav = [[UINavigationController alloc]
        initWithRootViewController:[TPKPlusSettingsController new]];
    nav.modalPresentationStyle = UIModalPresentationFormSheet;
    nav.overrideUserInterfaceStyle = UIUserInterfaceStyleDark;
    [presenter presentViewController:nav animated:YES completion:nil];
}
