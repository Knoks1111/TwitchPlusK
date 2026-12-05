#import "System/tpK-system-drops-claim.h"
#import <UIKit/UIKit.h>
#import "Core/tpK-json.h"
#import "Core/tpK-health.h"
#import "Core/tpK-network-monitor.h"
#import "Core/tpK-feature-flags.h"
#import "Core/tpK-gql-operations.h"
#import "Core/tpK-twitch-names.h"
#import "Core/tpK-core-manager.h"
#import "Core/tpK-channel-resolver.h"
#import "Core/tpK-safe-guard.h"

static NSString *const kTPKDropsEnabledKey = @"tpk_autoclaim_drops";
static NSString *const kTPKSelfTestThreadKey = @"tpk.selftest";
static const NSTimeInterval kTPKInventoryInterval = 15 * 60;
static const NSTimeInterval kTPKInventoryMaxInterval = 2 * 60 * 60;

BOOL TPKDropsAutoClaimEnabled(void) {
    return TPKFlag(kTPKDropsEnabledKey, YES);
}

void TPKDropsAutoClaimSetEnabled(BOOL enabled) {
    TPKSetFlag(kTPKDropsEnabledKey, enabled);
}

static void tpk_dropsLog(NSString *format, ...) {
    va_list args;
    va_start(args, format);
    NSString *message = [[NSString alloc] initWithFormat:format arguments:args];
    va_end(args);
    dispatch_async(dispatch_get_main_queue(), ^{
        [[TPKManager sharedManager] log:@"[ChannelPoints] 🎁 Drops: %@", message];
    });
}

static BOOL tpk_dropsTesting(void) {
    return [NSThread.currentThread.threadDictionary[kTPKSelfTestThreadKey] boolValue];
}

static BOOL tpk_headerPresent(NSDictionary *headers, NSString *name) {
    for (NSString *key in headers) {
        if ([key caseInsensitiveCompare:name] == NSOrderedSame) return YES;
    }
    return NO;
}

@interface TPKDropsClaimer : NSObject
@property (nonatomic, copy) NSDictionary<NSString *, NSString *> *appHeaders;
@property (nonatomic, strong) NSMutableSet<NSString *> *claimedIDs;
@property (nonatomic, strong) NSMutableSet<NSString *> *inFlightIDs;
@property (nonatomic, strong) NSDate *lastInventory;
@property (nonatomic, assign) BOOL inventoryUnavailable;
@property (nonatomic, copy) NSString *inventoryTriedHash;
@property (nonatomic, assign) NSUInteger inventoryFailures;
@property (nonatomic, strong) NSURLSession *session;
@property (nonatomic, strong) NSMutableArray<NSString *> *testFound;
+ (instancetype)shared;
@end

@implementation TPKDropsClaimer

+ (instancetype)shared {
    static TPKDropsClaimer *instance;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ instance = [TPKDropsClaimer new]; });
    return instance;
}

- (instancetype)init {
    self = [super init];
    if (self) {
        _claimedIDs = [NSMutableSet set];
        _inFlightIDs = [NSMutableSet set];
        _session = [NSURLSession sessionWithConfiguration:NSURLSessionConfiguration.ephemeralSessionConfiguration];
    }
    return self;
}

// Claims reuse the app's own GraphQL headers (token, client ID, integrity) so Twitch treats them like a tap in the app.
- (void)noteRequest:(NSURLRequest *)request {
    NSDictionary *headers = request.allHTTPHeaderFields;
    if (!tpk_headerPresent(headers, @"Authorization")) return;
    NSMutableDictionary *copy = [NSMutableDictionary dictionary];
    for (NSString *key in headers) {
        if ([key caseInsensitiveCompare:@"Content-Length"] != NSOrderedSame) copy[key] = headers[key];
    }
    @synchronized (self) { self.appHeaders = copy; }
}

- (NSDictionary *)requestHeaders {
    NSMutableDictionary *result;
    @synchronized (self) { result = [self.appHeaders mutableCopy] ?: [NSMutableDictionary dictionary]; }
    BOOL hasAuth = tpk_headerPresent(result, @"Authorization");
    BOOL hasClient = tpk_headerPresent(result, @"Client-ID");
    if (!hasAuth || !hasClient) {
        NSDictionary *snapshot = [[TPKManager sharedManager] tpk_twitchCredentialsSnapshot];
        NSString *token = snapshot[@"Authorization"];
        if (!token.length || !snapshot[@"Client-ID"]) return nil;
        if ([token hasPrefix:@"Bearer "]) token = [@"OAuth " stringByAppendingString:[token substringFromIndex:7]];
        if (!hasAuth) result[@"Authorization"] = token;
        if (!hasClient) result[@"Client-ID"] = snapshot[@"Client-ID"];
    }
    result[@"Content-Type"] = @"application/json";
    return result;
}

