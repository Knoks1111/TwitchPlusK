#import "System/tpK-system-chat-highlights.h"
#import "Chat/Emote/tpK-chat-emotes.h"
#import "Chat/Appearance/tpK-7tv-cosmetics.h"
#import "System/tpK-system-autoclaim.h"
#import "Core/tpK-core-manager.h"
#import "Core/tpK-channel-resolver.h"
#import "Picker/tpK-native-emote-picker.h"
#import <objc/runtime.h>

static NSString *const kHighlightKeys[] = {
    [TPKChatHighlightPinned] = @"tpk_hide_chat_pinned",
    [TPKChatHighlightHypeTrain] = @"tpk_hide_chat_hype_train",
    [TPKChatHighlightPrediction] = @"tpk_hide_chat_prediction",
    [TPKChatHighlightPoll] = @"tpk_hide_chat_poll",
    [TPKChatHighlightGoal] = @"tpk_hide_chat_goal",
    [TPKChatHighlightDrops] = @"tpk_hide_chat_drops",
};

static const struct {
    __unsafe_unretained NSString *name;
    TPKChatHighlight option;
} kHighlightOperations[] = {
    {@"GetPinnedChat", TPKChatHighlightPinned},
    {@"GetOngoingHypeTrain", TPKChatHighlightHypeTrain},
    {@"GetActivePrediction", TPKChatHighlightPrediction},
    {@"GetViewablePoll", TPKChatHighlightPoll},
    {@"GetActiveGoals", TPKChatHighlightGoal},
    {@"CommunityChallengeGoals", TPKChatHighlightGoal},
    {@"ChannelDropsCampaigns", TPKChatHighlightDrops},
    {@"DropChannelCampaignsProgress", TPKChatHighlightDrops},
};
static const NSUInteger kHighlightOperationCount = sizeof(kHighlightOperations) / sizeof(kHighlightOperations[0]);

BOOL TPKChatHighlightSetting(TPKChatHighlight option) {
    return [NSUserDefaults.standardUserDefaults boolForKey:kHighlightKeys[option]];
}

void TPKSetChatHighlightSetting(TPKChatHighlight option, BOOL enabled) {
    [NSUserDefaults.standardUserDefaults setBool:enabled forKey:kHighlightKeys[option]];
}

static TPKChatHighlight TPKHighlightForOperation(id operation) {
    if (![operation isKindOfClass:NSString.class]) return TPKChatHighlightCount;
    for (NSUInteger index = 0; index < kHighlightOperationCount; index++)
        if ([operation isEqualToString:kHighlightOperations[index].name]) return kHighlightOperations[index].option;
    return TPKChatHighlightCount;
}

static BOOL TPKHighlightOperationHidden(id operation) {
    TPKChatHighlight option = TPKHighlightForOperation(operation);
    return option != TPKChatHighlightCount && TPKChatHighlightSetting(option);
}

BOOL TPKShouldHideHypeTrainFrame(NSString *frame) {
    if (![frame hasPrefix:@"{"] ||
        (![frame containsString:@"hype-train"] && ![frame containsString:@"hype_train"]) ||
        !TPKChatHighlightSetting(TPKChatHighlightHypeTrain)) return NO;
    id json = [NSJSONSerialization JSONObjectWithData:[frame dataUsingEncoding:NSUTF8StringEncoding] options:0 error:nil];
    if (![json isKindOfClass:NSDictionary.class]) return NO;
    id notification = json[@"notification"];
    if (![notification isKindOfClass:NSDictionary.class] || ![@"pubsub" isEqual:notification[@"type"]]) return NO;
    id payload = notification[@"pubsub"];
    return [payload isKindOfClass:NSString.class] &&
        ([payload containsString:@"\"hype-train\""] || [payload containsString:@"\"hype_train\""] ||
         [payload containsString:@"\"hype-train-events-v2."] || [payload containsString:@"\"hype-train-"] ||
         [payload containsString:@"\"hype_train_"]);
}

