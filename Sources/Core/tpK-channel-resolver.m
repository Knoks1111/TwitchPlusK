#import "Core/tpK-channel-resolver.h"
#import "Core/tpK-core-manager.h"
#import "System/tpK-system-player-controls.h"
#import <objc/message.h>
#import <objc/runtime.h>

NSNotificationName const TPKChannelResolverDidChangeNotification = @"TPKChannelResolverDidChangeNotification";

@interface TPKChannelContext ()
@property (nonatomic, readwrite) uint32_t channelID;
@property (nonatomic, copy, readwrite) NSString *channelName;
@property (nonatomic, readwrite) TPKChannelMediaKind mediaKind;
@property (nonatomic, copy) NSString *videoID;
@end

@implementation TPKChannelContext
@end

@interface TPKChannelResolver ()
@property (atomic, strong) TPKChannelContext *context;
@end

@implementation TPKChannelResolver
+ (instancetype)sharedResolver {
    static TPKChannelResolver *resolver;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ resolver = [self new]; });
    return resolver;
}
@end

TPKChannelContext *TPKCurrentChannelContext(void) {
    return TPKChannelResolver.sharedResolver.context;
}

BOOL TPKChannelContextIsCurrent(TPKChannelContext *context) {
    return context && context == TPKCurrentChannelContext();
}

static void tpk_resolverLog(NSString *format, ...) {
    TPKManager *manager = TPKManager.sharedManager;
    if (!manager.logsEnabled || !manager.logChannelResolver) return;
    va_list arguments;
    va_start(arguments, format);
    NSString *message = [[NSString alloc] initWithFormat:format arguments:arguments];
    va_end(arguments);
    [manager log:@"[ChannelResolver] 🧭 %@", message];
}

static uint32_t TPKResolverParseChannelID(const char *text) {
    if (!text || !*text) return 0;
    uint32_t value = 0;
    for (const char *p = text; *p; p++) {
        if (*p < '0' || *p > '9') return 0;
        unsigned digit = (unsigned)(*p - '0');
        if (value > (UINT32_MAX - digit) / 10) return 0;
        value = value * 10 + digit;
    }
    return value;
}

static NSString *tpk_login(id value) {
    if (![value isKindOfClass:NSString.class] || ![value length]) return nil;
    static NSCharacterSet *invalid;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        invalid = [NSCharacterSet characterSetWithCharactersInString:@"abcdefghijklmnopqrstuvwxyz0123456789_"].invertedSet;
    });
    NSString *login = [value lowercaseString];
    return [login rangeOfCharacterFromSet:invalid].location == NSNotFound ? login : nil;
}

// Writes happen on the main thread; each selection is an immutable snapshot.
static void tpk_publish(uint32_t channelID, NSString *login, NSString *videoID) {
    TPKChannelResolver *resolver = TPKChannelResolver.sharedResolver;
    TPKChannelContext *previous = resolver.context;
    if ((!previous && !channelID) ||
        (previous.channelID == channelID && [previous.channelName isEqualToString:login] &&
         (previous.videoID == videoID || [previous.videoID isEqualToString:videoID]))) return;

    TPKChannelContext *next = nil;
    if (channelID) {
        next = [TPKChannelContext new];
        next.channelID = channelID;
        next.channelName = login;
        next.videoID = videoID;
        next.mediaKind = videoID ? TPKChannelMediaKindReplay : TPKChannelMediaKindLive;
    }
    resolver.context = next;
    dispatch_async(dispatch_get_main_queue(), ^{
        if (resolver.context != next) return;
        [NSNotificationCenter.defaultCenter postNotificationName:TPKChannelResolverDidChangeNotification
            object:resolver userInfo:next ? @{@"context": next} : nil];
    });
}

static __weak UIView *s_liveView;
static __weak UIView *s_navigationView;
static BOOL s_navigationSelected;
static BOOL s_navigationBound;
static __weak id s_legacyConnection;
static BOOL s_legacyVisible;
static __weak UIView *s_replayView;
static NSString *s_videoID;
static NSURLSessionDataTask *s_ownerTask;
static uint64_t s_preloadGeneration;