- (void)post:(NSDictionary *)body completion:(void (^)(id json, NSInteger status))completion {
    NSDictionary *headers = [self requestHeaders];
    if (!headers) { tpk_dropsLog(@"no Twitch login captured yet"); return; }
    NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:TPK_TWITCH_GQL_URL]];
    request.HTTPMethod = @"POST";
    request.timeoutInterval = 20;
    for (NSString *key in headers) [request setValue:headers[key] forHTTPHeaderField:key];
    request.HTTPBody = [NSJSONSerialization dataWithJSONObject:body options:0 error:NULL];
    [[self.session dataTaskWithRequest:request completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
        NSInteger status = [response isKindOfClass:NSHTTPURLResponse.class] ? ((NSHTTPURLResponse *)response).statusCode : 0;
        id json = data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL] : nil;
        if (error) tpk_dropsLog(@"request failed: %@", error.localizedDescription);
        if (completion) completion(json, status);
    }] resume];
}

// Prefer the request IDs the app itself was seen using; the built-in ones are a fallback.
static NSDictionary *tpk_dropsOperation(NSString *fragment, NSString *defaultName, NSString *defaultHash) {
    NSString *exact = TPKGQLLearnedHash(defaultName);
    if (exact) return @{@"name": defaultName, @"hash": exact, @"source": @"app"};
    NSDictionary *learned = TPKGQLLearnedOperationContaining(fragment);
    if (learned) return @{@"name": learned[@"name"], @"hash": learned[@"hash"], @"source": @"app"};
    return @{@"name": defaultName, @"hash": defaultHash, @"source": @"built-in"};
}

// Used when Twitch no longer knows a stored request ID: the same request written out in full.
static NSString *const kTPKRawInventoryQuery =
    @"query TPKInventory { currentUser { inventory { dropCampaignsInProgress { id name "
     "timeBasedDrops { id name requiredMinutesWatched self { dropInstanceID isClaimed "
     "currentMinutesWatched hasPreconditionsMet } } } } } }";
static NSString *const kTPKRawClaimMutation =
    @"mutation TPKClaimDrop($input: ClaimDropRewardsInput!) { claimDropRewards(input: $input) { status } }";

static BOOL tpk_isUnknownPersistedQuery(NSString *message) {
    return [message rangeOfString:@"PersistedQueryNotFound"].location != NSNotFound;
}

static NSString *tpk_firstErrorMessage(NSDictionary *root) {
    NSArray *errors = TPKJSONAs(root[@"errors"], NSArray.class);
    return TPKJSONAs(TPKJSONAs(errors.firstObject, NSDictionary.class)[@"message"], NSString.class);
}

static NSDictionary *tpk_persistedBody(NSDictionary *operation, NSDictionary *variables) {
    return @{@"operationName": operation[@"name"], @"variables": variables,
             @"extensions": @{@"persistedQuery": @{@"version": @1, @"sha256Hash": operation[@"hash"]}}};
}

- (void)claim:(NSString *)instanceID name:(NSString *)name {
    if (tpk_dropsTesting()) { if (instanceID.length) [self.testFound addObject:instanceID]; return; }
    if (!instanceID.length || !TPKDropsAutoClaimEnabled()) return;
    @synchronized (self) {
        if ([self.claimedIDs containsObject:instanceID] || [self.inFlightIDs containsObject:instanceID]) return;
        [self.inFlightIDs addObject:instanceID];
    }
    NSString *label = name.length ? name : @"drop";
    // First the iPad app's own claim request (same name, text and hash as in its GraphQL framework):
    // Twitch accepts it from this app, unlike the website's version.
    NSDictionary *appOperation = @{@"name": TPK_TWITCH_GQL_IOS_CLAIM_DROP_OPERATION,
                                   @"hash": TPK_TWITCH_GQL_IOS_CLAIM_DROP_HASH, @"source": @"app's own"};
    tpk_dropsLog(@"claiming %@ (app's own request)…", label);
    [self post:tpk_persistedBody(appOperation, @{@"dropInstanceID": instanceID})
    completion:^(id appJSON, NSInteger appStatus) {
        NSDictionary *root = TPKJSONAs(appJSON, NSDictionary.class);
        if (TPKJSONAs(root[@"data"], NSDictionary.class)[@"claimDropRewards"] &&
            !tpk_isUnknownPersistedQuery(tpk_firstErrorMessage(root))) {
            [self finishClaim:instanceID label:label json:appJSON status:appStatus source:@"app's own"];
            return;
        }
        tpk_dropsLog(@"app's own claim request not accepted (%@), trying the others",
                     tpk_firstErrorMessage(root) ?: [NSString stringWithFormat:@"HTTP %ld", (long)appStatus]);
        [self claimWithFallbacks:instanceID label:label];
    }];
}

