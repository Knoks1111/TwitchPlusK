#import <UIKit/UIKit.h>
#import <objc/runtime.h>
#include <stdatomic.h>
#import "Adblock/Proxy/tpK-adblock-data.h"
#import "Adblock/Proxy/tpK-adblock-proxy.h"
#import "Adblock/tpK-adblock-runtime.h"
#import "Adblock/tpK-adblock-settings.h"
#import "Chat/Emote/tpK-chat-emotes.h"
#import "Chat/Emote/UIKit/VOD/tpK-chat-vod-emotes.h"
#import "Chat/Appearance/tpK-7tv-cosmetics.h"
#import "Chat/tpK-chat-runtime.h"
#import "Core/tpK-channel-resolver.h"
#import "Core/tpK-core-manager.h"
#import "Emote/tpK-emote-catalog.h"
#import "Emote/tpK-emote-image-transport.h"
#import "Picker/tpK-emote-autocomplete.h"
#import "Picker/tpK-native-emote-picker.h"
#import "Settings/tpK-hook-diagnostics.h"
#import "Settings/tpK-settings-controller.h"
#import "Settings/tpK-tap-logger.h"
#import "System/tpK-system-autoclaim.h"
#import "System/tpK-system-chat-highlights.h"
#import "System/tpK-system-default-quality.h"
#import "System/tpK-system-home-features.h"
#import "System/tpK-system-player-controls.h"
#import "System/tpK-system-player-gestures.h"
#import "System/tpK-system-screen-layout.h"
#import "System/tpK-system-tab-and-launch.h"
#import "System/tpK-system-update-checker.h"
#import "UI/tpK-oled-mode.h"

#pragma mark - Hook installation

static char HookAliasesKey;

static BOOL MatchingSignatures(Method original, Method replacement) {
    if (!original || !replacement) return NO;
    const char *originalTypes = method_getTypeEncoding(original);
    const char *replacementTypes = method_getTypeEncoding(replacement);
    if (!originalTypes || !replacementTypes) return NO;
    NSMethodSignature *left = [NSMethodSignature signatureWithObjCTypes:originalTypes];
    NSMethodSignature *right = [NSMethodSignature signatureWithObjCTypes:replacementTypes];
    if (!left || !right) return NO;
    if (left.numberOfArguments != right.numberOfArguments || strcmp(left.methodReturnType, right.methodReturnType)) return NO;
    for (NSUInteger index = 0; index < left.numberOfArguments; index++) {
        if (strcmp([left getArgumentTypeAtIndex:index], [right getArgumentTypeAtIndex:index])) return NO;
    }
    return YES;
}

