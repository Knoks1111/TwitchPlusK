#import "Emote/tpK-emote-catalog.h"
#import "Emote/tpK-emote-image-transport.h"
#import "Adblock/Emote/tpK-adblock-emote-proxy.h"
#import "Core/tpK-core-manager.h"
#import <math.h>
#import <stdlib.h>

NSString *const TPKProviderCatalogDidUpdateNotification =
    @"TPKProviderCatalogDidUpdateNotification";
NSString *const TPKFavoritesDidChangeNotification = @"TPKFavoritesDidChangeNotification";

static NSString *const TPKCatalogCacheDirectoryName = @"tpk-emote-catalog";
static NSString *const TPKLegacyCacheDirectoryName = @"s7tv-emote-providers";
static NSString *const TPKFavoriteMetadataKey = @"tpk_emote_favorite_metadata_v1";
static NSString *const TPKFavoritesKey = @"tpk_favorites_v2";
static NSString *const TPKLegacyFavoritesKey = @"tpk_favorites";
static NSInteger const TPKCatalogCacheVersion = 3;
static NSUInteger const TPKMaximumEmotes = 16384;
static NSUInteger const TPKMaximumSets = 128;
static NSUInteger const TPKMaximumFilesPerEmote = 32;
static NSUInteger const TPKMaximumCatalogBytes = 8 * 1024 * 1024;
static NSUInteger const TPKMaximumCacheBytes = 32 * 1024 * 1024;
static NSUInteger const TPKMaximumRecentChannels = 3;

static NSString *TPKString(id value) {
    return [value isKindOfClass:NSString.class] ? value : nil;
}

static NSInteger TPKInteger(id value) {
    return [value respondsToSelector:@selector(integerValue)] ? [value integerValue] : 0;
}

static CGFloat TPKDouble(id value) {
    return [value respondsToSelector:@selector(doubleValue)] ? (CGFloat)[value doubleValue] : 0.0;
}

static BOOL TPKBool(id value) {
    return [value respondsToSelector:@selector(boolValue)] && [value boolValue];
}

NSString *TPKEmoteProviderKey(TPKEmoteProviderID provider) {
    switch (provider) {
        case TPKEmoteProviderIDTPK: return @"7tv";
        case TPKEmoteProviderIDBTTV: return @"bttv";
        case TPKEmoteProviderIDFFZ: return @"ffz";
    }
    return @"unknown";
}