- (void)claimWithFallbacks:(NSString *)instanceID label:(NSString *)label {
    NSDictionary *operation = tpk_dropsOperation(@"ClaimDrop", TPK_TWITCH_GQL_CLAIM_DROP_OPERATION,
                                                 TPK_TWITCH_GQL_CLAIM_DROP_HASH);
    NSDictionary *variables = @{@"input": @{@"dropInstanceID": instanceID}};
    [self post:tpk_persistedBody(operation, variables) completion:^(id json, NSInteger status) {
        if (tpk_isUnknownPersistedQuery(tpk_firstErrorMessage(TPKJSONAs(json, NSDictionary.class)))) {
            tpk_dropsLog(@"claim request ID unknown to Twitch, sending the full request");
            [self post:@{@"query": kTPKRawClaimMutation, @"variables": variables} completion:^(id rawJSON, NSInteger rawStatus) {
                [self finishClaim:instanceID label:label json:rawJSON status:rawStatus source:@"full-text"];
            }];
            return;
        }
        [self finishClaim:instanceID label:label json:json status:status source:operation[@"source"]];
    }];
}

- (void)finishClaim:(NSString *)instanceID label:(NSString *)label json:(id)json status:(NSInteger)status
             source:(NSString *)source {
    {
        NSDictionary *root = TPKJSONAs(json, NSDictionary.class);
        NSDictionary *claim = TPKJSONAs(TPKJSONAs(root[@"data"], NSDictionary.class)[@"claimDropRewards"],
                                        NSDictionary.class);
        NSString *result = TPKJSONAs(claim[@"status"], NSString.class);
        NSArray *errors = TPKJSONAs(root[@"errors"], NSArray.class);
        BOOL claimed = claim != nil && !errors.count;
        BOOL already = [result rangeOfString:@"ALREADY_CLAIMED" options:NSCaseInsensitiveSearch].location != NSNotFound;
        @synchronized (self) {
            [self.inFlightIDs removeObject:instanceID];
            if (claimed || already) [self.claimedIDs addObject:instanceID];
        }
        if (claimed) {
            tpk_dropsLog(@"✅ claimed %@ (%@)", label, result ?: @"ok");
            TPKHealthReport(TPKHealthDrops, TPKHealthStatusOK, [NSString stringWithFormat:@"claimed %@", label]);
            return;
        }
        NSString *message = TPKJSONAs(TPKJSONAs(errors.firstObject, NSDictionary.class)[@"message"], NSString.class);
        tpk_dropsLog(@"⚠️ could not claim %@ (HTTP %ld, %@)", label, (long)status, message ?: result ?: @"no answer");
        TPKHealthReport(TPKHealthDrops, TPKHealthStatusFailed,
            [NSString stringWithFormat:@"claim failed for %@ with %@ request: HTTP %ld %@", label,
             source, (long)status, message ?: result ?: @"no answer"]);
    }
}

