#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

FOUNDATION_EXPORT NSNotificationName const TPKNetworkDidBecomeReachableNotification;

void TPKNetworkMonitorStart(void);
BOOL TPKNetworkIsOnline(void);

NSTimeInterval TPKBackoffDelay(NSTimeInterval base, NSUInteger attempt, NSTimeInterval cap);

NS_ASSUME_NONNULL_END
