#import "System/tpK-system-autoclaim.h"
#import "Core/tpK-core-manager.h"
#import <objc/runtime.h>
#include <ctype.h>

static NSString *const kAutoClaimPreference = @"TCDBGLiveAutoCollectChannelPoints";
static NSDictionary<NSString *, NSString *> *s_claimHeaders;
static NSMutableOrderedSet<NSString *> *s_seenClaims;
static char kPointsResponse;
static const NSUInteger kPointsResponseLimit = 256 * 1024;

static BOOL TPKAutoClaimEnabled(void) {
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    return ![defaults objectForKey:kAutoClaimPreference] || [defaults boolForKey:kAutoClaimPreference];
}

static BOOL TPKIsTwitchGQL(NSURLRequest *request) {
    NSURL *url = request.URL;
    return [url.scheme isEqualToString:@"https"] && [url.host.lowercaseString isEqualToString:@"gql.twitch.tv"] &&
        [url.path isEqualToString:@"/gql"] && ![request valueForHTTPHeaderField:@"X-TAS-Internal"].length;
}

static BOOL TPKAutoClaimLogsEnabled(void) {
    TPKManager *manager = TPKManager.sharedManager;
    return manager.logsEnabled && manager.logChannelPoints;
}

static void TPKAutoClaimLog(NSString *message) {
    if (TPKAutoClaimLogsEnabled()) [[TPKManager sharedManager] log:@"[ChannelPoints] [AutoClaim] %@", message];
}

static NSDictionary *TPKPointsObject(id object) {
    return [object isKindOfClass:NSDictionary.class] ? object : nil;
}

static NSString *TPKPointsString(id value) {
    return [value isKindOfClass:NSString.class] && [value length] > 0 && [value length] <= 128 ? value : nil;
}

void TPKAutoClaimObserveRequest(NSURLRequest *request) {
    if (!TPKIsTwitchGQL(request) || !TPKAutoClaimEnabled()) return;
    NSString *auth = [request valueForHTTPHeaderField:@"Authorization"];
    NSString *clientID = [request valueForHTTPHeaderField:@"Client-ID"];
    NSString *lowercaseAuth = auth.lowercaseString;
    if (!clientID.length || (![lowercaseAuth hasPrefix:@"oauth "] && ![lowercaseAuth hasPrefix:@"bearer "])) return;
    NSString *integrity = [request valueForHTTPHeaderField:@"Client-Integrity"];
    @synchronized (kAutoClaimPreference) {
        BOOL sameAccount = [s_claimHeaders[@"Authorization"] isEqualToString:auth] &&
            [s_claimHeaders[@"Client-ID"] isEqualToString:clientID];
        if (sameAccount && s_claimHeaders[@"Client-Integrity"].length && !integrity.length) return;
        if (sameAccount && (integrity == s_claimHeaders[@"Client-Integrity"] ||
            [s_claimHeaders[@"Client-Integrity"] isEqualToString:integrity])) return;
        NSMutableDictionary *headers = [@{@"Authorization": auth, @"Client-ID": clientID} mutableCopy];
        for (NSString *name in @[@"Client-Integrity", @"Client-Version", @"Client-Session-ID", @"X-Device-ID"]) {
            NSString *value = [request valueForHTTPHeaderField:name];
            if (value.length) headers[name] = value;
        }
        if (!sameAccount) [s_seenClaims removeAllObjects];
        s_claimHeaders = headers.copy;
    }
}