TPKEmoteProviderID TPKEmoteProviderFromIdentifier(NSString * _Null_unspecified identifier) {
    NSString *value = [identifier.lowercaseString stringByTrimmingCharactersInSet:
                       [NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if ([value isEqualToString:@"bttv"] || [value isEqualToString:@"betterttv"])
        return TPKEmoteProviderIDBTTV;
    if ([value isEqualToString:@"ffz"] || [value isEqualToString:@"frankerfacez"])
        return TPKEmoteProviderIDFFZ;
    return TPKEmoteProviderIDTPK;
}

NSString *TPKEmoteProviderName(TPKEmoteProviderID provider) {
    switch (provider) {
        case TPKEmoteProviderIDTPK: return @"7TV";
        case TPKEmoteProviderIDBTTV: return @"BTTV";
        case TPKEmoteProviderIDFFZ: return @"FFZ";
    }
    return @"Unknown";
}

NSString *TPKEmoteFavoriteKey(TPKEmoteProviderID provider, NSString *emoteID) {
    return emoteID.length ? [NSString stringWithFormat:@"%@:%@",
        TPKEmoteProviderKey(provider), emoteID] : @"";
}

static NSArray<NSString *> *TPKAliases(id value) {
    if ([value isKindOfClass:NSString.class]) return [value length] ? @[value] : @[];
    if (![value isKindOfClass:NSArray.class]) return @[];
    NSMutableOrderedSet<NSString *> *result = [NSMutableOrderedSet orderedSet];
    for (id item in (NSArray *)value) {
        NSString *alias = TPKString(item);
        if (!alias.length && [item isKindOfClass:NSDictionary.class]) {
            NSDictionary *dictionary = item;
            alias = TPKString(dictionary[@"name"]) ?: TPKString(dictionary[@"alias"]);
            if (!alias.length) alias = TPKString(dictionary[@"code"]);
        }
        alias = [alias stringByTrimmingCharactersInSet:
                 [NSCharacterSet whitespaceAndNewlineCharacterSet]];
        if (alias.length && alias.length <= 128) [result addObject:alias];
        if (result.count >= 64) break;
    }
    return result.array;
}

static NSString *TPKNormalizedURL(NSString *value, BOOL ffzRelative) {
    if (!value.length || value.length > 2048) return nil;
    NSString *url = [value stringByTrimmingCharactersInSet:
                     [NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if ([url hasPrefix:@"//"]) url = [@"https:" stringByAppendingString:url];
    else if ([url hasPrefix:@"/"] && ffzRelative)
        url = [@"https://cdn.frankerfacez.com" stringByAppendingString:url];
    NSURL *parsed = [NSURL URLWithString:url];
    if (!parsed.path.length || !TPKEmoteImageProviderURL(parsed)) return nil;
    return parsed.absoluteString;
}

static NSDictionary<NSNumber *, NSString *> *TPKURLMap(id value) {
    if (![value isKindOfClass:NSDictionary.class]) return @{};
    NSMutableDictionary<NSNumber *, NSString *> *result = [NSMutableDictionary dictionary];
    [(NSDictionary *)value enumerateKeysAndObjectsUsingBlock:^(id key, id object, BOOL *stop) {
        NSInteger scale = TPKInteger(key);
        NSString *url = TPKNormalizedURL(TPKString(object), YES);
        if (url.length && scale > 0 && scale <= 4 && result.count < 8)
            result[@(scale)] = url;
    }];
    return result.copy;
}

static NSInteger TPKScaleFromFilename(NSString *filename) {
    if (!filename.length || filename.length > 256) return 0;
    NSScanner *scanner = [NSScanner scannerWithString:filename];
    NSInteger scale = 0;
    [scanner scanInteger:&scale];
    return scale > 0 && scale <= 4 ? scale : 0;
}

static void TPKAddImage(NSMutableDictionary<NSNumber *, NSString *> *urls,
                        NSString *url, NSInteger scale) {
    if (scale > 0 && scale <= 4 && url.length && urls.count < 8) urls[@(scale)] = url;
}

static void TPKAddSevenTVImage(NSMutableDictionary *formats, NSString *url, NSInteger scale) {
    NSString *format = [NSURL URLWithString:url].pathExtension.lowercaseString;
    if (!format.length || !url.length || scale < 1 || scale > 4) return;
    NSMutableDictionary *images = formats[format];
    if (!images) formats[format] = images = [NSMutableDictionary dictionary];
    TPKAddImage(images, url, scale);
}

static NSMutableDictionary *TPKEmoteMetadata(id owner, NSInteger flags) {
    NSMutableDictionary *metadata = [@{ @"flags": @(flags) } mutableCopy];
    if ([owner isKindOfClass:NSDictionary.class]) {
        NSString *name = TPKString(owner[@"display_name"]) ?: TPKString(owner[@"displayName"])
            ?: TPKString(owner[@"username"]) ?: TPKString(owner[@"name"]);
        NSString *identifier = TPKString(owner[@"id"]);
        if (name.length && name.length <= 256) metadata[@"creatorName"] = name;
        if (identifier.length && identifier.length <= 256) metadata[@"creatorID"] = identifier;
    }
    return metadata;
}

@interface TPKEmoteDescriptor ()
@property (nonatomic, assign, readwrite) TPKEmoteProviderID provider;
@property (nonatomic, copy, readwrite) NSString *emoteID;
@property (nonatomic, copy, readwrite) NSString *name;
@property (nonatomic, copy, readwrite) NSArray<NSString *> *aliases;
@property (nonatomic, assign, readwrite) TPKEmoteScope scope;
@property (nonatomic, copy, readwrite, nullable) NSString *setID;
@property (nonatomic, assign, readwrite) CGSize nativeSize;
@property (nonatomic, assign, readwrite) BOOL animated;
@property (nonatomic, assign, readwrite) BOOL zeroWidth;
@property (nonatomic, copy, readwrite) NSDictionary<NSString *, id> *modifierMetadata;
@property (nonatomic, copy, readwrite) NSDictionary<NSNumber *, NSString *> *imageURLs;
@end

@implementation TPKEmoteDescriptor
- (instancetype)initWithProvider:(TPKEmoteProviderID)provider
                          emoteID:(NSString *)emoteID
                             name:(NSString *)name
                          aliases:(NSArray<NSString *> *)aliases
                            scope:(TPKEmoteScope)scope
                            setID:(NSString *)setID
                       nativeSize:(CGSize)nativeSize
                         animated:(BOOL)animated
                        zeroWidth:(BOOL)zeroWidth
                 modifierMetadata:(NSDictionary<NSString *,id> *)modifierMetadata
                        imageURLs:(NSDictionary<NSNumber *,NSString *> *)imageURLs {
    if ((self = [super init])) {
        _provider = provider;
        _emoteID = [emoteID copy] ?: @"";
        _name = [name copy] ?: @"";
        _aliases = [aliases copy] ?: @[];
        _scope = scope == TPKEmoteScopeGlobal ? TPKEmoteScopeGlobal : TPKEmoteScopeChannel;
        _setID = [setID copy];
        CGFloat width = nativeSize.width, height = nativeSize.height;
        _nativeSize = (width > 0 && height > 0 && width <= 4096 && height <= 4096)
            ? nativeSize : CGSizeMake(1, 1);
        _animated = animated;
        _zeroWidth = zeroWidth;
        _modifierMetadata = [modifierMetadata copy] ?: @{};
        _imageURLs = [imageURLs copy] ?: @{};
    }
    return self;
}

- (NSString *)providerIdentifier { return TPKEmoteProviderKey(_provider); }
- (NSString *)providerName { return TPKEmoteProviderName(_provider); }
- (id)copyWithZone:(NSZone *)zone { return self; }

- (NSURL *)imageURLForResolution:(NSInteger)resolution {
    if (!self.imageURLs.count) return nil;
    resolution = MIN(4, MAX(1, resolution));
    NSString *url = self.imageURLs[@(resolution)];
    if (!url.length && resolution == 3) url = self.imageURLs[@4];
    if (!url.length && resolution == 4) url = self.imageURLs[@3];
    if (!url.length) url = self.imageURLs[@2];
    if (!url.length) url = self.imageURLs[@1];
    if (!url.length) {
        NSArray *keys = [self.imageURLs.allKeys sortedArrayUsingSelector:@selector(compare:)];
        NSNumber *closest = nil;
        for (NSNumber *key in keys) {
            if (!closest || labs(key.integerValue - resolution) <
                labs(closest.integerValue - resolution)) closest = key;
        }
        url = closest ? self.imageURLs[closest] : nil;
    }
    NSURL *result = url.length ? [NSURL URLWithString:url] : nil;
    return TPKEmoteImageProviderURL(result) ? result : nil;
}
@end

static TPKEmoteDescriptor *TPKDescriptorByMerging(TPKEmoteDescriptor *first,
                                                   TPKEmoteDescriptor *second) {
    if (!first) return second;
    if (!second) return first;
    // Channel scope always takes precedence over Global for the same emote ID.
    if (first.scope != second.scope && second.scope == TPKEmoteScopeChannel) {
        TPKEmoteDescriptor *swap = first;
        first = second;
        second = swap;
    }
    NSMutableOrderedSet<NSString *> *aliases = [NSMutableOrderedSet orderedSet];
    for (NSString *value in @[first.name ?: @"", second.name ?: @""])
        if (value.length) [aliases addObject:value];
    [aliases addObjectsFromArray:first.aliases ?: @[]];
    [aliases addObjectsFromArray:second.aliases ?: @[]];
    NSString *name = (first.scope != second.scope)
        ? first.name
        : ([first.name compare:second.name options:NSCaseInsensitiveSearch] <= NSOrderedSame
            ? first.name : second.name);
    [aliases removeObject:name];
    NSMutableDictionary<NSNumber *, NSString *> *urls = [first.imageURLs mutableCopy] ?: [NSMutableDictionary dictionary];
    [second.imageURLs enumerateKeysAndObjectsUsingBlock:^(NSNumber *scale, NSString *url, BOOL *stop) {
        NSString *existing = urls[scale];
        if (!existing.length || [url compare:existing options:NSCaseInsensitiveSearch] == NSOrderedAscending)
            urls[scale] = url;
    }];
    NSMutableDictionary *modifiers = [first.modifierMetadata mutableCopy] ?: [NSMutableDictionary dictionary];
    [second.modifierMetadata enumerateKeysAndObjectsUsingBlock:^(NSString *key, id value, BOOL *stop) {
        if (!modifiers[key]) modifiers[key] = value;
    }];
    NSString *setID = first.setID.length ? first.setID : second.setID;
    CGSize size = first.nativeSize;
    if (second.nativeSize.width * second.nativeSize.height > size.width * size.height)
        size = second.nativeSize;
    return [[TPKEmoteDescriptor alloc] initWithProvider:first.provider
        emoteID:first.emoteID name:name aliases:aliases.array scope:first.scope setID:setID
        nativeSize:size animated:first.animated || second.animated
        zeroWidth:first.zeroWidth || second.zeroWidth modifierMetadata:modifiers imageURLs:urls];
}

static NSArray<TPKEmoteDescriptor *> *TPKCanonicalEmotes(NSArray *input) {
    NSMutableDictionary<NSString *, TPKEmoteDescriptor *> *byID = [NSMutableDictionary dictionary];
    for (id value in input) {
        if (![value isKindOfClass:TPKEmoteDescriptor.class]) continue;
        TPKEmoteDescriptor *emote = value;
        NSString *key = TPKEmoteFavoriteKey(emote.provider, emote.emoteID);
        if (!key.length || !emote.name.length) continue;
        byID[key] = TPKDescriptorByMerging(byID[key], emote);
        if (byID.count >= TPKMaximumEmotes) break;
    }
    return [[byID.allValues sortedArrayUsingComparator:^NSComparisonResult(TPKEmoteDescriptor *a,
                                                                           TPKEmoteDescriptor *b) {
        NSComparisonResult result = [a.name compare:b.name options:NSCaseInsensitiveSearch | NSNumericSearch];
        if (result != NSOrderedSame) return result;
        result = [a.name compare:b.name];
        return result == NSOrderedSame ? [a.emoteID compare:b.emoteID options:NSNumericSearch] : result;
    }] copy];
}

static TPKEmoteDescriptor *TPKSevenTVDescriptor(NSDictionary *entry,
                                                 NSDictionary *set,
                                                 TPKEmoteScope scope) {
    NSDictionary *nested = [entry[@"emote"] isKindOfClass:NSDictionary.class] ? entry[@"emote"] : nil;
    NSDictionary *data = [entry[@"data"] isKindOfClass:NSDictionary.class] ? entry[@"data"] : (nested ?: entry);
    NSString *identifier = TPKString(nested[@"id"]) ?: TPKString(data[@"id"]) ?: TPKString(entry[@"id"]);
    NSString *name = TPKString(entry[@"name"]) ?: TPKString(entry[@"alias"]) ?:
        TPKString(data[@"name"]) ?: TPKString(data[@"defaultName"]);
    if (!name.length || !identifier.length || identifier.length > 256 || name.length > 128) return nil;
    NSDictionary *host = [data[@"host"] isKindOfClass:NSDictionary.class] ? data[@"host"] : @{};
    NSString *hostURL = TPKNormalizedURL(TPKString(host[@"url"]), NO);
    NSMutableDictionary *formats = [NSMutableDictionary dictionary];
    NSInteger width = TPKInteger(data[@"width"]), height = TPKInteger(data[@"height"]);
    NSInteger dataFlags = TPKInteger(data[@"flags"]), entryFlags = TPKInteger(entry[@"flags"]);
    NSDictionary *flagObject = [data[@"flags"] isKindOfClass:NSDictionary.class] ? data[@"flags"] : @{};
    NSDictionary *entryFlagObject = [entry[@"flags"] isKindOfClass:NSDictionary.class] ? entry[@"flags"] : @{};
    BOOL animated = TPKBool(data[@"animated"]) || TPKBool(entry[@"animated"]) ||
        TPKBool(flagObject[@"animated"]) || (dataFlags & 1);
    NSArray *files = [host[@"files"] isKindOfClass:NSArray.class] ? host[@"files"] : @[];
    if (files.count > TPKMaximumFilesPerEmote) return nil;
    for (id rawFile in files) {
        NSString *filename = nil;
        NSInteger fileWidth = 0, fileHeight = 0;
        if ([rawFile isKindOfClass:NSString.class]) filename = rawFile;
        else if ([rawFile isKindOfClass:NSDictionary.class]) {
            filename = TPKString(rawFile[@"name"]) ?: TPKString(rawFile[@"path"]);
            fileWidth = TPKInteger(rawFile[@"width"]); fileHeight = TPKInteger(rawFile[@"height"]);
            animated |= TPKInteger(rawFile[@"frame_count"]) > 1 || TPKInteger(rawFile[@"frameCount"]) > 1;
            animated |= TPKBool(rawFile[@"animated"]);
        }
        NSInteger scale = TPKScaleFromFilename(filename);
        if (!scale || !hostURL.length || !filename.length) continue;
        NSString *base = [hostURL hasSuffix:@"/"] ? [hostURL substringToIndex:hostURL.length - 1] : hostURL;
        NSString *url = TPKNormalizedURL([NSString stringWithFormat:@"%@/%@", base, filename], NO);
        if (!url.length) continue;
        TPKAddSevenTVImage(formats, url, scale);
        if (!width) width = fileWidth;
        if (!height) height = fileHeight;
    }
    NSArray *images = [data[@"images"] isKindOfClass:NSArray.class] ? data[@"images"] : @[];
    if (images.count > TPKMaximumFilesPerEmote) return nil;
    for (NSDictionary *image in images) {
        if (![image isKindOfClass:NSDictionary.class]) continue;
        NSString *url = TPKNormalizedURL(TPKString(image[@"url"]), NO);
        NSInteger scale = TPKInteger(image[@"scale"]);
        TPKAddSevenTVImage(formats, url, scale);
        width = width ?: TPKInteger(image[@"width"]);
        height = height ?: TPKInteger(image[@"height"]);
        animated |= TPKBool(image[@"animated"]) || TPKInteger(image[@"frameCount"]) > 1;
    }
    NSMutableDictionary *urls = [NSMutableDictionary dictionary];
    for (NSString *format in animated ? @[@"webp", @"gif", @"png"] : @[@"png", @"webp", @"gif"])
        if (formats[format]) [urls addEntriesFromDictionary:formats[format]];
    if (!urls.count) return nil;
    CGFloat ratio = TPKDouble(data[@"aspect_ratio"]) ?: TPKDouble(data[@"aspectRatio"]);
    if (ratio <= 0) ratio = TPKDouble(entry[@"aspectRatio"]) ?: TPKDouble(nested[@"aspectRatio"]);
    if (ratio > 0 && (width <= 0 || height <= 0)) {
        if (width > 0) height = MAX(1, (NSInteger)llround(width / ratio));
        else if (height > 0) width = MAX(1, (NSInteger)llround(height * ratio));
        else { height = 32; width = MAX(1, (NSInteger)llround(height * ratio)); }
    }
    if (width <= 0) width = 1;
    if (height <= 0) height = 1;
    if (width > 4096 || height > 4096) return nil;
    BOOL zeroWidth = TPKBool(data[@"zeroWidth"]) || TPKBool(data[@"zero_width"]) ||
        TPKBool(entry[@"zeroWidth"]) || TPKBool(entry[@"zero_width"]) ||
        TPKBool(flagObject[@"zeroWidth"]) || TPKBool(flagObject[@"zero_width"]) ||
        TPKBool(data[@"defaultZeroWidth"]) || TPKBool(entry[@"defaultZeroWidth"]) ||
        TPKBool(data[@"default_zero_width"]) || TPKBool(entry[@"default_zero_width"]) ||
        TPKBool(flagObject[@"defaultZeroWidth"]) || TPKBool(flagObject[@"default_zero_width"]) ||
        TPKBool(entryFlagObject[@"zeroWidth"]) || TPKBool(entryFlagObject[@"zero_width"]) ||
        TPKBool(entryFlagObject[@"defaultZeroWidth"]) || TPKBool(entryFlagObject[@"default_zero_width"]) ||
        (entryFlags & 1) || (dataFlags & 2) || ((entryFlags | dataFlags) & (1 << 8));
    NSArray *aliases = TPKAliases(entry[@"aliases"]);
    if (!aliases.count) aliases = TPKAliases(data[@"aliases"]);
    return [[TPKEmoteDescriptor alloc] initWithProvider:TPKEmoteProviderIDTPK
        emoteID:identifier name:name aliases:aliases scope:scope setID:TPKString(set[@"id"])
        nativeSize:CGSizeMake(width, height) animated:animated zeroWidth:zeroWidth
        modifierMetadata:TPKEmoteMetadata(data[@"owner"] ?: nested[@"owner"], entryFlags | dataFlags)
        imageURLs:urls];
}

static NSArray<TPKEmoteDescriptor *> *TPKSevenTVEmotes(NSDictionary *set, TPKEmoteScope scope) {
    NSArray *entries = set[@"emotes"];
    if (![entries isKindOfClass:NSArray.class] || entries.count > TPKMaximumEmotes) return nil;
    NSMutableArray *emotes = [NSMutableArray array];
    for (id raw in entries) {
        if (![raw isKindOfClass:NSDictionary.class]) continue;
        TPKEmoteDescriptor *emote = TPKSevenTVDescriptor(raw, set, scope);
        if (emote) [emotes addObject:emote];
    }
    if (entries.count && !emotes.count) return nil;
    return TPKCanonicalEmotes(emotes);
}

static NSArray<TPKEmoteDescriptor *> *TPKParseSevenTVObject(id object, BOOL global) {
    if (![object isKindOfClass:NSDictionary.class]) return nil;
    NSDictionary *root = object;
    NSDictionary *set = root;
    if (!global) {
        set = [root[@"emote_set"] isKindOfClass:NSDictionary.class] ? root[@"emote_set"] : nil;
        if (!set) return nil;
    }
    return TPKSevenTVEmotes(set, global ? TPKEmoteScopeGlobal : TPKEmoteScopeChannel);
}

static NSArray<TPKEmoteDescriptor *> *TPKParseBTTVObject(id object, BOOL global) {
    NSArray *(^arrayForKey)(NSString *) = ^NSArray *(NSString *key) {
        id value = [object isKindOfClass:NSDictionary.class] ? object[key] : nil;
        return [value isKindOfClass:NSArray.class] ? value : nil;
    };
    NSArray *entries = nil;
    if (global && [object isKindOfClass:NSArray.class]) entries = object;
    else if ([object isKindOfClass:NSDictionary.class]) {
        entries = arrayForKey(global ? @"emotes" : @"channelEmotes");
        if (!global && !entries) entries = arrayForKey(@"emotes");
    }
    NSArray *shared = !global ? arrayForKey(@"sharedEmotes") : nil;
    BOOL structural = global ? entries != nil : (entries != nil || shared != nil);
    if (!structural || entries.count + shared.count > TPKMaximumEmotes) return nil;
    NSMutableArray *emotes = [NSMutableArray array];
    for (NSArray *group in @[entries ?: @[], shared ?: @[]]) {
        for (NSDictionary *raw in group) {
            if (![raw isKindOfClass:NSDictionary.class] || TPKBool(raw[@"modifier"]) || TPKBool(raw[@"isModifier"])) continue;
            NSString *identifier = TPKString(raw[@"id"]), *name = TPKString(raw[@"code"]);
            if (!name.length || !identifier.length || identifier.length > 256) continue;
            NSMutableDictionary *urls = [NSMutableDictionary dictionary];
            for (NSInteger scale = 1; scale <= 3; scale++)
                urls[@(scale)] = [NSString stringWithFormat:@"https://cdn.betterttv.net/emote/%@/%ldx", identifier, (long)scale];
            TPKEmoteDescriptor *emote = [[TPKEmoteDescriptor alloc] initWithProvider:TPKEmoteProviderIDBTTV
                emoteID:identifier name:name aliases:TPKAliases(raw[@"aliases"])
                scope:global ? TPKEmoteScopeGlobal : TPKEmoteScopeChannel setID:nil
                nativeSize:CGSizeMake(MAX(1, TPKInteger(raw[@"width"])), MAX(1, TPKInteger(raw[@"height"])))
                animated:TPKBool(raw[@"animated"]) || [TPKString(raw[@"imageType"]).lowercaseString isEqualToString:@"gif"]
                zeroWidth:NO modifierMetadata:TPKEmoteMetadata(raw[@"user"], 0) imageURLs:urls];
            [emotes addObject:emote];
        }
    }
    if ((entries.count || shared.count) && !emotes.count) return nil;
    return TPKCanonicalEmotes(emotes);
}

static NSArray<TPKEmoteDescriptor *> *TPKParseFFZObject(id object, BOOL global) {
    if (![object isKindOfClass:NSDictionary.class] || ![object[@"sets"] isKindOfClass:NSDictionary.class]) return nil;
    NSDictionary *sets = object[@"sets"];
    if (sets.count > TPKMaximumSets) return nil;
    NSMutableSet *defaultIDs = [NSMutableSet set];
    if ([object[@"default_sets"] isKindOfClass:NSArray.class])
        for (id value in object[@"default_sets"]) [defaultIDs addObject:[NSString stringWithFormat:@"%@", value]];
    NSMutableArray *emotes = [NSMutableArray array];
    __block BOOL malformed = NO;
    __block NSUInteger matchedSets = 0;
    [sets enumerateKeysAndObjectsUsingBlock:^(id key, id value, BOOL *stop) {
        if (![value isKindOfClass:NSDictionary.class]) { malformed = YES; return; }
        NSString *setID = [NSString stringWithFormat:@"%@", key ?: @""];
        if (global && defaultIDs.count && ![defaultIDs containsObject:setID]) return;
        matchedSets++;
        NSArray *rawEmotes = [value[@"emoticons"] isKindOfClass:NSArray.class] ? value[@"emoticons"] : value[@"emotes"];
        if (![rawEmotes isKindOfClass:NSArray.class] || rawEmotes.count > TPKMaximumEmotes) { malformed = YES; return; }
        for (NSDictionary *raw in rawEmotes) {
            if (![raw isKindOfClass:NSDictionary.class] || TPKBool(raw[@"modifier"]) || TPKBool(raw[@"isModifier"])) continue;
            NSString *identifier = raw[@"id"] ? [NSString stringWithFormat:@"%@", raw[@"id"]] : nil;
            NSString *name = TPKString(raw[@"name"]);
            if (!identifier.length || !name.length) continue;
            NSMutableDictionary *urls = [TPKURLMap(raw[@"urls"]) mutableCopy];
            NSDictionary *animatedURLs = TPKURLMap(raw[@"animated"]);
            if (animatedURLs.count) [urls addEntriesFromDictionary:animatedURLs];
            BOOL animated = animatedURLs.count || TPKBool(raw[@"animated"]);
            if (!urls.count) continue;
            [emotes addObject:[[TPKEmoteDescriptor alloc] initWithProvider:TPKEmoteProviderIDFFZ
                emoteID:identifier name:name aliases:TPKAliases(raw[@"aliases"])
                scope:global ? TPKEmoteScopeGlobal : TPKEmoteScopeChannel setID:setID
                nativeSize:CGSizeMake(MAX(1, TPKInteger(raw[@"width"])), MAX(1, TPKInteger(raw[@"height"])))
                animated:animated zeroWidth:NO modifierMetadata:TPKEmoteMetadata(raw[@"owner"], TPKInteger(raw[@"flags"]))
                imageURLs:urls]];
        }
    }];
    if (malformed || (global && defaultIDs.count && !matchedSets) || (sets.count && !emotes.count && !defaultIDs.count))
        return nil;
    return TPKCanonicalEmotes(emotes);
}

static NSArray<TPKEmoteDescriptor *> *TPKParseProviderObject(id object, TPKEmoteProviderID provider, BOOL global) {
    if (provider == TPKEmoteProviderIDTPK) return TPKParseSevenTVObject(object, global);
    if (provider == TPKEmoteProviderIDBTTV) return TPKParseBTTVObject(object, global);
    if (provider == TPKEmoteProviderIDFFZ) return TPKParseFFZObject(object, global);
    return nil;
}

// One descriptor representation serves both normalized cache records and
// favorite metadata. It deliberately contains only business/rendering data.
static NSDictionary *TPKDescriptorDictionary(TPKEmoteDescriptor *emote) {
    NSMutableDictionary *dictionary = [@{
        @"id": emote.emoteID ?: @"",
        @"name": emote.name ?: @"",
        @"aliases": emote.aliases ?: @[],
        @"provider": @(emote.provider),
        @"scope": @(emote.scope),
        @"width": @(MAX(1.0, emote.nativeSize.width)),
        @"height": @(MAX(1.0, emote.nativeSize.height)),
        @"animated": @(emote.animated),
        @"zeroWidth": @(emote.zeroWidth),
    } mutableCopy];
    if (emote.setID.length) dictionary[@"setID"] = emote.setID;
    NSMutableDictionary *urls = [NSMutableDictionary dictionary];
    [emote.imageURLs enumerateKeysAndObjectsUsingBlock:^(NSNumber *scale, NSString *url, BOOL *stop) {
        if (url.length && scale.integerValue > 0 && scale.integerValue <= 4)
            urls[scale.stringValue] = url;
    }];
    dictionary[@"urls"] = urls;
    if (emote.modifierMetadata.count &&
        [NSPropertyListSerialization propertyList:emote.modifierMetadata
                               isValidForFormat:NSPropertyListBinaryFormat_v1_0])
        dictionary[@"modifiers"] = emote.modifierMetadata;
    return dictionary;
}

static TPKEmoteDescriptor *TPKDescriptorFromDictionary(NSDictionary *dictionary,
                                                        TPKEmoteProviderID fallbackProvider,
                                                        TPKEmoteScope fallbackScope,
                                                        BOOL requireImage) {
    if (![dictionary isKindOfClass:NSDictionary.class]) return nil;
    NSString *identifier = TPKString(dictionary[@"id"]);
    NSString *name = TPKString(dictionary[@"name"]);
    if (!identifier.length || !name.length || identifier.length > 256 || name.length > 128) return nil;
    TPKEmoteProviderID provider = (TPKEmoteProviderID)TPKInteger(dictionary[@"provider"]);
    if (provider < TPKEmoteProviderIDTPK || provider > TPKEmoteProviderIDFFZ) provider = fallbackProvider;
    if (provider != fallbackProvider) return nil;
    id rawScopeValue = dictionary[@"scope"];
    TPKEmoteScope scope = fallbackScope;
    if ([rawScopeValue respondsToSelector:@selector(integerValue)]) {
        NSInteger rawScope = [rawScopeValue integerValue];
        scope = (rawScope == TPKEmoteScopeGlobal || rawScope == 2)
            ? TPKEmoteScopeGlobal : TPKEmoteScopeChannel;
    }
    CGSize size = CGSizeMake(TPKDouble(dictionary[@"width"]), TPKDouble(dictionary[@"height"]));
    if (size.width <= 0 || size.height <= 0 || size.width > 4096 || size.height > 4096)
        size = CGSizeMake(1, 1);
    id urlsValue = dictionary[@"urls"] ?: dictionary[@"imageURLs"];
    NSDictionary *urls = TPKURLMap(urlsValue);
    if (requireImage && !urls.count) return nil;
    NSDictionary *modifiers = [dictionary[@"modifiers"] isKindOfClass:NSDictionary.class]
        ? dictionary[@"modifiers"] : ([dictionary[@"modifierMetadata"] isKindOfClass:NSDictionary.class]
            ? dictionary[@"modifierMetadata"] : @{});
    return [[TPKEmoteDescriptor alloc] initWithProvider:provider emoteID:identifier name:name
        aliases:TPKAliases(dictionary[@"aliases"]) scope:scope setID:TPKString(dictionary[@"setID"])
        nativeSize:size animated:TPKBool(dictionary[@"animated"]) zeroWidth:TPKBool(dictionary[@"zeroWidth"])
        modifierMetadata:modifiers imageURLs:urls];
}

static NSArray<TPKEmoteDescriptor *> *TPKResultFromCacheEnvelope(NSDictionary *envelope,
    TPKEmoteProviderID provider, BOOL global, NSString *scope) {
    if (![envelope isKindOfClass:NSDictionary.class]) return nil;
    NSInteger version = TPKInteger(envelope[@"version"]);
    if (version != TPKCatalogCacheVersion && version != 2) return nil;
    if (TPKInteger(envelope[@"provider"]) != provider || TPKBool(envelope[@"global"]) != global)
        return nil;
    NSString *storedScope = TPKString(envelope[@"scope"]);
    if (!storedScope.length || ![storedScope isEqualToString:(global ? @"global" : scope)]) return nil;
    if (version == 2) {
        id discovered = envelope[@"discoveredSets"];
        if ([discovered isKindOfClass:NSArray.class]) {
            for (id entry in (NSArray *)discovered) {
                if ([entry isKindOfClass:NSDictionary.class] && TPKBool(entry[@"primary"]))
                    return nil;
            }
        }
    }
    NSArray *rawEmotes = envelope[@"emotes"];
    if (![rawEmotes isKindOfClass:NSArray.class] || rawEmotes.count > TPKMaximumEmotes) return nil;
    TPKEmoteScope expectedScope = global ? TPKEmoteScopeGlobal : TPKEmoteScopeChannel;
    NSMutableArray *emotes = [NSMutableArray array];
    for (id value in rawEmotes) {
        TPKEmoteDescriptor *emote = TPKDescriptorFromDictionary(value, provider, expectedScope, YES);
        if (!emote || emote.scope != expectedScope) return nil;
        [emotes addObject:emote];
    }
    return TPKCanonicalEmotes(emotes);
}

static NSDictionary *TPKCacheEnvelope(TPKEmoteProviderID provider, BOOL global,
                                      NSString *scope, NSArray<TPKEmoteDescriptor *> *emotes) {
    NSMutableArray *serialized = [NSMutableArray arrayWithCapacity:emotes.count];
    for (TPKEmoteDescriptor *emote in emotes) [serialized addObject:TPKDescriptorDictionary(emote)];
    return @{
        @"version": @(TPKCatalogCacheVersion),
        @"provider": @(provider),
        @"global": @(global),
        @"scope": global ? @"global" : (scope ?: @""),
        @"updated": @([NSDate date].timeIntervalSince1970),
        @"emotes": serialized,
    };
}

static NSString *TPKCacheDirectory(void) {
    NSString *base = NSSearchPathForDirectoriesInDomains(NSCachesDirectory, NSUserDomainMask, YES).firstObject;
    return [base stringByAppendingPathComponent:TPKCatalogCacheDirectoryName];
}

static NSString *TPKSafePathComponent(NSString *value) {
    if (!value.length) return @"empty";
    NSMutableString *result = [NSMutableString string];
    for (NSUInteger index = 0; index < value.length; index++) {
        unichar character = [value characterAtIndex:index];
        if ((character >= 'a' && character <= 'z') || (character >= 'A' && character <= 'Z') ||
            (character >= '0' && character <= '9') || character == '-' || character == '_')
            [result appendFormat:@"%C", character];
        else [result appendFormat:@"%02x", (unsigned int)character & 0xff];
    }
    return result;
}

static NSString *TPKScopeKey(TPKEmoteProviderID provider, BOOL global, NSString *channel) {
    return global ? [NSString stringWithFormat:@"%@|g", TPKEmoteProviderKey(provider)]
                  : [NSString stringWithFormat:@"%@|c:%@", TPKEmoteProviderKey(provider), channel ?: @""];
}

static NSString *TPKCachePath(TPKEmoteProviderID provider, BOOL global, NSString *channel) {
    NSString *scope = global ? @"global" : [NSString stringWithFormat:@"channel-%@", TPKSafePathComponent(channel)];
    NSString *file = [NSString stringWithFormat:@"%@-%@.catalog", TPKEmoteProviderKey(provider), scope];
    return [TPKCacheDirectory() stringByAppendingPathComponent:file];
}

static NSString *TPKLegacyCacheDirectory(void) {
    NSString *base = NSSearchPathForDirectoriesInDomains(NSCachesDirectory, NSUserDomainMask, YES).firstObject;
    return [base stringByAppendingPathComponent:TPKLegacyCacheDirectoryName];
}

static NSData *TPKSerializedEnvelope(NSDictionary *envelope) {
    NSError *error = nil;
    NSData *data = [NSPropertyListSerialization dataWithPropertyList:envelope
        format:NSPropertyListBinaryFormat_v1_0 options:0 error:&error];
    return error || data.length > TPKMaximumCacheBytes ? nil : data;
}

static BOOL TPKWriteEnvelope(NSDictionary *envelope, NSString *path) {
    NSData *data = TPKSerializedEnvelope(envelope);
    if (!data.length || !path.length) return NO;
    NSString *directory = path.stringByDeletingLastPathComponent;
    if (![[NSFileManager defaultManager] createDirectoryAtPath:directory
        withIntermediateDirectories:YES attributes:nil error:NULL]) return NO;
    return [data writeToFile:path options:NSDataWritingAtomic error:NULL];
}

static NSArray<TPKEmoteDescriptor *> *TPKReadNormalizedCache(NSString *path,
    TPKEmoteProviderID provider, BOOL global, NSString *scope) {
    NSDictionary *attributes = [NSFileManager.defaultManager attributesOfItemAtPath:path error:NULL];
    if ([attributes[NSFileSize] unsignedIntegerValue] > TPKMaximumCacheBytes) return nil;
    NSData *data = [NSData dataWithContentsOfFile:path];
    if (!data.length) return nil;
    id plist = [NSPropertyListSerialization propertyListWithData:data options:NSPropertyListImmutable
        format:NULL error:NULL];
    return [plist isKindOfClass:NSDictionary.class]
        ? TPKResultFromCacheEnvelope(plist, provider, global, scope) : nil;
}

@interface TPKCatalogScopeEntry : NSObject
@property (nonatomic, copy) NSArray<TPKEmoteDescriptor *> *emotes;
@property (nonatomic) TPKEmoteProviderState state;
@property (nonatomic, copy, nullable) NSString *errorMessage;
@property (nonatomic, strong, nullable) NSDate *lastSuccessDate;
- (BOOL)hasData;
@end

@implementation TPKCatalogScopeEntry
- (instancetype)init {
    if ((self = [super init])) {
        _emotes = @[];
    }
    return self;
}
- (BOOL)hasData {
    return self.emotes.count > 0;
}
@end

@interface TPKCatalogRequest : NSObject
@property (nonatomic, copy) NSString *key;
@property (nonatomic, strong) NSURL *url;
@property (nonatomic) TPKEmoteProviderID provider;
@property (nonatomic) BOOL global;
@property (nonatomic, copy) NSString *scope;
@property (nonatomic) NSUInteger epoch;
@property (nonatomic, strong) NSURLSessionDataTask *task;
@end
@implementation TPKCatalogRequest
@end

static NSUInteger const TPKProviderCount = 3;

static void TPKRegisterEmotesInIndex(NSArray<TPKEmoteDescriptor *> *emotes,
                                     NSMutableDictionary<NSString *, TPKEmoteDescriptor *> *perProvider,
                                     NSMutableDictionary<NSString *, TPKEmoteDescriptor *> *combined) {
    // Primary names claim slots before aliases within the same scope and provider.
    for (TPKEmoteDescriptor *emote in emotes) {
        if (!emote.name.length) continue;
        if (!perProvider[emote.name]) perProvider[emote.name] = emote;
        if (!combined[emote.name]) combined[emote.name] = emote;
    }
    for (TPKEmoteDescriptor *emote in emotes) {
        for (NSString *alias in emote.aliases) {
            if (!alias.length) continue;
            if (!perProvider[alias]) perProvider[alias] = emote;
            if (!combined[alias]) combined[alias] = emote;
        }
    }
}

@interface TPKEmoteCatalogView ()
@property (nonatomic, assign, readwrite) NSUInteger revision;
@property (nonatomic, copy, readwrite) NSString *activeChannelID;
@property (nonatomic, copy) NSArray<NSArray<TPKEmoteDescriptor *> *> *providerEmotes;
@property (nonatomic, copy) NSDictionary<NSString *, TPKEmoteDescriptor *> *names;
@property (nonatomic, copy) NSArray<NSDictionary<NSString *, TPKEmoteDescriptor *> *> *providerNames;
@property (nonatomic, copy) NSArray<NSNumber *> *states;
@property (nonatomic, copy) NSDictionary<NSNumber *, NSString *> *errors;
@property (nonatomic, copy) NSSet<NSString *> *loadedScopes;
@end

@implementation TPKEmoteCatalogView
- (instancetype)initWithRevision:(NSUInteger)revision
                   activeChannel:(NSString *)activeChannel
                   channelScopes:(NSDictionary<NSString *, NSDictionary<NSNumber *, TPKCatalogScopeEntry *> *> *)channelScopes
                    globalScopes:(NSDictionary<NSNumber *, TPKCatalogScopeEntry *> *)globalScopes
                        priority:(NSArray<NSNumber *> *)priority {
    if ((self = [super init])) {
        _revision = revision;
        _activeChannelID = [activeChannel copy] ?: @"";
        NSDictionary<NSNumber *, TPKCatalogScopeEntry *> *activeEntries =
            _activeChannelID.length ? channelScopes[_activeChannelID] : nil;

        NSMutableArray *allEmotes = [NSMutableArray arrayWithCapacity:TPKProviderCount];
        NSMutableArray *perProviderMaps = [NSMutableArray arrayWithCapacity:TPKProviderCount];
        NSMutableArray *stateList = [NSMutableArray arrayWithCapacity:TPKProviderCount];
        NSMutableDictionary *errorMap = [NSMutableDictionary dictionary];
        for (NSUInteger i = 0; i < TPKProviderCount; i++) {
            [allEmotes addObject:@[]];
            [perProviderMaps addObject:[NSMutableDictionary dictionary]];
            [stateList addObject:@(TPKEmoteProviderStateIdle)];
        }

        NSMutableDictionary *combined = [NSMutableDictionary dictionary];
        // Pass 1: Channel emotes across providers in priority order (7TV > BTTV > FFZ).
        for (NSNumber *providerNumber in priority) {
            NSUInteger idx = (NSUInteger)providerNumber.integerValue;
            if (idx >= TPKProviderCount) continue;
            TPKCatalogScopeEntry *channelEntry = activeEntries[providerNumber];
            if (channelEntry.emotes.count)
                TPKRegisterEmotesInIndex(channelEntry.emotes, perProviderMaps[idx], combined);
        }
        // Pass 2: Global emotes across providers in priority order (7TV > BTTV > FFZ).
        for (NSNumber *providerNumber in priority) {
            NSUInteger idx = (NSUInteger)providerNumber.integerValue;
            if (idx >= TPKProviderCount) continue;
            TPKCatalogScopeEntry *channelEntry = activeEntries[providerNumber];
            TPKCatalogScopeEntry *globalEntry = globalScopes[providerNumber];
            if (globalEntry.emotes.count)
                TPKRegisterEmotesInIndex(globalEntry.emotes, perProviderMaps[idx], combined);

            NSArray *channelList = channelEntry.emotes;
            NSArray *globalList = globalEntry.emotes;
            if (!channelList.count) allEmotes[idx] = globalList ?: @[];
            else if (!globalList.count) allEmotes[idx] = channelList;
            else allEmotes[idx] = TPKCanonicalEmotes([channelList arrayByAddingObjectsFromArray:globalList]);

            TPKEmoteProviderState state = _activeChannelID.length
                ? (channelEntry ? channelEntry.state : TPKEmoteProviderStateIdle)
                : (globalEntry ? globalEntry.state : TPKEmoteProviderStateIdle);
            stateList[idx] = @(state);
            NSString *error = channelEntry.errorMessage.length ? channelEntry.errorMessage : globalEntry.errorMessage;
            if (error.length) errorMap[providerNumber] = error;
        }

        NSMutableSet *loaded = [NSMutableSet set];
        [globalScopes enumerateKeysAndObjectsUsingBlock:^(NSNumber *provider, TPKCatalogScopeEntry *entry, BOOL *stop) {
            if (entry.state == TPKEmoteProviderStateLoaded)
                [loaded addObject:TPKScopeKey((TPKEmoteProviderID)provider.integerValue, YES, nil)];
        }];
        [channelScopes enumerateKeysAndObjectsUsingBlock:^(NSString *channel, NSDictionary<NSNumber *, TPKCatalogScopeEntry *> *entries, BOOL *stop) {
            [entries enumerateKeysAndObjectsUsingBlock:^(NSNumber *provider, TPKCatalogScopeEntry *entry, BOOL *innerStop) {
                if (entry.state == TPKEmoteProviderStateLoaded)
                    [loaded addObject:TPKScopeKey((TPKEmoteProviderID)provider.integerValue, NO, channel)];
            }];
        }];

        NSMutableArray *frozenProviderMaps = [NSMutableArray arrayWithCapacity:TPKProviderCount];
        for (NSMutableDictionary *map in perProviderMaps) [frozenProviderMaps addObject:map.copy];
        _providerEmotes = allEmotes.copy;
        _providerNames = frozenProviderMaps.copy;
        _names = combined.copy;
        _states = stateList.copy;
        _errors = errorMap.copy;
        _loadedScopes = loaded.copy;
    }
    return self;
}

- (id)copyWithZone:(NSZone *)zone { return self; }
- (NSArray<TPKEmoteDescriptor *> *)allEmotesForProvider:(TPKEmoteProviderID)provider {
    return (NSUInteger)provider < self.providerEmotes.count ? self.providerEmotes[(NSUInteger)provider] : @[];
}
- (TPKEmoteProviderState)stateForProvider:(TPKEmoteProviderID)provider {
    return (NSUInteger)provider < self.states.count
        ? (TPKEmoteProviderState)self.states[(NSUInteger)provider].integerValue : TPKEmoteProviderStateIdle;
}
- (NSString *)channelIDForProvider:(TPKEmoteProviderID)provider {
    (void)provider;
    return self.activeChannelID;
}
- (NSString *)errorMessageForProvider:(TPKEmoteProviderID)provider {
    return self.errors[@(provider)];
}
- (BOOL)hasLoadedScope:(TPKEmoteScope)scope provider:(TPKEmoteProviderID)provider channel:(NSString *)channelID {
    return [self.loadedScopes containsObject:TPKScopeKey(provider, scope == TPKEmoteScopeGlobal, channelID)];
}
- (TPKEmoteDescriptor *)resolveEmoteNamed:(NSString *)name provider:(TPKEmoteProviderID)provider {
    if (!name.length || (NSUInteger)provider >= self.providerNames.count) return nil;
    return self.providerNames[(NSUInteger)provider][name];
}
- (TPKEmoteDescriptor *)resolveEmoteNamed:(NSString *)name {
    return name.length ? self.names[name] : nil;
}
@end

@interface TPKEmoteCatalog ()
@property (nonatomic, strong) dispatch_queue_t stateQueue;
@property (nonatomic, strong) dispatch_queue_t ioQueue;
@property (nonatomic, strong) NSMutableDictionary<NSNumber *, TPKCatalogScopeEntry *> *globalScopes;
@property (nonatomic, strong) NSMutableDictionary<NSString *, NSMutableDictionary<NSNumber *, TPKCatalogScopeEntry *> *> *channelScopes;
@property (nonatomic, strong) NSMutableDictionary<NSString *, TPKCatalogRequest *> *requests;
@property (nonatomic, strong) NSMutableArray<NSString *> *recentChannels;
@property (nonatomic, strong) NSDate *lastCacheMaintenance;
@property (nonatomic, copy) NSString *activeChannelID;
@property (nonatomic, strong, nullable) TPKEmoteCatalogView *cachedView;
@property (nonatomic) NSUInteger epoch;
@property (nonatomic) NSUInteger revision;
@property (nonatomic) BOOL favoritesLoaded;
@property (nonatomic, strong) NSMutableArray<NSString *> *favoriteKeys;
@property (nonatomic, strong) NSMutableDictionary<NSString *, NSDictionary *> *favoriteMetadata;
@end

@implementation TPKEmoteCatalog

+ (instancetype)sharedCatalog {
    static TPKEmoteCatalog *catalog;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{ catalog = [self new]; });
    return catalog;
}

- (instancetype)init {
    if ((self = [super init])) {
        _stateQueue = dispatch_queue_create("com.twitchplusk.emote-catalog.state", DISPATCH_QUEUE_SERIAL);
        _ioQueue = dispatch_queue_create("com.twitchplusk.emote-catalog.io", DISPATCH_QUEUE_SERIAL);
        _globalScopes = [NSMutableDictionary dictionary];
        _channelScopes = [NSMutableDictionary dictionary];
        _requests = [NSMutableDictionary dictionary];
        _recentChannels = [NSMutableArray array];
        _favoriteKeys = [NSMutableArray array];
        _favoriteMetadata = [NSMutableDictionary dictionary];
        dispatch_async(_ioQueue, ^{ [self maintainCachesAndMigrateLegacy]; });
    }
    return self;
}

- (NSArray<NSNumber *> *)providerPriority {
    static NSArray<NSNumber *> *priority;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        priority = @[@(TPKEmoteProviderIDTPK), @(TPKEmoteProviderIDBTTV), @(TPKEmoteProviderIDFFZ)];
    });
    return priority;
}

- (NSUInteger)catalogRevision {
    __block NSUInteger value;
    dispatch_sync(self.stateQueue, ^{ value = self.revision; });
    return value;
}

- (void)invalidateViewLocked {
    self.cachedView = nil;
    self.revision++;
}

- (TPKEmoteCatalogView *)viewLocked {
    if (!self.cachedView) {
        self.cachedView = [[TPKEmoteCatalogView alloc] initWithRevision:self.revision
            activeChannel:self.activeChannelID channelScopes:self.channelScopes
            globalScopes:self.globalScopes priority:self.providerPriority];
    }
    return self.cachedView;
}

- (TPKEmoteCatalogView *)view {
    __block TPKEmoteCatalogView *value;
    dispatch_sync(self.stateQueue, ^{ value = [self viewLocked]; });
    return value;
}

- (NSArray<TPKEmoteDescriptor *> *)allEmotesForProvider:(TPKEmoteProviderID)provider {
    return [[self view] allEmotesForProvider:provider];
}

- (TPKEmoteDescriptor *)resolveEmoteNamed:(NSString *)name provider:(TPKEmoteProviderID)provider {
    return [[self view] resolveEmoteNamed:name provider:provider];
}

- (TPKEmoteDescriptor *)resolveEmoteNamed:(NSString *)name {
    return [[self view] resolveEmoteNamed:name];
}

- (BOOL)hasLoadedScope:(TPKEmoteScope)scope provider:(TPKEmoteProviderID)provider channel:(NSString *)channelID {
    return [[self view] hasLoadedScope:scope provider:provider channel:channelID];
}

- (NSString *)errorMessageForProvider:(TPKEmoteProviderID)provider {
    return [[self view] errorMessageForProvider:provider];
}

- (TPKCatalogScopeEntry *)scopeEntryLocked:(TPKEmoteProviderID)provider
                                    global:(BOOL)global
                                   channel:(NSString *)channel
                                    create:(BOOL)create {
    if (global) {
        TPKCatalogScopeEntry *entry = self.globalScopes[@(provider)];
        if (!entry && create) {
            entry = [TPKCatalogScopeEntry new];
            self.globalScopes[@(provider)] = entry;
        }
        return entry;
    }
    if (!channel.length) return nil;
    NSMutableDictionary *byProvider = self.channelScopes[channel];
    if (!byProvider && create) {
        byProvider = [NSMutableDictionary dictionary];
        self.channelScopes[channel] = byProvider;
    }
    TPKCatalogScopeEntry *entry = byProvider[@(provider)];
    if (!entry && create) {
        entry = [TPKCatalogScopeEntry new];
        byProvider[@(provider)] = entry;
    }
    return entry;
}

- (void)postUpdate:(TPKEmoteProviderID)provider revision:(NSUInteger)revision {
    dispatch_async(dispatch_get_main_queue(), ^{
        [[NSNotificationCenter defaultCenter] postNotificationName:TPKProviderCatalogDidUpdateNotification
            object:self userInfo:@{@"provider": @(provider), @"revision": @(revision)}];
    });
}

- (BOOL)requestIsCurrentLocked:(TPKCatalogRequest *)request {
    if (self.requests[request.key] != request || request.epoch != self.epoch) return NO;
    if (!request.global && ![self.activeChannelID isEqualToString:request.scope]) return NO;
    return YES;
}

- (void)publishResultLocked:(NSArray<TPKEmoteDescriptor *> *)emotes request:(TPKCatalogRequest *)request
    loading:(BOOL)loading error:(NSError *)error {
    TPKCatalogScopeEntry *entry = [self scopeEntryLocked:request.provider
        global:request.global channel:request.global ? nil : request.scope create:YES];
    if (!entry) return;
    if (!emotes) {
        entry.state = entry.hasData ? TPKEmoteProviderStateLoaded : TPKEmoteProviderStateError;
        entry.errorMessage = error.localizedDescription ?: @"Unable to load emotes";
    } else {
        entry.emotes = emotes;
        entry.state = loading ? TPKEmoteProviderStateLoading : TPKEmoteProviderStateLoaded;
        entry.errorMessage = nil;
        if (!loading) entry.lastSuccessDate = [NSDate date];
    }
    [self invalidateViewLocked];
    [self postUpdate:request.provider revision:self.revision];
}

- (NSURL *)urlForProvider:(TPKEmoteProviderID)provider global:(BOOL)global channel:(NSString *)channel {
    NSString *encodedChannel = [channel stringByAddingPercentEncodingWithAllowedCharacters:
                                [NSCharacterSet URLPathAllowedCharacterSet]] ?: channel;
    NSString *string = nil;
    switch (provider) {
        case TPKEmoteProviderIDTPK:
            string = global ? @"https://7tv.io/v3/emote-sets/global" :
                [NSString stringWithFormat:@"https://7tv.io/v3/users/twitch/%@", encodedChannel];
            break;
        case TPKEmoteProviderIDBTTV:
            string = global ? @"https://api.betterttv.net/3/cached/emotes/global" :
                [NSString stringWithFormat:@"https://api.betterttv.net/3/cached/users/twitch/%@", encodedChannel];
            break;
        case TPKEmoteProviderIDFFZ:
            string = global ? @"https://api.frankerfacez.com/v1/set/global" :
                [NSString stringWithFormat:@"https://api.frankerfacez.com/v1/room/id/%@", encodedChannel];
            break;
    }
    return TPKEmoteProxyRewriteURL([NSURL URLWithString:string]);
}

- (NSString *)cachePathForRequest:(TPKCatalogRequest *)request {
    return TPKCachePath(request.provider, request.global, request.global ? nil : request.scope);
}

- (NSString *)legacyPathForRequest:(TPKCatalogRequest *)request {
    NSString *scope = request.global ? @"global" :
        [request.scope stringByReplacingOccurrencesOfString:@"/" withString:@"_"];
    NSString *file = [NSString stringWithFormat:@"%@-%@.json", TPKEmoteProviderKey(request.provider), scope];
    return [TPKLegacyCacheDirectory() stringByAppendingPathComponent:file];
}

- (NSArray<TPKEmoteDescriptor *> *)readCacheForRequest:(TPKCatalogRequest *)request {
    NSString *path = [self cachePathForRequest:request];
    NSArray<TPKEmoteDescriptor *> *normalized = TPKReadNormalizedCache(path, request.provider,
        request.global, request.global ? @"global" : request.scope);
    NSFileManager *manager = NSFileManager.defaultManager;
    if (normalized) {
        [manager setAttributes:@{NSFileModificationDate: NSDate.date} ofItemAtPath:path error:NULL];
        return normalized;
    }
    NSString *legacyPath = [self legacyPathForRequest:request];
    NSData *legacyData = [NSData dataWithContentsOfFile:legacyPath];
    if (!legacyData.length || legacyData.length > TPKMaximumCatalogBytes) return nil;
    id object = [NSJSONSerialization JSONObjectWithData:legacyData options:0 error:NULL];
    NSArray<TPKEmoteDescriptor *> *legacy = TPKParseProviderObject(object, request.provider, request.global);
    if (!legacy) return nil;
    NSDictionary *envelope = TPKCacheEnvelope(request.provider, request.global, request.scope, legacy);
    if (TPKWriteEnvelope(envelope, path) &&
        TPKReadNormalizedCache(path, request.provider, request.global, request.global ? @"global" : request.scope))
        [manager removeItemAtPath:legacyPath error:NULL];
    return legacy;
}

- (void)beginRequest:(TPKCatalogRequest *)request {
    if (!request.url || (!request.global && ![self.activeChannelID isEqualToString:request.scope])) return;
    if (self.requests[request.key]) return;
    TPKCatalogScopeEntry *entry = [self scopeEntryLocked:request.provider
        global:request.global channel:request.global ? nil : request.scope create:YES];
    request.epoch = self.epoch;
    entry.state = TPKEmoteProviderStateLoading;
    entry.errorMessage = nil;
    [self invalidateViewLocked];
    [self postUpdate:request.provider revision:self.revision];
    self.requests[request.key] = request;

    NSString *cachePath = [self cachePathForRequest:request];
    __weak TPKEmoteCatalog *weakSelf = self;
    if (!entry.hasData && !entry.lastSuccessDate) {
        dispatch_async(self.ioQueue, ^{
            TPKEmoteCatalog *catalog = weakSelf;
            if (!catalog) return;
            NSArray<TPKEmoteDescriptor *> *cached = [catalog readCacheForRequest:request];
            if (!cached) return;
            dispatch_async(catalog.stateQueue, ^{
                if (![catalog requestIsCurrentLocked:request]) return;
                TPKCatalogScopeEntry *currentEntry = [catalog scopeEntryLocked:request.provider
                    global:request.global channel:request.global ? nil : request.scope create:NO];
                if (!currentEntry.hasData && !currentEntry.lastSuccessDate)
                    [catalog publishResultLocked:cached request:request loading:YES error:nil];
            });
        });
    }

    NSMutableURLRequest *networkRequest = [NSMutableURLRequest requestWithURL:request.url];
    networkRequest.timeoutInterval = 15.0;
    [networkRequest setValue:@"TwitchPlusK/2" forHTTPHeaderField:@"User-Agent"];
    request.task = [NSURLSession.sharedSession dataTaskWithRequest:networkRequest
        completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
        TPKEmoteCatalog *catalog = weakSelf;
        if (!catalog) return;
        dispatch_async(catalog.ioQueue, ^{
            NSError *failure = error;
            BOOL emptyChannel = NO;
            if (!failure && [response isKindOfClass:NSHTTPURLResponse.class]) {
                NSInteger status = [(NSHTTPURLResponse *)response statusCode];
                emptyChannel = status == 404 && !request.global;
                if (!emptyChannel && (status < 200 || status >= 300))
                    failure = [NSError errorWithDomain:@"TPKEmoteCatalog" code:status
                        userInfo:@{NSLocalizedDescriptionKey: [NSString stringWithFormat:@"HTTP %ld", (long)status]}];
            }
            if (!failure && data.length > TPKMaximumCatalogBytes)
                failure = [NSError errorWithDomain:@"TPKEmoteCatalog" code:6
                    userInfo:@{NSLocalizedDescriptionKey: @"Catalogue response is too large"}];
            id object = !failure && !emptyChannel && data.length
                ? [NSJSONSerialization JSONObjectWithData:data options:0 error:&failure] : nil;
            NSArray<TPKEmoteDescriptor *> *emotes = nil;
            if (!failure) {
                emotes = emptyChannel ? @[] : TPKParseProviderObject(object, request.provider, request.global);
                if (!emotes)
                    failure = [NSError errorWithDomain:@"TPKEmoteCatalog" code:4
                        userInfo:@{NSLocalizedDescriptionKey: [NSString stringWithFormat:@"%@ returned an invalid response", TPKEmoteProviderName(request.provider)]}];
            }
            dispatch_async(catalog.stateQueue, ^{
                if (![catalog requestIsCurrentLocked:request]) {
                    if (catalog.requests[request.key] == request)
                        [catalog.requests removeObjectForKey:request.key];
                    return;
                }
                [catalog.requests removeObjectForKey:request.key];
                [catalog publishResultLocked:emotes request:request loading:NO error:failure];
                if (emotes) {
                    NSUInteger writeEpoch = request.epoch;
                    dispatch_async(catalog.ioQueue, ^{
                        __block BOOL write = NO;
                        dispatch_sync(catalog.stateQueue, ^{ write = catalog.epoch == writeEpoch; });
                        if (write) {
                            NSDictionary *envelope = TPKCacheEnvelope(request.provider, request.global,
                                request.global ? @"global" : request.scope, emotes);
                            TPKWriteEnvelope(envelope, cachePath);
                            [catalog maintainCachesAndMigrateLegacy];
                        }
                    });
                } else {
                    TPKManager *manager = TPKManager.sharedManager;
                    if (manager.logsEnabled && manager.logErrors)
                        [manager log:@"⚠️ %@ emote catalogue (%@) failed, code %ld",
                            TPKEmoteProviderName(request.provider), request.global ? @"global" : @"channel",
                            (long)failure.code];
                }
            });
        });
    }];
    [request.task resume];
}

