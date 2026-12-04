#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

typedef NS_ENUM(NSInteger, TPKHealthStatus) {
    TPKHealthStatusUnknown = 0,
    TPKHealthStatusOK,
    TPKHealthStatusWarning,
    TPKHealthStatusFailed,
    TPKHealthStatusOff,
};

FOUNDATION_EXPORT NSString *const TPKHealthNetwork;
FOUNDATION_EXPORT NSString *const TPKHealthSelfTests;
FOUNDATION_EXPORT NSString *const TPKHealthPlayer;
FOUNDATION_EXPORT NSString *const TPKHealthStreamStart;
FOUNDATION_EXPORT NSString *const TPKHealthAdblockProxies;
FOUNDATION_EXPORT NSString *const TPKHealthQualityMemory;
FOUNDATION_EXPORT NSString *const TPKHealthAutoClaim;
FOUNDATION_EXPORT NSString *const TPKHealthDrops;
FOUNDATION_EXPORT NSString *const TPKHealthPinned;
FOUNDATION_EXPORT NSString *const TPKHealthLiveEvents;
FOUNDATION_EXPORT NSString *const TPKHealthSevenTV;
FOUNDATION_EXPORT NSString *const TPKHealthSevenTVLookup;
FOUNDATION_EXPORT NSString *const TPKHealthStreamerAvatar;
FOUNDATION_EXPORT NSString *const TPKHealthUpdatePrompt;
FOUNDATION_EXPORT NSString *const TPKHealthSafety;
FOUNDATION_EXPORT NSString *const TPKHealthSettingsBackup;
FOUNDATION_EXPORT NSString *const TPKHealthAccounts;

FOUNDATION_EXPORT NSNotificationName const TPKHealthDidChangeNotification;

void TPKHealthReport(NSString *check, TPKHealthStatus status, NSString *detail);

NSArray<NSDictionary *> *TPKHealthSnapshot(void);

NSString *TPKHealthSymbol(TPKHealthStatus status);

NSString *TPKHealthReportText(void);

NS_ASSUME_NONNULL_END
