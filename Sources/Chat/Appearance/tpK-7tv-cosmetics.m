#import "Chat/Appearance/tpK-7tv-cosmetics.h"
#import "Chat/Appearance/tpK-7tv-paint-names.h"
#import "Core/tpK-core-manager.h"
#import "Localization/tpK-localization-manager.h"
#import <UIKit/UIKit.h>
#import <ImageIO/ImageIO.h>
#import <os/lock.h>
#include <stdatomic.h>

NSNotificationName const TPKSevenTVCosmeticsDidChangeNotification = @"TPKSevenTVCosmeticsDidChangeNotification";

static NSString *const kBadgesKey = @"tpk_7tv_badges_enabled";
static NSString *const kLegacyPaintsKey = @"tpk_7tv_paints_enabled";
static NSString *const kPaintStyleKey = @"tpk_7tv_paint_style";
static NSString *const kLegacyEnabledKey = @"tpk_7tv_cosmetics_enabled";
static NSString *const kBadgeSet = @"tpk7tv";
static NSString *const kGQLURL = @"https://7tv.io/v3/gql";
static const NSUInteger kLookupBatch = 25;
static const NSTimeInterval kLookupDelay = 0.8;
static const NSUInteger kMetaBatch = 16;
static const NSTimeInterval kMetaDelay = 0.15;
static const NSUInteger kMaxPaints = 1600;
static const NSUInteger kMaxBadges = 300;
static const NSUInteger kMaxUsers = 4000;
static const NSUInteger kMaxLookedUp = 4000;
static const NSUInteger kMaxLogins = 8000;
static const NSUInteger kMaxPending = 500;
static const NSUInteger kMaxImageLoading = 8;
static const NSUInteger kMaxImageTried = 300;
static const NSTimeInterval kLookupFresh = 7 * 24 * 60 * 60;

static os_unfair_lock s_lock = OS_UNFAIR_LOCK_INIT;
static NSMutableDictionary<NSString *, NSString *> *s_paintColors;
static NSMutableDictionary<NSString *, NSDictionary *> *s_badges;
static NSMutableDictionary<NSString *, NSString *> *s_userPaint;
static NSMutableDictionary<NSString *, NSString *> *s_userBadge;
static NSMutableDictionary<NSString *, NSDictionary *> *s_paintGradients;
static NSMutableDictionary<NSString *, NSDictionary *> *s_paintShadows;
static NSMutableDictionary<NSString *, NSString *> *s_paintRaw;
static NSMutableDictionary<NSString *, NSString *> *s_paintJSONCache;
static NSMutableDictionary<NSString *, NSString *> *s_loginPaint;
static NSMutableSet<NSURLSessionTask *> *s_tasks;
static NSString *s_ownID;

static dispatch_queue_t s_queue;
static void *s_queueKey;
static NSURLSession *s_session;
static NSMutableOrderedSet<NSString *> *s_lookupPending;
static NSMutableSet<NSString *> *s_lookupInFlight;
static NSMutableDictionary<NSString *, NSNumber *> *s_lookedUp;
static NSMutableOrderedSet<NSString *> *s_metaPending;
static NSMutableSet<NSString *> *s_metaQueued;
static NSMutableSet<NSString *> *s_metaMissed;
static BOOL s_lookupScheduled, s_metaScheduled, s_saveScheduled, s_notifyScheduled, s_backgrounded, s_badgesCatalog, s_paintsCatalog, s_preloadInFlight;
static NSUInteger s_lookupFailures, s_metaFailures, s_lookupLimit = kLookupBatch, s_metaLimit = kMetaBatch;
static NSDate *s_lookupPausedUntil, *s_metaPausedUntil;
static NSMutableSet<NSString *> *s_unreadablePaints, *s_imagePaintsLoading, *s_imagePaintsTried;
static NSMutableDictionary<NSString *, NSString *> *s_imagePaintURLs;
static id s_backgroundObserver, s_foregroundObserver;
static _Atomic(uint_fast64_t) s_generation;
static _Atomic(BOOL) s_nameAdapterActive;
static _Atomic(NSUInteger) s_imagePaintsDone, s_linesSeen, s_linesColoured, s_linesBadged, s_paintMissing;

static id TPKAs(id value, Class cls) { return [value isKindOfClass:cls] ? value : nil; }
static NSString *TPKStr(id value) { return TPKAs(value, NSString.class); }
static NSDictionary *TPKDict(id value) { return TPKAs(value, NSDictionary.class); }
static NSArray *TPKArr(id value) { return TPKAs(value, NSArray.class); }
static NSNumber *TPKNum(id value) { return TPKAs(value, NSNumber.class); }

static void tpk_stvLog(NSString *format, ...) NS_FORMAT_FUNCTION(1, 2);
static void tpk_stvLog(NSString *format, ...) {
    va_list args;
    va_start(args, format);
    NSString *text = [[NSString alloc] initWithFormat:format arguments:args];
    va_end(args);
    [[TPKManager sharedManager] log:@"[Chat] 🎨 7TV %@", text];
}

BOOL TPKSevenTVBadgesEnabled(void) {
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    return [defaults objectForKey:kBadgesKey] ? [defaults boolForKey:kBadgesKey] : NO;
}

TPKSevenTVPaintStyle TPKSevenTVCosmeticsPaintStyle(void) {
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    if (![defaults objectForKey:kPaintStyleKey]) return TPKSevenTVPaintStyleOff;
    NSInteger value = [defaults integerForKey:kPaintStyleKey];
    return value >= TPKSevenTVPaintStyleFull && value <= TPKSevenTVPaintStyleOff ? (TPKSevenTVPaintStyle)value
                                                                                  : TPKSevenTVPaintStyleOff;
}

NSString *TPKSevenTVCosmeticsPaintStyleName(TPKSevenTVPaintStyle style) {
    switch (style) {
        case TPKSevenTVPaintStyleNoGlow: return L(@"stv_paint_style_noglow");
        case TPKSevenTVPaintStyleOff: return L(@"stv_paint_style_off");
        default: return L(@"stv_paint_style_full");
    }
}

static BOOL tpk_paintsEnabled(void) { return TPKSevenTVCosmeticsPaintStyle() != TPKSevenTVPaintStyleOff; }
static BOOL tpk_isEnabledNow(void) { return TPKSevenTVBadgesEnabled() || tpk_paintsEnabled(); }
static uint64_t tpk_generation(void) { return atomic_load(&s_generation); }
static BOOL tpk_current(uint64_t generation) {
    return generation == atomic_load(&s_generation) && tpk_isEnabledNow();
}
static BOOL tpk_isSafeID(NSString *value) {
    if (!value.length || value.length > 64) return NO;
    NSCharacterSet *bad = [NSCharacterSet characterSetWithCharactersInString:
        @"abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_"].invertedSet;
    return [value rangeOfCharacterFromSet:bad].location == NSNotFound;
}
static BOOL tpk_isCosmeticID(NSString *value) {
    if (value.length != 26) return NO;
    static NSCharacterSet *bad;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        bad = [NSCharacterSet characterSetWithCharactersInString:
            @"0123456789ABCDEFGHJKMNPQRSTVWXYZabcdefghjkmnpqrstvwxyz"].invertedSet;
    });
    return [value rangeOfCharacterFromSet:bad].location == NSNotFound;
}
static BOOL tpk_dataContains(NSData *data, const char *needle) {
    return [data rangeOfData:[NSData dataWithBytes:needle length:strlen(needle)] options:0 range:NSMakeRange(0, data.length)].location != NSNotFound;
}
static void tpk_trim(NSMutableDictionary *map, NSUInteger limit) {
    if (map.count <= limit) return;
    NSArray *keys = map.allKeys;
    [map removeObjectsForKeys:[keys subarrayWithRange:NSMakeRange(0, keys.count - limit)]];
}
static void tpk_trimSet(NSMutableSet *set, NSUInteger limit) {
    while (set.count > limit) [set removeObject:set.anyObject];
}

static uint32_t tpk_u32(id value) {
    return [value isKindOfClass:NSNumber.class] ? (uint32_t)([value longLongValue] & 0xFFFFFFFFLL) : 0;
}

static NSString *tpk_hex(CGFloat r, CGFloat g, CGFloat b) {
    return [NSString stringWithFormat:@"#%02X%02X%02X", (int)lround(MIN(1, MAX(0, r)) * 255),
            (int)lround(MIN(1, MAX(0, g)) * 255), (int)lround(MIN(1, MAX(0, b)) * 255)];
}

static NSString *tpk_paintColorHex(NSDictionary *data) {
    if (![data isKindOfClass:NSDictionary.class]) return nil;
    NSDictionary *g = data;
    NSArray *layers = TPKArr(data[@"layers"]);
    if (!layers.count) layers = TPKArr(data[@"gradients"]);
    if (![TPKArr(data[@"stops"]) count] && [layers.firstObject isKindOfClass:NSDictionary.class]) g = layers.firstObject;
    NSMutableArray<NSNumber *> *colors = [NSMutableArray array];
    if (data[@"color"] && data[@"color"] != NSNull.null && (tpk_u32(data[@"color"]) & 0xFF)) [colors addObject:data[@"color"]];
    if (!colors.count) {
        for (NSDictionary *stop in TPKArr(g[@"stops"])) {
            if ([stop isKindOfClass:NSDictionary.class] && [stop[@"color"] isKindOfClass:NSNumber.class]) [colors addObject:stop[@"color"]];
        }
    }
    if (!colors.count) return nil;
    CGFloat bestR = 0, bestG = 0, bestB = 0, bestL = -1;
    for (NSNumber *value in colors) {
        uint32_t rgba = tpk_u32(value);
        CGFloat r = ((rgba >> 24) & 0xFF) / 255.0, gr = ((rgba >> 16) & 0xFF) / 255.0, b = ((rgba >> 8) & 0xFF) / 255.0;
        CGFloat l = 0.2126 * r + 0.7152 * gr + 0.0722 * b;
        if (l > bestL) { bestL = l; bestR = r; bestG = gr; bestB = b; }
    }
    if (bestL < 0.3) {
        CGFloat mix = 0.45;
        bestR += (1 - bestR) * mix; bestG += (1 - bestG) * mix; bestB += (1 - bestB) * mix;
    }
    return tpk_hex(bestR, bestG, bestB);
}