- (void)beginProvider:(TPKEmoteProviderID)provider global:(BOOL)global channel:(NSString *)channel {
    if (!global && !channel.length) return;
    NSString *scope = global ? @"global" : channel;
    NSString *key = [NSString stringWithFormat:@"%@:%@", TPKEmoteProviderKey(provider), scope];
    if (self.requests[key]) return;
    TPKCatalogScopeEntry *entry = [self scopeEntryLocked:provider global:global channel:channel create:NO];
    if (entry.state == TPKEmoteProviderStateLoaded && entry.lastSuccessDate &&
        -[entry.lastSuccessDate timeIntervalSinceNow] < 300.0) return;
    TPKCatalogRequest *request = [TPKCatalogRequest new];
    request.key = key; request.provider = provider; request.global = global; request.scope = scope;
    request.url = [self urlForProvider:provider global:global channel:channel];
    [self beginRequest:request];
}

- (void)evictOldChannelsLocked {
    while (self.recentChannels.count > TPKMaximumRecentChannels) {
        NSString *evicted = self.recentChannels.lastObject;
        [self.recentChannels removeLastObject];
        [self.channelScopes removeObjectForKey:evicted];
    }
}

- (void)loadGlobalProviders {
    dispatch_async(self.stateQueue, ^{
        for (NSNumber *provider in self.providerPriority)
            [self beginProvider:(TPKEmoteProviderID)provider.integerValue global:YES channel:nil];
    });
}

