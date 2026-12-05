// Installs runtime hooks and routes events to the native chat, picker and player modules.

#import "Core/tpK-gql-tap.h"
#import "Core/tpK-gql-operations.h"
#import "Adblock/Proxy/tpK-adblock-failover.h"
#import "System/tpK-system-account-switcher.h"
#import "System/tpK-system-update-prompt.h"
#import "System/tpK-system-perf-monitor.h"
#import "System/tpK-system-drops-claim.h"
#import "System/tpK-system-channel-player-memory.h"
#import "System/tpK-system-pad-layout.h"
#import "Settings/tpK-settings-autobackup.h"
#import "Core/tpK-self-tests.h"
#import "Chat/SevenTV/tpK-7tv-native.h"
#import "Picker/tpK-emote-autocomplete.h"
#import <objc/runtime.h>
#include <stdatomic.h>
#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import "Chat/tpK-chat-runtime.h"
#import "System/tpK-system-chat-highlights.h"
#import "Chat/Emote/tpK-chat-emotes.h"
#import "Chat/Emote/UIKit/VOD/tpK-chat-vod-emotes.h"
#import "Emote/tpK-emote-image-transport.h"
#import "Core/tpK-core-manager.h"
#import "Core/tpK-channel-resolver.h"
#import "Settings/tpK-settings-controller.h"
#import "Emote/tpK-emote-catalog.h"
#import "Picker/tpK-picker-controller.h"
#import "System/tpK-system-autoclaim.h"
#import "System/tpK-system-update-checker.h"
#import "System/tpK-system-home-features.h"
#import "System/tpK-system-tab-and-launch.h"
#import "Adblock/Proxy/tpK-adblock-data.h"
#import "Adblock/Proxy/tpK-adblock-proxy.h"
#import "Adblock/tpK-adblock-runtime.h"
#import "Adblock/tpK-adblock-settings.h"
#import "Settings/tpK-hook-diagnostics.h"
#import "Settings/tpK-tap-logger.h"
#import "UI/tpK-oled-mode.h"
#import "System/tpK-system-player-gestures.h"
#import "System/tpK-system-player-controls.h"


// ────────────────────────────────────────────────────────────
// MARK: - Helper swizzle
// ────────────────────────────────────────────────────────────

void tpk_swizzle(Class targetClass,
                         Class sourceClass,
                         SEL   original,
                         SEL   swizzled) {
    if (!targetClass || !sourceClass) {
        [[TPKManager sharedManager] log:@"⚠️  swizzle ignoré (classe nil): %@",
         NSStringFromSelector(original)];
        return;
    }

    Method swizzledMethod = class_getInstanceMethod(sourceClass, swizzled);
    if (!swizzledMethod) {
        [[TPKManager sharedManager] log:@"⚠️  méthode swizzlée introuvable: %@",
         NSStringFromSelector(swizzled)];
        return;
    }
    class_addMethod(targetClass,
                    swizzled,
                    method_getImplementation(swizzledMethod),
                    method_getTypeEncoding(swizzledMethod));

    Method origMethod = class_getInstanceMethod(targetClass, original);
    if (!origMethod) {
        [[TPKManager sharedManager] log:@"⚠️  méthode originale introuvable sur %@: %@",
         NSStringFromClass(targetClass), NSStringFromSelector(original)];
        return;
    }

    Method swizzledOnTarget = class_getInstanceMethod(targetClass, swizzled);
    method_exchangeImplementations(origMethod, swizzledOnTarget);

}


// ────────────────────────────────────────────────────────────
// MARK: - Routeur UIKit vers les modules UI

// Preserve native chat identity and Live/VOD player state independently of rendering.
static void tpk_observeNativeChatLifecycle(UIView *view) {
    if (!view.window || !view.superview) return;
    NSString *name = NSStringFromClass(view.class);
    BOOL legacy = [name.lowercaseString hasSuffix:@"chattranscriptview"];
    BOOL live = legacy ||
        ([name isEqualToString:@"RCTScrollViewComponentView"] &&
         [view.accessibilityIdentifier isEqualToString:@"chat-message-list"]);
    BOOL replay = NO;
    if ([view isKindOfClass:UITableView.class]) {
        UIResponder *responder = view;
        for (NSUInteger depth = 0; responder && depth < 16; depth++, responder = responder.nextResponder) {
            NSString *className = NSStringFromClass(responder.class);
            if ([className isEqualToString:@"Twitch.ChatReplayTableViewController"] ||
                [className isEqualToString:@"Twitch.ChatReplayViewController"] ||
                [className isEqualToString:@"Twitch.ChatReplayListViewController"]) {
                replay = YES;
                break;
            }
        }
    }
    if (!live && !replay) return;
    TPKChannelResolverNoteChatView(view, replay, legacy);
    tpk_setPlayerReloadVODState(view, replay);
}

@interface UIView (TPKChatInputHook)
- (void)tpk_didMoveToWindow;
- (void)tpk_didMoveToSuperview;
@end

@implementation UIView (TPKChatInputHook)

- (void)tpk_didMoveToWindow {
    [self tpk_didMoveToWindow]; // appel original

    tpk_trackPlayerHostViewLifecycle(self);

    tpk_observeNativeChatLifecycle(self);
    tpk_handleChatTrayButtonLifecycle(self);
}

// Re-parents même window (invisibles à didMoveToWindow) : re-clé sur le
// nouveau container. Détachements couverts par didMoveToWindow, skip ici.
- (void)tpk_didMoveToSuperview {
    [self tpk_didMoveToSuperview]; // appel original
    if (!self.window) return;

    tpk_trackPlayerHostViewLifecycle(self);

    tpk_observeNativeChatLifecycle(self);
    tpk_handleChatTrayButtonLifecycle(self);
}