- (void)walk:(id)node parentName:(NSString *)parentName depth:(NSUInteger)depth {
    if (depth > 14) return;
    if ([node isKindOfClass:NSArray.class]) {
        for (id item in node) [self walk:item parentName:parentName depth:depth + 1];
        return;
    }
    NSDictionary *dict = TPKJSONAs(node, NSDictionary.class);
    if (!dict) return;
    NSString *name = TPKJSONAs(dict[@"name"], NSString.class) ?: parentName;
    NSDictionary *selfInfo = TPKJSONAs(dict[@"self"], NSDictionary.class);
    NSDictionary *candidate = selfInfo[@"dropInstanceID"] ? selfInfo : (dict[@"dropInstanceID"] ? dict : nil);
    if (candidate) {
        NSString *instanceID = TPKJSONAs(candidate[@"dropInstanceID"], NSString.class);
        BOOL claimed = [TPKJSONAs(candidate[@"isClaimed"], NSNumber.class) boolValue];
        id preconditions = candidate[@"hasPreconditionsMet"];
        BOOL blocked = [preconditions isKindOfClass:NSNumber.class] && ![preconditions boolValue];
        NSNumber *current = TPKJSONAs(candidate[@"currentMinutesWatched"], NSNumber.class);
        NSNumber *required = TPKJSONAs(dict[@"requiredMinutesWatched"], NSNumber.class);
        BOOL complete = !current || !required || current.integerValue >= required.integerValue;
        if (instanceID.length && !claimed && !blocked && complete) [self claim:instanceID name:name];
    }
    for (NSString *key in dict) {
        if (![key isEqualToString:@"self"]) [self walk:dict[key] parentName:name depth:depth + 1];
    }
}

- (NSArray<NSString *> *)testClaimableIDs:(NSData *)data {
    self.testFound = [NSMutableArray array];
    NSThread.currentThread.threadDictionary[kTPKSelfTestThreadKey] = @YES;
    id root = [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL];
    if (root) [self walk:root parentName:nil depth:0];
    [NSThread.currentThread.threadDictionary removeObjectForKey:kTPKSelfTestThreadKey];
    NSArray *found = [self.testFound copy];
    self.testFound = nil;
    return found;
}

- (void)checkInventory {
    if (!TPKDropsAutoClaimEnabled() || !TPKNetworkIsOnline()) return;
    if (UIApplication.sharedApplication.applicationState == UIApplicationStateBackground) return;
    TPKChannelContext *context = TPKCurrentChannelContext();
    if (!context || context.mediaKind != TPKChannelMediaKindLive) return;
    NSDictionary *operation = tpk_dropsOperation(@"Inventory", TPK_TWITCH_GQL_INVENTORY_OPERATION,
                                                 TPK_TWITCH_GQL_INVENTORY_HASH);
    BOOL newIDs = ![operation[@"hash"] isEqualToString:self.inventoryTriedHash];
    if (self.inventoryUnavailable && !newIDs) return;
    NSTimeInterval interval = self.inventoryFailures
        ? TPKBackoffDelay(kTPKInventoryInterval, self.inventoryFailures, kTPKInventoryMaxInterval)
        : kTPKInventoryInterval;
    if (!newIDs && self.lastInventory && -self.lastInventory.timeIntervalSinceNow < interval) return;
    self.lastInventory = [NSDate date];
    self.inventoryTriedHash = operation[@"hash"];
    [self post:tpk_persistedBody(operation, @{@"fetchRewardCampaigns": @NO}) completion:^(id json, NSInteger status) {
        if (tpk_isUnknownPersistedQuery(tpk_firstErrorMessage(TPKJSONAs(json, NSDictionary.class)))) {
            [self post:@{@"query": kTPKRawInventoryQuery} completion:^(id rawJSON, NSInteger rawStatus) {
                [self finishInventory:rawJSON status:rawStatus source:@"full-text" persistedRejected:YES];
            }];
            return;
        }
        [self finishInventory:json status:status source:operation[@"source"] persistedRejected:NO];
    }];
}

- (void)finishInventory:(id)json status:(NSInteger)status source:(NSString *)source persistedRejected:(BOOL)rejected {
    NSDictionary *root = TPKJSONAs(json, NSDictionary.class);
    NSString *message = tpk_firstErrorMessage(root);
    BOOL ok = root[@"data"] != nil && root[@"data"] != NSNull.null && !message;
    dispatch_async(dispatch_get_main_queue(), ^{
        if (ok) {
            self.inventoryFailures = 0;
            self.inventoryUnavailable = NO;
            TPKHealthReport(TPKHealthDrops, TPKHealthStatusOK,
                [NSString stringWithFormat:@"inventory checked (%@ request)", source]);
            return;
        }
        if (rejected) {
            self.inventoryUnavailable = YES;
            NSString *seen = [TPKGQLLearnedOperationNamesContaining(@"drop") componentsJoinedByString:@", "];
            tpk_dropsLog(@"inventory: stored and full-text requests refused (%@); drop-related app requests seen: %@",
                         message ?: @"?", seen.length ? seen : @"none");
            TPKHealthReport(TPKHealthDrops, TPKHealthStatusWarning,
                [NSString stringWithFormat:@"inventory check refused by Twitch (%@); app drop requests seen: %@. Live drop events are still claimed",
                 message ?: [NSString stringWithFormat:@"HTTP %ld", (long)status], seen.length ? seen : @"none"]);
            return;
        }
        self.inventoryFailures += 1;
        tpk_dropsLog(@"inventory check failed (HTTP %ld, %@), next try later", (long)status, message ?: @"?");
        TPKHealthReport(TPKHealthDrops, TPKHealthStatusWarning,
            [NSString stringWithFormat:@"inventory check failed (HTTP %ld %@), retrying later", (long)status, message ?: @""]);
    });
    if (ok) TPKDropsInspectGQLResponse([NSJSONSerialization dataWithJSONObject:root options:0 error:NULL]);
}