- (void)loadChannelProvidersForTwitchID:(NSString *)twitchID {
    if (!twitchID.length) return;
    dispatch_async(self.stateQueue, ^{
        NSString *oldChannel = self.activeChannelID;
        BOOL changed = ![oldChannel isEqualToString:twitchID];
        if (changed) {
            [self cancelRequestsForChannel:oldChannel];
            self.activeChannelID = [twitchID copy];
            [self invalidateViewLocked];
            for (NSNumber *provider in self.providerPriority)
                [self postUpdate:(TPKEmoteProviderID)provider.integerValue revision:self.revision];
        }
        [self.recentChannels removeObject:twitchID];
        [self.recentChannels insertObject:twitchID atIndex:0];
        [self evictOldChannelsLocked];
        for (NSNumber *provider in self.providerPriority)
            [self beginProvider:(TPKEmoteProviderID)provider.integerValue global:NO channel:twitchID];
    });
}

- (void)clearActiveChannelScope {
    dispatch_async(self.stateQueue, ^{
        [self cancelRequestsForChannel:self.activeChannelID];
        self.activeChannelID = @"";
        [self invalidateViewLocked];
        for (NSNumber *provider in self.providerPriority)
            [self postUpdate:(TPKEmoteProviderID)provider.integerValue revision:self.revision];
    });
}

