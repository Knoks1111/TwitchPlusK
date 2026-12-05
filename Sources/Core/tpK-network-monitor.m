#import "Core/tpK-health.h"
#import "Core/tpK-network-monitor.h"
#import <Network/Network.h>
#import <stdatomic.h>

NSNotificationName const TPKNetworkDidBecomeReachableNotification = @"TPKNetworkDidBecomeReachableNotification";

@interface TPKNetworkMonitor : NSObject
+ (instancetype)shared;
- (void)start;
- (BOOL)isOnline;
@end

@implementation TPKNetworkMonitor {
    atomic_bool _online;
    nw_path_monitor_t _monitor;
}

+ (instancetype)shared {
    static TPKNetworkMonitor *monitor;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ monitor = [TPKNetworkMonitor new]; });
    return monitor;
}

- (instancetype)init {
    self = [super init];
    // Optimistic until the first path update arrives.
    if (self) atomic_init(&_online, true);
    return self;
}

- (void)start {
    if (_monitor) return;
    _monitor = nw_path_monitor_create();
    nw_path_monitor_set_queue(_monitor, dispatch_queue_create("tpk.network.monitor", DISPATCH_QUEUE_SERIAL));
    __weak typeof(self) weakSelf = self;
    nw_path_monitor_set_update_handler(_monitor, ^(nw_path_t path) {
        [weakSelf pathChanged:nw_path_get_status(path) == nw_path_status_satisfied];
    });
    nw_path_monitor_start(_monitor);
}

- (void)pathChanged:(BOOL)online {
    bool was = atomic_exchange(&_online, online);
    TPKHealthReport(TPKHealthNetwork, online ? TPKHealthStatusOK : TPKHealthStatusWarning,
                    online ? @"online" : @"offline — connections paused until the network is back");
    if (online && !was) {
        [NSNotificationCenter.defaultCenter postNotificationName:TPKNetworkDidBecomeReachableNotification object:nil];
    }
}

- (BOOL)isOnline {
    return atomic_load(&_online);
}

@end

void TPKNetworkMonitorStart(void) {
    dispatch_async(dispatch_get_main_queue(), ^{ [[TPKNetworkMonitor shared] start]; });
}

BOOL TPKNetworkIsOnline(void) {
    return [[TPKNetworkMonitor shared] isOnline];
}

NSTimeInterval TPKBackoffDelay(NSTimeInterval base, NSUInteger attempt, NSTimeInterval cap) {
    double delay = MIN(cap, base * pow(2.0, (double)MIN(attempt, (NSUInteger)16)));
    double jitter = 0.8 + 0.4 * ((double)arc4random_uniform(1000) / 1000.0);
    return MAX(1.0, delay * jitter);
}