- (void)networkReturned {
    self.inventoryFailures = 0;
    self.inventoryUnavailable = NO;
}

@end

void TPKDropsNoteGQLRequest(NSURLRequest *request) {
    if (![request.URL.host isEqualToString:@"gql.twitch.tv"]) return;
    [[TPKDropsClaimer shared] noteRequest:request];
    TPKGQLNoteRequestBody(request.HTTPBody);
}

NSArray<NSString *> *TPKDropsTestClaimableIDs(NSData *data) {
    return [[TPKDropsClaimer shared] testClaimableIDs:data];
}

void TPKDropsInspectGQLResponse(NSData *data) {
    if (!TPKDropsAutoClaimEnabled() || data.length < 30 || data.length > 4 * 1024 * 1024) return;
    BOOL hasInstances = TPKDataContains(data, "dropInstanceID");
    BOOL hasCampaigns = TPKDataContains(data, "dropCampaign") || TPKDataContains(data, "DropCampaign");
    if (!hasInstances && !hasCampaigns) return;
    TPKGuardRun(TPKGuardFeatureLiveEvents, @"drops", ^{
        id root = [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL];
        if (!root) return;
        [[TPKDropsClaimer shared] walk:root parentName:nil depth:0];
        if (!tpk_dropsTesting()) {
            TPKHealthReport(TPKHealthDrops, TPKHealthStatusOK,
                hasInstances ? @"drop progress read from Twitch; finished drops are claimed"
                             : @"drop campaigns read from Twitch; nothing in progress yet");
        }
    });
}

void TPKDropsInspectWebSocketText(NSString *text) {
    if (!TPKDropsAutoClaimEnabled() || text.length < 20) return;
    if ([text rangeOfString:TPK_TWITCH_EVENT_DROP_CLAIM].location == NSNotFound) return;
    TPKGuardRun(TPKGuardFeatureLiveEvents, @"drop event", ^{
        NSCharacterSet *skip = [NSCharacterSet characterSetWithCharactersInString:@"\\\": "];
        NSRange range = [text rangeOfString:@"drop_instance_id"];
        while (range.location != NSNotFound) {
            NSUInteger start = NSMaxRange(range);
            while (start < text.length && [skip characterIsMember:[text characterAtIndex:start]]) start++;
            NSUInteger end = start;
            while (end < text.length && [text characterAtIndex:end] != '"' && [text characterAtIndex:end] != '\\') end++;
            if (end > start) [[TPKDropsClaimer shared] claim:[text substringWithRange:NSMakeRange(start, end - start)] name:nil];
            if (end >= text.length) break;
            range = [text rangeOfString:@"drop_instance_id" options:0 range:NSMakeRange(end, text.length - end)];
        }
    });
}

void TPKDropsAutoClaimSetup(void) {
    TPKNetworkMonitorStart();
    [NSNotificationCenter.defaultCenter addObserverForName:TPKNetworkDidBecomeReachableNotification object:nil
                                                    queue:NSOperationQueue.mainQueue
                                               usingBlock:^(__unused NSNotification *note) {
        [[TPKDropsClaimer shared] networkReturned];
    }];
    dispatch_async(dispatch_get_main_queue(), ^{
        [NSTimer scheduledTimerWithTimeInterval:20 repeats:YES block:^(__unused NSTimer *timer) {
            TPKGuardRun(TPKGuardFeatureLiveEvents, @"drops inventory", ^{ [[TPKDropsClaimer shared] checkInventory]; });
        }];
    });
}