- (void)cancelRequestsForChannel:(NSString *)channel {
    if (!channel.length) return;
    for (NSString *key in self.requests.allKeys.copy) {
        TPKCatalogRequest *request = self.requests[key];
        if (!request.global && [request.scope caseInsensitiveCompare:channel] == NSOrderedSame) {
            [request.task cancel];
            [self.requests removeObjectForKey:key];
        }
    }
    for (TPKCatalogScopeEntry *entry in self.channelScopes[channel].allValues) {
        if (entry.state == TPKEmoteProviderStateLoading)
            entry.state = entry.hasData ? TPKEmoteProviderStateLoaded : TPKEmoteProviderStateIdle;
    }
}

- (void)clearCachedDataWithCompletion:(dispatch_block_t)completion {
    dispatch_async(self.stateQueue, ^{
        self.epoch++;
        for (TPKCatalogRequest *request in self.requests.allValues) [request.task cancel];
        [self.requests removeAllObjects];
        [self.globalScopes removeAllObjects];
        [self.channelScopes removeAllObjects];
        [self.recentChannels removeAllObjects];
        [self invalidateViewLocked];
        for (NSNumber *provider in self.providerPriority)
            [self postUpdate:(TPKEmoteProviderID)provider.integerValue revision:self.revision];
        NSString *newDirectory = TPKCacheDirectory(), *oldDirectory = TPKLegacyCacheDirectory();
        dispatch_async(self.ioQueue, ^{
            NSFileManager *manager = [NSFileManager defaultManager];
            for (NSString *directory in @[newDirectory ?: @"", oldDirectory ?: @""]) {
                if (!directory.length) continue;
                for (NSString *file in [manager contentsOfDirectoryAtPath:directory error:NULL])
                    [manager removeItemAtPath:[directory stringByAppendingPathComponent:file] error:NULL];
            }
            if (completion) dispatch_async(dispatch_get_main_queue(), completion);
        });
    });
}

