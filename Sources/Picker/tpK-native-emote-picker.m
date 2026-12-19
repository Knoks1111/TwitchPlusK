#import "Picker/tpK-native-emote-picker.h"
#import "Chat/Emote/tpK-chat-emotes.h"
#import "Core/tpK-channel-resolver.h"
#import "Core/tpK-core-manager.h"
#import "Emote/tpK-emote-catalog.h"
#import "Emote/tpK-emote-image-transport.h"
#import "Settings/tpK-chat-appearance-config.h"
#import "Settings/tpK-settings-controller.h"
#import "Localization/tpK-localization-manager.h"
#import <UIKit/UIKit.h>
#import <dlfcn.h>
#import <objc/runtime.h>

#pragma mark - Picker settings

NSString *const TPKEmoteProviderSettingsDidChangeNotification =
    @"TPKEmoteProviderSettingsDidChangeNotification";


static NSString *const kTPKMixedPickerEnabled = @"tpk_emote_picker_mixed_providers_enabled";
static NSString *const kTPKMoveNativeRecents = @"tpk_emote_picker_move_native_recents";

static NSUserDefaults *TPKProviderDefaults(void) {
    return [NSUserDefaults standardUserDefaults];
}

@implementation TPKEmoteProviderSettings
+ (BOOL)moveNativeRecents {
    return [TPKProviderDefaults() boolForKey:kTPKMoveNativeRecents];
}

+ (void)setMoveNativeRecents:(BOOL)enabled {
    [TPKProviderDefaults() setBool:enabled forKey:kTPKMoveNativeRecents];
}

+ (BOOL)mixedPickerEnabled {
    NSUserDefaults *defaults = TPKProviderDefaults();
    return [defaults objectForKey:kTPKMixedPickerEnabled] ? [defaults boolForKey:kTPKMixedPickerEnabled] : YES;
}

+ (void)setMixedPickerEnabled:(BOOL)enabled {
    [TPKProviderDefaults() setBool:enabled forKey:kTPKMixedPickerEnabled];
    [[NSNotificationCenter defaultCenter]
        postNotificationName:TPKEmoteProviderSettingsDidChangeNotification object:nil];
}

@end

#pragma mark - Native picker

static NSString *const kNativePickerSetPrefix = @"tpk-picker-";
static NSString *const kNativePickerOperation = @"ChatEmoteSets";

static NSArray<NSString *> *PickerFavoriteIdentifiers(TPKEmoteCatalog *catalog, TPKEmoteCatalogView *view,
                                                      NSArray<NSString *> *keys, NSInteger resolution) {
    static id token;
    static dispatch_once_t once;
    static NSUInteger cachedRevision;
    static NSInteger cachedResolution;
    static NSArray<NSString *> *cachedKeys, *cachedIdentifiers;
    dispatch_once(&once, ^{ token = [NSObject new]; });
    if (!keys.count) return @[];
    @synchronized (token) {
        if (cachedKeys && cachedRevision == view.revision && cachedResolution == resolution &&
            [cachedKeys isEqualToArray:keys])
            return cachedIdentifiers;
    }

    NSSet *wanted = [NSSet setWithArray:keys];
    NSMutableDictionary<NSString *, NSString *> *found = [NSMutableDictionary dictionaryWithCapacity:wanted.count];
    for (NSNumber *number in catalog.providerPriority) {
        for (TPKEmoteDescriptor *emote in [view allEmotesForProvider:(TPKEmoteProviderID)number.integerValue]) {
            NSString *key = TPKEmoteFavoriteKey(emote.provider, emote.emoteID);
            if (![wanted containsObject:key] || found[key]) continue;
            NSURL *url = [emote imageURLForResolution:resolution];
            NSString *identifier = url ? TPKChatEmoteIdentifier(url, emote.nativeSize) : nil;
            if (identifier.length) found[key] = identifier;
        }
    }

    NSMutableArray<NSString *> *identifiers = [NSMutableArray arrayWithCapacity:keys.count];
    NSMutableSet<NSString *> *seen = [NSMutableSet setWithCapacity:keys.count];
    for (NSString *key in keys) {
        NSString *identifier = found[key];
        if (!identifier || [seen containsObject:identifier]) continue;
        [seen addObject:identifier];
        [identifiers addObject:identifier];
    }
    @synchronized (token) {
        cachedRevision = view.revision;
        cachedResolution = resolution;
        cachedKeys = [keys copy];
        cachedIdentifiers = [identifiers copy];
        return cachedIdentifiers;
    }
}