static NSDictionary *tpk_shadowInfo(NSDictionary *data) {
    NSDictionary *best = nil;
    double bestRadius = -1;
    for (NSDictionary *sh in TPKArr(data[@"shadows"])) {
        if (![sh isKindOfClass:NSDictionary.class] || ![sh[@"color"] isKindOfClass:NSNumber.class]) continue;
        double radius = [TPKNum(sh[@"radius"]) doubleValue];
        if (radius > bestRadius) { bestRadius = radius; best = sh; }
    }
    if (!best) return nil;
    uint32_t rgba = tpk_u32(best[@"color"]);
    double alpha = (rgba & 0xFF) / 255.0;
    if (alpha <= 0.05) alpha = 1.0;
    NSString *color = [NSString stringWithFormat:@"rgba(%u,%u,%u,%.2f)", (rgba >> 24) & 0xFF, (rgba >> 16) & 0xFF, (rgba >> 8) & 0xFF, alpha];
    return @{@"x": @([TPKNum(best[@"x_offset"]) doubleValue]), @"y": @([TPKNum(best[@"y_offset"]) doubleValue]),
             @"r": @(MIN(12.0, MAX(0.0, bestRadius))), @"c": color};
}

static NSDictionary *tpk_gradientInfo(NSDictionary *data) {
    NSDictionary *g = data;
    NSArray *layers = TPKArr(data[@"layers"]);
    if (!layers.count) layers = TPKArr(data[@"gradients"]);
    if (![TPKArr(data[@"stops"]) count] && [layers.firstObject isKindOfClass:NSDictionary.class]) g = layers.firstObject;
    NSMutableArray *stops = [NSMutableArray array];
    for (NSDictionary *stop in TPKArr(g[@"stops"])) {
        if (![stop isKindOfClass:NSDictionary.class] || ![stop[@"color"] isKindOfClass:NSNumber.class]) continue;
        uint32_t rgba = tpk_u32(stop[@"color"]);
        double at = [TPKNum(stop[@"at"]) doubleValue];
        [stops addObject:@[@(MIN(1, MAX(0, at))),
                           tpk_hex(((rgba >> 24) & 0xFF) / 255.0, ((rgba >> 16) & 0xFF) / 255.0, ((rgba >> 8) & 0xFF) / 255.0),
                           @((rgba & 0xFF) / 255.0)]];
    }
    if (stops.count < 2) return nil;
    NSString *base = nil;
    if ([data[@"color"] isKindOfClass:NSNumber.class] && (tpk_u32(data[@"color"]) & 0xFF)) {
        uint32_t c = tpk_u32(data[@"color"]);
        base = tpk_hex(((c >> 24) & 0xFF) / 255.0, ((c >> 16) & 0xFF) / 255.0, ((c >> 8) & 0xFF) / 255.0);
    }
    return @{@"s": stops, @"b": base ?: @"", @"a": TPKNum(g[@"angle"]) ?: TPKNum(data[@"angle"]) ?: @90,
             @"r": @([TPKNum(g[@"repeat"]) ?: TPKNum(data[@"repeat"]) boolValue]),
             @"f": TPKStr(g[@"function"]) ?: TPKStr(data[@"function"]) ?: @"LINEAR_GRADIENT"};
}

static NSDictionary *tpk_badgeInfo(NSDictionary *data) {
    NSDictionary *host = TPKDict(data[@"host"]);
    NSString *base = TPKStr(host[@"url"]);
    if (!base.length) return nil;
    if ([base hasPrefix:@"//"]) base = [@"https:" stringByAppendingString:base];
    if (![base hasPrefix:@"https://"]) return nil;
    NSMutableDictionary<NSString *, NSString *> *byScale = [NSMutableDictionary dictionary];
    for (NSString *format in @[@"PNG", @"WEBP"]) {
        for (NSDictionary *file in TPKArr(host[@"files"])) {
            NSString *name = TPKStr(file[@"name"]);
            NSString *fileFormat = [TPKStr(file[@"format"]) uppercaseString] ?: name.pathExtension.uppercaseString;
            if (name.length < 2 || ![fileFormat isEqualToString:format]) continue;
            NSString *scale = [name substringToIndex:2];
            if (!byScale[scale]) byScale[scale] = [NSString stringWithFormat:@"%@/%@", base, name];
        }
    }
    NSString *one = byScale[@"1x"] ?: [base stringByAppendingString:@"/1x.webp"];
    NSString *two = byScale[@"2x"] ?: byScale[@"3x"] ?: [base stringByAppendingString:@"/2x.webp"];
    NSString *four = byScale[@"4x"] ?: byScale[@"3x"] ?: two;
    NSString *title = TPKStr(data[@"tooltip"]) ?: TPKStr(data[@"name"]) ?: @"7TV";
    return @{@"title": title, @"1x": one, @"2x": two, @"4x": four};
}

static NSURL *tpk_storeURL(void) {
    NSURL *dir = [NSFileManager.defaultManager URLsForDirectory:NSCachesDirectory inDomains:NSUserDomainMask].firstObject;
    dir = [dir URLByAppendingPathComponent:@"TwitchPlusK" isDirectory:YES];
    [NSFileManager.defaultManager createDirectoryAtURL:dir withIntermediateDirectories:YES attributes:nil error:NULL];
    return [dir URLByAppendingPathComponent:@"7tv-cosmetics.plist"];
}

static void tpk_initMaps(void) {
    os_unfair_lock_lock(&s_lock);
    if (!s_paintColors) {
        s_paintColors = [NSMutableDictionary dictionary];
        s_badges = [NSMutableDictionary dictionary];
        s_userPaint = [NSMutableDictionary dictionary];
        s_userBadge = [NSMutableDictionary dictionary];
        s_paintGradients = [NSMutableDictionary dictionary];
        s_paintShadows = [NSMutableDictionary dictionary];
        s_paintRaw = [NSMutableDictionary dictionary];
        s_paintJSONCache = [NSMutableDictionary dictionary];
        s_loginPaint = [NSMutableDictionary dictionary];
        s_tasks = [NSMutableSet set];
    }
    os_unfair_lock_unlock(&s_lock);
    if (!s_lookupPending) {
        s_lookupPending = [NSMutableOrderedSet orderedSet];
        s_lookupInFlight = [NSMutableSet set];
        s_lookedUp = [NSMutableDictionary dictionary];
        s_metaPending = [NSMutableOrderedSet orderedSet];
        s_metaQueued = [NSMutableSet set];
        s_metaMissed = [NSMutableSet set];
        s_unreadablePaints = [NSMutableSet set];
        s_imagePaintsLoading = [NSMutableSet set];
        s_imagePaintsTried = [NSMutableSet set];
        s_imagePaintURLs = [NSMutableDictionary dictionary];
    }
}

static void tpk_load(void) {
    NSDictionary *stored = [NSDictionary dictionaryWithContentsOfURL:tpk_storeURL()];
    if (![stored isKindOfClass:NSDictionary.class]) return;
    os_unfair_lock_lock(&s_lock);
    NSDictionary *gradients = TPKDict(stored[@"gradients"]);
    if (gradients) {
        for (id key in gradients) if ([key isKindOfClass:NSString.class] && [gradients[key] isKindOfClass:NSDictionary.class])
            s_paintGradients[key] = gradients[key];
    }
    NSDictionary *shadows = TPKDict(stored[@"shadows"]);
    if (shadows) {
        for (id key in shadows) if ([key isKindOfClass:NSString.class] && [shadows[key] isKindOfClass:NSDictionary.class])
            s_paintShadows[key] = shadows[key];
    }
    NSDictionary *raw = TPKDict(stored[@"raw"]);
    if (raw) {
        for (id key in raw) {
            if (![key isKindOfClass:NSString.class] || ![raw[key] isKindOfClass:NSString.class]) continue;
            s_paintRaw[key] = raw[key];
            id object = [NSJSONSerialization JSONObjectWithData:[raw[key] dataUsingEncoding:NSUTF8StringEncoding] options:0 error:NULL];
            NSString *image = [object isKindOfClass:NSDictionary.class] ? TPKStr(object[@"image_url"]) : nil;
            if (!image.length) continue;
            if ([image hasPrefix:@"//"]) image = [@"https:" stringByAppendingString:image];
            s_imagePaintURLs[key] = image;
        }
    }
    s_badgesCatalog = [TPKNum(stored[@"catalog"]) boolValue];
    s_paintsCatalog = [TPKNum(stored[@"paintsCatalog"]) boolValue];
    NSDictionary *paints = TPKDict(stored[@"paints"]);
    if (paints) {
        for (id key in paints) if ([key isKindOfClass:NSString.class] && [paints[key] isKindOfClass:NSString.class])
            s_paintColors[key] = paints[key];
    }
    NSDictionary *badges = TPKDict(stored[@"badges"]);
    if (badges) {
        for (id key in badges) {
            NSDictionary *info = TPKDict(badges[key]);
            if (![key isKindOfClass:NSString.class] || ![info isKindOfClass:NSDictionary.class]) continue;
            if (![TPKStr(info[@"1x"]) length]) continue;
            s_badges[key] = @{@"title": TPKStr(info[@"title"]) ?: @"7TV", @"1x": TPKStr(info[@"1x"]),
                              @"2x": TPKStr(info[@"2x"]) ?: TPKStr(info[@"1x"]),
                              @"4x": TPKStr(info[@"4x"]) ?: TPKStr(info[@"2x"]) ?: TPKStr(info[@"1x"])};
        }
    }
    for (NSString *key in @[@"userPaint", @"userBadge"]) {
        NSDictionary *map = TPKDict(stored[key]);
        if (!map) continue;
        NSMutableDictionary *target = [key isEqualToString:@"userPaint"] ? s_userPaint : s_userBadge;
        for (id k in map) if ([k isKindOfClass:NSString.class] && [map[k] isKindOfClass:NSString.class] && [map[k] length])
            target[k] = map[k];
    }
    os_unfair_lock_unlock(&s_lock);
    NSDictionary *looked = TPKDict(stored[@"lookedUp"]);
    double now = NSDate.date.timeIntervalSince1970;
    if (looked) {
        for (id key in looked) {
            NSNumber *stamp = TPKNum(looked[key]);
            if (![key isKindOfClass:NSString.class] || !stamp) continue;
            if (now - stamp.doubleValue < kLookupFresh) s_lookedUp[key] = stamp;
        }
        tpk_trim(s_lookedUp, kMaxLookedUp);
    }
}