- (void)maintainCachesAndMigrateLegacy {
    NSDate *now = [NSDate date];
    if (self.lastCacheMaintenance && [now timeIntervalSinceDate:self.lastCacheMaintenance] < 3600) return;
    self.lastCacheMaintenance = now;
    NSFileManager *manager = NSFileManager.defaultManager;
    NSString *directory = TPKCacheDirectory();
    [manager createDirectoryAtPath:directory withIntermediateDirectories:YES attributes:nil error:NULL];
    NSString *legacyDirectory = TPKLegacyCacheDirectory();
    NSTimeInterval retention = 7 * 24 * 60 * 60;
    NSMutableArray *evictable = [NSMutableArray array];
    NSUInteger totalBytes = 0;

    for (NSString *file in [manager contentsOfDirectoryAtPath:legacyDirectory error:NULL] ?: @[]) {
        NSString *oldPath = [legacyDirectory stringByAppendingPathComponent:file];
        NSDictionary *attrs = [manager attributesOfItemAtPath:oldPath error:NULL];
        NSUInteger oldSize = [attrs[NSFileSize] unsignedIntegerValue];
        NSDate *modified = attrs[NSFileModificationDate] ?: now;
        if ([file containsString:@"-set-"]) {
            if (![manager removeItemAtPath:oldPath error:NULL]) totalBytes += oldSize;
            continue;
        }
        if (![file.pathExtension.lowercaseString isEqualToString:@"json"]) {
            totalBytes += oldSize;
            continue;
        }
        NSString *base = file.stringByDeletingPathExtension;
        NSArray *parts = [base componentsSeparatedByString:@"-"];
        BOOL global = [base hasSuffix:@"-global"];
        if (parts.count < 2 || (!global && [now timeIntervalSinceDate:modified] > retention)) {
            if (![manager removeItemAtPath:oldPath error:NULL]) totalBytes += oldSize;
            continue;
        }
        TPKEmoteProviderID provider = TPKEmoteProviderFromIdentifier(parts.firstObject);
        NSRange separator = [base rangeOfString:@"-"];
        NSString *scope = global ? @"global" : [base substringFromIndex:separator.location + 1];
        NSString *path = TPKCachePath(provider, global, global ? nil : scope);
        NSArray<TPKEmoteDescriptor *> *replacement = TPKReadNormalizedCache(path, provider, global, scope);
        if (replacement) {
            if ([manager removeItemAtPath:oldPath error:NULL]) continue;
            totalBytes += oldSize;
            if (!global) [evictable addObject:@{ @"path": oldPath, @"date": modified, @"size": @(oldSize) }];
            continue;
        }
        NSData *data = [NSData dataWithContentsOfFile:oldPath];
        id object = data.length <= TPKMaximumCatalogBytes
            ? [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL] : nil;
        NSArray<TPKEmoteDescriptor *> *parsed = TPKParseProviderObject(object, provider, global);
        if (!parsed) {
            totalBytes += oldSize;
            if (!global) [evictable addObject:@{ @"path": oldPath, @"date": modified, @"size": @(oldSize) }];
            continue;
        }
        if (TPKWriteEnvelope(TPKCacheEnvelope(provider, global, scope, parsed), path))
            replacement = TPKReadNormalizedCache(path, provider, global, scope);
        if (replacement && [manager removeItemAtPath:oldPath error:NULL]) continue;
        totalBytes += oldSize;
        if (!global) [evictable addObject:@{ @"path": oldPath, @"date": modified, @"size": @(oldSize) }];
    }

    for (NSString *file in [manager contentsOfDirectoryAtPath:directory error:NULL] ?: @[]) {
        NSString *path = [directory stringByAppendingPathComponent:file];
        NSDictionary *attributes = [manager attributesOfItemAtPath:path error:NULL];
        NSUInteger size = [attributes[NSFileSize] unsignedIntegerValue];
        NSDate *modified = attributes[NSFileModificationDate] ?: now;
        if ([file containsString:@"-set-"]) {
            if (![manager removeItemAtPath:path error:NULL]) totalBytes += size;
            continue;
        }
        BOOL channel = [file containsString:@"-channel-"];
        if (channel && [now timeIntervalSinceDate:modified] > retention &&
            [manager removeItemAtPath:path error:NULL]) continue;
        totalBytes += size;
        if (channel) [evictable addObject:@{ @"path": path, @"date": modified, @"size": @(size) }];
    }

    if (totalBytes > TPKMaximumCacheBytes) {
        [evictable sortUsingComparator:^NSComparisonResult(NSDictionary *left, NSDictionary *right) {
            return [left[@"date"] compare:right[@"date"]];
        }];
        for (NSDictionary *file in evictable) {
            if (totalBytes <= TPKMaximumCacheBytes) break;
            NSUInteger size = [file[@"size"] unsignedIntegerValue];
            if ([manager removeItemAtPath:file[@"path"] error:NULL]) totalBytes -= size;
        }
    }
}