NSArray<NSString *> *TPKNativePickerCatalogAction(NSArray<NSString *> *ids, NSString *action, NSString *value) {
    TPKEmoteCatalog *catalog = TPKEmoteCatalog.sharedCatalog;
    NSSet *allowed = [NSSet setWithArray:ids];
    BOOL search = [action isEqualToString:@"search"], toggle = [action isEqualToString:@"toggle"];
    NSString *query = value.lowercaseString;
    if (!allowed.count || (search && !query.length)) return @[];
    NSInteger resolution = TPKChatAppearanceConfig.sharedConfig.emoteImageResolution;
    TPKEmoteCatalogView *view = catalog.view;
    if (!search && !toggle) {
        NSMutableArray<NSString *> *result = [NSMutableArray array];
        for (NSString *identifier in PickerFavoriteIdentifiers(catalog, view, catalog.favoriteKeysSnapshot, resolution))
            if ([allowed containsObject:identifier]) [result addObject:identifier];
        return result;
    }

    NSMutableDictionary *matches = [NSMutableDictionary dictionary];
    for (NSNumber *provider in catalog.providerPriority) {
        for (TPKEmoteDescriptor *emote in [view allEmotesForProvider:(TPKEmoteProviderID)provider.integerValue]) {
            NSUInteger rank = 0;
            if (search) {
                rank = 3;
                for (NSString *term in [@[emote.name] arrayByAddingObjectsFromArray:emote.aliases]) {
                    NSString *name = term.lowercaseString;
                    if ([name isEqualToString:query]) { rank = 0; break; }
                    if ([name hasPrefix:query]) rank = MIN(rank, 1);
                    else if ([name containsString:query]) rank = MIN(rank, 2);
                }
                if (rank == 3) continue;
            }
            NSURL *url = [emote imageURLForResolution:resolution];
            if (!url) continue;
            NSString *identifier = TPKChatEmoteIdentifier(url, emote.nativeSize);
            if (![allowed containsObject:identifier] || matches[identifier]) continue;
            if (toggle) {
                BOOL favorite = ![catalog isEmoteFavorited:emote];
                [catalog setEmote:emote favorited:favorite];
                return @[];
            }
            matches[identifier] = @[@(rank), emote.name];
        }
    }
    return [matches.allKeys sortedArrayUsingComparator:^NSComparisonResult(NSString *a, NSString *b) {
        NSComparisonResult rank = [matches[a][0] compare:matches[b][0]];
        return rank != NSOrderedSame ? rank : [matches[a][1] localizedCaseInsensitiveCompare:matches[b][1]];
    }];
}

void TPKNativePickerPrompt(NSString *query, void (^reply)(NSString *)) {
    dispatch_async(dispatch_get_main_queue(), ^{
        UIViewController *presenter = nil;
        for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
            if (![scene isKindOfClass:UIWindowScene.class] || scene.activationState != UISceneActivationStateForegroundActive) continue;
            for (UIWindow *window in ((UIWindowScene *)scene).windows)
                if (window.isKeyWindow) { presenter = window.rootViewController; break; }
            if (presenter) break;
        }
        while (presenter.presentedViewController) presenter = presenter.presentedViewController;
        if (!presenter || [presenter isKindOfClass:UIAlertController.class]) return;
        UIAlertController *alert = [UIAlertController alertControllerWithTitle:L(@"alert_search_emote_title")
            message:nil preferredStyle:UIAlertControllerStyleAlert];
        [alert addTextFieldWithConfigurationHandler:^(UITextField *field) {
            field.text = query;
            field.placeholder = L(@"placeholder_search_picker");
            field.autocorrectionType = UITextAutocorrectionTypeNo;
            field.clearButtonMode = UITextFieldViewModeWhileEditing;
        }];
        [alert addAction:[UIAlertAction actionWithTitle:L(@"common_cancel") style:UIAlertActionStyleCancel handler:nil]];
        if (query.length) [alert addAction:[UIAlertAction actionWithTitle:L(@"common_clear") style:UIAlertActionStyleDefault
            handler:^(__unused UIAlertAction *action) { reply(@""); }]];
        __weak UIAlertController *weakAlert = alert;
        UIAlertAction *search = [UIAlertAction actionWithTitle:L(@"native_picker_search") style:UIAlertActionStyleDefault
            handler:^(__unused UIAlertAction *action) {
                reply([weakAlert.textFields.firstObject.text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet] ?: @"");
            }];
        [alert addAction:search];
        alert.preferredAction = search;
        alert.view.tintColor = TPKAccent();
        [presenter presentViewController:alert animated:YES completion:nil];
    });
}