static void tpk_writeStore(void) {
    NSDictionary *snapshot;
    os_unfair_lock_lock(&s_lock);
    tpk_trim(s_paintColors, kMaxPaints);
    tpk_trim(s_paintGradients, kMaxPaints);
    tpk_trim(s_paintShadows, kMaxPaints);
    tpk_trim(s_paintRaw, kMaxPaints);
    tpk_trim(s_badges, kMaxBadges);
    tpk_trim(s_userPaint, kMaxUsers);
    tpk_trim(s_userBadge, kMaxUsers);
    tpk_trim(s_loginPaint, kMaxLogins);
    tpk_trim(s_imagePaintURLs, kMaxPaints);
    tpk_trim(s_paintJSONCache, 800);
    snapshot = @{@"version": @1, @"paints": [s_paintColors copy], @"gradients": [s_paintGradients copy],
                 @"shadows": [s_paintShadows copy], @"raw": [s_paintRaw copy], @"badges": [s_badges copy],
                 @"catalog": @(s_badgesCatalog), @"paintsCatalog": @(s_paintsCatalog),
                 @"userPaint": [s_userPaint copy], @"userBadge": [s_userBadge copy], @"lookedUp": [s_lookedUp copy]};
    os_unfair_lock_unlock(&s_lock);
    if (snapshot) [snapshot writeToURL:tpk_storeURL() atomically:YES];
}

static void tpk_scheduleSave(void) {
    if (s_saveScheduled) return;
    s_saveScheduled = YES;
    uint64_t gen = tpk_generation();
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(8 * NSEC_PER_SEC)), s_queue, ^{
        if (!tpk_current(gen)) return;
        s_saveScheduled = NO;
        tpk_writeStore();
    });
}

static void tpk_notifyChanged(void) {
    tpk_scheduleSave();
    if (s_notifyScheduled) return;
    s_notifyScheduled = YES;
    uint64_t gen = tpk_generation();
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.0 * NSEC_PER_SEC)), s_queue, ^{
        if (!tpk_current(gen)) return;
        s_notifyScheduled = NO;
        dispatch_async(dispatch_get_main_queue(), ^{
            [NSNotificationCenter.defaultCenter postNotificationName:TPKSevenTVCosmeticsDidChangeNotification object:nil];
        });
    });
}

void TPKSevenTVCosmeticsSetNameAdapterActive(BOOL active) {
    atomic_store(&s_nameAdapterActive, active);
}

static void tpk_trackTask(NSURLSessionTask *task) {
    if (!task) return;
    os_unfair_lock_lock(&s_lock);
    [s_tasks addObject:task];
    os_unfair_lock_unlock(&s_lock);
}
static void tpk_forgetTask(NSURLSessionTask *task) {
    if (!task) return;
    os_unfair_lock_lock(&s_lock);
    [s_tasks removeObject:task];
    os_unfair_lock_unlock(&s_lock);
}

static void tpk_loadImagePaint(NSString *paintID, NSString *url, uint64_t gen);

static BOOL tpk_storeCosmetic(NSString *kind, NSString *cosmeticID, NSDictionary *data) {
    if (!cosmeticID.length || ![data isKindOfClass:NSDictionary.class]) return NO;
    if ([kind isEqualToString:@"PAINT"]) {
        NSString *hex = tpk_paintColorHex(data);
        NSDictionary *shadow = tpk_shadowInfo(data);
        NSMutableDictionary *raw = [data mutableCopy];
        if (!TPKArr(raw[@"layers"]).count) {
            NSArray *gradients = TPKArr(raw[@"gradients"]);
            if (gradients.count) raw[@"layers"] = gradients;
        }
        NSData *rawJSON = [NSJSONSerialization isValidJSONObject:raw] ? [NSJSONSerialization dataWithJSONObject:raw options:0 error:nil] : nil;
        NSString *rawText = rawJSON.length && rawJSON.length < 16384 ? [[NSString alloc] initWithData:rawJSON encoding:NSUTF8StringEncoding] : nil;
        NSDictionary *gradient = tpk_gradientInfo(data);
        NSString *imageURL = TPKStr(data[@"image_url"]);
        if ([imageURL hasPrefix:@"//"]) imageURL = [@"https:" stringByAppendingString:imageURL];
        NSString *function = [TPKStr(data[@"function"]) uppercaseString];
        BOOL urlPaint = imageURL.length && ([function isEqualToString:@"URL"] || !hex);
        os_unfair_lock_lock(&s_lock);
        BOOL rawChanged = rawText && ![s_paintRaw[cosmeticID] isEqualToString:rawText];
        BOOL shadowChanged = shadow ? ![s_paintShadows[cosmeticID] isEqualToDictionary:shadow] : (s_paintShadows[cosmeticID] != nil);
        BOOL urlChanged = urlPaint && ![s_imagePaintURLs[cosmeticID] isEqualToString:imageURL];
        if (shadow) s_paintShadows[cosmeticID] = shadow; else [s_paintShadows removeObjectForKey:cosmeticID];
        if (rawText) s_paintRaw[cosmeticID] = rawText;
        if (urlPaint) s_imagePaintURLs[cosmeticID] = imageURL;
        BOOL changed = rawChanged || shadowChanged || urlChanged;
        if (hex) {
            changed = changed || ![s_paintColors[cosmeticID] isEqualToString:hex] ||
                ![s_paintGradients[cosmeticID] isEqualToDictionary:gradient];
            s_paintColors[cosmeticID] = hex;
            if (gradient) s_paintGradients[cosmeticID] = gradient; else [s_paintGradients removeObjectForKey:cosmeticID];
            if (!urlPaint) [s_imagePaintURLs removeObjectForKey:cosmeticID];
        }
        if (changed) [s_paintJSONCache removeAllObjects];
        os_unfair_lock_unlock(&s_lock);
        return changed;
    }
    if ([kind isEqualToString:@"BADGE"] && tpk_isSafeID(cosmeticID)) {
        NSDictionary *info = tpk_badgeInfo(data);
        if (!info) return NO;
        os_unfair_lock_lock(&s_lock);
        BOOL changed = ![s_badges[cosmeticID] isEqualToDictionary:info];
        s_badges[cosmeticID] = info;
        tpk_trim(s_badges, kMaxBadges);
        os_unfair_lock_unlock(&s_lock);
        return changed;
    }
    return NO;
}

static NSArray *tpk_imageColumnStops(CGImageRef cg, NSString **averageHex) {
    if (!cg) return nil;
    const size_t columns = 12, rows = 6;
    uint8_t pixels[columns * rows * 4];
    memset(pixels, 0, sizeof(pixels));
    CGColorSpaceRef space = CGColorSpaceCreateDeviceRGB();
    CGContextRef ctx = CGBitmapContextCreate(pixels, columns, rows, 8, columns * 4, space,
                                             kCGImageAlphaPremultipliedLast | kCGBitmapByteOrder32Big);
    CGColorSpaceRelease(space);
    if (!ctx) return nil;
    CGContextSetInterpolationQuality(ctx, kCGInterpolationMedium);
    CGContextDrawImage(ctx, CGRectMake(0, 0, columns, rows), cg);
    CGContextRelease(ctx);
    NSMutableArray *stops = [NSMutableArray array];
    double tr = 0, tg = 0, tb = 0, tw = 0;
    for (size_t x = 0; x < columns; x++) {
        double r = 0, g = 0, b = 0, w = 0;
        for (size_t y = 0; y < rows; y++) {
            const uint8_t *p = pixels + (y * columns + x) * 4;
            double a = p[3] / 255.0;
            if (a < 0.2) continue;
            r += p[0] / 255.0; g += p[1] / 255.0; b += p[2] / 255.0; w += a;
        }
        if (w <= 0) continue;
        tr += r; tg += g; tb += b; tw += w;
        r /= w; g /= w; b /= w;
        [stops addObject:@[@(columns > 1 ? (double)x / (columns - 1) : 0), tpk_hex(r, g, b), @1]];
    }
    if (tw > 0 && averageHex) {
        double r = tr / tw, g = tg / tw, b = tb / tw;
        if (0.2126 * r + 0.7152 * g + 0.0722 * b < 0.3) { r += (1 - r) * 0.45; g += (1 - g) * 0.45; b += (1 - b) * 0.45; }
        *averageHex = tpk_hex(r, g, b);
    }
    return stops.count >= 2 ? stops : nil;
}