static NSString *TPKCanonicalFavoriteKey(id value) {
    if (![value isKindOfClass:NSString.class] || ![(NSString *)value length]) return nil;
    NSString *raw = [(NSString *)value stringByTrimmingCharactersInSet:
                     [NSCharacterSet whitespaceAndNewlineCharacterSet]];
    NSRange separator = [raw rangeOfString:@":"];
    if (separator.location == NSNotFound)
        return TPKEmoteFavoriteKey(TPKEmoteProviderIDTPK, raw);
    if (!separator.location || separator.location == raw.length - 1) return nil;
    NSString *provider = [[raw substringToIndex:separator.location] lowercaseString];
    if (![@[@"7tv", @"bttv", @"ffz"] containsObject:provider]) return nil;
    NSString *identifier = [raw substringFromIndex:separator.location + 1];
    return identifier.length <= 256 ? [NSString stringWithFormat:@"%@:%@", provider, identifier] : nil;
}

static BOOL TPKParseFavoriteKey(NSString *key, TPKEmoteProviderID *provider, NSString **identifier) {
    NSString *canonical = TPKCanonicalFavoriteKey(key);
    NSRange separator = [canonical rangeOfString:@":"];
    if (!canonical.length || separator.location == NSNotFound) return NO;
    TPKEmoteProviderID value = TPKEmoteProviderFromIdentifier([canonical substringToIndex:separator.location]);
    if (provider) *provider = value;
    if (identifier) *identifier = [canonical substringFromIndex:separator.location + 1];
    return YES;
}