static void tpk_clearReplay(void) {
    [s_ownerTask cancel];
    s_ownerTask = nil;
    s_replayView = nil;
    s_videoID = nil;
}

static void tpk_selectLive(uint32_t channelID, NSString *login) {
    tpk_clearReplay();
    s_navigationSelected = YES;
    s_navigationBound = NO;
    s_navigationView = nil;
    s_legacyConnection = nil;
    tpk_publish(channelID, login, nil);
}

static void tpk_openLive(id name, id identifier) {
    if (!NSThread.isMainThread) {
        dispatch_async(dispatch_get_main_queue(), ^{ tpk_openLive(name, identifier); });
        return;
    }
    NSString *login = tpk_login(name);
    uint32_t channelID = [identifier isKindOfClass:NSString.class] ? TPKResolverParseChannelID([identifier UTF8String]) : 0;
    if (!channelID || !login) return;
    ++s_preloadGeneration;
    tpk_resolverLog(@"navigation opens id=%u login=%@", channelID, login);
    tpk_selectLive(channelID, login);
}

@interface NSObject (TPKResolverLegacyIdentity)
- (unsigned int)channelID;
- (NSString *)channelName;
@end

@interface NSObject (TPKResolverLegacy)
- (void)tpk_resolverConnect;
- (void)tpk_resolverSetChannelName:(id)name;
@end

static void tpk_confirmLegacy(id connection) {
    if (!NSThread.isMainThread) {
        dispatch_async(dispatch_get_main_queue(), ^{ tpk_confirmLegacy(connection); });
        return;
    }
    if (!connection || connection != s_legacyConnection || !s_legacyVisible ||
        !s_liveView.window || s_navigationSelected || s_replayView.window) return;
    if (![connection respondsToSelector:@selector(channelID)] ||
        ![connection respondsToSelector:@selector(channelName)]) return;
    uint32_t channelID = [connection channelID];
    NSString *login = tpk_login([connection channelName]);
    if (!channelID || !login) return;
    s_legacyConnection = nil;
    tpk_resolverLog(@"legacy confirms id=%u login=%@", channelID, login);
    tpk_publish(channelID, login, nil);
}

@implementation NSObject (TPKResolverLegacy)
- (void)tpk_resolverConnect {
    [self tpk_resolverConnect];
    dispatch_async(dispatch_get_main_queue(), ^{
        s_legacyConnection = self;
        tpk_confirmLegacy(self);
    });
}

- (void)tpk_resolverSetChannelName:(id)name {
    [self tpk_resolverSetChannelName:name];
    tpk_confirmLegacy(self);
}
@end

static NSString *tpk_videoIDFromURL(id value) {
    if (![value isKindOfClass:NSURL.class]) return nil;
    NSURL *url = value;
    if (![url.host.lowercaseString isEqualToString:@"usher.ttvnw.net"]) return nil;
    NSArray<NSString *> *parts = url.pathComponents;
    if (parts.count != 3 || ![parts[1] isEqualToString:@"vod"] || ![parts[2] hasSuffix:@".m3u8"]) return nil;
    NSString *videoID = parts[2].stringByDeletingPathExtension;
    static NSCharacterSet *nonDigits;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        nonDigits = [NSCharacterSet characterSetWithCharactersInString:@"0123456789"].invertedSet;
    });
    if (!videoID.length || videoID.length > 20 || [videoID rangeOfCharacterFromSet:nonDigits].location != NSNotFound)
        return nil;
    return videoID;
}

static id tpk_replayGetter(id object, SEL selector) {
    Method method = object ? class_getInstanceMethod(object_getClass(object), selector) : NULL;
    if (!method || method_getNumberOfArguments(method) != 2) return nil;
    char type[16];
    method_getReturnType(method, type, sizeof(type));
    return type[0] == '@' ? ((id (*)(id, SEL))objc_msgSend)(object, selector) : nil;
}