static NSArray *TPKHighlightOperations(NSURLRequest *request, BOOL picker) {
    if (![request.URL.host.lowercaseString isEqualToString:@"gql.twitch.tv"] ||
        ![request.URL.path isEqualToString:@"/gql"] || !request.HTTPBody.length) return nil;
    NSUInteger enabled = 0;
    for (TPKChatHighlight option = 0; option < TPKChatHighlightCount; option++)
        if (TPKChatHighlightSetting(option)) enabled |= 1u << option;
    NSData *body = request.HTTPBody;
    static NSData *cardName;
    static dispatch_once_t cardOnce;
    dispatch_once(&cardOnce, ^{ cardName = [@"\"EmoteCard\"" dataUsingEncoding:NSUTF8StringEncoding]; });
    BOOL matches = picker || [body rangeOfData:cardName options:0 range:NSMakeRange(0, body.length)].location != NSNotFound;
    if (!enabled && !matches) return nil;
    static NSArray<NSData *> *operationNames;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSMutableArray *needles = [NSMutableArray arrayWithCapacity:kHighlightOperationCount];
        for (NSUInteger index = 0; index < kHighlightOperationCount; index++) {
            NSString *name = kHighlightOperations[index].name;
            [needles addObject:[[NSString stringWithFormat:@"\"%@\"", name] dataUsingEncoding:NSUTF8StringEncoding]];
        }
        operationNames = needles.copy;
    });
    for (NSUInteger index = 0; !matches && index < kHighlightOperationCount; index++) {
        if (!(enabled & (1u << kHighlightOperations[index].option))) continue;
        NSData *name = operationNames[index];
        if ([body rangeOfData:name options:0 range:NSMakeRange(0, body.length)].location == NSNotFound) continue;
        matches = YES;
        break;
    }
    if (!matches) return nil;
    id json = [NSJSONSerialization JSONObjectWithData:body options:0 error:nil];
    if ([json isKindOfClass:NSArray.class]) return json;
    return [json isKindOfClass:NSDictionary.class] ? @[json] : nil;
}

static NSString *TPKHighlightOperationName(id object, NSString *key) {
    if (![object isKindOfClass:NSDictionary.class]) return nil;
    id name = object[key];
    return [name isKindOfClass:NSString.class] ? name : nil;
}

static NSMutableDictionary *TPKHighlightObject(id object) {
    return [object isKindOfClass:NSMutableDictionary.class] ? object : nil;
}

static BOOL TPKEmptyHighlightList(NSMutableDictionary *object, NSString *key) {
    id list = object[key];
    if (![list isKindOfClass:NSArray.class] || ![list count]) return NO;
    object[key] = @[];
    return YES;
}

static BOOL TPKNullHighlight(NSMutableDictionary *object, NSString *key) {
    if (!TPKHighlightObject(object[key])) return NO;
    object[key] = NSNull.null;
    return YES;
}

static BOOL TPKHideHighlight(NSMutableDictionary *data, TPKChatHighlight option) {
    NSMutableDictionary *user = TPKHighlightObject(data[@"user"]);
    NSMutableDictionary *userChannel = TPKHighlightObject(user[@"channel"]);
    NSMutableDictionary *channel = TPKHighlightObject(data[@"channel"]);
    BOOL changed = NO;
    switch (option) {
        case TPKChatHighlightPinned:
            changed |= TPKEmptyHighlightList(TPKHighlightObject(channel[@"pinnedChatMessages"]), @"edges");
            changed |= TPKEmptyHighlightList(TPKHighlightObject(data[@"pinnedChatMessages"]), @"edges");
            return changed;
        case TPKChatHighlightHypeTrain:
            changed |= TPKNullHighlight(TPKHighlightObject(userChannel[@"hypeTrain"]), @"execution");
            changed |= TPKNullHighlight(TPKHighlightObject(channel[@"hypeTrain"]), @"execution");
            changed |= TPKNullHighlight(TPKHighlightObject(data[@"hypeTrain"]), @"execution");
            return changed;
        case TPKChatHighlightPrediction: {
            changed |= TPKEmptyHighlightList(userChannel, @"activePredictionEvents");
            changed |= TPKEmptyHighlightList(userChannel, @"lockedPredictionEvents");
            changed |= TPKEmptyHighlightList(TPKHighlightObject(userChannel[@"resolvedPredictionEvents"]), @"edges");
            changed |= TPKEmptyHighlightList(data, @"activePredictionEvents");
            changed |= TPKEmptyHighlightList(data, @"lockedPredictionEvents");
            changed |= TPKEmptyHighlightList(TPKHighlightObject(data[@"resolvedPredictionEvents"]), @"edges");
            return changed;
        }
        case TPKChatHighlightPoll:
            changed |= TPKNullHighlight(user, @"viewablePoll");
            changed |= TPKNullHighlight(data, @"viewablePoll");
            return changed;
        case TPKChatHighlightGoal: {
            changed |= TPKEmptyHighlightList(TPKHighlightObject(userChannel[@"goals"]), @"edges");
            changed |= TPKEmptyHighlightList(TPKHighlightObject(channel[@"communityPointsSettings"]), @"goals");
            changed |= TPKEmptyHighlightList(TPKHighlightObject(data[@"goals"]), @"edges");
            changed |= TPKEmptyHighlightList(TPKHighlightObject(data[@"communityPointsSettings"]), @"goals");
            return changed;
        }
        default:
            return NO;
    }
}