static void tpk_loadImagePaint(NSString *paintID, NSString *url, uint64_t gen) {
    if ([url hasPrefix:@"//"]) url = [@"https:" stringByAppendingString:url];
    NSURL *link = [NSURL URLWithString:url];
    if (!link || ![link.scheme isEqualToString:@"https"] || [s_imagePaintsLoading containsObject:paintID] ||
        [s_unreadablePaints containsObject:paintID] || s_imagePaintsLoading.count >= kMaxImageLoading || !s_session) {
        [s_imagePaintsTried removeObject:paintID];
        return;
    }
    [s_imagePaintsLoading addObject:paintID];
    __block NSURLSessionDataTask *task;
    task = [s_session dataTaskWithURL:link completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
        NSString *hex = nil;
        NSArray *stops = nil;
        CGImageSourceRef source = data.length && data.length < 6 * 1024 * 1024
            ? CGImageSourceCreateWithData((__bridge CFDataRef)data, NULL) : NULL;
        if (source) {
            CGImageRef cg = CGImageSourceCreateImageAtIndex(source, 0, NULL);
            NSString *frameHex = nil;
            NSArray *frameStops = tpk_imageColumnStops(cg, &frameHex);
            if (cg) CFRelease(cg);
            hex = frameHex;
            stops = frameStops;
            CFRelease(source);
        }
        tpk_forgetTask(task);
        dispatch_async(s_queue, ^{
            if (!tpk_current(gen)) return;
            [s_imagePaintsLoading removeObject:paintID];
            if (!hex) {
                if (![s_unreadablePaints containsObject:paintID]) [s_unreadablePaints addObject:paintID];
                tpk_trimSet(s_unreadablePaints, 100);
                if (s_unreadablePaints.count <= 2)
                    tpk_stvLog(@"image paint %@ unreadable (%@, %lu bytes)", paintID, error.localizedDescription ?: @"no image",
                               (unsigned long)data.length);
                return;
            }
            s_imagePaintsDone++;
            os_unfair_lock_lock(&s_lock);
            if (!s_paintColors[paintID]) s_paintColors[paintID] = hex;
            if (stops) s_paintGradients[paintID] = @{@"s": stops, @"a": @90, @"r": @NO, @"f": @"URL", @"fr": @YES};
            [s_paintJSONCache removeAllObjects];
            tpk_trim(s_paintColors, kMaxPaints);
            tpk_trim(s_paintGradients, kMaxPaints);
            os_unfair_lock_unlock(&s_lock);
            if (s_imagePaintsDone <= 3)
                tpk_stvLog(@"image paint %@ read: %lu colours across", paintID, (unsigned long)stops.count);
            tpk_notifyChanged();
        });
    }];
    tpk_trackTask(task);
    [task resume];
}

static void tpk_checkLookupResult(NSString *userID, NSDictionary *style, BOOL *changed, NSMutableArray *wantsMeta, uint64_t gen) {
    NSString *paintID = TPKStr(style[@"paint_id"]);
    NSString *badgeID = TPKStr(style[@"badge_id"]);
    if (!tpk_isCosmeticID(paintID)) paintID = nil;
    if (!tpk_isCosmeticID(badgeID)) badgeID = nil;
    os_unfair_lock_lock(&s_lock);
    NSString *oldPaint = s_userPaint[userID], *oldBadge = s_userBadge[userID];
    if (paintID) s_userPaint[userID] = paintID; else [s_userPaint removeObjectForKey:userID];
    if (badgeID) s_userBadge[userID] = badgeID; else [s_userBadge removeObjectForKey:userID];
    BOOL knownPaint = paintID ? (s_paintRaw[paintID] != nil || s_paintColors[paintID] != nil) : YES;
    BOOL knownBadge = badgeID ? s_badges[badgeID] != nil : YES;
    if ((paintID && ![paintID isEqualToString:oldPaint]) || (!paintID && oldPaint)) *changed = YES;
    if ((badgeID && ![badgeID isEqualToString:oldBadge]) || (!badgeID && oldBadge)) *changed = YES;
    os_unfair_lock_unlock(&s_lock);
    if (paintID && !knownPaint && tpk_paintsEnabled()) [wantsMeta addObject:paintID];
    if (badgeID && !knownBadge && TPKSevenTVBadgesEnabled()) [wantsMeta addObject:badgeID];
}

static void tpk_scheduleMeta(uint64_t gen);

static void tpk_queueMeta(NSString *cosmeticID, uint64_t gen) {
    if (!s_metaPending || !tpk_isCosmeticID(cosmeticID)) return;
    if ([s_metaQueued containsObject:cosmeticID] || [s_metaMissed containsObject:cosmeticID]) return;
    os_unfair_lock_lock(&s_lock);
    BOOL known = (s_paintRaw[cosmeticID] != nil || s_paintColors[cosmeticID] != nil || s_badges[cosmeticID] != nil);
    os_unfair_lock_unlock(&s_lock);
    if (known) return;
    if (s_metaPending.count >= kMaxPending) return;
    [s_metaPending addObject:cosmeticID];
    [s_metaQueued addObject:cosmeticID];
    tpk_scheduleMeta(gen);
}

static void tpk_scheduleLookup(uint64_t gen);

static void tpk_noteUser(NSString *userID, NSString *login, uint64_t gen) {
    if (!userID.length || !tpk_isSafeID(userID)) return;
    dispatch_async(s_queue, ^{
        if (!tpk_current(gen)) return;
        if (login.length) {
            os_unfair_lock_lock(&s_lock);
            if (s_loginPaint.count >= kMaxLogins) tpk_trim(s_loginPaint, kMaxLogins);
            s_loginPaint[login.lowercaseString] = userID;
            os_unfair_lock_unlock(&s_lock);
        }
        double now = NSDate.date.timeIntervalSince1970;
        NSNumber *seen = s_lookedUp[userID];
        if (seen && now - seen.doubleValue < kLookupFresh) return;
        if ([s_lookupPending containsObject:userID] || [s_lookupInFlight containsObject:userID]) return;
        if (s_lookupPending.count >= kMaxPending) return;
        [s_lookupPending addObject:userID];
        tpk_scheduleLookup(gen);
    });
}