static NSString *tpk_visibleVideo(UIView *chat) {
    if (!chat.window) return nil;
    for (UIView *view = chat; view; view = view.superview)
        if (view.hidden || view.alpha <= 0) return nil;
    id player = tpk_playerActivePlayerForView(chat);
    return tpk_videoIDFromURL(tpk_replayGetter(player, @selector(path)));
}

static void tpk_requestOwner(NSString *videoID, NSDictionary<NSString *, NSString *> *headers) {
    NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:@"https://gql.twitch.tv/gql"]];
    request.HTTPMethod = @"POST";
    request.timeoutInterval = 12;
    request.allHTTPHeaderFields = headers;
    [request setValue:@"application/json" forHTTPHeaderField:@"Content-Type"];
    request.HTTPBody = [NSJSONSerialization dataWithJSONObject:@{
        @"operationName": @"TPKVideoOwner", @"variables": @{@"id": videoID},
        @"query": @"query TPKVideoOwner($id: ID!) { video(id: $id) { id owner { userID: id name: login } } }"
    } options:0 error:nil];
    __block __weak NSURLSessionDataTask *expectedTask;
    s_ownerTask = [NSURLSession.sharedSession dataTaskWithRequest:request completionHandler:
        ^(NSData *data, NSURLResponse *response, NSError *error) {
        NSInteger status = [response isKindOfClass:NSHTTPURLResponse.class] ? ((NSHTTPURLResponse *)response).statusCode : 0;
        id json = !error && status == 200 && data.length && data.length <= 65536
            ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
        id root = [json isKindOfClass:NSDictionary.class] ? json[@"data"] : nil;
        id video = [root isKindOfClass:NSDictionary.class] ? root[@"video"] : nil;
        id owner = [video isKindOfClass:NSDictionary.class] && [video[@"id"] isEqual:videoID] ? video[@"owner"] : nil;
        id ownerID = [owner isKindOfClass:NSDictionary.class] ? owner[@"userID"] : nil;
        uint32_t channelID = [ownerID isKindOfClass:NSString.class] ? TPKResolverParseChannelID([ownerID UTF8String]) : 0;
        NSString *login = channelID ? tpk_login(owner[@"name"]) : nil;
        dispatch_async(dispatch_get_main_queue(), ^{
            if (!expectedTask || expectedTask != s_ownerTask) return;
            s_ownerTask = nil;
            if (!s_replayView.window || ![videoID isEqualToString:tpk_visibleVideo(s_replayView)]) return;
            if (channelID && login) {
                tpk_resolverLog(@"VOD confirmed video=%@ id=%u login=%@", videoID, channelID, login);
                tpk_publish(channelID, login, videoID);
            } else {
                tpk_resolverLog(@"VOD owner unavailable video=%@ HTTP=%ld error=%ld", videoID, (long)status, (long)error.code);
            }
        });
    }];
    expectedTask = s_ownerTask;
    [s_ownerTask resume];
}

void TPKChannelResolverRefreshReplay(void) {
    if (!NSThread.isMainThread || !s_replayView.window) return;
    NSString *videoID = tpk_visibleVideo(s_replayView);
    if (!videoID || [s_videoID isEqualToString:videoID]) return;
    NSDictionary<NSString *, NSString *> *headers = [TPKManager.sharedManager tpk_twitchCredentialsSnapshot];
    if (!headers[@"Client-ID"].length) return;
    [s_ownerTask cancel];
    s_videoID = videoID;
    tpk_publish(0, nil, nil);
    tpk_requestOwner(videoID, headers);
}