BOOL TPKNativePickerEnabled(void) {
    return TPKChatAppearanceConfig.sharedConfig.nativeEmotesEnabled;
}

// Only the RN composer's attachment returns a square regardless of the image ratio.
typedef CFStringRef __attribute__((swiftcall)) (*PickerSwiftStringBridge)(uint64_t, uint64_t);
static PickerSwiftStringBridge composerStringBridge;
static ptrdiff_t composerURLOffset;
static char composerAspectKey;
static CGRect (*originalComposerBounds)(id, SEL, NSTextContainer *, CGRect, CGPoint, NSInteger);

static CGFloat ComposerAspect(NSTextAttachment *attachment) {
    NSNumber *cached = objc_getAssociatedObject(attachment, &composerAspectKey);
    if (cached) return cached.doubleValue;

    uint64_t urlWords[2];
    memcpy(urlWords, (const char *)(__bridge const void *)attachment + composerURLOffset, sizeof(urlWords));
    if (!urlWords[1]) return 0;
    NSString *urlString = CFBridgingRelease(composerStringBridge(urlWords[0], urlWords[1]));
    NSURL *url = [NSURL URLWithString:urlString ?: @""];
    NSArray<NSString *> *parts = url.pathComponents;
    CGFloat aspect = 0;
    if ([url.host isEqualToString:@"static-cdn.jtvnw.net"] && parts.count >= 5 &&
        [parts[1] isEqualToString:@"emoticons"] && [parts[3] hasPrefix:@"tpk_r"]) {
        NSString *identifier = parts[3];
        NSRange separator = [identifier rangeOfString:@"_" options:0 range:NSMakeRange(5, identifier.length - 5)];
        NSUInteger end = separator.location;
        if (end != NSNotFound && end >= 8 && end <= 9 && end + 1 < identifier.length) {
            NSString *digits = [identifier substringWithRange:NSMakeRange(5, end - 5)];
            if ([digits rangeOfCharacterFromSet:NSCharacterSet.decimalDigitCharacterSet.invertedSet].location == NSNotFound) {
                NSInteger value = digits.integerValue;
                if (value >= 125 && value <= 5000) aspect = value / 1000.0;
            }
        }
    }
    objc_setAssociatedObject(attachment, &composerAspectKey, @(aspect), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    return aspect;
}

static CGRect PickerComposerBounds(NSTextAttachment *attachment, SEL selector, NSTextContainer *container,
                                   CGRect line, CGPoint position, NSInteger index) {
    CGRect bounds = originalComposerBounds(attachment, selector, container, line, position, index);
    if (!NSThread.isMainThread || !TPKNativePickerEnabled() ||
        !isfinite(bounds.size.height) || bounds.size.height <= 0) return bounds;
    CGFloat aspect = ComposerAspect(attachment);
    if (aspect > 0) bounds.size.width = bounds.size.height * aspect;
    return bounds;
}

static void InstallPickerComposerSizing(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSBundle *bundle = NSBundle.mainBundle;
        NSString *build = [bundle objectForInfoDictionaryKey:@"TPKOriginalTwitchBuild"] ?:
            [bundle objectForInfoDictionaryKey:@"CFBundleVersion"];
        if (![build isEqualToString:@"263450423512954076"]) return;
        Class cls = NSClassFromString(@"_TtC21twitch_rn_emote_input21TwitchEmoteAttachment");
        if (!cls || class_getSuperclass(cls) != NSTextAttachment.class) return;
        SEL selector = @selector(attachmentBoundsForTextContainer:proposedLineFragment:glyphPosition:characterIndex:);
        Method method = class_getInstanceMethod(cls, selector);
        Ivar url = class_getInstanceVariable(cls, "url"), loaded = class_getInstanceVariable(cls, "loaded");
        if (!method || method == class_getInstanceMethod(NSTextAttachment.class, selector) || !url || !loaded ||
            strcmp(method_getTypeEncoding(method), "{CGRect={CGPoint=dd}{CGSize=dd}}80@0:8@16{CGRect={CGPoint=dd}{CGSize=dd}}24{CGPoint=dd}56q72")) return;
        ptrdiff_t offset = ivar_getOffset(url), end = ivar_getOffset(loaded);
        if (offset < (ptrdiff_t)sizeof(void *) || end - offset != 2 * sizeof(uint64_t) ||
            (size_t)end >= class_getInstanceSize(cls)) return;
        composerStringBridge = (PickerSwiftStringBridge)dlsym(RTLD_DEFAULT, "$sSS10FoundationE19_bridgeToObjectiveCSo8NSStringCyF");
        if (!composerStringBridge) return;
        composerURLOffset = offset;
        originalComposerBounds = (void *)method_getImplementation(method);
        method_setImplementation(method, (IMP)PickerComposerBounds);
    });
}