static void tpk_scheduleMeta(uint64_t gen) {
    if (s_metaScheduled || s_backgrounded || !s_metaPending.count) return;
    if (!tpk_current(gen) || !s_session) return;
    s_metaScheduled = YES;
    NSTimeInterval delay = kMetaDelay;
    if (s_metaPausedUntil) delay = MAX(delay, s_metaPausedUntil.timeIntervalSinceNow);
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(delay * NSEC_PER_SEC)), s_queue, ^{
        if (!tpk_current(gen)) return;
        s_metaScheduled = NO;
        if (s_backgrounded || !s_metaPending.count || !s_session) return;
        NSUInteger count = MIN(s_metaLimit, s_metaPending.count);
        NSArray<NSString *> *taken = [s_metaPending.array subarrayWithRange:NSMakeRange(0, count)];
        [s_metaPending removeObjectsInRange:NSMakeRange(0, count)];
        NSMutableString *query = [NSMutableString stringWithString:@"query{cosmetics(list:["];
        for (NSUInteger i = 0; i < taken.count; i++) {
            if (i) [query appendString:@","];
            [query appendFormat:@"\"%@\"", taken[i]];
        }
        [query appendString:@"]){paints{id name color function angle repeat shape image_url stops{at color} shadows{x_offset y_offset radius color} layers:gradients{function angle repeat shape image_url stops{at color}}} badges{id name tooltip host{url files{name format}}}}}"];
        NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:kGQLURL]];
        request.HTTPMethod = @"POST";
        [request setValue:@"application/json" forHTTPHeaderField:@"Content-Type"];
        request.HTTPBody = [NSJSONSerialization dataWithJSONObject:@{@"query": query} options:0 error:NULL];
        request.timeoutInterval = 15;
        __block NSURLSessionDataTask *task;
        task = [s_session dataTaskWithRequest:request completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
            tpk_forgetTask(task);
            dispatch_async(s_queue, ^{
                if (!tpk_current(gen)) return;
                NSInteger status = [response isKindOfClass:NSHTTPURLResponse.class] ? ((NSHTTPURLResponse *)response).statusCode : 0;
                NSDictionary *root = data ? TPKDict([NSJSONSerialization JSONObjectWithData:data options:0 error:NULL]) : nil;
                NSDictionary *cosmetics = TPKDict(TPKDict(root[@"data"])[@"cosmetics"]);
                NSArray *errors = TPKArr(root[@"errors"]);
                NSString *graphError = TPKStr(TPKDict(errors.firstObject)[@"message"]);
                BOOL rejected = status == 200 && !error && !cosmetics && errors.count > 0;
                if ((status >= 400 && status < 500 && status != 429) || rejected) {
                    if (taken.count > 1) {
                        s_metaLimit = MAX((NSUInteger)1, taken.count / 2);
                        NSIndexSet *indexes = [NSIndexSet indexSetWithIndexesInRange:NSMakeRange(0, taken.count)];
                        [s_metaPending insertObjects:taken atIndexes:indexes];
                        if (s_metaPending.count > kMaxPending) [s_metaPending removeObjectsInRange:NSMakeRange(kMaxPending, s_metaPending.count - kMaxPending)];
                        [s_metaQueued minusSet:[NSSet setWithArray:taken]];
                    } else if (taken.count) {
                        [s_metaMissed addObject:taken.firstObject];
                        tpk_trimSet(s_metaMissed, 500);
                        [s_metaQueued minusSet:[NSSet setWithArray:taken]];
                        s_metaLimit = MIN(kMetaBatch, s_metaLimit * 2);
                        if (rejected)
                            tpk_stvLog(@"cosmetics rejected %@: %@", taken.firstObject, graphError ?: @"GraphQL error");
                    }
                    tpk_scheduleMeta(gen);
                    return;
                }
                if (error || status != 200 || !cosmetics) {
                    NSIndexSet *indexes = [NSIndexSet indexSetWithIndexesInRange:NSMakeRange(0, taken.count)];
                    [s_metaPending insertObjects:taken atIndexes:indexes];
                    if (s_metaPending.count > kMaxPending) [s_metaPending removeObjectsInRange:NSMakeRange(kMaxPending, s_metaPending.count - kMaxPending)];
                    NSTimeInterval pause = MIN(300.0, 5.0 * pow(2.0, (double)MIN(s_metaFailures++, (NSUInteger)7)));
                    s_metaPausedUntil = [NSDate dateWithTimeIntervalSinceNow:pause];
                    if (s_metaFailures <= 3 || s_metaFailures % 10 == 0) {
                        NSString *snippet = graphError ?: @"";
                        if (!snippet.length && data.length) {
                            NSData *head = [data subdataWithRange:NSMakeRange(0, MIN(data.length, (NSUInteger)160))];
                            snippet = [[NSString alloc] initWithData:head encoding:NSUTF8StringEncoding] ?: @"";
                        }
                        tpk_stvLog(@"cosmetics fetch failed (HTTP %ld %@, %lu bytes) %@, retry in %.0fs",
                            (long)status, error.localizedDescription ?: @"", (unsigned long)data.length, snippet, pause);
                    }
                    tpk_scheduleMeta(gen);
                    return;
                }
                s_metaFailures = 0;
                s_metaPausedUntil = nil;
                s_metaLimit = MIN(kMetaBatch, s_metaLimit * 2);
                NSMutableSet *returned = [NSMutableSet set];
                BOOL changed = NO;
                NSUInteger paints = 0;
                for (NSDictionary *paint in TPKArr(cosmetics[@"paints"])) {
                    NSString *identifier = TPKStr(paint[@"id"]);
                    if (![paint isKindOfClass:NSDictionary.class] || !identifier.length) continue;
                    [returned addObject:identifier];
                    if (tpk_storeCosmetic(@"PAINT", identifier, paint)) { changed = YES; paints++; }
                }
                for (NSDictionary *badge in TPKArr(cosmetics[@"badges"])) {
                    NSString *identifier = TPKStr(badge[@"id"]);
                    if (![badge isKindOfClass:NSDictionary.class] || !identifier.length) continue;
                    [returned addObject:identifier];
                    if (tpk_storeCosmetic(@"BADGE", identifier, badge)) changed = YES;
                }
                for (NSString *identifier in taken) {
                    if (![returned containsObject:identifier]) {
                        [s_metaMissed addObject:identifier];
                        tpk_trimSet(s_metaMissed, 500);
                    }
                }
                [s_metaQueued minusSet:[NSSet setWithArray:taken]];
                if (changed) {
                    if (paints) tpk_stvLog(@"paint metadata loaded: %lu (%@)", (unsigned long)paints, taken.firstObject ?: @"?");
                    tpk_notifyChanged();
                }
                tpk_scheduleMeta(gen);
            });
        }];
        tpk_trackTask(task);
        [task resume];
    });
}

static void tpk_scheduleLookup(uint64_t gen) {
    if (s_lookupScheduled || s_backgrounded || !s_lookupPending.count) return;
    if (!tpk_current(gen) || !s_session) return;
    s_lookupScheduled = YES;
    NSTimeInterval delay = kLookupDelay;
    if (s_lookupPausedUntil) delay = MAX(delay, s_lookupPausedUntil.timeIntervalSinceNow);
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(delay * NSEC_PER_SEC)), s_queue, ^{
        if (!tpk_current(gen)) return;
        s_lookupScheduled = NO;
        if (s_backgrounded || !s_lookupPending.count || !s_session) return;
        NSUInteger count = MIN(s_lookupLimit, s_lookupPending.count);
        NSArray<NSString *> *taken = [s_lookupPending.array subarrayWithRange:NSMakeRange(0, count)];
        [s_lookupPending removeObjectsInRange:NSMakeRange(0, count)];
        NSMutableArray<NSString *> *ordered = [NSMutableArray array];
        NSMutableString *query = [NSMutableString stringWithString:@"query{"];
        for (NSString *userID in taken) {
            if (!tpk_isSafeID(userID)) continue;
            [query appendFormat:@"u%lu:userByConnection(platform:TWITCH,id:\"%@\"){style{color paint_id badge_id}}",
             (unsigned long)ordered.count, userID];
            [ordered addObject:userID];
        }
        [query appendString:@"}"];
        if (!ordered.count) { tpk_scheduleLookup(gen); return; }
        [s_lookupInFlight addObjectsFromArray:ordered];
        NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:kGQLURL]];
        request.HTTPMethod = @"POST";
        [request setValue:@"application/json" forHTTPHeaderField:@"Content-Type"];
        request.HTTPBody = [NSJSONSerialization dataWithJSONObject:@{@"query": query} options:0 error:NULL];
        request.timeoutInterval = 15;
        __block NSURLSessionDataTask *task;
        task = [s_session dataTaskWithRequest:request completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
            tpk_forgetTask(task);
            dispatch_async(s_queue, ^{
                if (!tpk_current(gen)) return;
                [s_lookupInFlight minusSet:[NSSet setWithArray:ordered]];
                NSInteger status = [response isKindOfClass:NSHTTPURLResponse.class] ? ((NSHTTPURLResponse *)response).statusCode : 0;
                NSDictionary *root = data ? TPKDict([NSJSONSerialization JSONObjectWithData:data options:0 error:NULL]) : nil;
                NSDictionary *dataObject = TPKDict(root[@"data"]);
                NSArray *errors = TPKArr(root[@"errors"]);
                NSString *graphError = TPKStr(TPKDict(errors.firstObject)[@"message"]);
                BOOL rejected = status == 200 && !error && !dataObject && errors.count > 0;
                if ((status >= 400 && status < 500 && status != 429) || rejected) {
                    if (ordered.count > 1) {
                        s_lookupLimit = MAX((NSUInteger)1, ordered.count / 2);
                        NSIndexSet *indexes = [NSIndexSet indexSetWithIndexesInRange:NSMakeRange(0, ordered.count)];
                        [s_lookupPending insertObjects:ordered atIndexes:indexes];
                        if (s_lookupPending.count > kMaxPending)
                            [s_lookupPending removeObjectsInRange:NSMakeRange(kMaxPending, s_lookupPending.count - kMaxPending)];
                        s_lookupPausedUntil = [NSDate dateWithTimeIntervalSinceNow:2];
                    } else if (ordered.count) {
                        double now = NSDate.date.timeIntervalSince1970;
                        s_lookedUp[ordered.firstObject] = @(now);
                        tpk_trim(s_lookedUp, kMaxLookedUp);
                        s_lookupLimit = MIN(kLookupBatch, s_lookupLimit * 2);
                        tpk_scheduleSave();
                        if (rejected)
                            tpk_stvLog(@"lookup rejected %@: %@", ordered.firstObject, graphError ?: @"GraphQL error");
                        else if (++s_lookupFailures <= 2)
                            tpk_stvLog(@"lookup refused (HTTP %ld), skipping one viewer", (long)status);
                    }
                    tpk_scheduleLookup(gen);
                    return;
                }
                if (error || status != 200 || !dataObject) {
                    NSIndexSet *indexes = [NSIndexSet indexSetWithIndexesInRange:NSMakeRange(0, ordered.count)];
                    [s_lookupPending insertObjects:ordered atIndexes:indexes];
                    if (s_lookupPending.count > kMaxPending)
                        [s_lookupPending removeObjectsInRange:NSMakeRange(kMaxPending, s_lookupPending.count - kMaxPending)];
                    NSTimeInterval pause = MIN(300.0, 5.0 * pow(2.0, (double)MIN(s_lookupFailures++, (NSUInteger)7)));
                    s_lookupPausedUntil = [NSDate dateWithTimeIntervalSinceNow:pause];
                    if (s_lookupFailures <= 3 || s_lookupFailures % 10 == 0) {
                        NSString *snippet = graphError ?: @"";
                        if (!snippet.length && !error && data.length) {
                            NSData *head = [data subdataWithRange:NSMakeRange(0, MIN(data.length, (NSUInteger)160))];
                            snippet = [[NSString alloc] initWithData:head encoding:NSUTF8StringEncoding] ?: @"";
                        }
                        tpk_stvLog(@"lookup failed (HTTP %ld %@, %lu bytes) %@, retry in %.0fs",
                            (long)status, error.localizedDescription ?: @"", (unsigned long)data.length, snippet, pause);
                    }
                    tpk_scheduleLookup(gen);
                    return;
                }
                s_lookupFailures = 0;
                s_lookupPausedUntil = nil;
                s_lookupLimit = MIN(kLookupBatch, s_lookupLimit * 2);
                BOOL changed = NO;
                NSMutableArray<NSString *> *wantsMeta = [NSMutableArray array];
                double now = NSDate.date.timeIntervalSince1970;
                for (NSUInteger i = 0; i < ordered.count; i++) {
                    NSString *userID = ordered[i];
                    NSDictionary *entry = TPKDict(dataObject[[NSString stringWithFormat:@"u%lu", (unsigned long)i]]);
                    NSDictionary *style = TPKDict(entry[@"style"]);
                    if (style) tpk_checkLookupResult(userID, style, &changed, wantsMeta, gen);
                    s_lookedUp[userID] = @(now);
                }
                tpk_trim(s_lookedUp, kMaxLookedUp);
                for (NSString *cosmeticID in wantsMeta) tpk_queueMeta(cosmeticID, gen);
                if (changed) tpk_notifyChanged(); else tpk_scheduleSave();
                tpk_scheduleLookup(gen);
            });
        }];
        tpk_trackTask(task);
        [task resume];
    });
}