void TPKChannelResolverNoteChatView(UIView *view, BOOL replay, BOOL legacy) {
    if (!NSThread.isMainThread || !view.window) return;
    TPKChannelResolverSetup();
    if (replay) {
        if (view != s_replayView) {
            ++s_preloadGeneration;
            tpk_clearReplay();
            s_replayView = view;
            s_navigationSelected = NO;
            s_liveView = nil;
            s_legacyConnection = nil;
            tpk_publish(0, nil, nil);
        }
        TPKChannelResolverRefreshReplay();
        return;
    }
    if (s_replayView || s_videoID) {
        tpk_clearReplay();
        if (TPKCurrentChannelContext().mediaKind == TPKChannelMediaKindReplay) tpk_publish(0, nil, nil);
    }
    if (s_navigationSelected) {
        if (!s_navigationBound) {
            s_navigationView = view;
            s_navigationBound = YES;
        } else if (s_navigationView != view && !s_navigationView.window) {
            s_navigationSelected = NO;
        }
    }
    s_liveView = view;
    s_legacyVisible = legacy;
    if (legacy) tpk_confirmLegacy(s_legacyConnection);
}

static void (*s_open)(id, SEL, id, id, BOOL, long long, long long, BOOL, id, id);
static void (*s_openAttributed)(id, SEL, id, id, BOOL, long long, long long, BOOL, id, id, id, id);

static void tpk_open(id self, SEL selector, id login, id channelID, BOOL dual, long long height,
                      long long width, BOOL encrypted, id medium, id content) {
    tpk_openLive(login, channelID);
    s_open(self, selector, login, channelID, dual, height, width, encrypted, medium, content);
}

static void tpk_openAttributed(id self, SEL selector, id login, id channelID, BOOL dual, long long height,
                               long long width, BOOL encrypted, id medium, id content, id session, id raid) {
    tpk_openLive(login, channelID);
    s_openAttributed(self, selector, login, channelID, dual, height, width, encrypted, medium, content, session, raid);
}

typedef void (^TPKPreloadResolve)(id);
typedef void (^TPKPreloadReject)(NSString *, NSString *, NSError *);
static void (*s_awaitPreload)(id, SEL, NSString *, TPKPreloadResolve, TPKPreloadReject);

static NSDictionary *tpk_preloadDictionary(id object) {
    return [object isKindOfClass:NSDictionary.class] ? object : nil;
}

static uint32_t tpk_preloadChannelID(id value, NSString *login) {
    if ([value isKindOfClass:NSString.class]) {
        NSData *json = [value dataUsingEncoding:NSUTF8StringEncoding];
        value = json ? [NSJSONSerialization JSONObjectWithData:json options:0 error:NULL] : nil;
    }
    NSDictionary *data = tpk_preloadDictionary(tpk_preloadDictionary(value)[@"data"]);
    NSDictionary *user = tpk_preloadDictionary(data[@"user"]);
    NSString *identifier = user[@"id"];
    if (![login isEqualToString:tpk_login(user[@"login"])] || ![identifier isKindOfClass:NSString.class]) return 0;
    return TPKResolverParseChannelID(identifier.UTF8String);
}

static void tpk_awaitPreload(id self, SEL selector, NSString *name, TPKPreloadResolve resolve, TPKPreloadReject reject) {
    NSString *login = tpk_login(name);
    if (!login || !resolve) {
        s_awaitPreload(self, selector, name, resolve, reject);
        return;
    }

    __block uint64_t generation;
    void (^begin)(void) = ^{
        generation = ++s_preloadGeneration;
        tpk_resolverLog(@"RN theatre preload requested login=%@", login);
    };
    if (NSThread.isMainThread) begin();
    else dispatch_async(dispatch_get_main_queue(), begin);

    TPKPreloadReject observeReject = nil;
    if (reject) {
        observeReject = ^(NSString *code, NSString *message, NSError *error) {
            reject(code, message, error);
            dispatch_async(dispatch_get_main_queue(), ^{
                if (generation == s_preloadGeneration)
                    tpk_resolverLog(@"RN theatre preload rejected login=%@", login);
            });
        };
    }
    s_awaitPreload(self, selector, name, ^(id value) {
        resolve(value);
        uint32_t channelID = tpk_preloadChannelID(value, login);
        dispatch_async(dispatch_get_main_queue(), ^{
            if (generation != s_preloadGeneration) return;
            if (!channelID) {
                tpk_resolverLog(@"RN theatre preload returned no matching ID login=%@", login);
                return;
            }
            TPKChannelContext *current = TPKCurrentChannelContext();
            if (current.mediaKind == TPKChannelMediaKindLive && current.channelID == channelID &&
                [current.channelName isEqualToString:login]) return;
            tpk_selectLive(channelID, login);
            tpk_resolverLog(@"RN theatre preload published id=%u login=%@", channelID, login);
        });
    }, observeReject);
}