static void TPKClaimPoints(NSString *claimID, NSString *channelID, NSString *source) {
    if (!claimID.length || !channelID.length || !TPKAutoClaimEnabled()) return;
    NSDictionary<NSString *, NSString *> *headers;
    @synchronized (kAutoClaimPreference) {
        headers = s_claimHeaders;
        if (headers) {
            if (!s_seenClaims) s_seenClaims = [NSMutableOrderedSet orderedSet];
            if ([s_seenClaims containsObject:claimID]) return;
            if (s_seenClaims.count >= 64) [s_seenClaims removeObjectAtIndex:0];
            [s_seenClaims addObject:claimID];
        }
    }
    if (!headers) {
        TPKAutoClaimLog(@"Bonus detected, waiting for Twitch request headers");
        return;
    }
    NSDictionary *payload = @{
        @"operationName": @"ClaimCommunityPoints",
        @"variables": @{@"input": @{@"channelID": channelID, @"claimID": claimID}},
        @"extensions": @{@"persistedQuery": @{@"version": @1,
            @"sha256Hash": @"46aaeebe02c99afdf4fc97c7c0cba964124bf6b0af229395f1f6d1feed05b3d0"}},
    };
    NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:@"https://gql.twitch.tv/gql"]];
    request.HTTPMethod = @"POST";
    request.allHTTPHeaderFields = headers;
    [request setValue:@"application/json" forHTTPHeaderField:@"Content-Type"];
    request.HTTPBody = [NSJSONSerialization dataWithJSONObject:payload options:0 error:nil];
    if (!request.HTTPBody.length) return;
    if (TPKAutoClaimLogsEnabled()) TPKAutoClaimLog([NSString stringWithFormat:@"Bonus detected via %@, sending claim", source]);
    [[NSURLSession.sharedSession dataTaskWithRequest:request completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
        if (!TPKAutoClaimLogsEnabled()) return;
        NSInteger status = [response isKindOfClass:NSHTTPURLResponse.class] ? ((NSHTTPURLResponse *)response).statusCode : 0;
        id json = data.length ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
        NSDictionary *result = TPKPointsObject([TPKPointsObject(json) objectForKey:@"data"]);
        id errors = TPKPointsObject(json)[@"errors"];
        BOOL failed = error || status < 200 || status >= 300 || ([errors isKindOfClass:NSArray.class] && [errors count]) ||
            !TPKPointsObject(result[@"claimCommunityPoints"]);
        TPKAutoClaimLog([NSString stringWithFormat:@"Claim %@ (HTTP %ld, error %ld)",
            failed ? @"failed" : @"accepted", (long)status, (long)error.code]);
    }] resume];
}

static BOOL TPKPointsRequest(NSURLRequest *request) {
    if (!TPKIsTwitchGQL(request) || !request.HTTPBody.length) return NO;
    static NSData *operation;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ operation = [@"ChatChannelPoints" dataUsingEncoding:NSUTF8StringEncoding]; });
    NSData *body = request.HTTPBody;
    return [body rangeOfData:operation options:0 range:NSMakeRange(0, body.length)].location != NSNotFound;
}

static void TPKFindAvailableClaim(id node, NSString *channelID, NSUInteger depth) {
    if (depth >= 12) return;
    if ([node isKindOfClass:NSArray.class]) {
        for (id child in node) TPKFindAvailableClaim(child, channelID, depth + 1);
        return;
    }
    NSDictionary *dict = TPKPointsObject(node);
    if (!dict) return;
    NSDictionary *channel = TPKPointsObject(dict[@"channel"]);
    NSString *localChannel = TPKPointsString(dict[@"channelID"]) ?: TPKPointsString(dict[@"channel_id"]) ?:
        TPKPointsString(channel[@"id"]) ?: channelID;
    if ([dict[@"__typename"] isEqual:@"Channel"]) localChannel = TPKPointsString(dict[@"id"]) ?: localChannel;
    NSDictionary *claim = TPKPointsObject(dict[@"availableClaim"]);
    if (claim) TPKClaimPoints(TPKPointsString(claim[@"id"]),
        TPKPointsString(claim[@"channelID"]) ?: TPKPointsString(claim[@"channel_id"]) ?: localChannel, @"GraphQL");
    for (NSString *key in dict) {
        id child = dict[key];
        if ([child isKindOfClass:NSDictionary.class] || [child isKindOfClass:NSArray.class])
            TPKFindAvailableClaim(child, localChannel, depth + 1);
    }
}

static BOOL TPKResponseHasAvailableClaim(NSData *data) {
    static NSData *field;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ field = [@"\"availableClaim\"" dataUsingEncoding:NSUTF8StringEncoding]; });
    const uint8_t *bytes = data.bytes;
    NSUInteger start = 0;
    while (start < data.length) {
        NSRange match = [data rangeOfData:field options:0 range:NSMakeRange(start, data.length - start)];
        if (match.location == NSNotFound) return NO;
        start = NSMaxRange(match);
        NSUInteger cursor = start;
        while (cursor < data.length && isspace(bytes[cursor])) cursor++;
        if (cursor == data.length || bytes[cursor++] != ':') continue;
        while (cursor < data.length && isspace(bytes[cursor])) cursor++;
        if (cursor < data.length && bytes[cursor] == '{') return YES;
    }
    return NO;
}

