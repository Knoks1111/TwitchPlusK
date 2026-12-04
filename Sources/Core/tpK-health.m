#import "Core/tpK-locked-store.h"
#import "Core/tpK-health.h"
#import "Localization/tpK-localization-manager.h"

NSString *const TPKHealthNetwork = @"network";
NSString *const TPKHealthSelfTests = @"self_tests";
NSString *const TPKHealthPlayer = @"player";
NSString *const TPKHealthStreamStart = @"stream_start";
NSString *const TPKHealthAdblockProxies = @"adblock_proxies";
NSString *const TPKHealthQualityMemory = @"quality_memory";
NSString *const TPKHealthAutoClaim = @"autoclaim";
NSString *const TPKHealthDrops = @"drops";
NSString *const TPKHealthPinned = @"pinned";
NSString *const TPKHealthLiveEvents = @"live_events";
NSString *const TPKHealthSevenTV = @"seventv";
NSString *const TPKHealthSevenTVLookup = @"seventv_lookup";
NSString *const TPKHealthStreamerAvatar = @"streamer_avatar";
NSString *const TPKHealthUpdatePrompt = @"update_prompt";
NSString *const TPKHealthSafety = @"safety";
NSString *const TPKHealthSettingsBackup = @"settings_backup";
NSString *const TPKHealthAccounts = @"accounts";

NSNotificationName const TPKHealthDidChangeNotification = @"TPKHealthDidChangeNotification";

static TPKLockedStore<NSString *, NSDictionary *> *tpk_healthStore(void) {
    static TPKLockedStore *store;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ store = [TPKLockedStore new]; });
    return store;
}

static NSArray<NSString *> *tpk_healthOrder(void) {
    return @[TPKHealthNetwork, TPKHealthSelfTests, TPKHealthPlayer, TPKHealthStreamStart, TPKHealthAdblockProxies, TPKHealthQualityMemory,
             TPKHealthAutoClaim, TPKHealthDrops, TPKHealthSevenTV, TPKHealthSevenTVLookup,
             TPKHealthUpdatePrompt, TPKHealthSettingsBackup, TPKHealthAccounts, TPKHealthSafety];
}

static NSString *tpk_healthTitle(NSString *check) {
    return L([@"health_title_" stringByAppendingString:check]);
}

void TPKHealthReport(NSString *check, TPKHealthStatus status, NSString *detail) {
    if (!check.length) return;
    NSDictionary *entry = @{@"status": @(status), @"detail": detail ?: @"", @"date": [NSDate date]};
    BOOL same = [[tpk_healthStore() withDictionary:^id(NSMutableDictionary *store) {
        NSDictionary *previous = store[check];
        store[check] = entry;
        return @(previous && [previous[@"status"] isEqual:entry[@"status"]] &&
                 [previous[@"detail"] isEqualToString:entry[@"detail"]]);
    }] boolValue];
    if (same) return;
    dispatch_async(dispatch_get_main_queue(), ^{
        [NSNotificationCenter.defaultCenter postNotificationName:TPKHealthDidChangeNotification object:nil];
    });
}

NSArray<NSDictionary *> *TPKHealthSnapshot(void) {
    NSDictionary *health = [tpk_healthStore() snapshot];
    NSMutableArray *rows = [NSMutableArray array];
    for (NSString *check in tpk_healthOrder()) {
        NSDictionary *entry = health[check];
        NSMutableDictionary *row = [@{@"id": check, @"title": tpk_healthTitle(check),
                                      @"status": entry[@"status"] ?: @(TPKHealthStatusUnknown),
                                      @"detail": entry[@"detail"] ?: L(@"health_not_seen")} mutableCopy];
        if (entry[@"date"]) row[@"date"] = entry[@"date"];
        [rows addObject:row];
    }
    return rows;
}

static NSString *tpk_healthSymbol(TPKHealthStatus status) {
    switch (status) {
        case TPKHealthStatusOK: return @"🟢";
        case TPKHealthStatusWarning: return @"🟡";
        case TPKHealthStatusFailed: return @"🔴";
        case TPKHealthStatusOff: return @"⚫️";
        default: return @"⚪️";
    }
}

NSString *TPKHealthReportText(void) {
    NSMutableString *text = [NSMutableString stringWithFormat:@"TwitchPlusK health check — version %@\n",
                                                              @TPK_BUILD_VERSION];
    NSDictionary *info = NSBundle.mainBundle.infoDictionary;
    [text appendFormat:@"Twitch %@ (%@)\n\n", info[@"CFBundleShortVersionString"] ?: @"?",
                       info[@"CFBundleVersion"] ?: @"?"];
    NSDateFormatter *formatter = [NSDateFormatter new];
    formatter.dateFormat = @"HH:mm:ss";
    for (NSDictionary *row in TPKHealthSnapshot()) {
        [text appendFormat:@"%@ %@ — %@", tpk_healthSymbol([row[@"status"] integerValue]), row[@"title"], row[@"detail"]];
        if (row[@"date"]) [text appendFormat:@" (%@)", [formatter stringFromDate:row[@"date"]]];
        [text appendString:@"\n"];
    }
    return text;
}

NSString *TPKHealthSymbol(TPKHealthStatus status) { return tpk_healthSymbol(status); }