static NSString *tpk_tag(NSArray<NSString *> *tags, NSString *name) {
    NSString *prefix = [name stringByAppendingString:@"="];
    for (NSString *tag in tags) if ([tag hasPrefix:prefix]) return [tag substringFromIndex:prefix.length];
    return nil;
}

static NSString *tpk_rewriteTags(NSString *tags, NSString *hexColor, NSString *badgeID) {
    NSMutableArray<NSString *> *parts = [[tags componentsSeparatedByString:@";"] mutableCopy];
    BOOL hadColor = NO, hadBadges = NO;
    for (NSUInteger i = 0; i < parts.count; i++) {
        if (hexColor && [parts[i] hasPrefix:@"color="]) { parts[i] = [@"color=" stringByAppendingString:hexColor]; hadColor = YES; }
        else if (badgeID && [parts[i] hasPrefix:@"badges="]) {
            NSString *value = [parts[i] substringFromIndex:7];
            NSString *mine = [NSString stringWithFormat:@"%@/%@", kBadgeSet, badgeID];
            if ([value rangeOfString:mine].location == NSNotFound)
                parts[i] = [NSString stringWithFormat:@"badges=%@%@%@", value, value.length ? @"," : @"", mine];
            hadBadges = YES;
        }
    }
    if (hexColor && !hadColor) [parts addObject:[@"color=" stringByAppendingString:hexColor]];
    if (badgeID && !hadBadges) [parts addObject:[NSString stringWithFormat:@"badges=%@/%@", kBadgeSet, badgeID]];
    return [parts componentsJoinedByString:@";"];
}

static NSString *tpk_rewriteLine(NSString *line, uint64_t gen) {
    if (line.length < 8 || line.length > 65536 || [line characterAtIndex:0] != '@') return nil;
    NSRange space = [line rangeOfString:@" "];
    if (space.location == NSNotFound) return nil;
    NSString *tagText = [line substringWithRange:NSMakeRange(1, space.location - 1)];
    NSString *rest = [line substringFromIndex:space.location + 1];
    NSString *login = nil;
    if ([rest hasPrefix:@":"]) {
        NSRange end = [rest rangeOfString:@" "];
        if (end.location == NSNotFound) return nil;
        NSString *prefix = [rest substringWithRange:NSMakeRange(1, end.location - 1)];
        NSRange bang = [prefix rangeOfString:@"!"];
        if (bang.location != NSNotFound) login = [prefix substringToIndex:bang.location].lowercaseString;
        rest = [rest substringFromIndex:end.location + 1];
    }
    NSRange commandEnd = [rest rangeOfString:@" "];
    NSString *command = commandEnd.location == NSNotFound ? rest : [rest substringToIndex:commandEnd.location];
    NSArray<NSString *> *tags = [tagText componentsSeparatedByString:@";"];
    if ([command isEqualToString:@"GLOBALUSERSTATE"]) {
        NSString *own = tpk_tag(tags, @"user-id");
        if (own.length) { os_unfair_lock_lock(&s_lock); s_ownID = own; os_unfair_lock_unlock(&s_lock); }
        return nil;
    }
    BOOL message = [command isEqualToString:@"PRIVMSG"] || [command isEqualToString:@"USERNOTICE"];
    BOOL ownState = [command isEqualToString:@"USERSTATE"];
    if (!message && !ownState) return nil;
    BOOL paints = tpk_paintsEnabled();
    BOOL badges = TPKSevenTVBadgesEnabled();
    os_unfair_lock_lock(&s_lock);
    NSString *userID = ownState ? s_ownID : tpk_tag(tags, @"user-id");
    NSString *paintID = userID && paints ? s_userPaint[userID] : nil;
    NSString *hex = paintID ? s_paintColors[paintID] : nil;
    NSString *badgeID = userID && badges ? s_userBadge[userID] : nil;
    NSString *missingBadgeID = badgeID && !s_badges[badgeID] ? badgeID : nil;
    if (missingBadgeID) badgeID = nil;
    BOOL paintMissing = paintID && !hex;
    NSDictionary *knownGradient = paintID ? s_paintGradients[paintID] : nil;
    BOOL needsImage = paintID && (!knownGradient || ([knownGradient[@"f"] isEqual:@"URL"] && !knownGradient[@"fr"]));
    BOOL hasRaw = paintID ? s_paintRaw[paintID] != nil : NO;
    if (message && login.length && userID.length) {
        if (s_loginPaint.count >= kMaxLogins) tpk_trim(s_loginPaint, kMaxLogins);
        s_loginPaint[login] = userID;
    }
    os_unfair_lock_unlock(&s_lock);
    if (!userID.length) return nil;
    if (message) {
        s_linesSeen++;
        if ((paintMissing && !hasRaw) || missingBadgeID.length) {
            dispatch_async(s_queue, ^{
                if (!tpk_current(gen)) return;
                if (paintMissing && !hasRaw) tpk_queueMeta(paintID, gen);
                if (missingBadgeID.length) tpk_queueMeta(missingBadgeID, gen);
            });
        }
        if (needsImage && (!hex || hasRaw)) {
            NSString *wanted = paintID;
            dispatch_async(s_queue, ^{
                if (!tpk_current(gen)) return;
                os_unfair_lock_lock(&s_lock);
                NSString *url = s_imagePaintURLs[wanted];
                os_unfair_lock_unlock(&s_lock);
                if (url && ![s_imagePaintsTried containsObject:wanted] && ![s_unreadablePaints containsObject:wanted] &&
                    s_imagePaintsLoading.count < kMaxImageLoading) {
                    if (s_imagePaintsTried.count >= kMaxImageTried) tpk_trimSet(s_imagePaintsTried, kMaxImageTried - 1);
                    [s_imagePaintsTried addObject:wanted];
                    tpk_loadImagePaint(wanted, url, gen);
                }
            });
        }
        if (paintMissing && !hasRaw && s_paintMissing++ < 2)
            tpk_stvLog(@"paint %@ of %@ not known yet", paintID, login ?: userID);
        if (hex) s_linesColoured++;
        if (badgeID) s_linesBadged++;
        tpk_noteUser(userID, login, gen);
    }
    if (atomic_load(&s_nameAdapterActive) || !paints) hex = nil;
    if (!hex && !badgeID) return nil;
    static NSUInteger rewrites;
    if (++rewrites <= 3 || rewrites % 500 == 0)
        tpk_stvLog(@"coloured line #%lu (%@ colour=%@ badge=%@)", (unsigned long)rewrites, login ?: userID, hex ?: @"-", badgeID ?: @"-");
    return [NSString stringWithFormat:@"@%@ %@", tpk_rewriteTags(tagText, hex, badgeID), [line substringFromIndex:space.location + 1]];
}

id TPKSevenTVCosmeticsChatReceive(id message) {
    if (!s_queue || !tpk_isEnabledNow()) return message;
    uint64_t gen = tpk_generation();
    @autoreleasepool {
        BOOL binary = [message isKindOfClass:NSData.class];
        NSString *text = binary ? [[NSString alloc] initWithData:message encoding:NSUTF8StringEncoding]
                                : [message isKindOfClass:NSString.class] ? message : nil;
        if (text.length < 8 || text.length > 1048576 || [text characterAtIndex:0] != '@') return message;
        static BOOL loggedFirst;
        if (!loggedFirst) {
            loggedFirst = YES;
            tpk_stvLog(@"chat messages reach the 7TV code (%@)", binary ? @"data" : @"text");
        }
        NSArray<NSString *> *lines = [text componentsSeparatedByString:@"\n"];
        NSMutableArray<NSString *> *output = nil;
        for (NSUInteger i = 0; i < lines.count; i++) {
            NSString *line = lines[i];
            BOOL cr = [line hasSuffix:@"\r"];
            NSString *content = cr ? [line substringToIndex:line.length - 1] : line;
            NSString *rewritten = tpk_rewriteLine(content, gen);
            if (rewritten && !output) output = [lines mutableCopy];
            if (rewritten) output[i] = cr ? [rewritten stringByAppendingString:@"\r"] : rewritten;
        }
        if (!output) return message;
        NSString *result = [output componentsJoinedByString:@"\n"];
        return binary ? [result dataUsingEncoding:NSUTF8StringEncoding] : result;
    }
}

static NSArray<NSDictionary *> *tpk_gqlOperations(NSURLRequest *request) {
    if (![request.URL.host.lowercaseString isEqualToString:@"gql.twitch.tv"] ||
        ![request.URL.path isEqualToString:@"/gql"] || !request.HTTPBody.length ||
        request.HTTPBody.length > 65536 || !tpk_dataContains(request.HTTPBody, "ChatBadges")) return nil;
    id body = [NSJSONSerialization JSONObjectWithData:request.HTTPBody options:0 error:nil];
    NSArray *operations = [body isKindOfClass:NSArray.class] ? body : body ? @[body] : nil;
    for (id operation in operations) if (![operation isKindOfClass:NSDictionary.class]) return nil;
    return operations;
}