BOOL TPKNativePickerRequestMatches(NSURLRequest *request) {
    if (![request.URL.host.lowercaseString isEqualToString:@"gql.twitch.tv"] ||
        ![request.URL.path isEqualToString:@"/gql"] || !TPKNativePickerEnabled() ||
        [request valueForHTTPHeaderField:@"X-TAS-Internal"].length) return NO;
    NSData *body = request.HTTPBody;
    if (!body.length || body.length > 256 * 1024) return NO;
    static NSData *needle;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ needle = [kNativePickerOperation dataUsingEncoding:NSUTF8StringEncoding]; });
    return [body rangeOfData:needle options:0 range:NSMakeRange(0, body.length)].location != NSNotFound;
}

static void PickerLogSkip(NSString *reason) {
    TPKManager *manager = TPKManager.sharedManager;
    if (manager.logsEnabled && manager.logChat)
        [manager log:@"[Chat] Native picker skipped: %@", reason];
}

static NSDictionary *PickerObject(id object) {
    return [object isKindOfClass:NSDictionary.class] ? object : nil;
}

static NSString *PickerChannelID(id operation) {
    NSDictionary *entry = PickerObject(operation);
    if (![entry[@"operationName"] isEqual:kNativePickerOperation]) return nil;
    id channelID = PickerObject(entry[@"variables"])[@"channelID"];
    if ([channelID isKindOfClass:NSNumber.class]) channelID = [channelID stringValue];
    if (![channelID isKindOfClass:NSString.class] || ![channelID length] || [channelID length] > 10 ||
        [channelID rangeOfCharacterFromSet:NSCharacterSet.decimalDigitCharacterSet.invertedSet].location != NSNotFound)
        return nil;
    return channelID;
}

BOOL TPKNativePickerOperationMatches(id operation) {
    return TPKNativePickerEnabled() && PickerChannelID(operation) != nil;
}

static BOOL PickerMatchesChannel(NSString *channelID, TPKChannelContext *context) {
    return context.mediaKind == TPKChannelMediaKindLive &&
           [[NSString stringWithFormat:@"%u", context.channelID] isEqualToString:channelID];
}

BOOL TPKNativePickerWaitsForCatalog(NSArray *operations, TPKChannelContext *context) {
    if (!operations.count || !TPKNativePickerEnabled()) return NO;
    NSString *channelID = nil;
    for (id operation in operations) {
        channelID = PickerChannelID(operation);
        if (channelID) break;
    }
    TPKChannelContext *current = TPKCurrentChannelContext();
    if (!channelID || (context && !TPKChannelContextIsCurrent(context))) return NO;
    if (!current) return YES;
    if (!PickerMatchesChannel(channelID, current)) return NO;
    TPKEmoteCatalog *catalog = TPKEmoteCatalog.sharedCatalog;
    TPKEmoteCatalogView *view = catalog.view;
    if (![view.activeChannelID isEqualToString:channelID]) return YES;
    for (NSNumber *providerNumber in catalog.providerPriority) {
        TPKEmoteProviderID provider = (TPKEmoteProviderID)providerNumber.integerValue;
        TPKEmoteProviderState state = [view stateForProvider:provider];
        if (state == TPKEmoteProviderStateIdle || state == TPKEmoteProviderStateLoading) {
            BOOL hasChannel = [view hasLoadedScope:TPKEmoteScopeChannel provider:provider channel:channelID];
            if (!hasChannel) {
                for (TPKEmoteDescriptor *emote in [view allEmotesForProvider:provider]) {
                    if (emote.scope == TPKEmoteScopeChannel) { hasChannel = YES; break; }
                }
            }
            if (!hasChannel) return YES;
        }
    }
    return NO;
}