@end


// ────────────────────────────────────────────────────────────
// MARK: - Hook NSURLSession (réponses API GraphQL Twitch)
// ────────────────────────────────────────────────────────────

// Définie plus bas avec le hook delegate Apollo. Le chemin NSURLSession sans
// completion est justement emprunté au moment où Apollo crée sa requête :
// c'est donc également le dernier point fiable pour installer son swizzle si
// le framework n'était pas encore chargé au constructeur du tweak.
static BOOL tpk_try_swizzle_apollo_gql(void);

static NSString *const kTPKVAFTInternalHeader = @"X-TAS-Internal";

static BOOL tpk_requestTargetsTwitchGQL(NSURLRequest *request) {
    // Les requêtes GQL privées de VAFT utilisent leur propre Client-ID : elles
    // ne doivent jamais alimenter le couple de credentials destiné à Helix.
    NSString *host = request.URL.host;
    return host.length && [host caseInsensitiveCompare:@"gql.twitch.tv"] == NSOrderedSame &&
        ![request valueForHTTPHeaderField:kTPKVAFTInternalHeader].length;
}

static NSString *tpk_HTTPHeaderValue(NSDictionary<NSString *, NSString *> *headers,
                                      NSString *expectedField) {
    for (NSString *field in headers) {
        if ([field caseInsensitiveCompare:expectedField] == NSOrderedSame) {
            NSString *value = headers[field];
            return [value isKindOfClass:[NSString class]] ? value : nil;
        }
    }
    return nil;
}

// Capture le couple provenant de LA MEME requête GQL. Sauvegarder les deux
// valeurs atomiquement est important : les hooks partiels peuvent sinon
// associer un nouveau token à un ancien Client-ID (Helix répond alors 401).
static void tpk_captureTwitchCredentialsFromGQLRequest(NSURLRequest *request) {
    if (!tpk_requestTargetsTwitchGQL(request)) return;
    TPKAutoClaimObserveRequest(request);
    TPKDropsNoteGQLRequest(request);

    NSString *auth = [request valueForHTTPHeaderField:@"Authorization"];
    NSString *clientID = [request valueForHTTPHeaderField:@"Client-ID"];
    if (!auth.length && !clientID.length) return;
    TPKManager *manager = [TPKManager sharedManager];
    if (auth.length && clientID.length) {
        [manager saveTwitchToken:auth clientID:clientID];
    } else {
        if (auth.length) [manager tpk_captureAuthorizationHeader:auth context:request];
        if (clientID.length) [manager tpk_captureClientIDHeader:clientID context:request];
    }
}

@interface NSURLSession (TPK)
- (NSURLSessionDataTask *)tpk_dataTaskWithRequest:(NSURLRequest *)request
                                 completionHandler:(void (^)(NSData *, NSURLResponse *, NSError *))completionHandler;
- (NSURLSessionDataTask *)tpk_dataTaskWithURL:(NSURL *)url
                             completionHandler:(void (^)(NSData *, NSURLResponse *, NSError *))completionHandler;
// Variante SANS completion handler — c'est celle-ci qu'utilise Apollo en
// interne pour ses requêtes delegate-based (voir plus bas, hook
// Apollo.URLSessionClient). Les hooks delegate ne donnent ensuite accès qu'à
// la réponse, pas au corps de la requête sortante.
- (NSURLSessionDataTask *)tpk_dataTaskWithRequest:(NSURLRequest *)request;
- (NSURLSessionUploadTask *)tpk_uploadTaskWithRequest:(NSURLRequest *)request
                                              fromData:(NSData *)bodyData;
@end

@implementation NSURLSession (TPK)

- (NSURLSessionDataTask *)tpk_dataTaskWithRequest:(NSURLRequest *)request {
    // A proxy-configured fallback session re-enters this same concrete
    // NSURLSession class. Let it reach Apple's implementation directly.
    if (TPKAdblockIsInternalProxyDispatch()) {
        return [self tpk_dataTaskWithRequest:request];
    }
    tpk_captureTwitchCredentialsFromGQLRequest(request);
    request = TPKChatEmotesImageRequest(request);
    BOOL blocked = NO;
    request = TPKAdblockPrepareRequest(request, &blocked);
    if (blocked) return nil;

    // Apollo uses the delegate API, so install its response hook before the
    // first request is sent.
    tpk_try_swizzle_apollo_gql();
    NSURLSessionDataTask *task = TPKAdblockCreateConnectTaskIfNeeded(self, request);
    if (!task) task = [self tpk_dataTaskWithRequest:request];
    TPKVODEmotesTrack(task, request);
    TPKVODEmotesNoteSession(task, self);
    return task;
}
- (NSURLSessionDataTask *)tpk_dataTaskWithRequest:(NSURLRequest *)request
                                 completionHandler:(void (^)(NSData *, NSURLResponse *, NSError *))completionHandler {
    if (TPKAdblockIsInternalProxyDispatch()) {
        return [self tpk_dataTaskWithRequest:request completionHandler:completionHandler];
    }
    tpk_captureTwitchCredentialsFromGQLRequest(request);
    request = TPKChatEmotesImageRequest(request);
    BOOL blocked = NO;
    request = TPKAdblockPrepareRequest(request, &blocked);
    if (blocked) return nil;
    if ([request.URL.host isEqualToString:@"gql.twitch.tv"] && completionHandler) {
        void (^wrapped)(NSData *, NSURLResponse *, NSError *) =
            ^(NSData *data, NSURLResponse *response, NSError *error) {
                if (!error && [response isKindOfClass:NSHTTPURLResponse.class]) {
                    NSInteger status = ((NSHTTPURLResponse *)response).statusCode;
                    if (status >= 200 && status < 300) TPKAutoClaimObserveResponse(request, data);
                }
                NSData *filteredData = data && !error
                    ? TPKAdblockTransformResponseData(data, request) : data;
                if (filteredData && !error) {
                    TPKDropsInspectGQLResponse(filteredData);
                    TPKAccountsInspectGQLRequest(request.HTTPBody);
                    TPKAccountsInspectGQLResponse(filteredData);
                }
                completionHandler(!error ? TPKVODEmotesTransform(filteredData, request) : filteredData, response, error);
            };
        return [self tpk_dataTaskWithRequest:request completionHandler:wrapped];
    }
    NSURLSessionDataTask *proxyTask =
        TPKAdblockCreateConnectTaskWithCompletionIfNeeded(
            self, request, completionHandler);
    if (proxyTask) return proxyTask;
    return [self tpk_dataTaskWithRequest:request completionHandler:completionHandler];
}

