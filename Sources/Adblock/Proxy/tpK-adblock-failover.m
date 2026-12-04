#import "Adblock/Proxy/tpK-adblock-failover.h"
#import "Adblock/tpK-adblock-settings.h"
#import "Adblock/Combo/tpK-adblock-combo.h"
#import "Core/tpK-locked-store.h"
#import "Core/tpK-core-manager.h"
#import "Core/tpK-health.h"
#import "Core/tpK-json.h"
#import "Adblock/Proxy/tpK-adblock-proxy.h"
#import <UIKit/UIKit.h>

// First failure: skip for 15 minutes. Failing again within a day: skip for a day.
static const NSTimeInterval kTPKProxySkipSeconds = 15 * 60;
static const NSTimeInterval kTPKProxyRepeatSkipSeconds = 24 * 60 * 60;
static NSString *const kTPKProxySkipsKey = @"tpk_adblock_proxy_skips";

// host → @{@"until": NSDate, @"failedAt": NSDate}, kept across launches.
static TPKLockedStore<NSString *, NSDictionary *> *tpk_afSkipped(void) {
    static TPKLockedStore *store;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        store = [TPKLockedStore new];
        // Skips recorded before previews were told apart from the stream being watched were mostly false alarms.
        NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
        if (![defaults boolForKey:@"tpk_adblock_proxy_skips_reset_v2"]) {
            [defaults removeObjectForKey:kTPKProxySkipsKey];
            [defaults setBool:YES forKey:@"tpk_adblock_proxy_skips_reset_v2"];
        }
        NSDictionary *saved = [defaults dictionaryForKey:kTPKProxySkipsKey];
        [store withDictionary:^id(NSMutableDictionary *skipped) {
            for (NSString *host in saved) {
                NSDictionary *entry = saved[host];
                if ([entry isKindOfClass:NSDictionary.class] && [entry[@"until"] isKindOfClass:NSDate.class]) {
                    skipped[host] = entry;
                }
            }
            return nil;
        }];
    });
    return store;
}

static void tpk_afSave(NSDictionary *skipped) {
    [NSUserDefaults.standardUserDefaults setObject:skipped forKey:kTPKProxySkipsKey];
}

static NSString *tpk_afHost(NSString *address) {
    NSURL *url = TPKAdblockNormalizedProxyURL(address);
    return url.host.lowercaseString;
}

static BOOL tpk_afIsSkipped(NSString *address) {
    NSString *host = tpk_afHost(address);
    if (!host) return NO;
    return [[tpk_afSkipped() withDictionary:^id(NSMutableDictionary *skipped) {
        NSDate *until = skipped[host][@"until"];
        return @(until && until.timeIntervalSinceNow > 0);
    }] boolValue];
}

// ── Startup test ────────────────────────────────────────────
// Each proxy is asked for a stream that is live right now; host → milliseconds, or -1 when it failed.
static TPKLockedStore<NSString *, NSNumber *> *tpk_afProbe(void) {
    static TPKLockedStore *store;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ store = [TPKLockedStore new]; });
    return store;
}

static NSNumber *tpk_afProbeResult(NSString *address) {
    NSString *host = tpk_afHost(address);
    return host ? [tpk_afProbe() snapshot][host] : nil;
}

NSArray<NSString *> *TPKAdblockFailoverFilter(NSArray<NSString *> *addresses, BOOL customList) {
    NSMutableArray *usable = [NSMutableArray array];
    // With the default proxies, every default one is a candidate so the fastest working one wins.
    NSMutableArray *candidates = [addresses mutableCopy];
    if (!customList) {
        for (NSString *address in TPKAdblockDefaultProxyAddresses()) {
            if (![candidates containsObject:address]) [candidates addObject:address];
        }
    }
    for (NSString *address in candidates) {
        if (tpk_afIsSkipped(address) || [tpk_afProbeResult(address) doubleValue] < 0) continue;
        [usable addObject:address];
    }
    if (!customList) {
        // Tested ones by speed; untested ones keep their place after them (the chosen default first).
        [usable sortWithOptions:NSSortStable usingComparator:^NSComparisonResult(NSString *a, NSString *b) {
            NSNumber *ta = tpk_afProbeResult(a), *tb = tpk_afProbeResult(b);
            if (ta && tb) return [ta compare:tb];
            if (ta) return NSOrderedAscending;
            if (tb) return NSOrderedDescending;
            return NSOrderedSame;
        }];
    }
    return usable;
}

