#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

FOUNDATION_EXPORT NSString *const TPKGuardFeatureSevenTV;
FOUNDATION_EXPORT NSString *const TPKGuardFeatureLiveEvents;
FOUNDATION_EXPORT NSString *const TPKGuardFeatureModeration;
FOUNDATION_EXPORT NSString *const TPKGuardFeatureAccounts;

BOOL TPKGuardTripped(NSString *feature);

BOOL TPKGuardRecordException(NSString *feature, NSString *where, NSException *exception);

void TPKGuardRun(NSString *feature, NSString *where, NS_NOESCAPE void (^block)(void));

NS_ASSUME_NONNULL_END