- (NSURLSessionDataTask *)tpk_dataTaskWithURL:(NSURL *)url
                             completionHandler:(void (^)(NSData *, NSURLResponse *, NSError *))completionHandler {
    NSURLRequest *imageRequest = TPKChatEmotesImageRequest([NSURLRequest requestWithURL:url]);
    if (![imageRequest.URL isEqual:url])
        return [self dataTaskWithRequest:imageRequest completionHandler:completionHandler];
    if (TPKAdblockIsEnabled() &&
        (TPKAdblockIsAdHost(url.host) || TPKAdblockIsMasterPlaylistHost(url.host))) {
        return [self dataTaskWithRequest:[NSURLRequest requestWithURL:url]
                       completionHandler:completionHandler];
    }
    return [self tpk_dataTaskWithURL:url completionHandler:completionHandler];
}

- (NSURLSessionUploadTask *)tpk_uploadTaskWithRequest:(NSURLRequest *)request
                                              fromData:(NSData *)bodyData {
    if (TPKAdblockIsInternalProxyDispatch())
        return [self tpk_uploadTaskWithRequest:request fromData:bodyData];
    tpk_captureTwitchCredentialsFromGQLRequest(request);
    if (tpk_requestTargetsTwitchGQL(request)) TPKGQLNoteRequestBody(bodyData);
    BOOL blocked = NO;
    request = TPKAdblockPrepareRequest(request, &blocked);
    if (blocked) return nil;
    NSData *preparedBody = TPKAdblockTransformRequestData(bodyData, request);
    return [self tpk_uploadTaskWithRequest:request fromData:preparedBody];
}

@end


// ────────────────────────────────────────────────────────────
// MARK: - Hook Apollo.URLSessionClient (GraphQL réel, delegate-based)
// ────────────────────────────────────────────────────────────
//
// Le client Apollo de Twitch utilise l'API delegate de NSURLSession pour les
// réponses GraphQL, ce qui nécessite un hook séparé de celui des callbacks.
//
// Raison confirmée dans le binaire (pas une hypothèse) :
//   @rpath/TwitchApollo.framework/TwitchApollo
//   Apollo.URLSessionClient                          (classe réelle)
//   TwitchKit.TKGraphQL.urlSessionClient              (Twitch s'en sert)
//   URLSession:dataTask:didReceiveData:                (sélecteur réel)
//   urlSession(_:task:didCompleteWithError:)           (signature réelle)
//
// Twitch embarque son propre framework Apollo (le client GraphQL open-source
// standard), et Apollo-iOS pilote ses requêtes via l'API delegate.

@interface NSObject (TPKApolloDelegate)
- (void)tpk_apolloURLSession:(NSURLSession *)session
                      dataTask:(NSURLSessionDataTask *)dataTask
                didReceiveData:(NSData *)data;
- (void)tpk_apolloURLSession:(NSURLSession *)session
                          task:(NSURLSessionTask *)task
          didCompleteWithError:(NSError *)error;
@end

@implementation NSObject (TPKApolloDelegate)

- (void)tpk_apolloURLSession:(NSURLSession *)session
                      dataTask:(NSURLSessionDataTask *)dataTask
                didReceiveData:(NSData *)data {
    TPKAutoClaimReceiveData(dataTask, data);
    NSString *host = dataTask.currentRequest.URL.host ?: dataTask.originalRequest.URL.host;
    NSURLRequest *request = dataTask.currentRequest ?: dataTask.originalRequest;
    NSData *filteredData = [host isEqualToString:@"gql.twitch.tv"]
        ? TPKAdblockTransformResponseData(data, request) : data;
    if ([host isEqualToString:@"gql.twitch.tv"] && filteredData) {
        TPKDropsInspectGQLResponse(filteredData);
        TPKAccountsInspectGQLResponse(filteredData);
    }
    if ([host isEqualToString:@"gql.twitch.tv"]) TPKAccountsInspectGQLRequest(request.HTTPBody);
    // Pass the transformed data to Apollo's original delegate implementation.
    BOOL buffered = TPKVODEmotesReceive(dataTask, filteredData, ^(NSData *prefix) {
        [self tpk_apolloURLSession:session dataTask:dataTask didReceiveData:prefix];
    });
    if (!buffered) [self tpk_apolloURLSession:session dataTask:dataTask didReceiveData:filteredData];
}