static NSArray<NSString *> *tpk_afConfigured(BOOL *customList) {
    if (TPKAdblockActiveMethod() == TPKAdblockMethodProxyPlusLocal) {
        *customList = TPKAdblockComboProxyCustomIsEnabled();
        return TPKAdblockComboProxyEffectiveAddresses();
    }
    *customList = TPKAdblockCustomProxyIsEnabled();
    return TPKAdblockEffectiveProxyAddresses();
}

NSString *TPKAdblockFailoverCurrentHost(void) {
    BOOL custom = NO;
    NSArray *addresses = tpk_afConfigured(&custom);
    return tpk_afHost(TPKAdblockFailoverFilter(addresses, custom).firstObject ?: @"");
}

NSString *TPKAdblockFailoverSkipHost(NSString *host) {
    if (host.length) {
        [tpk_afSkipped() withDictionary:^id(NSMutableDictionary *skipped) {
            NSString *key = host.lowercaseString;
            NSDate *lastFailure = skipped[key][@"failedAt"];
            BOOL repeat = lastFailure && -lastFailure.timeIntervalSinceNow < kTPKProxyRepeatSkipSeconds;
            NSTimeInterval skip = repeat ? kTPKProxyRepeatSkipSeconds : kTPKProxySkipSeconds;
            skipped[key] = @{@"until": [NSDate dateWithTimeIntervalSinceNow:skip], @"failedAt": [NSDate date]};
            tpk_afSave(skipped);
            return nil;
        }];
    }
    return TPKAdblockFailoverCurrentHost();
}

static NSString *tpk_afLiveChannel(NSString *clientID) {
    NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:@"https://gql.twitch.tv/gql"]];
    request.HTTPMethod = @"POST";
    request.timeoutInterval = 8.0;
    [request setValue:clientID forHTTPHeaderField:@"Client-ID"];
    [request setValue:@"application/json" forHTTPHeaderField:@"Content-Type"];
    request.HTTPBody = [NSJSONSerialization dataWithJSONObject:@{
        @"query": @"query { streams(first: 1) { edges { node { broadcaster { login } } } } }"} options:0 error:NULL];
    __block NSString *login = nil;
    dispatch_semaphore_t done = dispatch_semaphore_create(0);
    [[NSURLSession.sharedSession dataTaskWithRequest:request
                                   completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
        id json = data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL] : nil;
        NSArray *edges = TPKJSONAs([json valueForKeyPath:@"data.streams.edges"], NSArray.class);
        login = TPKJSONString([edges.firstObject valueForKeyPath:@"node.broadcaster.login"]);
        dispatch_semaphore_signal(done);
    }] resume];
    dispatch_semaphore_wait(done, dispatch_time(DISPATCH_TIME_NOW, (int64_t)(9 * NSEC_PER_SEC)));
    return login;
}