static void tpk_installPreload(void) {
    if (s_awaitPreload) return;
    Class cls = NSClassFromString(@"TwitchRNTheatrePreload");
    SEL selector = NSSelectorFromString(@"awaitTheatrePreload:resolver:rejecter:");
    Method method = class_getInstanceMethod(cls, selector);
    if (!method || method_getNumberOfArguments(method) != 5) return;
    char type[8];
    method_getReturnType(method, type, sizeof(type));
    if (type[0] != 'v') return;
    for (unsigned i = 2; i <= 4; ++i) {
        method_getArgumentType(method, i, type, sizeof(type));
        if (type[0] != '@' || (i > 2 && type[1] != '?')) return;
    }
    s_awaitPreload = (void *)method_setImplementation(method, (IMP)tpk_awaitPreload);
    tpk_resolverLog(@"RN theatre preload hook installed");
}

static IMP tpk_installOpen(Class cls, SEL selector, IMP replacement, unsigned count) {
    Method method = class_getInstanceMethod(cls, selector);
    if (!method || method_getNumberOfArguments(method) != count) return NULL;
    char type[16];
    method_getReturnType(method, type, sizeof(type));
    if (type[0] != 'v') return NULL;
    for (unsigned index = 0; index < count; index++) {
        method_getArgumentType(method, index, type, sizeof(type));
        if (type[0] != "@:@@BqqB@@@@"[index]) return NULL;
    }
    return class_replaceMethod(cls, selector, replacement, method_getTypeEncoding(method)) ?: method_getImplementation(method);
}

void TPKChannelResolverSetup(void) {
    if (!NSThread.isMainThread) {
        dispatch_async(dispatch_get_main_queue(), ^{ TPKChannelResolverSetup(); });
        return;
    }
    if (!s_open || !s_openAttributed) {
        Class navigation = NSClassFromString(@"TwitchRNHostNavigation");
        if (!s_open) s_open = (void *)tpk_installOpen(navigation,
            NSSelectorFromString(@"openChannel:channelId:isDualFormat:videoHeight:videoWidth:isEncrypted:medium:content:"),
            (IMP)tpk_open, 10);
        if (!s_openAttributed) s_openAttributed = (void *)tpk_installOpen(navigation,
            NSSelectorFromString(@"openChannelWithAttribution:channelId:isDualFormat:videoHeight:videoWidth:isEncrypted:medium:content:originalPlaySessionId:raidId:"),
            (IMP)tpk_openAttributed, 12);
    }
    tpk_installPreload();
    static BOOL legacyInstalled;
    if (legacyInstalled) return;
    Class legacy = NSClassFromString(@"Twitch.ChannelChatConnectionController") ?:
        NSClassFromString(@"_TtC6Twitch31ChannelChatConnectionController");
    if (!class_getInstanceMethod(legacy, @selector(connect)) ||
        !class_getInstanceMethod(legacy, @selector(setChannelName:))) return;
    for (NSString *selector in @[@"connect", @"setChannelName:"]) {
        Method method = class_getInstanceMethod(legacy, NSSelectorFromString(selector));
        class_addMethod(legacy, NSSelectorFromString(selector), method_getImplementation(method), method_getTypeEncoding(method));
    }
    tpk_swizzle(legacy, NSObject.class, @selector(connect), @selector(tpk_resolverConnect));
    tpk_swizzle(legacy, NSObject.class, @selector(setChannelName:), @selector(tpk_resolverSetChannelName:));
    legacyInstalled = YES;
}