- (void)tpk_apolloURLSession:(NSURLSession *)session
                          task:(NSURLSessionTask *)task
          didCompleteWithError:(NSError *)error {
    TPKAutoClaimCompleteTask(task, error);
    NSData *data = TPKVODEmotesComplete(task, error);
    if (data) [self tpk_apolloURLSession:session dataTask:(NSURLSessionDataTask *)task didReceiveData:data];
    [self tpk_apolloURLSession:session task:task didCompleteWithError:error];
}

@end

// Swizzle direct sur Apollo.URLSessionClient — classe concrète connue par
// son nom exact (confirmé dans le binaire), pas besoin de sonder une
// instance comme pour NSURLSessionWebSocketTask (qui est un vrai cluster
// de classes abstrait ; Apollo.URLSessionClient est une classe concrète
// normale, instanciée directement par Apollo).
static BOOL s_tpkApolloGQLSwizzled = NO;
static atomic_bool s_tpkNetworkDelegatesReady;

@interface NSObject (TPKVODNativeDelegate)
- (void)tpk_vodTKSession:(NSURLSession *)session dataTask:(NSURLSessionDataTask *)task didReceiveData:(NSData *)data;
- (void)tpk_vodTKSession:(NSURLSession *)session task:(NSURLSessionTask *)task didCompleteWithError:(NSError *)error;
@end

@implementation NSObject (TPKVODNativeDelegate)
- (void)tpk_vodTKSession:(NSURLSession *)session dataTask:(NSURLSessionDataTask *)task didReceiveData:(NSData *)data {
    TPKAutoClaimReceiveData(task, data);
    BOOL buffered = TPKVODEmotesReceive(task, data, ^(NSData *prefix) {
        [self tpk_vodTKSession:session dataTask:task didReceiveData:prefix];
    });
    if (!buffered) [self tpk_vodTKSession:session dataTask:task didReceiveData:data];
}
- (void)tpk_vodTKSession:(NSURLSession *)session task:(NSURLSessionTask *)task didCompleteWithError:(NSError *)error {
    TPKAutoClaimCompleteTask(task, error);
    NSData *data = TPKVODEmotesComplete(task, error);
    if (data) [self tpk_vodTKSession:session dataTask:(NSURLSessionDataTask *)task didReceiveData:data];
    [self tpk_vodTKSession:session task:task didCompleteWithError:error];
}
@end

// React Native's own networking (fetch from Twitch's JS, e.g. the ChatBadges query) runs through
// RCTHTTPRequestHandler; give it the same response buffering so its GraphQL answers can be changed.
@interface NSObject (TPKRNHTTPDelegate)
- (void)tpk_rnHTTPSession:(NSURLSession *)session dataTask:(NSURLSessionDataTask *)task didReceiveData:(NSData *)data;
- (void)tpk_rnHTTPSession:(NSURLSession *)session task:(NSURLSessionTask *)task didCompleteWithError:(NSError *)error;
@end

@implementation NSObject (TPKRNHTTPDelegate)
- (void)tpk_rnHTTPSession:(NSURLSession *)session dataTask:(NSURLSessionDataTask *)task didReceiveData:(NSData *)data {
    BOOL buffered = TPKVODEmotesReceive(task, data, ^(NSData *prefix) {
        [self tpk_rnHTTPSession:session dataTask:task didReceiveData:prefix];
    });
    if (!buffered) [self tpk_rnHTTPSession:session dataTask:task didReceiveData:data];
}
- (void)tpk_rnHTTPSession:(NSURLSession *)session task:(NSURLSessionTask *)task didCompleteWithError:(NSError *)error {
    NSData *data = TPKVODEmotesComplete(task, error);
    if (data) [self tpk_rnHTTPSession:session dataTask:(NSURLSessionDataTask *)task didReceiveData:data];
    [self tpk_rnHTTPSession:session task:task didCompleteWithError:error];
}
@end

static void tpk_installRNHTTPDelegate(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        Class cls = NSClassFromString(@"RCTHTTPRequestHandler");
        SEL data = @selector(URLSession:dataTask:didReceiveData:);
        SEL completion = @selector(URLSession:task:didCompleteWithError:);
        Method dataMethod = class_getInstanceMethod(cls, data);
        Method completionMethod = class_getInstanceMethod(cls, completion);
        if (!dataMethod || !completionMethod) {
            [[TPKManager sharedManager] log:@"[Chat] ⚠️ RN networking hook unavailable"];
            return;
        }
        class_addMethod(cls, data, method_getImplementation(dataMethod), method_getTypeEncoding(dataMethod));
        class_addMethod(cls, completion, method_getImplementation(completionMethod), method_getTypeEncoding(completionMethod));
        tpk_swizzle(cls, NSObject.class, data, @selector(tpk_rnHTTPSession:dataTask:didReceiveData:));
        tpk_swizzle(cls, NSObject.class, completion, @selector(tpk_rnHTTPSession:task:didCompleteWithError:));
    });
}

static BOOL tpk_installVODNativeDelegate(void) {
    static BOOL installed;
    if (installed) return YES;
    Class cls = NSClassFromString(@"_TtC9TwitchKit18TKURLSessionClient");
    SEL data = @selector(URLSession:dataTask:didReceiveData:);
    SEL completion = @selector(URLSession:task:didCompleteWithError:);
    Method dataMethod = class_getInstanceMethod(cls, data);
    Method completionMethod = class_getInstanceMethod(cls, completion);
    if (!dataMethod || !completionMethod) return NO;
    // Keep inherited callbacks on this class before exchanging implementations.
    class_addMethod(cls, data, method_getImplementation(dataMethod), method_getTypeEncoding(dataMethod));
    class_addMethod(cls, completion, method_getImplementation(completionMethod), method_getTypeEncoding(completionMethod));
    tpk_swizzle(cls, NSObject.class, data, @selector(tpk_vodTKSession:dataTask:didReceiveData:));
    tpk_swizzle(cls, NSObject.class, completion, @selector(tpk_vodTKSession:task:didCompleteWithError:));
    installed = YES;
    return YES;
}