static BOOL InstallHook(Class target, Class source, SEL selector, SEL alias, BOOL checkOnly) {
    if (!target || !source || selector == alias) return NO;
    @synchronized (target) {
        NSMutableDictionary *installed = objc_getAssociatedObject(target, &HookAliasesKey);
        NSString *name = NSStringFromSelector(alias);
        NSString *selectorName = NSStringFromSelector(selector);
        if (installed[name]) return [installed[name] isEqualToString:selectorName];

        Method original = class_getInstanceMethod(target, selector);
        Method replacement = class_getInstanceMethod(source, alias);
        if (!MatchingSignatures(original, replacement)) return NO;
        IMP hook = method_getImplementation(replacement);
        IMP current = method_getImplementation(original);
        Method previousAlias = class_getInstanceMethod(target, alias);
        if (current == hook) return previousAlias && method_getImplementation(previousAlias) != hook;
        if (previousAlias && method_getImplementation(previousAlias) != hook) return NO;
        if (checkOnly) return YES;
        const char *types = method_getTypeEncoding(original);
        class_replaceMethod(target, alias, current, types);
        class_replaceMethod(target, selector, hook, types);
        if (!installed) {
            installed = [NSMutableDictionary dictionary];
            objc_setAssociatedObject(target, &HookAliasesKey, installed, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
        installed[name] = selectorName;
        return YES;
    }
}

BOOL tpk_swizzle(Class target, Class source, SEL selector, SEL alias) {
    BOOL installed = InstallHook(target, source, selector, alias, NO);
    if (!installed) {
        [TPKManager.sharedManager log:@"⚠️ Hook unavailable: %@ %@", NSStringFromClass(target), NSStringFromSelector(selector)];
    }
    return installed;
}

#pragma mark - Request preparation

static BOOL InstallGraphQLDelegates(void);
static NSString *const InternalVAFTHeader = @"X-TAS-Internal";

static BOOL IsGraphQLHost(NSString *host) {
    return host.length && [host caseInsensitiveCompare:@"gql.twitch.tv"] == NSOrderedSame;
}

static BOOL IsTwitchCredentialRequest(NSURLRequest *request) {
    NSURL *url = request.URL;
    return [url.scheme.lowercaseString isEqualToString:@"https"] && IsGraphQLHost(url.host) &&
        !url.user && !url.password && (!url.port || url.port.integerValue == 443) &&
        ![request valueForHTTPHeaderField:InternalVAFTHeader].length;
}

static NSString *Header(NSDictionary *fields, NSString *name) {
    for (id key in fields) {
        if ([key isKindOfClass:NSString.class] && [key caseInsensitiveCompare:name] == NSOrderedSame) {
            id value = fields[key];
            return [value isKindOfClass:NSString.class] ? value : nil;
        }
    }
    return nil;
}

static NSURLRequest *PrepareRequest(NSURLSession *session, NSURLRequest *request, BOOL emoteImages) {
    if (IsTwitchCredentialRequest(request)) {
        NSString *token = [request valueForHTTPHeaderField:@"Authorization"];
        NSString *client = [request valueForHTTPHeaderField:@"Client-ID"];
        NSDictionary *headers = session.configuration.HTTPAdditionalHeaders;
        if (!Header(headers, InternalVAFTHeader).length) {
            NSURLRequest *observed = request;
            if (!token.length || !client.length) {
                token = token.length ? token : Header(headers, @"Authorization");
                client = client.length ? client : Header(headers, @"Client-ID");
                if (token.length && client.length) {
                    NSMutableURLRequest *effective = [request mutableCopy];
                    [effective setValue:token forHTTPHeaderField:@"Authorization"];
                    [effective setValue:client forHTTPHeaderField:@"Client-ID"];
                    observed = effective;
                }
            }
            if (token.length && client.length) [TPKManager.sharedManager saveTwitchToken:token clientID:client];
            TPKAutoClaimObserveRequest(observed);
        }
    }
    if (emoteImages) request = TPKChatEmotesImageRequest(request);

    BOOL blocked = NO;
    NSURLRequest *prepared = TPKAdblockPrepareRequest(request, &blocked);
    return blocked ? nil : prepared;
}

static _Thread_local void *PreparedSession;
static _Thread_local void *PreparedRequest;

static BOOL IsNestedRequest(NSURLSession *session, NSURLRequest *request) {
    return PreparedSession == (__bridge void *)session &&
        (PreparedRequest == (__bridge void *)request || [request isEqual:(__bridge NSURLRequest *)PreparedRequest]);
}

static BOOL IsNestedURL(NSURLSession *session, NSURL *url) {
    return PreparedSession == (__bridge void *)session &&
        [((__bridge NSURLRequest *)PreparedRequest).URL isEqual:url];
}

static NSURLRequest *ImageRequestForURL(NSURL *url) {
    if (TPKEmoteImageProviderURL(url)) return [NSURLRequest requestWithURL:url];
    if (![url.host.lowercaseString isEqualToString:@"static-cdn.jtvnw.net"]) return nil;
    NSURLRequest *request = TPKChatEmotesImageRequest([NSURLRequest requestWithURL:url]);
    return [request.URL isEqual:url] ? nil : request;
}

static id CreatePreparedTask(NSURLSession *session, NSURLRequest *request, id (^create)(void)) {
    void *previousSession = PreparedSession;
    void *previousRequest = PreparedRequest;
    PreparedSession = (__bridge void *)session;
    PreparedRequest = (__bridge void *)request;
    @try {
        return create();
    } @finally {
        PreparedSession = previousSession;
        PreparedRequest = previousRequest;
    }
}

typedef void (^TPKTaskCompletion)(NSData *, NSURLResponse *, NSError *);

static BOOL SuccessfulHTTP(NSURLResponse *response) {
    if (![response isKindOfClass:NSHTTPURLResponse.class]) return NO;
    NSInteger status = ((NSHTTPURLResponse *)response).statusCode;
    return status >= 200 && status < 300;
}

static TPKTaskCompletion GraphQLCompletion(NSURLRequest *request, TPKTaskCompletion completion) {
    BOOL picker = TPKNativePickerRequestMatches(request);
    TPKChannelContext *context = picker ? TPKCurrentChannelContext() : nil;
    return ^(NSData *data, NSURLResponse *response, NSError *error) {
        if (!error) {
            BOOL success = SuccessfulHTTP(response);
            if (success) TPKAutoClaimObserveResponse(request, data);
            if (data) data = TPKAdblockTransformResponseData(data, request);
            if (success && picker) data = TPKNativePickerTransform(data, request, context);
            if (success) data = TPKVODEmotesTransform(data, request);
            if (success) data = TPKSevenTVCosmeticsTransformGQL(data, request);
        }
        completion(data, response, error);
    };
}

@implementation NSURLSession (TPKRuntimeRequests)

- (NSURLSessionDataTask *)tpk_dataTaskWithRequest:(NSURLRequest *)request {
    if (TPKAdblockIsInternalProxyDispatch() || TPKEmoteImageRequestIsInternal(request) || IsNestedRequest(self, request))
        return [self tpk_dataTaskWithRequest:request];
    request = PrepareRequest(self, request, YES);
    if (!request) return nil;

    if (IsGraphQLHost(request.URL.host)) InstallGraphQLDelegates();
    NSURLSession *session = TPKEmoteImageProviderURL(request.URL) && self == NSURLSession.sharedSession
        ? TPKEmoteImageSession() : self;
    NSURLSessionDataTask *task = TPKAdblockCreateConnectTaskIfNeeded(self, request)
        ?: CreatePreparedTask(session, request, ^{
            return session == self ? [self tpk_dataTaskWithRequest:request] : [session dataTaskWithRequest:request];
        });
    TPKVODEmotesTrack(task, request);
    TPKVODEmotesNoteSession(task, session);
    return task;
}

- (NSURLSessionDataTask *)tpk_dataTaskWithRequest:(NSURLRequest *)request completionHandler:(TPKTaskCompletion)completion {
    if (TPKAdblockIsInternalProxyDispatch() || TPKEmoteImageRequestIsInternal(request) || IsNestedRequest(self, request))
        return [self tpk_dataTaskWithRequest:request completionHandler:completion];
    request = PrepareRequest(self, request, YES);
    if (!request) return nil;

    if (completion && IsGraphQLHost(request.URL.host)) {
        return CreatePreparedTask(self, request, ^{
            return [self tpk_dataTaskWithRequest:request completionHandler:GraphQLCompletion(request, completion)];
        });
    }

    NSURLSession *session = TPKEmoteImageProviderURL(request.URL) && self == NSURLSession.sharedSession
        ? TPKEmoteImageSession() : self;
    return TPKAdblockCreateConnectTaskWithCompletionIfNeeded(self, request, completion)
        ?: CreatePreparedTask(session, request, ^{
            return session == self ? [self tpk_dataTaskWithRequest:request completionHandler:completion]
                : [session dataTaskWithRequest:request completionHandler:completion];
        });
}

- (NSURLSessionDataTask *)tpk_dataTaskWithURL:(NSURL *)url completionHandler:(TPKTaskCompletion)completion {
    if (!TPKAdblockIsInternalProxyDispatch() && !IsNestedURL(self, url)) {
        NSURLRequest *image = ImageRequestForURL(url);
        if (image) return [self dataTaskWithRequest:image completionHandler:completion];
        NSString *host = url.host;
        if (TPKAdblockIsEnabled() && (TPKAdblockIsAdHost(host) || TPKAdblockIsMasterPlaylistHost(host))) {
            return [self dataTaskWithRequest:[NSURLRequest requestWithURL:url] completionHandler:completion];
        }
    }
    return [self tpk_dataTaskWithURL:url completionHandler:completion];
}

- (NSURLSessionDataTask *)tpk_dataTaskWithURL:(NSURL *)url {
    if (!TPKAdblockIsInternalProxyDispatch() && !IsNestedURL(self, url)) {
        NSURLRequest *image = ImageRequestForURL(url);
        if (image) return [self dataTaskWithRequest:image];
    }
    return [self tpk_dataTaskWithURL:url];
}

- (NSURLSessionUploadTask *)tpk_uploadTaskWithRequest:(NSURLRequest *)request fromData:(NSData *)body {
    if (TPKAdblockIsInternalProxyDispatch() || TPKEmoteImageRequestIsInternal(request) || IsNestedRequest(self, request))
        return [self tpk_uploadTaskWithRequest:request fromData:body];
    request = PrepareRequest(self, request, NO);
    if (!request) return nil;
    return CreatePreparedTask(self, request, ^{
        return [self tpk_uploadTaskWithRequest:request fromData:TPKAdblockTransformRequestData(body, request)];
    });
}

@end

#pragma mark - GraphQL delegates

typedef void (^TPKResponseSink)(NSData *);
static _Thread_local void *ForwardedGraphQLTask;

static void ForwardGraphQL(NSURLSessionTask *task, dispatch_block_t deliver) {
    void *previous = ForwardedGraphQLTask;
    ForwardedGraphQLTask = (__bridge void *)task;
    @try {
        deliver();
    } @finally {
        ForwardedGraphQLTask = previous;
    }
}

static void DeliverVODChunk(NSURLSessionDataTask *task, NSData *data, TPKResponseSink sink) {
    if (!SuccessfulHTTP(task.response) || !TPKVODEmotesReceive(task, data, sink)) sink(data);
}

static void FinishVODResponse(NSURLSessionTask *task, NSError *error, TPKResponseSink sink) {
    NSData *data = TPKVODEmotesComplete(task, error);
    if (data) sink(data);
}

static char ApolloFeedBufferKey;
static const NSUInteger ApolloFeedLimit = 2 * 1024 * 1024;

static BOOL BufferApolloFeed(NSURLSessionDataTask *task, NSData *data, TPKResponseSink flush) {
    id state = objc_getAssociatedObject(task, &ApolloFeedBufferKey);
    if (state == NSNull.null) return NO;
    NSMutableData *buffer = state;
    if (!buffer) {
        NSURLRequest *request = task.currentRequest ?: task.originalRequest;
        if (!SuccessfulHTTP(task.response) || !IsTwitchCredentialRequest(request) ||
            ![request.URL.path isEqualToString:@"/gql"] ||
            (!TPKAdblockFeedAdsFilteringEnabled() && !tpk_keepLiveFeedPlayingEnabled())) {
            objc_setAssociatedObject(task, &ApolloFeedBufferKey, NSNull.null, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            return NO;
        }
        buffer = [NSMutableData data];
        objc_setAssociatedObject(task, &ApolloFeedBufferKey, buffer, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    if (data.length > ApolloFeedLimit - buffer.length) {
        objc_setAssociatedObject(task, &ApolloFeedBufferKey, NSNull.null, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        if (buffer.length) flush(buffer);
        return NO;
    }
    [buffer appendData:data];
    return YES;
}

@implementation NSObject (TPKRuntimeGraphQL)

- (void)tpk_apolloURLSession:(NSURLSession *)session dataTask:(NSURLSessionDataTask *)task didReceiveData:(NSData *)data {
    if (ForwardedGraphQLTask == (__bridge void *)task) {
        [self tpk_apolloURLSession:session dataTask:task didReceiveData:data];
        return;
    }
    TPKAutoClaimReceiveData(task, data);
    TPKResponseSink original = ^(NSData *chunk) {
        ForwardGraphQL(task, ^{ [self tpk_apolloURLSession:session dataTask:task didReceiveData:chunk]; });
    };
    TPKResponseSink deliver = ^(NSData *chunk) { DeliverVODChunk(task, chunk, original); };
    if (!BufferApolloFeed(task, data, deliver)) deliver(data);
}

- (void)tpk_apolloURLSession:(NSURLSession *)session task:(NSURLSessionTask *)task didCompleteWithError:(NSError *)error {
    if (ForwardedGraphQLTask == (__bridge void *)task) {
        [self tpk_apolloURLSession:session task:task didCompleteWithError:error];
        return;
    }
    TPKAutoClaimCompleteTask(task, error);
    TPKResponseSink original = ^(NSData *chunk) {
        ForwardGraphQL(task, ^{ [self tpk_apolloURLSession:session dataTask:(NSURLSessionDataTask *)task didReceiveData:chunk]; });
    };
    id buffer = objc_getAssociatedObject(task, &ApolloFeedBufferKey);
    objc_setAssociatedObject(task, &ApolloFeedBufferKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    if ([buffer isKindOfClass:NSData.class] && [buffer length]) {
        if (!error && SuccessfulHTTP(task.response)) {
            NSData *filtered = TPKAdblockTransformResponseDataForTransport(buffer,
                task.currentRequest ?: task.originalRequest, @"Apollo");
            DeliverVODChunk((NSURLSessionDataTask *)task, filtered, original);
        } else {
            original(buffer);
        }
    }
    FinishVODResponse(task, error, original);
    ForwardGraphQL(task, ^{ [self tpk_apolloURLSession:session task:task didCompleteWithError:error]; });
}

- (void)tpk_vodTKSession:(NSURLSession *)session dataTask:(NSURLSessionDataTask *)task didReceiveData:(NSData *)data {
    if (ForwardedGraphQLTask == (__bridge void *)task) {
        [self tpk_vodTKSession:session dataTask:task didReceiveData:data];
        return;
    }
    TPKAutoClaimReceiveData(task, data);
    TPKResponseSink original = ^(NSData *chunk) {
        ForwardGraphQL(task, ^{ [self tpk_vodTKSession:session dataTask:task didReceiveData:chunk]; });
    };
    TPKResponseSink deliver = ^(NSData *chunk) { DeliverVODChunk(task, chunk, original); };
    if (!TPKChatResponseReceive(task, data, YES, deliver)) deliver(data);
}

- (void)tpk_vodTKSession:(NSURLSession *)session task:(NSURLSessionTask *)task didCompleteWithError:(NSError *)error {
    if (ForwardedGraphQLTask == (__bridge void *)task) {
        [self tpk_vodTKSession:session task:task didCompleteWithError:error];
        return;
    }
    TPKAutoClaimCompleteTask(task, error);
    TPKResponseSink original = ^(NSData *chunk) {
        ForwardGraphQL(task, ^{ [self tpk_vodTKSession:session dataTask:(NSURLSessionDataTask *)task didReceiveData:chunk]; });
    };
    void (^finish)(void) = ^{
        FinishVODResponse(task, error, original);
        ForwardGraphQL(task, ^{ [self tpk_vodTKSession:session task:task didCompleteWithError:error]; });
    };
    if (!TPKChatResponseComplete(session, task, error, YES, ^(NSData *chunk) {
        DeliverVODChunk((NSURLSessionDataTask *)task, chunk, original);
    }, finish)) finish();
}

@end

static BOOL InstallDelegate(Class target, SEL receiveAlias, SEL completeAlias) {
    SEL receive = @selector(URLSession:dataTask:didReceiveData:);
    SEL complete = @selector(URLSession:task:didCompleteWithError:);
    if (!InstallHook(target, NSObject.class, receive, receiveAlias, YES) ||
        !InstallHook(target, NSObject.class, complete, completeAlias, YES)) return NO;
    return InstallHook(target, NSObject.class, receive, receiveAlias, NO) &&
        InstallHook(target, NSObject.class, complete, completeAlias, NO);
}

static BOOL InstallGraphQLDelegates(void) {
    static atomic_bool ready;
    static BOOL apolloInstalled, twitchKitInstalled;
    if (atomic_load(&ready)) return YES;
    @synchronized (NSURLSession.class) {
        if (!twitchKitInstalled) {
            Class twitchKit = NSClassFromString(@"TwitchKit.TKURLSessionClient")
                ?: NSClassFromString(@"_TtC9TwitchKit18TKURLSessionClient");
            twitchKitInstalled = InstallDelegate(twitchKit,
                @selector(tpk_vodTKSession:dataTask:didReceiveData:), @selector(tpk_vodTKSession:task:didCompleteWithError:));
        }
        if (!apolloInstalled) {
            Class apollo = NSClassFromString(@"Apollo.URLSessionClient");
            apolloInstalled = InstallDelegate(apollo, @selector(tpk_apolloURLSession:dataTask:didReceiveData:),
                @selector(tpk_apolloURLSession:task:didCompleteWithError:));
            if (apolloInstalled) TPKChatHighlightsInstallApollo(apollo);
        }
        BOOL installed = apolloInstalled && twitchKitInstalled;
        if (installed) atomic_store(&ready, true);
        return installed;
    }
}

static void InstallSessionClass(Class target) {
    tpk_swizzle(target, NSURLSession.class, @selector(dataTaskWithRequest:), @selector(tpk_dataTaskWithRequest:));
    tpk_swizzle(target, NSURLSession.class, @selector(dataTaskWithRequest:completionHandler:),
        @selector(tpk_dataTaskWithRequest:completionHandler:));
    tpk_swizzle(target, NSURLSession.class, @selector(dataTaskWithURL:completionHandler:),
        @selector(tpk_dataTaskWithURL:completionHandler:));
    tpk_swizzle(target, NSURLSession.class, @selector(dataTaskWithURL:), @selector(tpk_dataTaskWithURL:));
    tpk_swizzle(target, NSURLSession.class, @selector(uploadTaskWithRequest:fromData:),
        @selector(tpk_uploadTaskWithRequest:fromData:));
}

static void InstallNetworkHooks(void) {
    NSURLSessionConfiguration *standard = NSURLSessionConfiguration.defaultSessionConfiguration;
    NSURLSession *session = [NSURLSession sessionWithConfiguration:standard];
    InstallSessionClass(object_getClass(session));
    InstallSessionClass(object_getClass(NSURLSession.sharedSession));
    [session finishTasksAndInvalidate];

    if (!InstallGraphQLDelegates()) {
        for (NSNumber *seconds in @[@0.5, @2, @5, @10]) {
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(seconds.doubleValue * NSEC_PER_SEC)),
                dispatch_get_main_queue(), ^{
                    if (!InstallGraphQLDelegates() && seconds.intValue == 10)
                        [TPKManager.sharedManager log:@"⚠️ A Twitch GraphQL delegate is unavailable"];
                });
        }
    }
}

#pragma mark - Chat sockets

static NSString *SocketText(id payload) {
    if ([payload isKindOfClass:NSString.class]) return payload;
    if ([payload isKindOfClass:NSData.class])
        return [[NSString alloc] initWithData:payload encoding:NSUTF8StringEncoding];
    return nil;
}

static NSString *const Keepalive = @"{\"type\":\"keepalive\"}";

typedef void (^TPKWebSocketCompletion)(NSURLSessionWebSocketMessage *, NSError *);

@implementation NSURLSessionWebSocketTask (TPKRuntimeChat)

- (void)tpk_receiveMessageWithCompletionHandler:(TPKWebSocketCompletion)completion {
    [self tpk_receiveMessageWithCompletionHandler:^(NSURLSessionWebSocketMessage *message, NSError *error) {
        if (error || !message) {
            completion(message, error);
            return;
        }
        BOOL binary = message.type == NSURLSessionWebSocketMessageTypeData;
        NSString *text = binary ? SocketText(message.data) : message.string;
        if (text && TPKShouldHideHypeTrainFrame(text)) {
            NSURLSessionWebSocketMessage *replacement = binary
                ? [[NSURLSessionWebSocketMessage alloc] initWithData:[Keepalive dataUsingEncoding:NSUTF8StringEncoding]]
                : [[NSURLSessionWebSocketMessage alloc] initWithString:Keepalive];
            completion(replacement, nil);
            return;
        }
        if (text) TPKAutoClaimObserveFrame(text);
        completion(TPKSevenTVCosmeticsChatReceive(TPKChatEmotesReceiveLegacy(self, message)), nil);
    }];
}

@end

@implementation NSObject (TPKRuntimeRNChat)

- (void)tpk_rnChatWebSocket:(id)socket didReceiveMessage:(id)payload {
    NSString *text = SocketText(payload);
    if (TPKShouldHideHypeTrainFrame(text)) {
        id replacement = [payload isKindOfClass:NSData.class] ? [Keepalive dataUsingEncoding:NSUTF8StringEncoding] : Keepalive;
        [self tpk_rnChatWebSocket:socket didReceiveMessage:replacement];
        return;
    }
    [self tpk_rnChatWebSocket:socket didReceiveMessage:TPKSevenTVCosmeticsChatReceive(TPKChatEmotesReceive(socket, payload))];
    if (text.length) TPKAutoClaimObserveFrame(text);
}

@end

static void InstallChatSockets(void) {
    Class webSocket = NSClassFromString(@"NSURLSessionWebSocketTask");
    if (webSocket) {
        NSURLSession *session = [NSURLSession sessionWithConfiguration:NSURLSessionConfiguration.ephemeralSessionConfiguration];
        NSURLSessionWebSocketTask *probe = [session webSocketTaskWithURL:[NSURL URLWithString:@"wss://irc-ws.chat.twitch.tv/irc"]];
        tpk_swizzle(object_getClass(probe), webSocket, @selector(receiveMessageWithCompletionHandler:),
            @selector(tpk_receiveMessageWithCompletionHandler:));
        [probe cancel];
        [session finishTasksAndInvalidate];
    }
    Class rn = NSClassFromString(@"RCTWebSocketModule");
    SEL receive = @selector(webSocket:didReceiveMessage:);
    if ([rn instancesRespondToSelector:receive])
        tpk_swizzle(rn, NSObject.class, receive, @selector(tpk_rnChatWebSocket:didReceiveMessage:));
}

#pragma mark - View lifecycle

static BOOL IsReplayChat(UIView *view) {
    if (![view isKindOfClass:UITableView.class]) return NO;
    UIResponder *responder = view;
    for (NSUInteger depth = 0; responder && depth < 16; ++depth, responder = responder.nextResponder) {
        NSString *name = NSStringFromClass(responder.class);
        if ([name isEqualToString:@"Twitch.ChatReplayTableViewController"] ||
            [name isEqualToString:@"Twitch.ChatReplayViewController"] ||
            [name isEqualToString:@"Twitch.ChatReplayListViewController"]) return YES;
    }
    return NO;
}

static void RouteViewLifecycle(UIView *view) {
    tpk_trackPlayerHostViewLifecycle(view);
    if (!view.window || !view.superview) return;

    NSString *name = NSStringFromClass(view.class);
    BOOL legacy = [name.lowercaseString hasSuffix:@"chattranscriptview"];
    BOOL replay = IsReplayChat(view);
    BOOL live = [name isEqualToString:@"RCTScrollViewComponentView"] &&
        [view.accessibilityIdentifier isEqualToString:@"chat-message-list"];
    if (!replay && !legacy && !live) return;
    TPKChannelResolverNoteChatView(view, replay, legacy);
    tpk_setPlayerReloadVODState(view, replay);
}

@implementation UIView (TPKRuntimeLifecycle)

- (void)tpk_didMoveToWindow {
    [self tpk_didMoveToWindow];
    RouteViewLifecycle(self);
}

- (void)tpk_didMoveToSuperview {
    [self tpk_didMoveToSuperview];
    if (self.window) RouteViewLifecycle(self);
}

@end

static void ApplyChannel(TPKChannelContext *context) {
    static TPKChannelContext *lastContext;
    if (context == lastContext || context != TPKCurrentChannelContext()) return;
    lastContext = context;
    NSString *channelID = context.channelID ? [NSString stringWithFormat:@"%u", context.channelID] : nil;
    if (channelID.length) [TPKEmoteCatalog.sharedCatalog loadChannelProvidersForTwitchID:channelID];
    else [TPKEmoteCatalog.sharedCatalog clearActiveChannelScope];
}

static void BindChannelResolver(void) {
    [NSNotificationCenter.defaultCenter addObserverForName:TPKChannelResolverDidChangeNotification
        object:TPKChannelResolver.sharedResolver queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *note) {
            ApplyChannel(note.userInfo[@"context"]);
        }];
    ApplyChannel(TPKCurrentChannelContext());
}

#pragma mark - Startup

__attribute__((constructor))
static void TwitchTPKInit(void) {
    if (NSThread.isMainThread) BindChannelResolver();
    else dispatch_async(dispatch_get_main_queue(), ^{ BindChannelResolver(); });
    TPKChannelResolverSetup();
    tpk_playerGesturesSetup();
    TPKOLEDModeSetup();
    TPKScreenLayoutSetup();
    TPKDefaultQualitySetup();
    TPKSevenTVCosmeticsSetup();
    TPKChatRuntimeSetup();
    TPKEmoteImageTransportSetup();
    TPKEmoteAutocompleteSetup();
    TPKAdblockInstallRuntimeHooks();
    TPKChatHighlightsSetup();
    tpk_swizzle_orientation_lock();
    TPKTapLoggerSetup();

    tpk_swizzle(UIView.class, UIView.class, @selector(didMoveToWindow), @selector(tpk_didMoveToWindow));
    tpk_swizzle(UIView.class, UIView.class, @selector(didMoveToSuperview), @selector(tpk_didMoveToSuperview));
    tpk_setupPlayerReloadRuntimeHooks();
    tpk_installHomeFeatureRuntimeHooks();
    InstallNetworkHooks();
    InstallChatSockets();

    [TPKSettingsController installTwitchSettingsIntegration];
    TPKHookDiagnosticsRegisterKnownTargets();
    dispatch_async(dispatch_get_main_queue(), ^{
        [TPKManager.sharedManager setup];
        TPKChatHighlightsSetup();
        TPKUpdateCheckerSetup();
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 2 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
            [TPKManager.sharedManager addSettingsButton];
        });
    });
}