BOOL TPKSevenTVCosmeticsWantsGQLRequest(NSURLRequest *request) {
    if (!request || !TPKSevenTVBadgesEnabled()) return NO;
    for (NSDictionary *operation in tpk_gqlOperations(request))
        if ([operation[@"operationName"] isEqual:@"ChatBadges"]) return YES;
    return NO;
}

NSData *TPKSevenTVCosmeticsTransformGQL(NSData *data, NSURLRequest *request) {
    if (!data.length || data.length > 4 * 1024 * 1024 || !TPKSevenTVCosmeticsWantsGQLRequest(request)) return data;
    NSArray *operations = tpk_gqlOperations(request);
    id json = [NSJSONSerialization JSONObjectWithData:data options:NSJSONReadingMutableContainers error:nil];
    NSArray *responses = [json isKindOfClass:NSArray.class] ? json : json ? @[json] : @[];
    if (!operations.count || responses.count != operations.count) return data;
    os_unfair_lock_lock(&s_lock);
    NSDictionary<NSString *, NSDictionary *> *badges = [s_badges copy];
    os_unfair_lock_unlock(&s_lock);
    if (!badges.count) return data;
    BOOL changed = NO;
    for (NSUInteger i = 0; i < responses.count; i++) {
        if (![operations[i][@"operationName"] isEqual:@"ChatBadges"]) continue;
        NSDictionary *response = TPKDict(responses[i]);
        NSDictionary *responseData = TPKDict(response[@"data"]);
        NSMutableDictionary *user = (NSMutableDictionary *)TPKDict(responseData[@"user"]);
        if (![user isKindOfClass:NSMutableDictionary.class]) continue;
        NSMutableArray *list = (NSMutableArray *)TPKArr(user[@"broadcastBadges"]);
        if (![list isKindOfClass:NSMutableArray.class]) { list = [NSMutableArray array]; user[@"broadcastBadges"] = list; }
        for (NSString *badgeID in badges) {
            NSDictionary *info = TPKDict(badges[badgeID]);
            NSString *one = TPKStr(info[@"1x"]);
            if (!one.length) continue;
            NSString *two = TPKStr(info[@"2x"]) ?: one;
            NSString *four = TPKStr(info[@"4x"]) ?: two;
            NSString *composite = [NSString stringWithFormat:@"%@;%@", kBadgeSet, badgeID];
            BOOL exists = NO;
            for (NSDictionary *existing in list) {
                if ([existing isKindOfClass:NSDictionary.class] && [TPKStr(existing[@"id"]) isEqualToString:composite]) { exists = YES; break; }
            }
            if (exists) continue;
            [list addObject:@{@"__typename": @"Badge", @"id": composite, @"setID": kBadgeSet, @"version": badgeID,
                              @"title": TPKStr(info[@"title"]) ?: @"7TV",
                              @"image1x": one, @"image2x": two, @"image4x": four}];
        }
        changed = YES;
    }
    if (!changed) return data;
    NSData *encoded = [NSJSONSerialization dataWithJSONObject:json options:0 error:nil];
    return encoded ?: data;
}

NSString *TPKSevenTVCosmeticsPaintJSONForLogin(NSString *login) {
    if (!login.length || !s_queue || !tpk_paintsEnabled()) return nil;
    TPKSevenTVPaintStyle style = TPKSevenTVCosmeticsPaintStyle();
    os_unfair_lock_lock(&s_lock);
    NSString *twitchID = s_loginPaint[login.lowercaseString];
    NSString *paintID = twitchID ? s_userPaint[twitchID] : nil;
    if (!paintID) { os_unfair_lock_unlock(&s_lock); return nil; }
    NSString *cacheKey = [NSString stringWithFormat:@"%@:%ld", paintID, (long)style];
    NSString *cached = s_paintJSONCache[cacheKey];
    if (cached) { os_unfair_lock_unlock(&s_lock); return cached; }
    NSString *hex = s_paintColors[paintID];
    NSDictionary *gradient = s_paintGradients[paintID];
    NSDictionary *shadow = s_paintShadows[paintID];
    NSString *rawText = s_paintRaw[paintID];
    os_unfair_lock_unlock(&s_lock);
    if (!gradient && !hex && !rawText) return nil;
    if (!gradient && !hex) hex = @"#FFFFFF";
    NSDictionary *value = gradient ?: @{@"s": @[@[@0, hex], @[@1, hex]], @"a": @90, @"r": @NO, @"f": @"SOLID"};
    NSMutableDictionary *payload = [@{@"id": paintID, @"p": value} mutableCopy];
    if (shadow && style != TPKSevenTVPaintStyleNoGlow) payload[@"sh"] = shadow;
    if (style == TPKSevenTVPaintStyleNoGlow) payload[@"ng"] = @YES;
    id rawObject = rawText ? [NSJSONSerialization JSONObjectWithData:[rawText dataUsingEncoding:NSUTF8StringEncoding] options:0 error:nil] : nil;
    if ([rawObject isKindOfClass:NSDictionary.class]) payload[@"raw"] = rawObject;
    NSData *json = [NSJSONSerialization dataWithJSONObject:payload options:0 error:nil];
    NSString *text = json ? [[NSString alloc] initWithData:json encoding:NSUTF8StringEncoding] : nil;
    if (text) {
        os_unfair_lock_lock(&s_lock);
        if (s_paintJSONCache.count >= 800) [s_paintJSONCache removeAllObjects];
        s_paintJSONCache[cacheKey] = text;
        os_unfair_lock_unlock(&s_lock);
    }
    return text;
}

static NSObject *tpk_controlToken(void) {
    static NSObject *token;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ token = [NSObject new]; });
    return token;
}

static void tpk_preloadCatalog(uint64_t gen) {
    BOOL wantPaints = !s_paintsCatalog && tpk_paintsEnabled();
    BOOL wantBadges = !s_badgesCatalog && TPKSevenTVBadgesEnabled();
    if ((!wantPaints && !wantBadges) || !s_session || s_preloadInFlight) return;
    s_preloadInFlight = YES;
    NSMutableString *query = [NSMutableString stringWithString:@"query{cosmetics(list:[]){"];
    if (wantPaints)
        [query appendString:@"paints{id name color function angle repeat shape image_url stops{at color} shadows{x_offset y_offset radius color} layers:gradients{function angle repeat shape image_url stops{at color}}}"];
    if (wantBadges)
        [query appendString:@"badges{id name tooltip host{url files{name format}}}"];
    [query appendString:@"}}"];
    NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:kGQLURL]];
    request.HTTPMethod = @"POST";
    [request setValue:@"application/json" forHTTPHeaderField:@"Content-Type"];
    request.HTTPBody = [NSJSONSerialization dataWithJSONObject:@{@"query": query} options:0 error:NULL];
    request.timeoutInterval = 30;
    __block NSURLSessionDataTask *task;
    task = [s_session dataTaskWithRequest:request completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
        tpk_forgetTask(task);
        dispatch_async(s_queue, ^{
            s_preloadInFlight = NO;
            if (!tpk_current(gen)) return;
            NSInteger status = [response isKindOfClass:NSHTTPURLResponse.class] ? ((NSHTTPURLResponse *)response).statusCode : 0;
            NSDictionary *root = data ? TPKDict([NSJSONSerialization JSONObjectWithData:data options:0 error:NULL]) : nil;
            NSDictionary *cosmetics = TPKDict(TPKDict(root[@"data"])[@"cosmetics"]);
            if (error || status != 200 || !cosmetics) {
                tpk_stvLog(@"catalog fetch failed (HTTP %ld %@), will retry next launch", (long)status, error.localizedDescription ?: @"");
                return;
            }
            NSArray *paints = TPKArr(cosmetics[@"paints"]);
            NSArray *badges = TPKArr(cosmetics[@"badges"]);
            NSUInteger loadedPaints = 0, loadedBadges = 0;
            if (wantPaints && paints.count) {
                for (NSDictionary *paint in paints) {
                    NSString *identifier = TPKStr(paint[@"id"]);
                    if (![paint isKindOfClass:NSDictionary.class] || !tpk_isCosmeticID(identifier)) continue;
                    if (tpk_storeCosmetic(@"PAINT", identifier, paint)) loadedPaints++;
                }
                s_paintsCatalog = YES;
            }
            if (wantBadges && badges.count) {
                for (NSDictionary *badge in badges) {
                    NSString *identifier = TPKStr(badge[@"id"]);
                    if (![badge isKindOfClass:NSDictionary.class] || !tpk_isCosmeticID(identifier)) continue;
                    if (tpk_storeCosmetic(@"BADGE", identifier, badge)) loadedBadges++;
                }
                s_badgesCatalog = YES;
            }
            NSMutableArray<NSString *> *parts = [NSMutableArray array];
            if (wantPaints && s_paintsCatalog)
                [parts addObject:[NSString stringWithFormat:@"%lu paints (%lu)", (unsigned long)loadedPaints, (unsigned long)paints.count]];
            if (wantBadges && s_badgesCatalog)
                [parts addObject:[NSString stringWithFormat:@"%lu badges (%lu)", (unsigned long)loadedBadges, (unsigned long)badges.count]];
            if (parts.count) {
                tpk_writeStore();
                tpk_stvLog(@"catalog loaded: %@", [parts componentsJoinedByString:@", "]);
                if (loadedPaints || loadedBadges) tpk_notifyChanged();
            }
            if ((wantPaints && !s_paintsCatalog) || (wantBadges && !s_badgesCatalog))
                tpk_stvLog(@"catalog incomplete (paints %lu, badges %lu), will retry next launch",
                           (unsigned long)paints.count, (unsigned long)badges.count);
        });
    }];
    tpk_trackTask(task);
    [task resume];
}

