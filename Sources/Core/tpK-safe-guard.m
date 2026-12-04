#import "Core/tpK-locked-store.h"
#import "Core/tpK-health.h"
#import "Core/tpK-safe-guard.h"
#import "Core/tpK-core-manager.h"

NSString *const TPKGuardFeatureSevenTV = @"7TV";
NSString *const TPKGuardFeatureLiveEvents = @"live events";
NSString *const TPKGuardFeatureModeration = @"moderation lines";
NSString *const TPKGuardFeatureAccounts = @"account switcher";

// After this many caught errors a feature turns itself off until the app restarts.
static const NSUInteger kTPKGuardMaxFailures = 3;

static TPKLockedStore<NSString *, NSNumber *> *tpk_guardFailures(void) {
    static TPKLockedStore *failures;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ failures = [TPKLockedStore new]; });
    return failures;
}

BOOL TPKGuardTripped(NSString *feature) {
    return [[tpk_guardFailures() objectForKey:feature] unsignedIntegerValue] >= kTPKGuardMaxFailures;
}

BOOL TPKGuardRecordException(NSString *feature, NSString *where, NSException *exception) {
    NSUInteger failures = [[tpk_guardFailures() withDictionary:^id(NSMutableDictionary *store) {
        NSNumber *count = @([store[feature] unsignedIntegerValue] + 1);
        store[feature] = count;
        return count;
    }] unsignedIntegerValue];
    BOOL tripped = failures == kTPKGuardMaxFailures;
    TPKHealthReport(TPKHealthSafety, failures >= kTPKGuardMaxFailures ? TPKHealthStatusFailed : TPKHealthStatusWarning,
        [NSString stringWithFormat:@"%@ %@ in %@ (%lu/%lu): %@", feature,
         failures >= kTPKGuardMaxFailures ? @"turned off after errors" : @"error caught", where,
         (unsigned long)failures, (unsigned long)kTPKGuardMaxFailures, exception.reason ?: exception.name]);
    NSString *reason = [NSString stringWithFormat:@"%@: %@", exception.name, exception.reason ?: @"?"];
    dispatch_async(dispatch_get_main_queue(), ^{
        [[TPKManager sharedManager] log:@"[Chat] 🛟 %@ error in %@ (%lu/%lu) — %@",
            feature, where, (unsigned long)failures, (unsigned long)kTPKGuardMaxFailures, reason];
        if (tripped) {
            [[TPKManager sharedManager] log:@"[Chat] 🛟 %@ turned off until the app restarts", feature];
        }
    });
    return tripped;
}

void TPKGuardRun(NSString *feature, NSString *where, NS_NOESCAPE void (^block)(void)) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{ TPKHealthReport(TPKHealthSafety, TPKHealthStatusOK, @"no errors caught"); });
    if (!block || TPKGuardTripped(feature)) return;
    @try {
        block();
    } @catch (NSException *exception) {
        TPKGuardRecordException(feature, where, exception);
    }
}