static void TPKInspectPointsResponse(NSURLRequest *request, NSData *data) {
    if (!data.length || data.length > kPointsResponseLimit || !TPKAutoClaimEnabled() ||
        !TPKResponseHasAvailableClaim(data)) return;
    TPKAutoClaimObserveRequest(request);
    id json = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
    if (![json isKindOfClass:NSArray.class] && !TPKPointsObject(json)) return;
    id input = [NSJSONSerialization JSONObjectWithData:request.HTTPBody options:0 error:nil];
    NSArray *operations = [input isKindOfClass:NSArray.class] ? input : (input ? @[input] : @[]);
    NSArray *results = [json isKindOfClass:NSArray.class] ? json : @[json];
    for (NSUInteger index = 0; index < results.count; index++) {
        NSDictionary *result = TPKPointsObject(results[index]);
        NSDictionary *op = operations.count == results.count ? TPKPointsObject(operations[index]) : nil;
        NSString *name = TPKPointsString(TPKPointsObject(result[@"extensions"])[@"operationName"]) ?: TPKPointsString(op[@"operationName"]);
        if (![name isEqualToString:@"ChatChannelPoints"]) continue;
        NSDictionary *variables = TPKPointsObject(op[@"variables"]);
        TPKFindAvailableClaim(result[@"data"], TPKPointsString(variables[@"channelID"]) ?: TPKPointsString(variables[@"channelId"]), 0);
    }
}

void TPKAutoClaimObserveResponse(NSURLRequest *request, NSData *data) {
    if (TPKPointsRequest(request)) TPKInspectPointsResponse(request, data);
}

void TPKAutoClaimReceiveData(NSURLSessionDataTask *task, NSData *data) {
    if (![task.originalRequest.URL.host isEqualToString:@"gql.twitch.tv"]) return;
    id buffer = objc_getAssociatedObject(task, &kPointsResponse);
    if (buffer == NSNull.null) return;
    if (!buffer) {
        if (!TPKAutoClaimEnabled() || !TPKPointsRequest(task.originalRequest)) {
            objc_setAssociatedObject(task, &kPointsResponse, NSNull.null, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            return;
        }
        buffer = [NSMutableData data];
        objc_setAssociatedObject(task, &kPointsResponse, buffer, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    NSMutableData *bytes = buffer;
    if (data.length <= kPointsResponseLimit - bytes.length) [bytes appendData:data];
    else objc_setAssociatedObject(task, &kPointsResponse, NSNull.null, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

void TPKAutoClaimCompleteTask(NSURLSessionTask *task, NSError *error) {
    id bytes = objc_getAssociatedObject(task, &kPointsResponse);
    if (!bytes) return;
    objc_setAssociatedObject(task, &kPointsResponse, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    if (bytes == NSNull.null || error || ![task.response isKindOfClass:NSHTTPURLResponse.class]) return;
    NSInteger status = ((NSHTTPURLResponse *)task.response).statusCode;
    if (status >= 200 && status < 300) TPKInspectPointsResponse(task.originalRequest, bytes);
}

void TPKAutoClaimObserveFrame(NSString *frame) {
    if (![frame hasPrefix:@"{"] || ![frame containsString:@"claim-available"] || !TPKAutoClaimEnabled()) return;
    NSDictionary *outer = TPKPointsObject([NSJSONSerialization JSONObjectWithData:
        [frame dataUsingEncoding:NSUTF8StringEncoding] options:0 error:nil]);
    id pubsub = TPKPointsObject(outer[@"notification"])[@"pubsub"];
    if (![pubsub isKindOfClass:NSString.class]) return;
    NSDictionary *event = TPKPointsObject([NSJSONSerialization JSONObjectWithData:
        [pubsub dataUsingEncoding:NSUTF8StringEncoding] options:0 error:nil]);
    if (![event[@"type"] isEqual:@"claim-available"]) return;
    NSDictionary *claim = TPKPointsObject(TPKPointsObject(event[@"data"])[@"claim"]);
    TPKClaimPoints(TPKPointsString(claim[@"id"]), TPKPointsString(claim[@"channel_id"]), @"WebSocket");
}
