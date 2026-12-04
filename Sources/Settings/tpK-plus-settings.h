#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

UIViewController *TPKMakePlusSettingsController(void);

typedef NS_ENUM(NSInteger, TPKPlusSection) {
    TPKPlusSectionAccounts = 0,
    TPKPlusSectionChat,
    TPKPlusSectionPlayer,
    TPKPlusSectionAutoClaim,
    TPKPlusSectionBackup,
    TPKPlusSectionHealth,
    TPKPlusSectionCount,
};

// The Accounts / Chat / Player / Auto-claim / Backup / Diagnostics settings. Either a page of their own,
// or some of these sections shown at the end of another settings page: the host gives the first
// section index they take in its table and which sections, then forwards its table calls for them.
@interface TPKPlusSettingsController : UITableViewController
- (instancetype)initEmbeddedInHost:(UITableViewController *)host firstSection:(NSInteger)firstSection
                          sections:(NSArray<NSNumber *> *)sections;
@property (nonatomic, readonly) NSInteger sectionCount;
- (BOOL)ownsSection:(NSInteger)hostSection;
- (NSInteger)rowsInHostSection:(NSInteger)section;
- (UITableViewCell *)cellAtHostPath:(NSIndexPath *)indexPath;
- (UIView *)headerForHostSection:(NSInteger)section;
- (nullable NSString *)footerForHostSection:(NSInteger)section;
- (void)selectHostPath:(NSIndexPath *)indexPath;
- (nullable UISwipeActionsConfiguration *)swipeForHostPath:(NSIndexPath *)indexPath;
- (void)hostWillAppear;
@end
void TPKPresentPlusSettings(UIViewController *presenter);

void TPKSettingsStyleTable(UITableView *tableView);
UIColor *TPKSettingsCellBackground(void);
UITableViewCell *TPKSettingsNavCell(NSString *title, NSString *_Nullable subtitle, NSString *sfName, UIColor *tint);
UITableViewCell *TPKSettingsSwitchCell(NSString *title, NSString *sfName, UIColor *tint, BOOL isOn,
                                       id target, SEL action);
UIView *TPKSettingsSectionHeader(NSString *title);

NS_ASSUME_NONNULL_END
