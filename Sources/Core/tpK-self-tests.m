#import "Core/tpK-self-tests.h"
#import "Chat/SevenTV/tpK-7tv-native.h"
#import "System/tpK-system-drops-claim.h"
#import "System/tpK-system-channel-player-memory.h"
#import <UIKit/UIKit.h>
#import "Core/tpK-health.h"
#import "Core/tpK-twitch-names.h"
#import "Core/tpK-core-manager.h"
#import "System/tpK-system-account-switcher.h"
#import "System/tpK-system-stream-start.h"
#import "Adblock/Proxy/tpK-adblock-failover.h"
#import <Security/Security.h>

@interface TPKSelfTestState : NSObject
@property (nonatomic, strong) NSDate *lastRun;
@end

@implementation TPKSelfTestState
@end

static TPKSelfTestState *tpk_TPKSelfTestStateShared(void) {
    static TPKSelfTestState *state;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ state = [TPKSelfTestState new]; });
    return state;
}

static NSString *tpk_stUnique(void) { return NSUUID.UUID.UUIDString; }

static NSString *tpk_stJSON(id object) {
    NSData *data = [NSJSONSerialization dataWithJSONObject:object options:0 error:NULL];
    return [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
}

static NSString *tpk_stPubSub(NSString *topic, NSDictionary *message) {
    return tpk_stJSON(@{@"type": @"MESSAGE",
                        @"data": @{@"topic": topic, @"message": tpk_stJSON(message)}});
}

static BOOL tpk_stContains(NSString *text, NSString *part) {
    return text && [text rangeOfString:part options:NSCaseInsensitiveSearch].location != NSNotFound;
}

typedef BOOL (^TPKSelfTest)(NSString **why);

static NSArray<NSArray *> *tpk_selfTests(void) {
    return @[
    @[@"ad-block proxy skip", ^BOOL(NSString **why) {
        NSArray *list = @[@"https://tpk-selftest-a.invalid", @"https://tpk-selftest-b.invalid"];
        TPKAdblockFailoverSkipHost(@"tpk-selftest-a.invalid");
        NSArray *left = TPKAdblockFailoverFilter(list, YES);
        if (![left isEqualToArray:@[@"https://tpk-selftest-b.invalid"]]) { *why = left.description; return NO; }
        return YES;
    }],
    @[@"stream start summary", ^BOOL(NSString **why) {
        NSString *text = TPKStreamStartSummary(@"bob", 7.84, 6.9, 2.05, @"eu.luminous.dev");
        for (NSString *part in @[@"7.8 s (bob)", @"6.9 s", @"2.0 s", @"eu.luminous.dev"]) {
            if (!tpk_stContains(text, part)) { *why = text; return NO; }
        }
        return tpk_stContains(TPKStreamStartSummary(@"bob", 1, -1, -1, nil), @"no ad-block proxy");
    }],
    @[@"account login finder", ^BOOL(NSString **why) {
        NSString *token = @"abcdefghij0123456789klmnopqrst";
        NSData *tokenData = [[NSString stringWithFormat:@"{\"token\":\"%@\"}", token] dataUsingEncoding:NSUTF8StringEncoding];
        NSArray *items = @[
            @{(__bridge id)kSecClass: (__bridge id)kSecClassInternetPassword,
              (__bridge id)kSecAttrServer: @"twitch.tv", (__bridge id)kSecAttrAccount: @"token",
              (__bridge id)kSecValueData: tokenData},
            // Other sideloaded apps share the keychain: never Twitch's, even with the same token.
            @{(__bridge id)kSecAttrService: @"com.example.OtherTwitchApp.tokens", (__bridge id)kSecValueData: tokenData},
            @{(__bridge id)kSecClass: (__bridge id)kSecClassInternetPassword,
              (__bridge id)kSecAttrServer: @"example.com", (__bridge id)kSecValueData: tokenData},
            @{(__bridge id)kSecAttrService: @"firebase", (__bridge id)kSecValueData: [@"other" dataUsingEncoding:NSUTF8StringEncoding]},
        ];
        NSSet *services = TPKAccountLoginServices(items, token);
        if (![services isEqualToSet:[NSSet setWithObject:@"internet:twitch.tv"]]) {
            *why = services.description; return NO;
        }
        if (TPKAccountLoginServices(items, @"short").count > 1) { *why = @"matched a short token"; return NO; }
        return YES;
    }],
    @[@"account save format", ^BOOL(NSString **why) {
        NSDictionary *record = @{@"id": @"123", @"name": @"Bob", @"savedAt": [NSDate date],
                                 @"items": @[@{@"svce": @"s", @"v_Data": [@"x" dataUsingEncoding:NSUTF8StringEncoding],
                                               @"sync": @NO}]};
        NSData *data = TPKAccountArchive(record);
        if (!data) { *why = @"couldn't save"; return NO; }
        NSDictionary *back = TPKAccountUnarchive(data);
        if (![back isEqualToDictionary:record]) { *why = @"read back differently"; return NO; }
        return YES;
    }],
    @[@"7TV: name colour + badge in chat line", ^BOOL(NSString **why) {
        NSString *line = @"@badge-info=;badges=subscriber/12;color=#1E90FF;display-name=Bob;user-id=42 :bob!bob@bob.tmi.twitch.tv PRIVMSG #chan :hi";
        NSString *out = TPKSevenTVNativeTestRewriteLine(line, @"#FFAA00", @"01ABC");
        for (NSString *part in @[@";badges=subscriber/12,tpk7tv/01ABC;", @";color=#FFAA00;", @" :bob!bob@bob.tmi.twitch.tv PRIVMSG #chan :hi"]) {
            if (![out containsString:part]) { *why = out; return NO; }
        }
        NSString *bare = TPKSevenTVNativeTestRewriteLine(@"@user-id=42 :bob!b@b PRIVMSG #c :x", @"#FFAA00", @"01ABC");
        if (![bare hasPrefix:@"@user-id=42;color=#FFAA00;badges=tpk7tv/01ABC "]) { *why = bare; return NO; }
        return YES;
    }],
    @[@"7TV: paint colour", ^BOOL(NSString **why) {
        // Stops: dark blue (0x000080FF) and yellow (0xFFFF00FF) → the brighter one.
        NSString *hex = TPKSevenTVNativeTestPaintColor(@{@"function": @"LINEAR_GRADIENT", @"color": [NSNull null],
            @"stops": @[@{@"at": @0, @"color": @(0x000080FF)}, @{@"at": @1, @"color": @(0xFFFF00FFLL)}]});
        if (![hex isEqualToString:@"#FFFF00"]) { *why = hex ?: @"nil"; return NO; }
        // Solid paint colour wins over stops; dark colours are lifted to stay readable on black.
        NSString *solid = TPKSevenTVNativeTestPaintColor(@{@"color": @(0x00FF00FFLL), @"stops": @[]});
        if (![solid isEqualToString:@"#00FF00"]) { *why = solid ?: @"nil"; return NO; }
        NSString *negative = TPKSevenTVNativeTestPaintColor(@{@"color": @((int)0xFF8800FF), @"stops": @[]});
        if (![negative isEqualToString:@"#FF8800"]) { *why = negative ?: @"nil"; return NO; }
        return YES;
    }],
    @[@"drops: claimable found", ^BOOL(NSString **why) {
        NSData *data = [tpk_stJSON(@{@"data": @{@"currentUser": @{@"inventory": @{@"dropCampaignsInProgress": @[
            @{@"name": @"Campaign", @"timeBasedDrops": @[
                @{@"name": @"Skin A", @"requiredMinutesWatched": @60,
                  @"self": @{@"dropInstanceID": @"1#2#3", @"isClaimed": @NO, @"currentMinutesWatched": @60,
                             @"hasPreconditionsMet": @YES}},
                @{@"name": @"Skin B", @"requiredMinutesWatched": @120,
                  @"self": @{@"dropInstanceID": [NSNull null], @"isClaimed": @NO, @"currentMinutesWatched": @60}},
                @{@"name": @"Skin C", @"requiredMinutesWatched": @30,
                  @"self": @{@"dropInstanceID": @"1#2#4", @"isClaimed": @YES, @"currentMinutesWatched": @30}}]}]}}}})
            dataUsingEncoding:NSUTF8StringEncoding];
        NSArray *ids = TPKDropsTestClaimableIDs(data);
        if (![ids isEqualToArray:@[@"1#2#3"]]) { *why = [ids componentsJoinedByString:@","] ?: @"none"; return NO; }
        return YES;
    }],
    ];
}

void TPKHealthRefreshSwitches(void) {
    if (!TPKDropsAutoClaimEnabled()) TPKHealthReport(TPKHealthDrops, TPKHealthStatusOff, @"turned off");
    if (!TPKChannelPlayerMemoryEnabled()) TPKHealthReport(TPKHealthQualityMemory, TPKHealthStatusOff, @"turned off");
    id points = [NSUserDefaults.standardUserDefaults objectForKey:@"TCDBGLiveAutoCollectChannelPoints"];
    if (points && ![points boolValue]) TPKHealthReport(TPKHealthAutoClaim, TPKHealthStatusOff, @"turned off");
}

static void tpk_stCheckClass(NSString *check, NSString *mangled, NSString *readable, NSString *what) {
    BOOL found = NSClassFromString(mangled) || NSClassFromString(readable);
    if (found) {
        TPKHealthReport(check, TPKHealthStatusOK, [NSString stringWithFormat:@"%@ found", what]);
    } else {
        TPKHealthReport(check, TPKHealthStatusFailed,
            [NSString stringWithFormat:@"%@ not found (%@) — Twitch renamed it", what, readable]);
    }
}

static void tpk_stStartupChecks(void) {
    tpk_stCheckClass(TPKHealthUpdatePrompt, TPK_TWITCH_UPDATE_PROMPT,
                     TPK_TWITCH_UPDATE_PROMPT_ALT, @"update prompt screen");
    TPKHealthRefreshSwitches();
}


NSString *TPKRunSelfTests(void) {
    NSArray *tests = tpk_selfTests();
    NSMutableArray<NSString *> *failures = [NSMutableArray array];
    for (NSArray *entry in tests) {
        NSString *name = entry[0];
        TPKSelfTest test = entry[1];
        NSString *why = nil;
        BOOL passed = NO;
        @try {
            passed = test(&why);
        } @catch (NSException *exception) {
            why = [NSString stringWithFormat:@"crash: %@", exception.reason ?: exception.name];
        }
        if (!passed) {
            [failures addObject:name];
            [[TPKManager sharedManager] log:@"[Chat] 🧪 self-test FAILED: %@ — %@", name, why ?: @"?"];
        }
    }
    NSUInteger passedCount = tests.count - failures.count;
    NSString *detail = failures.count
        ? [NSString stringWithFormat:@"%lu/%lu passed — failed: %@", (unsigned long)passedCount,
           (unsigned long)tests.count, [failures componentsJoinedByString:@", "]]
        : [NSString stringWithFormat:@"%lu/%lu passed", (unsigned long)passedCount, (unsigned long)tests.count];
    TPKHealthReport(TPKHealthSelfTests, failures.count ? TPKHealthStatusFailed : TPKHealthStatusOK, detail);
    [[TPKManager sharedManager] log:@"[Chat] 🧪 self-tests: %@ (version %@)", detail, @TPK_BUILD_VERSION];
    tpk_TPKSelfTestStateShared().lastRun = [NSDate date];
    return detail;
}

// The build machine cannot run iPad code, so the tests run once on the device shortly after launch.
void TPKSelfTestsSetup(void) {
    [NSNotificationCenter.defaultCenter addObserverForName:UIApplicationDidBecomeActiveNotification object:nil
                                                    queue:NSOperationQueue.mainQueue
                                               usingBlock:^(__unused NSNotification *note) {
        if (tpk_TPKSelfTestStateShared().lastRun) return;
        tpk_TPKSelfTestStateShared().lastRun = [NSDate date];
        tpk_stStartupChecks();
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            TPKRunSelfTests();
        });
    }];
}