@interface TPKPickerResponseWaiter : NSObject
@property (nonatomic, strong) NSOperationQueue *queue;
@property (nonatomic, copy) BOOL (^isReady)(void);
@property (nonatomic, copy) void (^finish)(void);
@property (nonatomic, strong) id catalogObserver;
@property (nonatomic, strong) id channelObserver;
@property (nonatomic, assign) BOOL finished;
@end

@implementation TPKPickerResponseWaiter

- (void)start {
    __weak TPKPickerResponseWaiter *weakSelf = self;
    void (^changed)(NSNotification *) = ^(NSNotification *note) {
        TPKPickerResponseWaiter *waiter = weakSelf;
        if (!waiter) return;
        if (waiter.isReady && !waiter.isReady()) return;
        [waiter finishNow];
    };
    self.catalogObserver = [NSNotificationCenter.defaultCenter addObserverForName:TPKProviderCatalogDidUpdateNotification
        object:nil queue:NSOperationQueue.mainQueue usingBlock:changed];
    self.channelObserver = [NSNotificationCenter.defaultCenter addObserverForName:TPKChannelResolverDidChangeNotification
        object:nil queue:NSOperationQueue.mainQueue usingBlock:changed];
    TPKPickerResponseWaiter *keep = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(3.0 * NSEC_PER_SEC)), dispatch_get_global_queue(QOS_CLASS_DEFAULT, 0), ^{
        if (!keep.finished) {
            TPKManager *manager = TPKManager.sharedManager;
            if (manager.logsEnabled && manager.logChat)
                [manager log:@"[Chat] Native picker: catalog wait timed out"];
        }
        [keep finishNow];
    });
    if (!self.isReady || self.isReady()) [self finishNow];
}

- (void)finishNow {
    BOOL run = NO;
    @synchronized (self) {
        if (!self.finished) {
            self.finished = YES;
            run = YES;
        }
    }
    if (!run) return;
    NSNotificationCenter *center = NSNotificationCenter.defaultCenter;
    if (self.catalogObserver) [center removeObserver:self.catalogObserver];
    if (self.channelObserver) [center removeObserver:self.channelObserver];
    self.catalogObserver = nil;
    self.channelObserver = nil;
    void (^finish)(void) = self.finish;
    self.finish = nil;
    if (finish) [self.queue addOperationWithBlock:finish];
}

@end

BOOL TPKNativePickerDeferCatalogWait(NSArray *operations, TPKChannelContext *context,
                                     NSOperationQueue *queue, dispatch_block_t finish) {
    if (!finish || !TPKNativePickerWaitsForCatalog(operations, context)) return NO;
    TPKPickerResponseWaiter *waiter = [[TPKPickerResponseWaiter alloc] init];
    waiter.queue = queue ?: NSOperationQueue.mainQueue;
    waiter.isReady = ^BOOL{
        return !TPKNativePickerWaitsForCatalog(operations, context);
    };
    waiter.finish = finish;
    [waiter start];
    return YES;
}

static NSDictionary *PickerEmote(TPKEmoteDescriptor *emote, NSString *setID, NSInteger resolution,
                                 NSString *typename) {
    NSURL *url = [emote imageURLForResolution:resolution];
    if (!TPKEmoteImageProviderURL(url) || url.absoluteString.length > 1024) return nil;
    NSString *identifier = TPKChatEmoteIdentifier(url, emote.nativeSize);
    if (!identifier.length || identifier.length > 1400) return nil;
    NSMutableDictionary *item = [@{
        @"id": identifier, @"setID": setID, @"token": emote.name,
        @"type": @"GLOBALS", @"assetType": emote.animated ? @"ANIMATED" : @"STATIC", @"modifiers": @[]
    } mutableCopy];
    if (typename) item[@"__typename"] = typename;
    return item;
}

static NSString *PickerTypename(NSDictionary *object) {
    id name = object[@"__typename"];
    return [name isKindOfClass:NSString.class] ? name : nil;
}