static BOOL tpk_try_swizzle_apollo_gql(void) {
    if (atomic_load(&s_tpkNetworkDelegatesReady)) return YES;
    @synchronized ([TPKManager class]) {
        BOOL vodReady = tpk_installVODNativeDelegate();
        if (s_tpkApolloGQLSwizzled) {
            if (vodReady) atomic_store(&s_tpkNetworkDelegatesReady, true);
            return YES;
        }

        Class apolloClass = NSClassFromString(@"Apollo.URLSessionClient");
        if (!apolloClass) return NO;

        SEL dataOriginal = @selector(URLSession:dataTask:didReceiveData:);
        SEL dataReplacement = @selector(tpk_apolloURLSession:dataTask:didReceiveData:);
        SEL completionOriginal = @selector(URLSession:task:didCompleteWithError:);
        SEL completionReplacement = @selector(tpk_apolloURLSession:task:didCompleteWithError:);
        if (!class_getInstanceMethod(apolloClass, dataOriginal) ||
            !class_getInstanceMethod(apolloClass, completionOriginal) ||
            !class_getInstanceMethod([NSObject class], dataReplacement) ||
            !class_getInstanceMethod([NSObject class], completionReplacement)) {
            return NO;
        }

        // Poser le garde avant les échanges : tous les essais sont exécutés
        // sur le main thread, mais le constructeur peut avoir commencé hors
        // main. Le bloc synchronized empêche aussi un double échange inverse.
        s_tpkApolloGQLSwizzled = YES;
        tpk_swizzle(apolloClass, [NSObject class], dataOriginal, dataReplacement);
        tpk_swizzle(apolloClass, [NSObject class], completionOriginal, completionReplacement);
        TPKChatHighlightsInstallApollo(apolloClass);
        if (vodReady) atomic_store(&s_tpkNetworkDelegatesReady, true);
        return YES;
    }
}

static void tpk_swizzle_apollo_gql(void) {
    if (tpk_try_swizzle_apollo_gql()) return;

    // TwitchApollo peut être chargé après le constructeur du tweak. Un échec
    // initial ne doit plus condamner l'acquisition des images de monnaie pour
    // toute la session. Les essais sont bornés et la fonction est idempotente.
    NSArray<NSNumber *> *delays = @[@0.5, @2.0, @5.0, @10.0];
    [delays enumerateObjectsUsingBlock:^(NSNumber *delay, NSUInteger index,
                                          __unused BOOL *stop) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
                       (int64_t)(delay.doubleValue * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
            if (!tpk_try_swizzle_apollo_gql() && index == delays.count - 1) {
                [[TPKManager sharedManager]
                    log:@"⚠️ Apollo.URLSessionClient toujours introuvable — images de monnaie indisponibles"];
            }
        });
    }];
}


// ────────────────────────────────────────────────────────────
// MARK: - Hook NSURLSessionWebSocketTask (chat IRC Twitch)
// ────────────────────────────────────────────────────────────

@interface NSURLSessionWebSocketTask (TPK)
- (void)tpk_receiveMessageWithCompletionHandler:
    (void (^)(NSURLSessionWebSocketMessage *, NSError *))completionHandler;
@end

@implementation NSURLSessionWebSocketTask (TPK)

// Compat UIKit : réception IRC native conservée jusqu'à la migration complète RN.
- (void)tpk_receiveMessageWithCompletionHandler:
    (void (^)(NSURLSessionWebSocketMessage *, NSError *))completionHandler {
    void (^wrappedHandler)(NSURLSessionWebSocketMessage *, NSError *) =
        ^(NSURLSessionWebSocketMessage *message, NSError *error) {
            if (!error && message) {
                NSString *textToProcess = nil;
                if (message.type == NSURLSessionWebSocketMessageTypeString) {
                    textToProcess = message.string;
                } else if (message.type == NSURLSessionWebSocketMessageTypeData) {
                    textToProcess = [[NSString alloc] initWithData:message.data
                                                          encoding:NSUTF8StringEncoding];
                }

                if (textToProcess) {
                    if (TPKShouldHideHypeTrainFrame(textToProcess)) {
                        NSString *keepalive = @"{\"type\":\"keepalive\"}";
                        NSURLSessionWebSocketMessage *replacement = message.type == NSURLSessionWebSocketMessageTypeData
                            ? [[NSURLSessionWebSocketMessage alloc] initWithData:[keepalive dataUsingEncoding:NSUTF8StringEncoding]]
                            : [[NSURLSessionWebSocketMessage alloc] initWithString:keepalive];
                        completionHandler(replacement, nil);
                        return;
                    }
                    TPKAutoClaimObserveFrame(textToProcess);
                    TPKDropsInspectWebSocketText(textToProcess);
                }
            }
            completionHandler(message && !error ? TPKChatEmotesReceiveLegacy(self, message) : message, error);
        };
    [self tpk_receiveMessageWithCompletionHandler:wrappedHandler];
}

@end