static void tpk_start(void) {
    static dispatch_once_t queueOnce;
    dispatch_once(&queueOnce, ^{
        s_queue = dispatch_queue_create("twitchplusk.7tv.cosmetics", DISPATCH_QUEUE_SERIAL);
        s_queueKey = &s_queueKey;
        dispatch_queue_set_specific(s_queue, s_queueKey, (__bridge void *)s_queue, NULL);
    });
    tpk_initMaps();
    uint64_t gen = atomic_fetch_add(&s_generation, 1) + 1;
    NSNotificationCenter *center = NSNotificationCenter.defaultCenter;
    if (!s_backgroundObserver) {
        s_backgroundObserver = [center addObserverForName:UIApplicationDidEnterBackgroundNotification object:nil queue:nil
            usingBlock:^(__unused NSNotification *note) {
                uint64_t current = tpk_generation();
                dispatch_async(s_queue, ^{
                    if (!tpk_current(current)) return;
                    s_backgrounded = YES;
                    s_saveScheduled = NO;
                    tpk_writeStore();
                });
            }];
    }
    if (!s_foregroundObserver) {
        s_foregroundObserver = [center addObserverForName:UIApplicationWillEnterForegroundNotification object:nil queue:nil
            usingBlock:^(__unused NSNotification *note) {
                uint64_t current = tpk_generation();
                dispatch_async(s_queue, ^{
                    if (!tpk_current(current)) return;
                    s_backgrounded = NO;
                    tpk_scheduleLookup(current);
                    tpk_scheduleMeta(current);
                });
            }];
    }
    dispatch_async(s_queue, ^{
        if (!tpk_current(gen)) return;
        s_lookupScheduled = s_metaScheduled = s_saveScheduled = s_notifyScheduled = NO;
        s_preloadInFlight = NO;
        s_lookupFailures = s_metaFailures = 0;
        s_lookupLimit = kLookupBatch;
        s_metaLimit = kMetaBatch;
        s_lookupPausedUntil = nil;
        s_metaPausedUntil = nil;
        s_backgrounded = NO;
        os_unfair_lock_lock(&s_lock);
        s_ownID = nil;
        [s_imagePaintURLs removeAllObjects];
        os_unfair_lock_unlock(&s_lock);
        [s_lookupPending removeAllObjects];
        [s_lookupInFlight removeAllObjects];
        [s_metaPending removeAllObjects];
        [s_metaQueued removeAllObjects];
        [s_metaMissed removeAllObjects];
        [s_unreadablePaints removeAllObjects];
        [s_imagePaintsLoading removeAllObjects];
        [s_imagePaintsTried removeAllObjects];
        NSURLSessionConfiguration *config = NSURLSessionConfiguration.ephemeralSessionConfiguration;
        config.HTTPAdditionalHeaders = @{@"User-Agent": @"TwitchPlusK (+https://github.com/Knoks1111/TwitchPlusK)"};
        config.timeoutIntervalForRequest = 20;
        s_session = [NSURLSession sessionWithConfiguration:config];
        tpk_load();
        tpk_preloadCatalog(gen);
    });
}

static void tpk_stop(void) {
    atomic_fetch_add(&s_generation, 1);
    NSNotificationCenter *center = NSNotificationCenter.defaultCenter;
    if (s_backgroundObserver) { [center removeObserver:s_backgroundObserver]; s_backgroundObserver = nil; }
    if (s_foregroundObserver) { [center removeObserver:s_foregroundObserver]; s_foregroundObserver = nil; }
    if (!s_queue) return;
    void (^teardown)(void) = ^{
        s_lookupScheduled = s_metaScheduled = s_saveScheduled = s_notifyScheduled = NO;
        s_preloadInFlight = NO;
        s_lookupPausedUntil = s_metaPausedUntil = nil;
        s_backgrounded = NO;
        [s_lookupPending removeAllObjects];
        [s_lookupInFlight removeAllObjects];
        [s_metaPending removeAllObjects];
        [s_metaQueued removeAllObjects];
        [s_metaMissed removeAllObjects];
        [s_unreadablePaints removeAllObjects];
        [s_imagePaintsLoading removeAllObjects];
        [s_imagePaintsTried removeAllObjects];
        tpk_writeStore();
        os_unfair_lock_lock(&s_lock);
        NSArray *tasks = s_tasks.allObjects;
        [s_tasks removeAllObjects];
        [s_paintColors removeAllObjects];
        [s_badges removeAllObjects];
        s_badgesCatalog = s_paintsCatalog = NO;
        [s_userPaint removeAllObjects];
        [s_userBadge removeAllObjects];
        [s_paintGradients removeAllObjects];
        [s_paintShadows removeAllObjects];
        [s_paintRaw removeAllObjects];
        [s_paintJSONCache removeAllObjects];
        [s_loginPaint removeAllObjects];
        [s_imagePaintURLs removeAllObjects];
        s_ownID = nil;
        os_unfair_lock_unlock(&s_lock);
        for (NSURLSessionTask *task in tasks) [task cancel];
        [s_session invalidateAndCancel];
        s_session = nil;
    };
    if (dispatch_get_specific(s_queueKey)) teardown();
    else dispatch_sync(s_queue, teardown);
}

static BOOL tpk_applyEnabledState(void) {
    BOOL enabled = tpk_isEnabledNow();
    @synchronized (tpk_controlToken()) {
        static BOOL started;
        if (enabled == started) return NO;
        started = enabled;
        if (enabled) tpk_start();
        else tpk_stop();
        return YES;
    }
}

static void tpk_requestPreload(uint64_t gen) {
    if (!s_queue) return;
    dispatch_async(s_queue, ^{
        if (tpk_current(gen)) tpk_preloadCatalog(gen);
    });
}

void TPKSevenTVCosmeticsSetPaintStyle(TPKSevenTVPaintStyle style) {
    if (style < TPKSevenTVPaintStyleFull || style > TPKSevenTVPaintStyleOff) style = TPKSevenTVPaintStyleOff;
    BOOL before = tpk_paintsEnabled();
    [NSUserDefaults.standardUserDefaults setInteger:style forKey:kPaintStyleKey];
    os_unfair_lock_lock(&s_lock);
    if (s_paintJSONCache) [s_paintJSONCache removeAllObjects];
    os_unfair_lock_unlock(&s_lock);
    BOOL after = tpk_paintsEnabled();
    tpk_applyEnabledState();
    if (before && !after) TPKSevenTVPaintNamesPurge();
    if (!before && after) tpk_requestPreload(tpk_generation());
    dispatch_async(dispatch_get_main_queue(), ^{
        [NSNotificationCenter.defaultCenter postNotificationName:TPKSevenTVCosmeticsDidChangeNotification object:nil];
    });
}

void TPKSevenTVBadgesSetEnabled(BOOL enabled) {
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    BOOL before = TPKSevenTVBadgesEnabled();
    if (before != enabled) [defaults setBool:enabled forKey:kBadgesKey];
    BOOL applied = tpk_applyEnabledState();
    if (before != enabled || applied) {
        if (enabled) tpk_requestPreload(tpk_generation());
        dispatch_async(dispatch_get_main_queue(), ^{
            [NSNotificationCenter.defaultCenter postNotificationName:TPKSevenTVCosmeticsDidChangeNotification object:nil];
        });
    }
}

static void tpk_migrateLegacyDefaults(void) {
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    BOOL legacyPresent = [defaults objectForKey:kLegacyEnabledKey] != nil;
    BOOL legacyOff = legacyPresent && ![defaults boolForKey:kLegacyEnabledKey];
    BOOL splitBefore = [defaults objectForKey:kBadgesKey] != nil;
    if (!splitBefore && legacyPresent) [defaults setBool:!legacyOff forKey:kBadgesKey];
    id legacyPaints = [defaults objectForKey:kLegacyPaintsKey];
    if (legacyPaints) {
        BOOL paintsOn = [defaults boolForKey:kLegacyPaintsKey];
        NSInteger stored = [defaults objectForKey:kPaintStyleKey] ? [defaults integerForKey:kPaintStyleKey] : TPKSevenTVPaintStyleFull;
        if (!paintsOn) stored = TPKSevenTVPaintStyleOff;
        else if (stored < TPKSevenTVPaintStyleFull || stored >= TPKSevenTVPaintStyleOff) stored = TPKSevenTVPaintStyleFull;
        [defaults setInteger:stored forKey:kPaintStyleKey];
        [defaults removeObjectForKey:kLegacyPaintsKey];
        return;
    }
    if (legacyPresent && legacyOff && !splitBefore) {
        [defaults setInteger:TPKSevenTVPaintStyleOff forKey:kPaintStyleKey];
        return;
    }
    if ([defaults objectForKey:kPaintStyleKey]) {
        NSInteger stored = [defaults integerForKey:kPaintStyleKey];
        if (stored < TPKSevenTVPaintStyleFull || stored > TPKSevenTVPaintStyleOff)
            [defaults setInteger:TPKSevenTVPaintStyleOff forKey:kPaintStyleKey];
        return;
    }
    if (legacyPresent) [defaults setInteger:legacyOff ? TPKSevenTVPaintStyleOff : TPKSevenTVPaintStyleFull forKey:kPaintStyleKey];
}

void TPKSevenTVCosmeticsSetup(void) {
    tpk_migrateLegacyDefaults();
    if (tpk_isEnabledNow()) tpk_applyEnabledState();
}