// Milliseconds until the proxy returned a usable answer for that stream, -1 if it didn't, nil if it can't be tested.
static NSNumber *tpk_afProbeProxy(NSString *address, NSString *login) {
    NSURL *proxyURL = TPKAdblockNormalizedProxyURL(address);
    NSString *usher = [NSString stringWithFormat:
        @"https://usher.ttvnw.net/api/channel/hls/%@.m3u8?allow_source=true&fast_bread=true&player_backend=mediaplayer"
        @"&playlist_include_framerate=true&supported_codecs=avc1&p=%u", login, arc4random_uniform(9000000) + 1000000];
    NSURL *original = [NSURL URLWithString:usher];
    if (!proxyURL || !original) return nil;
    NSURL *probe = TPKAdblockRewriteURLThroughProxy(original, proxyURL);
    if ([probe isEqual:original]) return nil;  // a plain CONNECT proxy: not testable this way
    NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:probe];
    request.timeoutInterval = 6.0;
    NSString *authorization = TPKAdblockBasicAuthHeader(proxyURL);
    if (authorization) [request setValue:authorization forHTTPHeaderField:@"Authorization"];
    __block BOOL ok = NO;
    CFAbsoluteTime start = CFAbsoluteTimeGetCurrent();
    __block CFAbsoluteTime end = 0;
    dispatch_semaphore_t done = dispatch_semaphore_create(0);
    [[NSURLSession.sharedSession dataTaskWithRequest:request
                                   completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
        end = CFAbsoluteTimeGetCurrent();
        NSString *text = data.length ? [[NSString alloc] initWithData:[data subdataWithRange:
                         NSMakeRange(0, MIN(data.length, 2048))] encoding:NSUTF8StringEncoding] : nil;
        // A playlist is a pass. A relay-type proxy without a playback token gets Twitch's own
        // error back, which still proves it reaches Twitch.
        ok = [text containsString:@"#EXTM3U"] ||
             ([text containsString:@"\"error\""] && [text containsString:@"\"url\""]);
        dispatch_semaphore_signal(done);
    }] resume];
    dispatch_semaphore_wait(done, dispatch_time(DISPATCH_TIME_NOW, (int64_t)(7 * NSEC_PER_SEC)));
    return ok ? @((long)((end - start) * 1000)) : @-1;
}

static void tpk_afRunProbe(void) {
    if (!TPKAdblockIsEnabled() || !TPKAdblockActiveMethodUsesProxy() || !TPKAdblockProxyIsEnabled()) {
        TPKHealthReport(TPKHealthAdblockProxies, TPKHealthStatusOff, @"ad-block proxy not in use");
        return;
    }
    NSString *clientID = nil;
    for (int i = 0; i < 30 && !clientID.length; i++) {
        clientID = [[TPKManager sharedManager] tpk_twitchCredentialsSnapshot][@"Client-ID"];
        if (!clientID.length) [NSThread sleepForTimeInterval:2.0];
    }
    NSString *login = clientID.length ? tpk_afLiveChannel(clientID) : nil;
    if (!login.length) {
        TPKHealthReport(TPKHealthAdblockProxies, TPKHealthStatusWarning, @"couldn't find a live stream to test with");
        return;
    }
    BOOL custom = NO;
    NSMutableArray *addresses = [tpk_afConfigured(&custom) mutableCopy];
    if (!custom) {
        for (NSString *address in TPKAdblockDefaultProxyAddresses()) {
            if (![addresses containsObject:address]) [addresses addObject:address];
        }
    }
    NSMutableArray *parts = [NSMutableArray array];
    NSUInteger working = 0;
    for (NSString *address in addresses) {
        NSString *host = tpk_afHost(address);
        if (!host) continue;
        NSNumber *result = tpk_afProbeProxy(address, login);
        [tpk_afProbe() withDictionary:^id(NSMutableDictionary *probe) {
            if (result) probe[host] = result; else [probe removeObjectForKey:host];
            return nil;
        }];
        if (!result) [parts addObject:[host stringByAppendingString:@" not testable"]];
        else if (result.doubleValue < 0) [parts addObject:[host stringByAppendingString:@" FAILED"]];
        else { working++; [parts addObject:[NSString stringWithFormat:@"%@ %ld ms", host, result.longValue]]; }
    }
    NSString *chosen = TPKAdblockFailoverCurrentHost();
    TPKHealthReport(TPKHealthAdblockProxies, working ? TPKHealthStatusOK : TPKHealthStatusFailed,
        [NSString stringWithFormat:@"using %@ · tested with %@: %@", chosen ?: @"no proxy (none worked)", login,
         [parts componentsJoinedByString:@", "]]);
}

void TPKAdblockProbeSetup(void) {
    static NSDate *lastRun;
    void (^run)(void) = ^{
        if (lastRun && -lastRun.timeIntervalSinceNow < 30 * 60) return;
        lastRun = [NSDate date];
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{ tpk_afRunProbe(); });
    };
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(4 * NSEC_PER_SEC)), dispatch_get_main_queue(), run);
    [NSNotificationCenter.defaultCenter addObserverForName:UIApplicationWillEnterForegroundNotification object:nil
                                                     queue:NSOperationQueue.mainQueue
                                                usingBlock:^(__unused NSNotification *note) { run(); }];
}