// ────────────────────────────────────────────────────────────
// MARK: - Interception du token Twitch (2 points de capture)
// ────────────────────────────────────────────────────────────
//
// Le hook sur dataTaskWithRequest: ne voit QUE les headers posés directement
// sur l'objet NSURLRequest. Si Twitch configure Authorization/Client-ID au
// niveau de la session (HTTPAdditionalHeaders), ils n'apparaissent jamais
// sur la requête individuelle. On capture donc à la source, aux deux
// endroits possibles où ces headers peuvent être écrits.

@interface NSMutableURLRequest (TPKTokenCapture)
- (void)tpk_setValue:(NSString *)value forHTTPHeaderField:(NSString *)field;
- (void)tpk_setAllHTTPHeaderFields:(NSDictionary<NSString *, NSString *> *)headerFields;
@end

@implementation NSMutableURLRequest (TPKTokenCapture)
- (void)tpk_setValue:(NSString *)value forHTTPHeaderField:(NSString *)field {
    // La capture globale voyait aussi l'Authorization Basic injectée par le
    // proxy adblock. Restreindre aux requêtes GQL empêche tout service tiers
    // (proxy compris) d'écraser le token Twitch destiné à Helix.
    if (value.length && tpk_requestTargetsTwitchGQL(self)) {
        if ([field caseInsensitiveCompare:@"Authorization"] == NSOrderedSame) {
            [[TPKManager sharedManager] tpk_captureAuthorizationHeader:value context:self];
        } else if ([field caseInsensitiveCompare:@"Client-ID"] == NSOrderedSame) {
            [[TPKManager sharedManager] tpk_captureClientIDHeader:value context:self];
        }
    }
    [self tpk_setValue:value forHTTPHeaderField:field];
}

// Beaucoup de code (surtout en Swift : `request.allHTTPHeaderFields = [...]`)
// pose TOUS les headers d'un coup via cette méthode plutôt que field par
// field — sans ce hook, ce cas échappe complètement à setValue:forHTTPHeaderField:.
- (void)tpk_setAllHTTPHeaderFields:(NSDictionary<NSString *, NSString *> *)headerFields {
    BOOL incomingVAFTInternal =
        tpk_HTTPHeaderValue(headerFields, kTPKVAFTInternalHeader).length > 0;
    if (!incomingVAFTInternal && tpk_requestTargetsTwitchGQL(self)) {
        NSString *auth = tpk_HTTPHeaderValue(headerFields, @"Authorization");
        NSString *clientID = tpk_HTTPHeaderValue(headerFields, @"Client-ID");
        TPKManager *manager = [TPKManager sharedManager];
        if (auth.length && clientID.length) {
            [manager saveTwitchToken:auth clientID:clientID];
        } else {
            if (auth.length) [manager tpk_captureAuthorizationHeader:auth context:self];
            if (clientID.length) [manager tpk_captureClientIDHeader:clientID context:self];
        }
    }
    [self tpk_setAllHTTPHeaderFields:headerFields];
}
@end

@interface NSURLSessionConfiguration (TPKTokenCapture)
- (void)tpk_setHTTPAdditionalHeaders:(NSDictionary *)headers;
@end

@implementation NSURLSessionConfiguration (TPKTokenCapture)
- (void)tpk_setHTTPAdditionalHeaders:(NSDictionary *)headers {
    NSString *auth = tpk_HTTPHeaderValue(headers, @"Authorization");
    NSString *clientID = tpk_HTTPHeaderValue(headers, @"Client-ID");
    TPKManager *manager = [TPKManager sharedManager];
    if (auth.length && clientID.length) {
        [manager saveTwitchToken:auth clientID:clientID];
    } else {
        if (auth.length) [manager tpk_captureAuthorizationHeader:auth context:self];
        if (clientID.length) [manager tpk_captureClientIDHeader:clientID context:self];
    }
    [self tpk_setHTTPAdditionalHeaders:headers];
}
@end

static void tpk_swizzle_token_capture(void) {
    // NSMutableURLRequest est un class cluster : l'instance réelle créée par
    // Twitch est une sous-classe privée d'Apple qui a SA PROPRE implémentation
    // de setValue:forHTTPHeaderField: — swizzler la classe publique de base
    // ne sert à rien (même piège que NSURLSession, cf. tpk_swizzle_session).
    // On sonde donc la vraie classe concrète avant de swizzler.
    NSMutableURLRequest *probeReq = [[NSMutableURLRequest alloc]
                                      initWithURL:[NSURL URLWithString:@"https://gql.twitch.tv/"]];
    Class classReq = object_getClass(probeReq);
    tpk_swizzle(classReq, [NSMutableURLRequest class],
                 @selector(setValue:forHTTPHeaderField:),
                 @selector(tpk_setValue:forHTTPHeaderField:));
    tpk_swizzle(classReq, [NSMutableURLRequest class],
                 @selector(setAllHTTPHeaderFields:),
                 @selector(tpk_setAllHTTPHeaderFields:));

    // NSURLSessionConfiguration n'est PAS un class cluster (classe concrète
    // normale) mais on sonde quand même par prudence/cohérence — et on
    // couvre les deux variantes (default + ephemeral) au cas où Twitch en
    // utilise une différente pour ses requêtes GQL.
    Class classCfgDefault = object_getClass([NSURLSessionConfiguration defaultSessionConfiguration]);
    Class classCfgEphemeral = object_getClass([NSURLSessionConfiguration ephemeralSessionConfiguration]);

    tpk_swizzle(classCfgDefault, [NSURLSessionConfiguration class],
                 @selector(setHTTPAdditionalHeaders:),
                 @selector(tpk_setHTTPAdditionalHeaders:));
    if (classCfgEphemeral != classCfgDefault) {
        tpk_swizzle(classCfgEphemeral, [NSURLSessionConfiguration class],
                     @selector(setHTTPAdditionalHeaders:),
                     @selector(tpk_setHTTPAdditionalHeaders:));
    }

}