static NSDictionary *PickerSet(NSArray *emotes, NSString *setID, TPKEmoteProviderID provider, BOOL global,
                               NSDictionary *setSample, NSDictionary *ownerSample) {
    NSString *scope = global ? @"Global" : @"Channel";
    NSUInteger slot = (NSUInteger)provider * 2 + (global ? 1 : 0);
    NSMutableDictionary *owner = [@{
        @"id": [NSString stringWithFormat:@"%llu", 9500732000ULL + slot],
        @"login": [NSString stringWithFormat:@"tpk_picker_%lu", (unsigned long)slot],
        @"displayName": [NSString stringWithFormat:@"%@ %@", TPKEmoteProviderName(provider), scope],
        @"profileImageURL": [ownerSample[@"profileImageURL"] isKindOfClass:NSString.class] ? ownerSample[@"profileImageURL"] : @""
    } mutableCopy];
    if (PickerTypename(ownerSample)) owner[@"__typename"] = PickerTypename(ownerSample);
    NSMutableDictionary *set = [@{@"id": setID, @"emotes": emotes, @"owner": owner} mutableCopy];
    if (PickerTypename(setSample)) set[@"__typename"] = PickerTypename(setSample);
    return set;
}

BOOL TPKNativePickerFill(NSMutableDictionary *result, id operation, TPKChannelContext *context) {
    if (!TPKNativePickerEnabled() ||
        ([result[@"errors"] isKindOfClass:NSArray.class] && [result[@"errors"] count])) {
        PickerLogSkip(@"disabled or error response");
        return NO;
    }
    NSString *channelID = PickerChannelID(operation);
    if (!channelID) {
        PickerLogSkip(@"invalid operation");
        return NO;
    }
    TPKChannelContext *current = TPKCurrentChannelContext();
    if ((context && context != current) || !PickerMatchesChannel(channelID, current)) {
        PickerLogSkip(@"context mismatch");
        return NO;
    }
    NSDictionary *channel = PickerObject(PickerObject(result[@"data"])[@"channel"]);
    if (![channel[@"id"] isEqual:channelID]) {
        PickerLogSkip(@"channel mismatch");
        return NO;
    }
    id viewer = channel[@"self"];
    if (![viewer isKindOfClass:NSMutableDictionary.class]) {
        PickerLogSkip(@"unexpected viewer");
        return NO;
    }
    id original = viewer[@"availableEmoteSets"];
    if (![original isKindOfClass:NSArray.class]) {
        PickerLogSkip(@"unexpected emote sets");
        return NO;
    }

    NSString *emoteTypename = nil;
    NSDictionary *setSample = nil, *ownerSample = nil;
    NSMutableSet<NSString *> *claimed = [NSMutableSet set];
    for (id object in original) {
        NSDictionary *set = PickerObject(object);
        if (!set) return NO;
        id identifier = set[@"id"];
        if ([identifier isKindOfClass:NSString.class] && [identifier hasPrefix:kNativePickerSetPrefix]) return NO;
        if (!setSample) setSample = set;
        if (!ownerSample) ownerSample = PickerObject(set[@"owner"]);
        if (![set[@"emotes"] isKindOfClass:NSArray.class]) continue;
        for (id item in set[@"emotes"]) {
            NSDictionary *emote = PickerObject(item);
            id token = emote[@"token"];
            if ([token isKindOfClass:NSString.class]) [claimed addObject:token];
            if (!emoteTypename) emoteTypename = PickerTypename(emote);
        }
    }

    TPKEmoteCatalog *catalog = TPKEmoteCatalog.sharedCatalog;
    NSInteger resolution = TPKChatAppearanceConfig.sharedConfig.emoteImageResolution;
    NSMutableDictionary<NSNumber *, NSMutableArray *> *channelItems = [NSMutableDictionary dictionary];
    NSMutableDictionary<NSNumber *, NSMutableArray *> *globalItems = [NSMutableDictionary dictionary];
    for (NSUInteger attempt = 0; attempt < 4; attempt++) {
        TPKEmoteCatalogView *view = catalog.view;
        NSUInteger revision = view.revision;
        BOOL channelMatches = [view.activeChannelID isEqualToString:channelID];
        [channelItems removeAllObjects];
        [globalItems removeAllObjects];
        for (NSNumber *number in catalog.providerPriority) {
            channelItems[number] = [NSMutableArray array];
            globalItems[number] = [NSMutableArray array];
        }
        NSMutableSet<NSString *> *taken = [claimed mutableCopy];

        // Deduplicate Channel emotes across all providers before Global emotes so
        // resolution matches chat priority (Channel > Global, then 7TV > BTTV > FFZ).
        for (NSNumber *scopeNumber in @[@(TPKEmoteScopeChannel), @(TPKEmoteScopeGlobal)]) {
            TPKEmoteScope scope = (TPKEmoteScope)scopeNumber.integerValue;
            BOOL global = scope == TPKEmoteScopeGlobal;
            if (!global && !channelMatches) continue;
            for (NSNumber *number in catalog.providerPriority) {
                TPKEmoteProviderID provider = (TPKEmoteProviderID)number.integerValue;
                NSString *setID = [NSString stringWithFormat:@"%@%@-%ld-%@",
                    kNativePickerSetPrefix, channelID, (long)provider, global ? @"g" : @"c"];
                NSMutableArray *bucket = global ? globalItems[number] : channelItems[number];
                for (TPKEmoteDescriptor *emote in [view allEmotesForProvider:provider]) {
                    if (emote.scope != scope || !emote.name.length || [taken containsObject:emote.name]) continue;
                    [taken addObject:emote.name];
                    [taken addObjectsFromArray:emote.aliases];
                    NSDictionary *item = PickerEmote(emote, setID, resolution, emoteTypename);
                    if (item) [bucket addObject:item];
                }
            }
        }
        if (catalog.catalogRevision == revision) break;
    }

    NSMutableArray *sets = [original mutableCopy];
    NSUInteger inserted = 0;
    for (NSNumber *number in catalog.providerPriority) {
        TPKEmoteProviderID provider = (TPKEmoteProviderID)number.integerValue;
        NSString *channelSet = [NSString stringWithFormat:@"%@%@-%ld-c", kNativePickerSetPrefix, channelID, (long)provider];
        NSString *globalSet = [NSString stringWithFormat:@"%@%@-%ld-g", kNativePickerSetPrefix, channelID, (long)provider];
        NSArray *cItems = channelItems[number];
        NSArray *gItems = globalItems[number];
        if (cItems.count) [sets addObject:PickerSet(cItems, channelSet, provider, NO, setSample, ownerSample)];
        if (gItems.count) [sets addObject:PickerSet(gItems, globalSet, provider, YES, setSample, ownerSample)];
        inserted += cItems.count + gItems.count;
    }
    if (!inserted) {
        PickerLogSkip(@"no catalog emotes");
        return NO;
    }
    if (!TPKChannelContextIsCurrent(current) || !TPKNativePickerEnabled()) {
        PickerLogSkip(@"context changed");
        return NO;
    }
    InstallPickerComposerSizing();
    viewer[@"availableEmoteSets"] = sets;
    TPKManager *manager = TPKManager.sharedManager;
    if (manager.logsEnabled && manager.logChat)
        [manager log:@"[Chat] Native picker: %lu emotes in %lu sets",
            (unsigned long)inserted, (unsigned long)(sets.count - [original count])];
    return YES;
}

NSData *TPKNativePickerTransform(NSData *data, NSURLRequest *request, TPKChannelContext *context) {
    if (!data.length || data.length > 2 * 1024 * 1024 || !TPKNativePickerRequestMatches(request)) return data;
    id body = [NSJSONSerialization JSONObjectWithData:request.HTTPBody options:0 error:nil];
    NSArray *operations = [body isKindOfClass:NSArray.class] ? body : (PickerObject(body) ? @[body] : nil);
    id json = [NSJSONSerialization JSONObjectWithData:data options:NSJSONReadingMutableContainers error:nil];
    NSArray *results = [json isKindOfClass:NSArray.class] ? json : (PickerObject(json) ? @[json] : nil);
    if (!results.count || results.count != operations.count) return data;
    BOOL changed = NO;
    for (NSUInteger index = 0; index < results.count; index++) {
        id result = results[index];
        id name = PickerObject(PickerObject(result)[@"extensions"])[@"operationName"];
        if ([result isKindOfClass:NSMutableDictionary.class] && (!name || [name isEqual:kNativePickerOperation]))
            changed |= TPKNativePickerFill(result, operations[index], context);
    }
    return changed ? ([NSJSONSerialization dataWithJSONObject:json options:0 error:nil] ?: data) : data;
}