static BOOL TPKHideHighlightInContainers(NSMutableDictionary *data, TPKChatHighlight option, NSUInteger depth) {
    if (depth > 8) return NO;
    BOOL changed = TPKHideHighlight(data, option);
    for (NSString *key in @[@"user", @"channel", @"community"]) {
        NSMutableDictionary *child = TPKHighlightObject(data[key]);
        if (child) changed |= TPKHideHighlightInContainers(child, option, depth + 1);
    }
    return changed;
}

static BOOL TPKDismissDropsBanners(NSMutableDictionary *data, NSString *operation) {
    NSString *field = [operation isEqualToString:@"ChannelDropsCampaigns"]
        ? @"channelDropCampaigns" : @"channelDropCampaignsProgress";
    id campaigns = data[field];
    if (![campaigns isKindOfClass:NSArray.class]) return NO;

    BOOL changed = NO;
    for (id campaign in campaigns) {
        if (![campaign isKindOfClass:NSMutableDictionary.class]) continue;
        id dismissed = campaign[@"hasViewerDismissedHighlight"];
        if (![dismissed isKindOfClass:NSNumber.class] || [dismissed boolValue]) continue;
        campaign[@"hasViewerDismissedHighlight"] = @YES;
        changed = YES;
    }
    return changed;
}

static NSData *TPKFilterHighlights(NSData *bytes, NSArray *operations, TPKChannelContext *context,
                                  BOOL picker, BOOL pickerOnly) {
    id json = [NSJSONSerialization JSONObjectWithData:bytes options:NSJSONReadingMutableContainers error:nil];
    NSArray *results = [json isKindOfClass:NSArray.class] ? json : (json ? @[json] : @[]);
    BOOL changed = NO;
    for (NSUInteger index = 0; index < results.count; index++) {
        id result = results[index];
        if (![result isKindOfClass:NSDictionary.class]) continue;
        NSString *operation = TPKHighlightOperationName(result[@"extensions"], @"operationName");
        if (picker && results.count == operations.count && (!operation.length || [operation isEqualToString:@"ChatEmoteSets"]) &&
            [result isKindOfClass:NSMutableDictionary.class] && TPKNativePickerFill(result, operations[index], context)) {
            changed = YES;
            continue;
        }
        if (pickerOnly) continue;
        if (results.count == operations.count && (!operation.length || [operation isEqualToString:@"EmoteCard"]) &&
            [result isKindOfClass:NSMutableDictionary.class] && TPKChatEmoteCardFill(result, operations[index])) {
            changed = YES;
            continue;
        }
        if (!operation.length && results.count == operations.count)
            operation = TPKHighlightOperationName(operations[index], @"operationName");
        TPKChatHighlight option = TPKHighlightForOperation(operation);
        if (option == TPKChatHighlightCount || !TPKChatHighlightSetting(option)) continue;
        id data = result[@"data"];
        if (![data isKindOfClass:NSMutableDictionary.class]) continue;
        if (option == TPKChatHighlightDrops) changed |= TPKDismissDropsBanners(data, operation);
        else changed |= TPKHideHighlightInContainers(data, option, 0);
    }
    return changed ? ([NSJSONSerialization dataWithJSONObject:json options:0 error:nil] ?: bytes) : bytes;
}

@interface TPKHighlightResponse : NSObject
@property(nonatomic, strong) NSArray *operations;
@property(nonatomic, strong) NSMutableData *bytes;
@property(nonatomic, strong) TPKChannelContext *pickerContext;
@property(nonatomic) BOOL picker;
@end
@implementation TPKHighlightResponse
@end

static char kHighlightResponseKey;
static char kPickerResponseKey;
static char kPickerHandledKey;
static char kHighlightGoalHiddenKey;
static char kSevenTVGQLBufferKey;
static const NSUInteger kHighlightResponseLimit = 2 * 1024 * 1024;