// ────────────────────────────────────────────────────────────
// MARK: - Swizzle NSURLSession (classe concrète via sonde)
// ────────────────────────────────────────────────────────────

static void tpk_swizzle_session(void) {
    SEL selRequest  = @selector(dataTaskWithRequest:completionHandler:);
    SEL selURL      = @selector(dataTaskWithURL:completionHandler:);
    SEL selReqOnly  = @selector(dataTaskWithRequest:);
    SEL selUpload   = @selector(uploadTaskWithRequest:fromData:);
    SEL swizRequest = @selector(tpk_dataTaskWithRequest:completionHandler:);
    SEL swizURL     = @selector(tpk_dataTaskWithURL:completionHandler:);
    SEL swizReqOnly = @selector(tpk_dataTaskWithRequest:);
    SEL swizUpload  = @selector(tpk_uploadTaskWithRequest:fromData:);

    NSURLSession *probeStd = [NSURLSession sessionWithConfiguration:
                              [NSURLSessionConfiguration defaultSessionConfiguration]];
    Class classStd = object_getClass(probeStd);
    tpk_swizzle(classStd, [NSURLSession class], selRequest, swizRequest);
    tpk_swizzle(classStd, [NSURLSession class], selURL, swizURL);
    tpk_swizzle(classStd, [NSURLSession class], selReqOnly, swizReqOnly);
    tpk_swizzle(classStd, [NSURLSession class], selUpload, swizUpload);

    Class classShared = object_getClass([NSURLSession sharedSession]);
    if (classShared != classStd) {
        tpk_swizzle(classShared, [NSURLSession class], selRequest, swizRequest);
        tpk_swizzle(classShared, [NSURLSession class], selURL, swizURL);
        tpk_swizzle(classShared, [NSURLSession class], selReqOnly, swizReqOnly);
        tpk_swizzle(classShared, [NSURLSession class], selUpload, swizUpload);
    }
}


// ────────────────────────────────────────────────────────────
// MARK: - Swizzle NSURLSessionWebSocketTask (classe concrète)
// ────────────────────────────────────────────────────────────

static void tpk_swizzle_websocket(void) {
    Class wsAbstractClass = NSClassFromString(@"NSURLSessionWebSocketTask");
    if (!wsAbstractClass) {
        [[TPKManager sharedManager] log:@"⚠️  NSURLSessionWebSocketTask introuvable"];
        return;
    }

    NSURLSessionConfiguration *cfg = [NSURLSessionConfiguration ephemeralSessionConfiguration];
    NSURLSession *probeSession = [NSURLSession sessionWithConfiguration:cfg];
    NSURL *probeURL = [NSURL URLWithString:@"wss://irc-ws.chat.twitch.tv/irc"];
    NSURLSessionWebSocketTask *probeTask = [probeSession webSocketTaskWithURL:probeURL];
    Class realWSClass = object_getClass(probeTask);
    [probeTask cancel];

    tpk_swizzle(realWSClass, wsAbstractClass,
                 @selector(receiveMessageWithCompletionHandler:),
                 @selector(tpk_receiveMessageWithCompletionHandler:));
}

// ────────────────────────────────────────────────────────────
// MARK: - Socket chat React Native (RCTWebSocketModule)
// ────────────────────────────────────────────────────────────
// Enrich native emote ranges before RN receives the IRC frame.

@interface NSObject (TPKRNChatSocket)
- (void)tpk_rnChatWebSocket:(id)webSocket didReceiveMessage:(id)message;
@end

@implementation NSObject (TPKRNChatSocket)

- (void)tpk_rnChatWebSocket:(id)webSocket didReceiveMessage:(id)message {
    NSString *text = nil;
    if ([message isKindOfClass:NSString.class]) {
        text = message;
    } else if ([message isKindOfClass:NSData.class]) {
        text = [[NSString alloc] initWithData:message encoding:NSUTF8StringEncoding];
    }
    if (TPKShouldHideHypeTrainFrame(text)) {
        NSString *keepalive = @"{\"type\":\"keepalive\"}";
        id replacement = [message isKindOfClass:NSData.class] ? [keepalive dataUsingEncoding:NSUTF8StringEncoding] : keepalive;
        [self tpk_rnChatWebSocket:webSocket didReceiveMessage:replacement];
        return;
    }
    [self tpk_rnChatWebSocket:webSocket didReceiveMessage:TPKChatEmotesReceive(webSocket, TPKSevenTVNativeChatReceive(message))];
    if (!text.length) return;
    TPKAutoClaimObserveFrame(text);
}

@end

static void tpk_swizzle_rn_chat_socket(void) {
    Class moduleClass = NSClassFromString(@"RCTWebSocketModule");
    if (!moduleClass) return;
    if (![moduleClass instancesRespondToSelector:@selector(webSocket:didReceiveMessage:)]) return;
    tpk_swizzle(moduleClass, [NSObject class],
                 @selector(webSocket:didReceiveMessage:),
                 @selector(tpk_rnChatWebSocket:didReceiveMessage:));
}

// ────────────────────────────────────────────────────────────
// MARK: - Contexte de chaîne partagé
// ────────────────────────────────────────────────────────────