static NSDictionary *TPKFavoriteMetadataForEmote(TPKEmoteDescriptor *emote) {
    return emote.emoteID.length && emote.name.length ? TPKDescriptorDictionary(emote) : nil;
}

static TPKEmoteDescriptor *TPKFavoriteEmoteFromMetadata(NSString *key, NSDictionary *metadata) {
    TPKEmoteProviderID provider;
    NSString *identifier = nil;
    if (!TPKParseFavoriteKey(key, &provider, &identifier) || !metadata.count) return nil;
    NSString *storedID = TPKString(metadata[@"id"]);
    if (storedID.length && ![storedID isEqualToString:identifier]) return nil;
    NSMutableDictionary *copy = [metadata mutableCopy];
    copy[@"id"] = identifier;
    return TPKDescriptorFromDictionary(copy, provider, TPKEmoteScopeGlobal, NO);
}

- (void)loadFavoritesLocked:(BOOL)persistMigration {
    if (self.favoritesLoaded) return;
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    @synchronized (defaults) {
        NSArray *stored = [defaults arrayForKey:TPKFavoritesKey] ?: @[];
        NSArray *legacy = [defaults arrayForKey:TPKLegacyFavoritesKey] ?: @[];
        NSMutableOrderedSet<NSString *> *keys = [NSMutableOrderedSet orderedSet];
        for (id value in [stored arrayByAddingObjectsFromArray:legacy]) {
            NSString *key = TPKCanonicalFavoriteKey(value);
            if (key.length) [keys addObject:key];
        }
        self.favoriteKeys = [keys.array mutableCopy];
        id rawMetadata = [defaults dictionaryForKey:TPKFavoriteMetadataKey];
        self.favoriteMetadata = [rawMetadata isKindOfClass:NSDictionary.class]
            ? [rawMetadata mutableCopy] : [NSMutableDictionary dictionary];
        NSSet *wanted = [NSSet setWithArray:self.favoriteKeys];
        for (NSString *key in self.favoriteMetadata.allKeys.copy)
            if (![wanted containsObject:key]) [self.favoriteMetadata removeObjectForKey:key];
        if (persistMigration) [self persistFavoritesLocked];
    }
    self.favoritesLoaded = YES;
}

- (void)persistFavoritesLocked {
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    @synchronized (defaults) {
        [defaults setObject:self.favoriteKeys ?: @[] forKey:TPKFavoritesKey];
        [defaults setObject:self.favoriteMetadata ?: @{} forKey:TPKFavoriteMetadataKey];
        if ([defaults objectForKey:TPKLegacyFavoritesKey]) [defaults removeObjectForKey:TPKLegacyFavoritesKey];
    }
}

- (void)postFavoritesChanged {
    dispatch_async(dispatch_get_main_queue(), ^{
        [[NSNotificationCenter defaultCenter] postNotificationName:TPKFavoritesDidChangeNotification object:self];
    });
}

- (NSArray<NSString *> *)favoriteKeysSnapshot {
    __block NSArray *keys;
    dispatch_sync(self.stateQueue, ^{
        [self loadFavoritesLocked:YES];
        keys = [self.favoriteKeys copy];
    });
    return keys ?: @[];
}

- (BOOL)isEmoteFavorited:(TPKEmoteDescriptor *)emote {
    if (!emote.emoteID.length) return NO;
    NSString *key = TPKEmoteFavoriteKey(emote.provider, emote.emoteID);
    __block BOOL favorited = NO;
    dispatch_sync(self.stateQueue, ^{
        [self loadFavoritesLocked:YES];
        favorited = [self.favoriteKeys containsObject:key];
    });
    return favorited;
}

- (void)updateFavoriteKey:(NSString *)key metadata:(NSDictionary *)metadata favorited:(BOOL)favorited {
    if (!key.length) return;
    dispatch_sync(self.stateQueue, ^{
        [self loadFavoritesLocked:NO];
        if (favorited) {
            if (![self.favoriteKeys containsObject:key]) [self.favoriteKeys addObject:key];
            if (metadata) self.favoriteMetadata[key] = metadata;
        } else {
            [self.favoriteKeys removeObject:key];
            [self.favoriteMetadata removeObjectForKey:key];
        }
        [self persistFavoritesLocked];
    });
    [self postFavoritesChanged];
}

- (void)setEmote:(TPKEmoteDescriptor *)emote favorited:(BOOL)favorited {
    if (!emote.emoteID.length) return;
    [self updateFavoriteKey:TPKEmoteFavoriteKey(emote.provider, emote.emoteID)
        metadata:favorited ? TPKFavoriteMetadataForEmote(emote) : nil favorited:favorited];
}

- (void)replaceLegacyTPKFavoriteIDs:(NSArray<NSString *> *)emoteIDs {
    NSMutableOrderedSet *imported = [NSMutableOrderedSet orderedSet];
    for (id value in emoteIDs)
        if ([value isKindOfClass:NSString.class] && [value length])
            [imported addObject:TPKEmoteFavoriteKey(TPKEmoteProviderIDTPK, value)];
    dispatch_sync(self.stateQueue, ^{
        [self loadFavoritesLocked:YES];
        NSMutableArray *keys = [NSMutableArray array];
        NSMutableDictionary *metadata = [self.favoriteMetadata mutableCopy];
        for (NSString *key in self.favoriteKeys)
            if (![key hasPrefix:@"7tv:"]) [keys addObject:key];
        [keys addObjectsFromArray:imported.array];
        for (NSString *key in metadata.allKeys.copy)
            if ([key hasPrefix:@"7tv:"] && ![imported containsObject:key]) [metadata removeObjectForKey:key];
        self.favoriteKeys = keys;
        self.favoriteMetadata = metadata;
        [self persistFavoritesLocked];
    });
    [self postFavoritesChanged];
}

- (void)setFavoriteKey:(NSString *)favoriteKey favorited:(BOOL)favorited {
    [self updateFavoriteKey:TPKCanonicalFavoriteKey(favoriteKey) metadata:nil favorited:favorited];
}

- (NSArray<NSString *> *)legacyTPKFavoriteIDsSnapshot {
    NSMutableArray *identifiers = [NSMutableArray array];
    for (NSString *key in [self favoriteKeysSnapshot]) {
        TPKEmoteProviderID provider; NSString *identifier = nil;
        if (TPKParseFavoriteKey(key, &provider, &identifier) && provider == TPKEmoteProviderIDTPK)
            [identifiers addObject:identifier];
    }
    return identifiers;
}

- (void)reloadFavoritesFromDefaults {
    dispatch_sync(self.stateQueue, ^{
        self.favoritesLoaded = NO;
        [self loadFavoritesLocked:YES];
    });
    [self postFavoritesChanged];
}

- (NSArray<TPKEmoteDescriptor *> *)favoriteDescriptorsSnapshot {
    __block NSArray *result;
    dispatch_sync(self.stateQueue, ^{
        [self loadFavoritesLocked:YES];
        if (!self.favoriteKeys.count) {
            result = @[];
            return;
        }
        TPKEmoteCatalogView *view = [self viewLocked];
        NSSet<NSString *> *wanted = [NSSet setWithArray:self.favoriteKeys];
        NSMutableDictionary *loaded = [NSMutableDictionary dictionaryWithCapacity:wanted.count];
        for (NSNumber *provider in self.providerPriority) {
            for (TPKEmoteDescriptor *emote in [view allEmotesForProvider:(TPKEmoteProviderID)provider.integerValue]) {
                NSString *key = TPKEmoteFavoriteKey(emote.provider, emote.emoteID);
                if ([wanted containsObject:key]) {
                    loaded[key] = emote;
                    if (loaded.count == wanted.count) break;
                }
            }
            if (loaded.count == wanted.count) break;
        }
        NSMutableArray *items = [NSMutableArray arrayWithCapacity:self.favoriteKeys.count];
        for (NSString *key in self.favoriteKeys) {
            TPKEmoteDescriptor *emote = loaded[key] ?: TPKFavoriteEmoteFromMetadata(key, self.favoriteMetadata[key]);
            if (emote) [items addObject:emote];
        }
        result = items.copy;
    });
    return result ?: @[];
}

@end