BOOL TPKChatResponseReceive(NSURLSessionDataTask *task, NSData *data, BOOL pickerOnly, void (^flush)(NSData *)) {
    const void *key = pickerOnly ? &kPickerResponseKey : &kHighlightResponseKey;
    id state = objc_getAssociatedObject(task, key);
    if (!state) {
        BOOL picker = !objc_getAssociatedObject(task, &kPickerHandledKey) &&
            TPKNativePickerRequestMatches(task.originalRequest);
        if (pickerOnly && !picker) return NO;
        state = NSNull.null;
        NSArray *operations = TPKHighlightOperations(task.originalRequest, picker);
        for (id operation in operations) {
            BOOL pickerOperation = picker && TPKNativePickerOperationMatches(operation);
            if (!pickerOperation && (pickerOnly || (!TPKChatEmoteCardMatches(operation) &&
                !TPKHighlightOperationHidden(TPKHighlightOperationName(operation, @"operationName"))))) continue;
            TPKHighlightResponse *response = [TPKHighlightResponse new];
            response.operations = operations;
            response.bytes = [NSMutableData data];
            response.picker = picker;
            response.pickerContext = picker ? TPKCurrentChannelContext() : nil;
            if (picker) objc_setAssociatedObject(task, &kPickerHandledKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            state = response;
            break;
        }
        objc_setAssociatedObject(task, key, state, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    if (state != NSNull.null) {
        TPKHighlightResponse *response = state;
        if (data.length <= kHighlightResponseLimit - response.bytes.length) {
            [response.bytes appendData:data];
            return YES;
        }
        objc_setAssociatedObject(task, key, NSNull.null, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        flush(response.bytes);
    }
    return NO;
}

BOOL TPKChatResponseComplete(NSURLSession *session, NSURLSessionTask *task, NSError *error, BOOL pickerOnly,
                             void (^deliver)(NSData *), dispatch_block_t completion) {
    const void *key = pickerOnly ? &kPickerResponseKey : &kHighlightResponseKey;
    TPKHighlightResponse *response = objc_getAssociatedObject(task, key);
    if (!response) return NO;
    objc_setAssociatedObject(task, key, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    if (![response isKindOfClass:TPKHighlightResponse.class]) return NO;
    NSInteger status = [task.response isKindOfClass:NSHTTPURLResponse.class] ?
        ((NSHTTPURLResponse *)task.response).statusCode : 0;
    BOOL valid = response.bytes.length && !error && status >= 200 && status < 300;
    dispatch_block_t finish = ^{
        NSData *data = response.bytes;
        if (valid) data = TPKFilterHighlights(data, response.operations, response.pickerContext, response.picker, pickerOnly);
        if (data.length) deliver(data);
        completion();
    };
    if (valid && response.picker &&
        TPKNativePickerDeferCatalogWait(response.operations, response.pickerContext,
                                        session.delegateQueue ?: NSOperationQueue.mainQueue, finish)) return YES;
    finish();
    return YES;
}

@implementation NSObject (TPKChatHighlightHooks)
- (void)tpk_highlightSession:(NSURLSession *)session dataTask:(NSURLSessionDataTask *)task didReceiveData:(NSData *)data {
    NSURLRequest *request = task.originalRequest ?: task.currentRequest;
    if (TPKSevenTVCosmeticsWantsGQLRequest(request)) {
        id state = objc_getAssociatedObject(task, &kSevenTVGQLBufferKey);
        if (state != NSNull.null) {
            NSMutableData *buffer = state;
            if (!buffer) {
                buffer = [NSMutableData data];
                objc_setAssociatedObject(task, &kSevenTVGQLBufferKey, buffer, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            }
            if (data.length <= 4 * 1024 * 1024 - buffer.length) {
                [buffer appendData:data];
                return;
            }
            objc_setAssociatedObject(task, &kSevenTVGQLBufferKey, NSNull.null, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
    }
    if (![self isKindOfClass:NSClassFromString(@"Apollo.URLSessionClient")]) TPKAutoClaimReceiveData(task, data);
    BOOL buffered = TPKChatResponseReceive(task, data, NO, ^(NSData *prefix) {
        [self tpk_highlightSession:session dataTask:task didReceiveData:prefix];
    });
    if (!buffered) [self tpk_highlightSession:session dataTask:task didReceiveData:data];
}

- (void)tpk_highlightSession:(NSURLSession *)session task:(NSURLSessionTask *)task didCompleteWithError:(NSError *)error {
    id state = objc_getAssociatedObject(task, &kSevenTVGQLBufferKey);
    if (state) {
        objc_setAssociatedObject(task, &kSevenTVGQLBufferKey, NSNull.null, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        if ([state isKindOfClass:NSData.class] && !error) {
            NSData *payload = TPKSevenTVCosmeticsTransformGQL(state, task.originalRequest ?: task.currentRequest);
            if (payload.length) {
                SEL receiveSelector = @selector(tpk_highlightSession:dataTask:didReceiveData:);
                Method receive = class_getInstanceMethod(NSObject.class, receiveSelector);
                if (receive)
                    ((void (*)(id, SEL, NSURLSession *, NSURLSessionDataTask *, NSData *))method_getImplementation(receive))(
                        self, receiveSelector, session, (NSURLSessionDataTask *)task, payload);
            }
        }
    }
    if (![self isKindOfClass:NSClassFromString(@"Apollo.URLSessionClient")]) TPKAutoClaimCompleteTask(task, error);
    if (TPKChatResponseComplete(session, task, error, NO, ^(NSData *data) {
        [self tpk_highlightSession:session dataTask:(NSURLSessionDataTask *)task didReceiveData:data];
    }, ^{
        [self tpk_highlightSession:session task:task didCompleteWithError:error];
    })) {
        return;
    }
    [self tpk_highlightSession:session task:task didCompleteWithError:error];
}

- (void)tpk_highlightSetIdentifier:(NSString *)identifier {
    [self tpk_highlightSetIdentifier:identifier];
    UIView *view = (UIView *)self;
    BOOL isGoal = [identifier hasPrefix:@"highlight-creator-goal"] ||
                  [identifier hasPrefix:@"chat-sub-goal"] ||
                  [identifier hasPrefix:@"creator-goal"] ||
                  [identifier isEqualToString:@"community-goal-progress"];
    NSNumber *previousHidden = objc_getAssociatedObject(view, &kHighlightGoalHiddenKey);
    if (!isGoal || !TPKChatHighlightSetting(TPKChatHighlightGoal)) {
        if (previousHidden) {
            view.hidden = previousHidden.boolValue;
            objc_setAssociatedObject(view, &kHighlightGoalHiddenKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
        return;
    }

    __weak UIView *weakView = view;
    dispatch_async(dispatch_get_main_queue(), ^{
        UIView *goal = weakView;
        if (![goal.accessibilityIdentifier isEqualToString:identifier] ||
            !TPKChatHighlightSetting(TPKChatHighlightGoal)) return;
        // Keep Fabric's child indices intact during unmount.
        if (!objc_getAssociatedObject(goal, &kHighlightGoalHiddenKey)) {
            objc_setAssociatedObject(goal, &kHighlightGoalHiddenKey, @(goal.hidden), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
        goal.hidden = YES;
    });
}
@end

static BOOL TPKInstallHighlightHook(Class cls, SEL original, SEL replacement) {
    Method method = class_getInstanceMethod(cls, original);
    if (!method) return NO;
    class_addMethod(cls, original, method_getImplementation(method), method_getTypeEncoding(method));
    return tpk_swizzle(cls, NSObject.class, original, replacement);
}

void TPKChatHighlightsInstallApollo(Class transport) {
    static BOOL installed;
    SEL receive = @selector(URLSession:dataTask:didReceiveData:);
    SEL complete = @selector(URLSession:task:didCompleteWithError:);
    if (installed || !class_getInstanceMethod(transport, receive) || !class_getInstanceMethod(transport, complete)) return;
    installed = TPKInstallHighlightHook(transport, receive, @selector(tpk_highlightSession:dataTask:didReceiveData:)) &&
        TPKInstallHighlightHook(transport, complete, @selector(tpk_highlightSession:task:didCompleteWithError:));
}

void TPKChatHighlightsSetup(void) {
    TPKChatEmoteCardSetup();
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    NSString *legacyKey = @"tpk_hide_chat_highlights";
    if ([defaults objectForKey:legacyKey]) {
        BOOL wasEnabled = [defaults boolForKey:legacyKey];
        for (TPKChatHighlight option = 0; option < TPKChatHighlightCount; option++) {
            NSString *key = kHighlightKeys[option];
            BOOL wasSelected = ![defaults objectForKey:key] || [defaults boolForKey:key];
            TPKSetChatHighlightSetting(option, wasEnabled && wasSelected);
        }
        [defaults removeObjectForKey:legacyKey];
    }
    static BOOL networkInstalled, viewInstalled;
    Class transport = NSClassFromString(@"RCTHTTPRequestHandler");
    SEL receive = @selector(URLSession:dataTask:didReceiveData:);
    SEL complete = @selector(URLSession:task:didCompleteWithError:);
    if (!networkInstalled && class_getInstanceMethod(transport, receive) && class_getInstanceMethod(transport, complete)) {
        TPKInstallHighlightHook(transport, receive, @selector(tpk_highlightSession:dataTask:didReceiveData:));
        networkInstalled = TPKInstallHighlightHook(transport, complete, @selector(tpk_highlightSession:task:didCompleteWithError:));
    }
    if (!viewInstalled)
        viewInstalled = TPKInstallHighlightHook(NSClassFromString(@"RCTViewComponentView"),
            @selector(setAccessibilityIdentifier:), @selector(tpk_highlightSetIdentifier:));
}