static void tpk_applyResolvedChannelContext(TPKChannelContext *context) {
    static TPKChannelContext *boundContext;
    if (context != TPKCurrentChannelContext() || context == boundContext) return;
    boundContext = context;

    TPKManager *manager = TPKManager.sharedManager;
    NSString *channelID = context.channelID ? [NSString stringWithFormat:@"%u", context.channelID] : nil;
    manager.currentChannelTwitchID = channelID;
    manager.currentChannelName = context.channelName;
    if (channelID.length) [manager loadEmotesForChannelTwitchID:channelID];
    else [TPKEmoteCatalog.sharedCatalog clearActiveChannelScope];
}

static void tpk_setupChannelResolverBindings(void) {
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        NSNotificationCenter *center = [NSNotificationCenter defaultCenter];
        [center addObserverForName:TPKChannelResolverDidChangeNotification
                            object:[TPKChannelResolver sharedResolver]
                             queue:NSOperationQueue.mainQueue
                        usingBlock:^(NSNotification *note) {
            TPKChannelContext *context = note.userInfo[@"context"];
            tpk_applyResolvedChannelContext(context);
        }];
        tpk_applyResolvedChannelContext(TPKCurrentChannelContext());
    });
}

// ────────────────────────────────────────────────────────────
// MARK: - Point d'entrée __attribute__((constructor))
// ────────────────────────────────────────────────────────────


__attribute__((constructor))
static void TwitchTPKInit(void) {
    TPKGQLTapSetup();
    TPKSettingsAutoBackupSetup();
    TPKUpdatePromptBlockerSetup();
    TPKPerfMonitorSetup();
    TPKChannelPlayerMemorySetup();
    TPKDropsAutoClaimSetup();
    TPKAccountSwitcherSetup();
    TPKAdblockProbeSetup();
    TPKSelfTestsSetup();
    TPKPadLayoutSetup();
    TPKSevenTVNativeSetup();
    tpk_installRNHTTPDelegate();
    TPKEmoteAutocompleteSetup();
    tpk_setupChannelResolverBindings();
    TPKChannelResolverSetup();

    // Gestes du lecteur.
    tpk_playerGesturesSetup();

    // Doit être installé avant toute création de vue Twitch, notamment le
    // premier écran et les en-têtes de catégories au lancement.
    TPKOLEDModeSetup();

    TPKChatRuntimeSetup();
    TPKEmoteImageTransportSetup();
    TPKPickerSetup();

    // Adblock TwitchAdBlock-derived : AVFoundation, contrôleurs pub Swift et
    // hooks Twitch tardifs. Les interceptions NSURLSession/Apollo restent
    // volontairement dans ce fichier afin de ne jamais les swizzler deux fois.
    TPKAdblockInstallRuntimeHooks();
    TPKChatHighlightsSetup();

    // Verrou d'orientation (bouton ajouté à côté de Share)
    tpk_swizzle_orientation_lock();

    // Tap logger (diagnostic) — swizzle inerte tant que le réglage est OFF.
    TPKTapLoggerSetup();

    // Injection bouton dans ChatInputView
    tpk_swizzle([UIView class],
                 [UIView class],
                 @selector(didMoveToWindow),
                 @selector(tpk_didMoveToWindow));
    // Re-parents même window (même routeur, détachements exclus).
    tpk_swizzle([UIView class],
                 [UIView class],
                 @selector(didMoveToSuperview),
                 @selector(tpk_didMoveToSuperview));

    // Les hooks RN doivent hériter du routeur UIKit déjà installé.
    tpk_setupPlayerReloadRuntimeHooks();
    tpk_installHomeFeatureRuntimeHooks();

    // Interception réponses GQL Twitch
    tpk_swizzle_token_capture();
    tpk_swizzle_session();
    tpk_swizzle_apollo_gql();

    // Compat UIKit : installation de la réception IRC native, à retirer après migration RN.
    tpk_swizzle_websocket();

    // Socket chat React Native (31.5) : observateur seul, inerte si absent.
    tpk_swizzle_rn_chat_socket();

    // Note historique : l'ancien pipeline de resize/ratio pour le rendu natif
    // (NetworkImageRequester, attachmentBoundsForTextContainer:,
    // setAttachmentSize:forGlyphRange:, displayLayer:, willDisplayCell BFS...)
    // a été retiré — il est devenu inutile avec le passage à un rendu de chat
    // maison qui connaît les dimensions dès la construction (voir plan.txt).
    //
    // Note historique 2 : l'interception NSURLProtocol des requêtes image
    // Twitch (redirection CDN 7TV via faux ID "7tv_") a aussi été retirée.
    // Elle ne se déclenchait que grâce au tag emotes= injecté dans les
    // messages IRC — injection elle-même retirée. Le cache et le prefetch
    // (TPKURLProtocol) restent actifs : ils sont alimentés directement
    // par le join de channel, indépendamment du chat.

    // Section 7TV dans les paramètres Twitch
    [TPKSettingsController installTwitchSettingsIntegration];

    // Même registre de classes résolues que TwitchAdBlock : il rend visibles
    // les cibles qui auraient été renommées par une version de Twitch.
    TPKHookDiagnosticsRegisterKnownTargets();

    // Setup sur le main thread
    dispatch_async(dispatch_get_main_queue(), ^{
        [[TPKManager sharedManager] setup];
        TPKChatHighlightsSetup();
        TPKUpdateCheckerSetup();
        // Catalogue global.

        dispatch_after(
            dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2.0 * NSEC_PER_SEC)),
            dispatch_get_main_queue(), ^{
                [[TPKManager sharedManager] addSettingsButton];
            }
        );
    });
}
