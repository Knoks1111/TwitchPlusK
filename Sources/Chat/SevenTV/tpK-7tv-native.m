#import "Chat/SevenTV/tpK-7tv-native.h"
#import "Core/tpK-core-manager.h"
#import "Core/tpK-feature-flags.h"
#import "Core/tpK-health.h"
#import "Core/tpK-json.h"
#import "Core/tpK-network-monitor.h"
#import "Core/tpK-safe-guard.h"
#import "Localization/tpK-localization-manager.h"
#import <UIKit/UIKit.h>
#import <ImageIO/ImageIO.h>
#import <os/lock.h>

NSNotificationName const TPKSevenTVNativeDidChangeNotification = @"TPKSevenTVNativeDidChangeNotification";

static NSString *const kEnabledKey = @"tpk_7tv_cosmetics_enabled";
static NSString *const kPaintStyleKey = @"tpk_7tv_paint_style";
static NSString *const kBadgeSet = @"tpk7tv";
static NSString *const kEventsURL = @"wss://events.7tv.io/v3?app=twitchplusk&version=2.0.6";
static NSString *const kBridgeURL = @"https://7tv.io/v3/bridge/event-api";
static NSString *const kGQLURL = @"https://7tv.io/v3/gql";
static const NSUInteger kBridgeBatch = 50;
static const NSTimeInterval kBridgeDelay = 1.5;
static const NSUInteger kMaxRememberedUsers = 20000;

// ── State ─────────────────────────────────────────────────────────────────────
// Read on the chat socket's thread for every message, so the maps the rewrite needs sit behind a
// lock; everything else lives on `s_queue`.

static os_unfair_lock s_lock = OS_UNFAIR_LOCK_INIT;
static NSMutableDictionary<NSString *, NSString *> *s_paintColors;      // paint id → "#RRGGBB"
static NSMutableDictionary<NSString *, NSDictionary *> *s_badges;       // badge id → {title, 1x, 2x, 4x}
static NSMutableDictionary<NSString *, NSString *> *s_userPaint;        // twitch id → paint id
static NSMutableDictionary<NSString *, NSString *> *s_userBadge;        // twitch id → badge id
static NSMutableDictionary<NSString *, NSDictionary *> *s_paintGradients; // paint id → {s: [[at, hex]], a, r, f}
static NSMutableDictionary<NSString *, NSDictionary *> *s_paintShadows;   // paint id → {x, y, r, c}
static NSMutableDictionary<NSString *, NSString *> *s_paintRaw;           // paint id → 7TV paint data (JSON text)
static NSMutableDictionary<NSString *, NSString *> *s_loginPaint;       // login → twitch id (for the name adapter)
static NSString *s_ownID;

static dispatch_queue_t s_queue;
static NSURLSession *s_session;
static NSMutableSet<NSString *> *s_queried;            // twitch ids already looked up this session
static NSMutableOrderedSet<NSString *> *s_pending;     // twitch ids waiting for a lookup
static NSMutableDictionary<NSString *, NSString *> *s_loginByID;
static BOOL s_bridgeScheduled, s_bridgeRetired, s_saveScheduled, s_catalogLoaded, s_backgrounded;
static NSUInteger s_bridgeFailures, s_bridgeRejected, s_bridgeFormat, s_bridgeLimit = kBridgeBatch;
static NSDate *s_bridgePausedUntil;
static NSString *s_wantedChannel, *s_socketChannel;
static NSURLSessionWebSocketTask *s_socket;
static NSUInteger s_socketFailures;
static BOOL s_reconnectScheduled;
static NSMutableSet<NSString *> *s_unreadablePaints, *s_imagePaintsLoading, *s_imagePaintsTried;
static NSMutableDictionary<NSString *, NSString *> *s_imagePaintURLs;   // s_queue only
static _Atomic(NSUInteger) s_imagePaintsDone, s_linesSeen, s_linesColoured, s_linesBadged, s_paintMissing;

static void tpk_stvLog(NSString *format, ...) NS_FORMAT_FUNCTION(1, 2);
static void tpk_stvLog(NSString *format, ...) {
    va_list args;
    va_start(args, format);
    NSString *text = [[NSString alloc] initWithFormat:format arguments:args];
    va_end(args);
    [[TPKManager sharedManager] log:@"[Chat] 🎨 7TV %@", text];
}

static _Atomic(BOOL) s_nameAdapterActive;
void TPKSevenTVNativeSetNameAdapterActive(BOOL active) { s_nameAdapterActive = active; }

BOOL TPKSevenTVNativeEnabled(void) {
    if (TPKGuardTripped(TPKGuardFeatureSevenTV)) return NO;
    return TPKFlag(kEnabledKey, YES);
}

TPKSevenTVPaintStyle TPKSevenTVNativePaintStyle(void) {
    NSInteger value = [NSUserDefaults.standardUserDefaults integerForKey:kPaintStyleKey];
    return value == TPKSevenTVPaintStyleNoGlow || value == TPKSevenTVPaintStyleOff ? (TPKSevenTVPaintStyle)value
                                                                                 : TPKSevenTVPaintStyleFull;
}

void TPKSevenTVNativeSetPaintStyle(TPKSevenTVPaintStyle style) {
    [NSUserDefaults.standardUserDefaults setInteger:style forKey:kPaintStyleKey];
    // Names on screen re-check their paint on this notification and redraw in the new style.
    dispatch_async(dispatch_get_main_queue(), ^{
        [NSNotificationCenter.defaultCenter postNotificationName:TPKSevenTVNativeDidChangeNotification object:nil];
    });
}

NSString *TPKSevenTVNativePaintStyleName(TPKSevenTVPaintStyle style) {
    switch (style) {
        case TPKSevenTVPaintStyleNoGlow: return L(@"stv_paint_style_noglow");
        case TPKSevenTVPaintStyleOff: return L(@"stv_paint_style_off");
        default: return L(@"stv_paint_style_full");
    }
}

// ── Paint / badge parsing ─────────────────────────────────────────────────────

static uint32_t tpk_u32(id value) {
    return [value isKindOfClass:NSNumber.class] ? (uint32_t)([value longLongValue] & 0xFFFFFFFFLL) : 0;
}

static NSString *tpk_hex(CGFloat r, CGFloat g, CGFloat b) {
    return [NSString stringWithFormat:@"#%02X%02X%02X", (int)lround(MIN(1, MAX(0, r)) * 255),
            (int)lround(MIN(1, MAX(0, g)) * 255), (int)lround(MIN(1, MAX(0, b)) * 255)];
}

// One colour for a paint: its own colour when it has one, otherwise the brightest gradient stop
// (chat is dark), lifted a little when even that is too dark to read.
NSString *TPKSevenTVNativeTestPaintColor(NSDictionary *data) {
    if (![data isKindOfClass:NSDictionary.class]) return nil;
    NSDictionary *g = data;
    NSArray *gradients = TPKJSONAs(data[@"gradients"], NSArray.class);
    if (![TPKJSONAs(data[@"stops"], NSArray.class) count] && [gradients.firstObject isKindOfClass:NSDictionary.class])
        g = gradients.firstObject;
    NSMutableArray<NSNumber *> *colors = [NSMutableArray array];
    if (data[@"color"] && data[@"color"] != NSNull.null && (tpk_u32(data[@"color"]) & 0xFF)) [colors addObject:data[@"color"]];
    if (!colors.count) {
        for (NSDictionary *stop in TPKJSONAs(g[@"stops"], NSArray.class)) {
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

// The paint's glow: the shadow with the largest radius (Twitch's text draws one shadow).
static NSDictionary *tpk_shadowInfo(NSDictionary *data) {
    NSDictionary *best = nil;
    double bestRadius = -1;
    for (NSDictionary *sh in TPKJSONAs(data[@"shadows"], NSArray.class)) {
        if (![sh isKindOfClass:NSDictionary.class] || ![sh[@"color"] isKindOfClass:NSNumber.class]) continue;
        double radius = [TPKJSONAs(sh[@"radius"], NSNumber.class) doubleValue];
        if (radius > bestRadius) { bestRadius = radius; best = sh; }
    }
    if (!best) return nil;
    uint32_t rgba = tpk_u32(best[@"color"]);
    double alpha = (rgba & 0xFF) / 255.0;
    if (alpha <= 0.05) alpha = 1.0;
    NSString *color = [NSString stringWithFormat:@"rgba(%u,%u,%u,%.2f)", (rgba >> 24) & 0xFF, (rgba >> 16) & 0xFF, (rgba >> 8) & 0xFF, alpha];
    return @{@"x": @([TPKJSONAs(best[@"x_offset"], NSNumber.class) doubleValue]),
             @"y": @([TPKJSONAs(best[@"y_offset"], NSNumber.class) doubleValue]),
             @"r": @(MIN(12.0, MAX(0.0, bestRadius))), @"c": color};
}

// Gradient stops of a paint for the name adapter: {s: [[at, "#RRGGBB"], ...], a: angle, r: repeat, f: function}.
static NSDictionary *tpk_gradientInfo(NSDictionary *data) {
    NSDictionary *g = data;
    NSArray *gradients = TPKJSONAs(data[@"gradients"], NSArray.class);
    if (![TPKJSONAs(data[@"stops"], NSArray.class) count] && [gradients.firstObject isKindOfClass:NSDictionary.class])
        g = gradients.firstObject;
    NSMutableArray *stops = [NSMutableArray array];
    for (NSDictionary *stop in TPKJSONAs(g[@"stops"], NSArray.class)) {
        if (![stop isKindOfClass:NSDictionary.class] || ![stop[@"color"] isKindOfClass:NSNumber.class]) continue;
        uint32_t rgba = tpk_u32(stop[@"color"]);
        double at = [TPKJSONAs(stop[@"at"], NSNumber.class) doubleValue];
        [stops addObject:@[@(MIN(1, MAX(0, at))),
                           tpk_hex(((rgba >> 24) & 0xFF) / 255.0, ((rgba >> 16) & 0xFF) / 255.0, ((rgba >> 8) & 0xFF) / 255.0),
                           @((rgba & 0xFF) / 255.0)]];
    }
    if (stops.count < 2) return nil;
    // The paint's own colour sits under the gradient (see-through stops show it), as on 7TV's site.
    NSString *base = nil;
    if ([data[@"color"] isKindOfClass:NSNumber.class] && (tpk_u32(data[@"color"]) & 0xFF)) {
        uint32_t c = tpk_u32(data[@"color"]);
        base = tpk_hex(((c >> 24) & 0xFF) / 255.0, ((c >> 16) & 0xFF) / 255.0, ((c >> 8) & 0xFF) / 255.0);
    }
    return @{@"s": stops, @"b": base ?: @"", @"a": TPKJSONAs(g[@"angle"], NSNumber.class) ?: TPKJSONAs(data[@"angle"], NSNumber.class) ?: @90,
             @"r": @([TPKJSONAs(g[@"repeat"], NSNumber.class) ?: TPKJSONAs(data[@"repeat"], NSNumber.class) boolValue]),
             @"f": TPKJSONAs(g[@"function"], NSString.class) ?: TPKJSONAs(data[@"function"], NSString.class) ?: @"LINEAR_GRADIENT"};
}

NSString *TPKSevenTVNativePaintJSONForLogin(NSString *login) {
    if (!login.length || !s_queue || !TPKSevenTVNativeEnabled()) return nil;
    TPKSevenTVPaintStyle style = TPKSevenTVNativePaintStyle();
    if (style == TPKSevenTVPaintStyleOff) return nil;
    os_unfair_lock_lock(&s_lock);
    NSString *twitchID = s_loginPaint[login.lowercaseString];
    NSString *paintID = twitchID ? s_userPaint[twitchID] : nil;
    NSDictionary *gradient = paintID ? s_paintGradients[paintID] : nil;
    NSString *hex = paintID ? s_paintColors[paintID] : nil;
    NSDictionary *shadow = paintID ? s_paintShadows[paintID] : nil;
    NSString *rawText = paintID ? s_paintRaw[paintID] : nil;
    os_unfair_lock_unlock(&s_lock);
    if (!gradient && !hex && !rawText) return nil;
    if (!gradient && !hex) hex = @"#FFFFFF";
    static _Atomic(NSUInteger) painted;
    if (painted++ < 3)
        tpk_stvLog(@"name painted: %@ with paint %@ (%@)", login, paintID,
                   gradient ? [NSString stringWithFormat:@"%@, %lu stops", gradient[@"f"], (unsigned long)[gradient[@"s"] count]] : @"one colour");
    NSDictionary *value = gradient ?: @{@"s": @[@[@0, hex], @[@1, hex]], @"a": @90, @"r": @NO, @"f": @"SOLID"};
    NSMutableDictionary *payload = [@{@"id": paintID, @"p": value} mutableCopy];
    if (shadow && style != TPKSevenTVPaintStyleNoGlow) payload[@"sh"] = shadow;
    if (style == TPKSevenTVPaintStyleNoGlow) payload[@"ng"] = @YES;
    id rawObject = rawText ? [NSJSONSerialization JSONObjectWithData:[rawText dataUsingEncoding:NSUTF8StringEncoding] options:0 error:nil] : nil;
    if ([rawObject isKindOfClass:NSDictionary.class]) payload[@"raw"] = rawObject;
    NSData *json = [NSJSONSerialization dataWithJSONObject:payload options:0 error:nil];
    return json ? [[NSString alloc] initWithData:json encoding:NSUTF8StringEncoding] : nil;
}

// Badge image links at 1x/2x/4x from a 7TV image host (PNG preferred, then WebP; never AVIF).
static NSDictionary *tpk_badgeInfo(NSDictionary *data) {
    NSDictionary *host = TPKJSONAs(data[@"host"], NSDictionary.class);
    NSString *base = TPKJSONAs(host[@"url"], NSString.class);
    if (!base.length) return nil;
    if ([base hasPrefix:@"//"]) base = [@"https:" stringByAppendingString:base];
    if (![base hasPrefix:@"https://"]) return nil;
    NSMutableDictionary<NSString *, NSString *> *byScale = [NSMutableDictionary dictionary];
    for (NSString *format in @[@"PNG", @"WEBP"]) {
        for (NSDictionary *file in TPKJSONAs(host[@"files"], NSArray.class)) {
            NSString *name = TPKJSONAs(file[@"name"], NSString.class);
            NSString *fileFormat = [TPKJSONAs(file[@"format"], NSString.class) uppercaseString] ?: name.pathExtension.uppercaseString;
            if (name.length < 2 || ![fileFormat isEqualToString:format]) continue;
            NSString *scale = [name substringToIndex:2];
            if (!byScale[scale]) byScale[scale] = [NSString stringWithFormat:@"%@/%@", base, name];
        }
    }
    NSString *one = byScale[@"1x"] ?: [base stringByAppendingString:@"/1x.webp"];
    NSString *two = byScale[@"2x"] ?: byScale[@"3x"] ?: [base stringByAppendingString:@"/2x.webp"];
    NSString *four = byScale[@"4x"] ?: byScale[@"3x"] ?: two;
    NSString *title = TPKJSONAs(data[@"tooltip"], NSString.class) ?: TPKJSONAs(data[@"name"], NSString.class) ?: @"7TV";
    return @{@"title": title, @"1x": one, @"2x": two, @"4x": four};
}

static BOOL tpk_isSafeBadgeID(NSString *badgeID) {
    if (!badgeID.length || badgeID.length > 64) return NO;
    NSCharacterSet *bad = [NSCharacterSet characterSetWithCharactersInString:@"abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_"].invertedSet;
    return [badgeID rangeOfCharacterFromSet:bad].location == NSNotFound;
}

// ── Saving between launches ───────────────────────────────────────────────────

static NSURL *tpk_storeURL(void) {
    NSURL *dir = [NSFileManager.defaultManager URLsForDirectory:NSApplicationSupportDirectory inDomains:NSUserDomainMask].firstObject;
    dir = [dir URLByAppendingPathComponent:@"TwitchPlusK" isDirectory:YES];
    [NSFileManager.defaultManager createDirectoryAtURL:dir withIntermediateDirectories:YES attributes:nil error:NULL];
    return [dir URLByAppendingPathComponent:@"7tv-cosmetics.plist"];
}

static void tpk_load(void) {
    NSDictionary *stored = [NSDictionary dictionaryWithContentsOfURL:tpk_storeURL()];
    os_unfair_lock_lock(&s_lock);
    NSDictionary *gradients = TPKJSONAs(stored[@"gradients"], NSDictionary.class);
    if (gradients) [s_paintGradients addEntriesFromDictionary:gradients];
    NSDictionary *shadows = TPKJSONAs(stored[@"shadows"], NSDictionary.class);
    if (shadows) [s_paintShadows addEntriesFromDictionary:shadows];
    NSDictionary *raw = TPKJSONAs(stored[@"raw"], NSDictionary.class);
    if (raw) [s_paintRaw addEntriesFromDictionary:raw];
    for (NSString *key in @[@"paints", @"badges", @"userPaint", @"userBadge"]) {
        NSDictionary *value = TPKJSONAs(stored[key], NSDictionary.class);
        if (!value) continue;
        NSMutableDictionary *target = [key isEqualToString:@"paints"] ? (NSMutableDictionary *)s_paintColors :
            [key isEqualToString:@"badges"] ? (NSMutableDictionary *)s_badges :
            [key isEqualToString:@"userPaint"] ? (NSMutableDictionary *)s_userPaint : (NSMutableDictionary *)s_userBadge;
        [target addEntriesFromDictionary:value];
    }
    os_unfair_lock_unlock(&s_lock);
}

static void tpk_trim(NSMutableDictionary *map) {
    if (map.count <= kMaxRememberedUsers) return;
    NSArray *keys = map.allKeys;
    [map removeObjectsForKeys:[keys subarrayWithRange:NSMakeRange(0, keys.count - kMaxRememberedUsers)]];
}

static void tpk_scheduleSave(void) {
    if (s_saveScheduled) return;
    s_saveScheduled = YES;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(10 * NSEC_PER_SEC)), s_queue, ^{
        s_saveScheduled = NO;
        os_unfair_lock_lock(&s_lock);
        tpk_trim(s_userPaint);
        tpk_trim(s_userBadge);
        NSDictionary *snapshot = @{@"paints": [s_paintColors copy], @"badges": [s_badges copy],
                                   @"gradients": [s_paintGradients copy], @"shadows": [s_paintShadows copy],
                                   @"raw": [s_paintRaw copy],
                                   @"userPaint": [s_userPaint copy], @"userBadge": [s_userBadge copy]};
        os_unfair_lock_unlock(&s_lock);
        [snapshot writeToURL:tpk_storeURL() atomically:YES];
    });
}

static BOOL s_notifyScheduled;

// Tell the name adapter (at most once a second) that paints changed, so names on screen can update.
static void tpk_notifyChanged(void) {
    tpk_scheduleSave();
    if (s_notifyScheduled) return;
    s_notifyScheduled = YES;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.0 * NSEC_PER_SEC)), s_queue, ^{
        s_notifyScheduled = NO;
        dispatch_async(dispatch_get_main_queue(), ^{
            [NSNotificationCenter.defaultCenter postNotificationName:TPKSevenTVNativeDidChangeNotification object:nil];
        });
    });
}

static void tpk_reportCounts(void) {
    os_unfair_lock_lock(&s_lock);
    NSUInteger paints = s_userPaint.count, badges = s_userBadge.count, kinds = s_badges.count, colours = s_paintColors.count;
    os_unfair_lock_unlock(&s_lock);
    TPKHealthReport(TPKHealthSevenTVLookup, TPKHealthStatusOK,
        [NSString stringWithFormat:@"%lu people with a paint (%lu paint colours known), %lu with a badge (%lu badge kinds) · "
                                    "image paints read: %lu, unreadable paints: %lu · chat lines: %lu seen, %lu coloured, %lu with a badge, %lu paint not known yet",
         (unsigned long)paints, (unsigned long)colours, (unsigned long)badges, (unsigned long)kinds,
         (unsigned long)s_imagePaintsDone, (unsigned long)s_unreadablePaints.count, (unsigned long)s_linesSeen, (unsigned long)s_linesColoured, (unsigned long)s_linesBadged, (unsigned long)s_paintMissing]);
}

// ── 7TV events (from the live socket and from lookups) ────────────────────────

static void tpk_loadImagePaint(NSString *paintID, NSString *url);

static BOOL tpk_storeCosmetic(NSString *kind, NSString *cosmeticID, NSDictionary *data) {
    if (!cosmeticID.length || !data) return NO;
    if ([kind isEqualToString:@"PAINT"]) {
        NSString *hex = TPKSevenTVNativeTestPaintColor(data);
        NSDictionary *shadow = tpk_shadowInfo(data);
        NSData *rawJSON = [NSJSONSerialization isValidJSONObject:data] ? [NSJSONSerialization dataWithJSONObject:data options:0 error:nil] : nil;
        NSString *rawText = rawJSON.length && rawJSON.length < 16384 ? [[NSString alloc] initWithData:rawJSON encoding:NSUTF8StringEncoding] : nil;
        os_unfair_lock_lock(&s_lock);
        if (shadow) s_paintShadows[cosmeticID] = shadow;
        BOOL rawChanged = rawText && ![s_paintRaw[cosmeticID] isEqualToString:rawText];
        if (rawText) s_paintRaw[cosmeticID] = rawText;
        os_unfair_lock_unlock(&s_lock);
        if (rawChanged && !hex) tpk_scheduleSave();
        NSString *imageURL = TPKJSONAs(data[@"image_url"], NSString.class);
        NSString *function = [TPKJSONAs(data[@"function"], NSString.class) uppercaseString];
        if (imageURL.length && ([function isEqualToString:@"URL"] || !hex)) s_imagePaintURLs[cosmeticID] = imageURL;
        if (!hex) {
            // Image paints ("URL") often carry no colour: use the picture's average colour instead.
            NSString *url = TPKJSONAs(data[@"image_url"], NSString.class);
            os_unfair_lock_lock(&s_lock);
            BOOL known = s_paintColors[cosmeticID] != nil;
            os_unfair_lock_unlock(&s_lock);
            if (!known && url.length) s_imagePaintURLs[cosmeticID] = url;   // loaded when someone with it chats
            else if (!known) {
                [s_unreadablePaints addObject:cosmeticID];
                if (s_unreadablePaints.count <= 2)
                    tpk_stvLog(@"paint %@ unreadable: function=%@ keys=%@", cosmeticID,
                               TPKJSONAs(data[@"function"], NSString.class) ?: @"?",
                               [data.allKeys componentsJoinedByString:@","]);
            }
            return NO;
        }
        NSDictionary *gradient = tpk_gradientInfo(data);
        os_unfair_lock_lock(&s_lock);
        BOOL changed = ![s_paintColors[cosmeticID] isEqualToString:hex] ||
            (gradient && ![s_paintGradients[cosmeticID] isEqualToDictionary:gradient]);
        s_paintColors[cosmeticID] = hex;
        if (gradient) s_paintGradients[cosmeticID] = gradient;
        os_unfair_lock_unlock(&s_lock);
        return changed;
    }
    if ([kind isEqualToString:@"BADGE"] && tpk_isSafeBadgeID(cosmeticID)) {
        NSDictionary *info = tpk_badgeInfo(data);
        if (!info) return NO;
        os_unfair_lock_lock(&s_lock);
        BOOL changed = ![s_badges[cosmeticID] isEqualToDictionary:info];
        s_badges[cosmeticID] = info;
        os_unfair_lock_unlock(&s_lock);
        return changed;
    }
    return NO;
}

// Colours across an image paint's picture (first frame): the average of each of 12 columns, used as
// gradient stops so a name follows the picture from left to right. Dark colours are lifted for black chat.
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

static void tpk_loadImagePaint(NSString *paintID, NSString *url) {
    if ([url hasPrefix:@"//"]) url = [@"https:" stringByAppendingString:url];
    NSURL *link = [NSURL URLWithString:url];
    if (!link || ![link.scheme isEqualToString:@"https"] || [s_imagePaintsLoading containsObject:paintID] || [s_unreadablePaints containsObject:paintID] ||
        s_imagePaintsLoading.count > 12) { [s_imagePaintsTried removeObject:paintID]; return; }
    [s_imagePaintsLoading addObject:paintID];
    [[s_session dataTaskWithURL:link completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
        // Animated paints (GIF / animated WebP): colours from up to 16 frames spread over the loop, and
        // the time each shown frame stays, so the name can step through them.
        NSString *hex = nil;
        NSArray *stops = nil;
        NSMutableArray *frames = [NSMutableArray array];
        double frameMs = 0;
        CGImageSourceRef source = data.length && data.length < 6 * 1024 * 1024
            ? CGImageSourceCreateWithData((__bridge CFDataRef)data, NULL) : NULL;
        if (source) {
            size_t count = CGImageSourceGetCount(source);
            double total = 0;
            for (size_t i = 0; i < count; i++) {
                NSDictionary *props = (__bridge_transfer NSDictionary *)CGImageSourceCopyPropertiesAtIndex(source, i, NULL);
                NSDictionary *gif = props[(__bridge NSString *)kCGImagePropertyGIFDictionary];
                NSDictionary *webp = props[(__bridge NSString *)kCGImagePropertyWebPDictionary];
                NSNumber *delay = gif[(__bridge NSString *)kCGImagePropertyGIFUnclampedDelayTime] ?:
                    gif[(__bridge NSString *)kCGImagePropertyGIFDelayTime] ?:
                    webp[(__bridge NSString *)kCGImagePropertyWebPUnclampedDelayTime] ?:
                    webp[(__bridge NSString *)kCGImagePropertyWebPDelayTime];
                double d = delay.doubleValue;
                total += d > 0.011 ? d : 0.1;
            }
            size_t take = MIN((size_t)1, count);   // first frame only (animating names was too slow)
            for (size_t k = 0; k < take; k++) {
                size_t index = take > 1 ? k * count / take : 0;
                CGImageRef cg = CGImageSourceCreateImageAtIndex(source, index, NULL);
                NSString *frameHex = nil;
                NSArray *frameStops = tpk_imageColumnStops(cg, k == 0 ? &frameHex : NULL);
                if (cg) CFRelease(cg);
                if (k == 0) { hex = frameHex; stops = frameStops; }
                if (frameStops) [frames addObject:frameStops];
            }
            if (frames.count > 1 && total > 0) frameMs = MAX(60.0, MIN(1000.0, total * 1000.0 / frames.count));
            CFRelease(source);
        }
        dispatch_async(s_queue, ^{
            [s_imagePaintsLoading removeObject:paintID];
            if (!hex) {
                [s_unreadablePaints addObject:paintID];
                if (s_unreadablePaints.count <= 2)
                    tpk_stvLog(@"image paint %@ unreadable (%@, %lu bytes)", paintID, error.localizedDescription ?: @"no image",
                               (unsigned long)data.length);
                return;
            }
            s_imagePaintsDone++;
            os_unfair_lock_lock(&s_lock);
            if (!s_paintColors[paintID]) s_paintColors[paintID] = hex;
            if (stops) {
                NSMutableDictionary *gradient = [@{@"s": stops, @"a": @90, @"r": @NO, @"f": @"URL"} mutableCopy];
                if (frameMs > 0 && frames.count > 1) { gradient[@"fr"] = frames; gradient[@"d"] = @(lround(frameMs)); }
                s_paintGradients[paintID] = gradient;
            }
            os_unfair_lock_unlock(&s_lock);
            if (s_imagePaintsDone <= 3)
                tpk_stvLog(@"image paint %@ read: %lu colours across, %lu frames (%.0f ms each)", paintID,
                           (unsigned long)stops.count, (unsigned long)(frames.count > 1 ? frames.count : 1), frameMs);
            tpk_notifyChanged();
        });
    }] resume];
}

static BOOL tpk_handleDispatch(NSDictionary *dispatch) {
    NSString *type = TPKJSONAs(dispatch[@"type"], NSString.class);
    NSDictionary *object = TPKJSONAs(TPKJSONAs(dispatch[@"body"], NSDictionary.class)[@"object"], NSDictionary.class);
    if (!type.length || !object) return NO;
    NSString *kind = TPKJSONAs(object[@"kind"], NSString.class);
    if ([type isEqualToString:@"cosmetic.create"]) {
        // Entitlements point at the paint's / badge's own id (data.id, as Chatterino uses); the
        // wrapper's id can differ, so keep it under both.
        NSDictionary *data = TPKJSONAs(object[@"data"], NSDictionary.class);
        NSString *dataID = TPKJSONAs(data[@"id"], NSString.class), *objectID = TPKJSONAs(object[@"id"], NSString.class);
        BOOL changed = tpk_storeCosmetic(kind, dataID ?: objectID, data);
        if (objectID.length && dataID.length && ![objectID isEqualToString:dataID])
            changed = tpk_storeCosmetic(kind, objectID, data) || changed;
        return changed;
    }
    BOOL create = [type isEqualToString:@"entitlement.create"], remove = [type isEqualToString:@"entitlement.delete"];
    if (!create && !remove) return NO;
    NSString *refID = TPKJSONAs(object[@"ref_id"], NSString.class);
    BOOL paint = [kind isEqualToString:@"PAINT"];
    if (!refID.length || (!paint && ![kind isEqualToString:@"BADGE"])) return NO;
    NSDictionary *user = TPKJSONAs(object[@"user"], NSDictionary.class);
    BOOL changed = NO;
    os_unfair_lock_lock(&s_lock);
    NSMutableDictionary *map = paint ? s_userPaint : s_userBadge;
    for (NSDictionary *connection in TPKJSONAs(user[@"connections"], NSArray.class)) {
        if (![connection isKindOfClass:NSDictionary.class] ||
            ![TPKJSONAs(connection[@"platform"], NSString.class) isEqualToString:@"TWITCH"]) continue;
        NSString *twitchID = TPKJSONString(connection[@"id"]);
        if (!twitchID.length) continue;
        if (create && ![map[twitchID] isEqualToString:refID]) { map[twitchID] = refID; changed = YES; }
        else if (remove && [map[twitchID] isEqualToString:refID]) { [map removeObjectForKey:twitchID]; changed = YES; }
    }
    os_unfair_lock_unlock(&s_lock);
    return changed;
}

// ── Full list of paints and badges (7TV GraphQL) ──────────────────────────────

static void tpk_loadCatalog(void) {
    if (s_catalogLoaded || s_backgrounded) return;
    s_catalogLoaded = YES;
    NSString *query = @"query{cosmetics(list:[]){paints{id name color function angle repeat image_url "
        "stops{at color} shadows{x_offset y_offset radius color}} badges{id name tooltip host{url files{name format}}}}}";
    NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:kGQLURL]];
    request.HTTPMethod = @"POST";
    [request setValue:@"application/json" forHTTPHeaderField:@"Content-Type"];
    request.HTTPBody = [NSJSONSerialization dataWithJSONObject:@{@"query": query} options:0 error:NULL];
    request.timeoutInterval = 20;
    [[s_session dataTaskWithRequest:request completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
        dispatch_async(s_queue, ^{
            NSInteger status = [response isKindOfClass:NSHTTPURLResponse.class] ? ((NSHTTPURLResponse *)response).statusCode : 0;
            NSDictionary *root = data ? TPKJSONAs([NSJSONSerialization JSONObjectWithData:data options:0 error:NULL], NSDictionary.class) : nil;
            NSDictionary *cosmetics = TPKJSONAs(TPKJSONAs(root[@"data"], NSDictionary.class)[@"cosmetics"], NSDictionary.class);
            if (!cosmetics) {
                tpk_stvLog(@"paint/badge list unavailable (HTTP %ld %@); collecting them from chat instead",
                           (long)status, error.localizedDescription ?: @"");
                return;
            }
            NSUInteger paints = 0, badges = 0;
            for (NSDictionary *paint in TPKJSONAs(cosmetics[@"paints"], NSArray.class))
                if ([paint isKindOfClass:NSDictionary.class] && tpk_storeCosmetic(@"PAINT", TPKJSONAs(paint[@"id"], NSString.class), paint)) paints++;
            for (NSDictionary *badge in TPKJSONAs(cosmetics[@"badges"], NSArray.class))
                if ([badge isKindOfClass:NSDictionary.class] && tpk_storeCosmetic(@"BADGE", TPKJSONAs(badge[@"id"], NSString.class), badge)) badges++;
            tpk_stvLog(@"paint/badge list loaded: %lu new paints, %lu new badges", (unsigned long)paints, (unsigned long)badges);
            if (paints || badges) tpk_notifyChanged();
        });
    }] resume];
}

// ── Per-person lookups (7TV "bridge") ─────────────────────────────────────────

static NSArray<NSString *> *tpk_bridgeFormats(void) {
    // 7TV asks for "username:<login>"; the ID forms are older ones kept as fallbacks.
    return @[@"username:%@", @"id:%@", @"twitch:%@", @"twitch:id:%@"];
}

static void tpk_flushBridge(void);

static void tpk_scheduleBridge(void) {
    if (s_bridgeRetired) { [s_pending removeAllObjects]; return; }
    if (s_bridgeScheduled || s_backgrounded || !s_pending.count || !TPKNetworkIsOnline()) return;
    s_bridgeScheduled = YES;
    NSTimeInterval delay = kBridgeDelay;
    if (s_bridgePausedUntil) delay = MAX(delay, s_bridgePausedUntil.timeIntervalSinceNow);
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(delay * NSEC_PER_SEC)), s_queue, ^{
        s_bridgeScheduled = NO;
        tpk_flushBridge();
    });
}

static void tpk_requeue(NSArray<NSString *> *batch) {
    [s_pending insertObjects:batch atIndexes:[NSIndexSet indexSetWithIndexesInRange:NSMakeRange(0, batch.count)]];
    if (s_pending.count > 2000) [s_pending removeObjectsInRange:NSMakeRange(2000, s_pending.count - 2000)];
}

static void tpk_flushBridge(void) {
    if (s_backgrounded || !TPKSevenTVNativeEnabled() || !s_pending.count) return;
    NSUInteger count = MIN(s_bridgeLimit, s_pending.count);
    NSArray<NSString *> *taken = [s_pending.array subarrayWithRange:NSMakeRange(0, count)];
    [s_pending removeObjectsInRange:NSMakeRange(0, count)];
    NSString *format = tpk_bridgeFormats()[MIN(s_bridgeFormat, tpk_bridgeFormats().count - 1)];
    BOOL byLogin = [format hasPrefix:@"username:"];
    NSMutableArray *identifiers = [NSMutableArray array], *batch = [NSMutableArray array];
    for (NSString *userID in taken) {
        NSString *key = byLogin ? s_loginByID[userID] : userID;
        if (!key.length) continue;
        [identifiers addObject:[NSString stringWithFormat:format, key]];
        [batch addObject:userID];
    }
    if (!identifiers.count) { tpk_scheduleBridge(); return; }

    NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:kBridgeURL]];
    request.HTTPMethod = @"POST";
    [request setValue:@"application/json" forHTTPHeaderField:@"Content-Type"];
    request.HTTPBody = [NSJSONSerialization dataWithJSONObject:@{@"identifiers": identifiers} options:0 error:NULL];
    request.timeoutInterval = 15;
    [[s_session dataTaskWithRequest:request completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
        dispatch_async(s_queue, ^{
            NSInteger status = [response isKindOfClass:NSHTTPURLResponse.class] ? ((NSHTTPURLResponse *)response).statusCode : 0;
            if (status >= 400 && status < 500 && status != 429) {
                // 7TV refuses the whole batch for one bad name: halve it to find that one, and move
                // to an older ID format if even single people keep being refused.
                if (batch.count > 1) {
                    s_bridgeLimit = MAX((NSUInteger)1, batch.count / 2);
                    tpk_requeue(batch);
                } else if (++s_bridgeRejected >= 5) {
                    s_bridgeRejected = 0;
                    s_bridgeLimit = kBridgeBatch;
                    if (s_bridgeFormat + 1 < tpk_bridgeFormats().count) {
                        s_bridgeFormat++;
                        tpk_stvLog(@"lookups refused (HTTP %ld), trying ID format %@", (long)status, tpk_bridgeFormats()[s_bridgeFormat]);
                    } else {
                        s_bridgeRetired = YES;
                        [s_pending removeAllObjects];
                        tpk_stvLog(@"lookups refused in every format (HTTP %ld): using 7TV live updates only", (long)status);
                        TPKHealthReport(TPKHealthSevenTVLookup, TPKHealthStatusWarning,
                                        @"7TV refuses lookups; paints and badges come from live updates only");
                    }
                }
            } else if (error || status != 200 || !data) {
                tpk_requeue(batch);
                NSTimeInterval pause = TPKBackoffDelay(5.0, s_bridgeFailures++, 300.0);
                s_bridgePausedUntil = [NSDate dateWithTimeIntervalSinceNow:pause];
                if (s_bridgeFailures <= 3 || s_bridgeFailures % 10 == 0)
                    tpk_stvLog(@"lookup failed (HTTP %ld %@), retry in %.0fs", (long)status, error.localizedDescription ?: @"", pause);
                TPKHealthReport(TPKHealthSevenTVLookup, s_bridgeFailures > 3 ? TPKHealthStatusFailed : TPKHealthStatusWarning,
                    [NSString stringWithFormat:@"lookup failed (HTTP %ld), retrying", (long)status]);
            } else {
                s_bridgeFailures = 0;
                s_bridgeRejected = 0;
                s_bridgePausedUntil = nil;
                s_bridgeLimit = MIN(kBridgeBatch, s_bridgeLimit * 2);
                BOOL changed = NO;
                for (id item in TPKJSONAs([NSJSONSerialization JSONObjectWithData:data options:0 error:NULL], NSArray.class)) {
                    NSDictionary *dispatch = TPKJSONAs(item, NSDictionary.class);
                    NSDictionary *inner = TPKJSONAs(dispatch[@"d"], NSDictionary.class);
                    changed = tpk_handleDispatch(inner ?: dispatch) || changed;
                }
                if (changed) tpk_notifyChanged();
                tpk_reportCounts();
            }
            tpk_scheduleBridge();
        });
    }] resume];
}

// ── Live updates (7TV EventAPI, subscribed to the channel being watched) ──────

static void tpk_connect(void);

static void tpk_closeSocket(void) {
    [s_socket cancelWithCloseCode:NSURLSessionWebSocketCloseCodeNormalClosure reason:nil];
    s_socket = nil;
    s_socketChannel = nil;
}

static void tpk_scheduleReconnect(void) {
    if (s_reconnectScheduled) return;
    s_reconnectScheduled = YES;
    NSTimeInterval delay = TPKBackoffDelay(3.0, s_socketFailures++, 120.0);
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(delay * NSEC_PER_SEC)), s_queue, ^{
        s_reconnectScheduled = NO;
        tpk_connect();
    });
}

static void tpk_send(NSDictionary *payload, NSURLSessionWebSocketTask *task) {
    NSData *data = [NSJSONSerialization dataWithJSONObject:payload options:0 error:NULL];
    NSString *text = data ? [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] : nil;
    if (text) [task sendMessage:[[NSURLSessionWebSocketMessage alloc] initWithString:text] completionHandler:^(NSError *e) {}];
}

static void tpk_receive(NSURLSessionWebSocketTask *task) {
    [task receiveMessageWithCompletionHandler:^(NSURLSessionWebSocketMessage *message, NSError *error) {
        dispatch_async(s_queue, ^{
            if (task != s_socket) return;
            if (error || !message) {
                if (s_socketFailures < 3 || s_socketFailures % 10 == 0)
                    tpk_stvLog(@"live updates closed: %@", error.localizedDescription ?: @"no message");
                if (error) TPKHealthReport(TPKHealthSevenTV, TPKHealthStatusWarning, error.localizedDescription ?: @"closed");
                s_socket = nil;
                s_socketChannel = nil;
                if (!s_backgrounded) tpk_scheduleReconnect();
                return;
            }
            NSData *data = message.type == NSURLSessionWebSocketMessageTypeData ? message.data
                : [message.string dataUsingEncoding:NSUTF8StringEncoding];
            TPKGuardRun(TPKGuardFeatureSevenTV, @"7TV socket", ^{
                NSDictionary *root = data ? TPKJSONAs([NSJSONSerialization JSONObjectWithData:data options:0 error:NULL], NSDictionary.class) : nil;
                NSInteger op = [TPKJSONAs(root[@"op"], NSNumber.class) integerValue];
                NSDictionary *d = TPKJSONAs(root[@"d"], NSDictionary.class);
                if (op == 1) {
                    s_socketFailures = 0;
                    NSDictionary *condition = @{@"ctx": @"channel", @"platform": @"TWITCH", @"id": s_socketChannel ?: @""};
                    for (NSString *type in @[@"cosmetic.create", @"entitlement.create", @"entitlement.delete"])
                        tpk_send(@{@"op": @35, @"d": @{@"type": type, @"condition": condition}}, task);
                    TPKHealthReport(TPKHealthSevenTV, TPKHealthStatusOK, @"connected to 7TV live updates");
                    tpk_stvLog(@"live updates connected, subscribed to channel %@", s_socketChannel);
                } else if (op == 0) {
                    static NSUInteger dispatches;
                    if (++dispatches <= 3 || dispatches % 200 == 0)
                        tpk_stvLog(@"live update #%lu: %@", (unsigned long)dispatches, TPKJSONAs(d[@"type"], NSString.class) ?: @"?");
                    if (tpk_handleDispatch(d)) tpk_notifyChanged();
                    if (dispatches % 50 == 0) tpk_reportCounts();
                } else if (op == 4 || op == 7) {
                    [task cancel];
                }
            });
            if (task == s_socket) tpk_receive(task);
        });
    }];
}

static void tpk_connect(void) {
    if (!TPKSevenTVNativeEnabled() || s_backgrounded || !s_wantedChannel.length) { tpk_closeSocket(); return; }
    if (s_socket && [s_socketChannel isEqualToString:s_wantedChannel]) return;
    tpk_closeSocket();
    s_socketChannel = s_wantedChannel;
    s_socket = [s_session webSocketTaskWithURL:[NSURL URLWithString:kEventsURL]];
    [s_socket resume];
    tpk_receive(s_socket);
}

// ── IRC rewrite ───────────────────────────────────────────────────────────────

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

static void tpk_noteUser(NSString *userID, NSString *login) {
    dispatch_async(s_queue, ^{
        if (login.length) s_loginByID[userID] = login;
        if ([s_queried containsObject:userID]) return;
        [s_queried addObject:userID];
        [s_pending addObject:userID];
        tpk_scheduleBridge();
    });
}

static void tpk_noteChannel(NSString *roomID) {
    dispatch_async(s_queue, ^{
        if ([s_wantedChannel isEqualToString:roomID]) return;
        s_wantedChannel = roomID;
        tpk_stvLog(@"watching channel %@, connecting to live updates", roomID);
        tpk_connect();
    });
}

// One IRC line. Returns nil when it stays as it is.
static NSString *tpk_rewriteLine(NSString *line) {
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
    if ([command isEqualToString:@"ROOMSTATE"] || message) {
        NSString *room = tpk_tag(tags, @"room-id");
        if (room.length && !tpk_tag(tags, @"source-room-id").length) tpk_noteChannel(room);
    }
    if (!message && !ownState) return nil;

    os_unfair_lock_lock(&s_lock);
    NSString *userID = ownState ? s_ownID : tpk_tag(tags, @"user-id");
    NSString *paintID = userID ? s_userPaint[userID] : nil;
    NSString *hex = paintID ? s_paintColors[paintID] : nil;
    NSString *badgeID = userID ? s_userBadge[userID] : nil;
    if (badgeID && !s_badges[badgeID]) badgeID = nil;
    BOOL paintMissing = paintID && !hex;
    NSDictionary *knownGradient = paintID ? s_paintGradients[paintID] : nil;
    BOOL needsImage = paintID && (!knownGradient || ([knownGradient[@"f"] isEqual:@"URL"] && !knownGradient[@"fr"]));
    if (message && login.length && userID.length) {
        // Remember who the login is, so a paint 7TV announces after this message is still found.
        if (s_loginPaint.count > 8000) [s_loginPaint removeAllObjects];
        s_loginPaint[login] = userID;
    }
    os_unfair_lock_unlock(&s_lock);
    if (!userID.length) return nil;
    if (message) {
        s_linesSeen++;
        if (needsImage) {
            NSString *wanted = paintID;
            dispatch_async(s_queue, ^{
                NSString *url = s_imagePaintURLs[wanted];
                if (url && ![s_imagePaintsTried containsObject:wanted]) {
                    [s_imagePaintsTried addObject:wanted];
                    tpk_loadImagePaint(wanted, url);
                }
            });
        }
        if (paintMissing && s_paintMissing++ < 2) {
            os_unfair_lock_lock(&s_lock);
            NSString *sample = s_paintColors.allKeys.firstObject ?: @"-";
            os_unfair_lock_unlock(&s_lock);
            tpk_stvLog(@"paint %@ of %@ not known (a known paint id looks like %@)", paintID, login ?: userID, sample);
        }
        if (hex) s_linesColoured++;
        if (badgeID) s_linesBadged++;
        tpk_noteUser(userID, login);
    }
    // With the name adapter drawing paints, keep Twitch's own colour in the message: it is the base the
    // paint is drawn over for paints without their own colour.
    if (s_nameAdapterActive || TPKSevenTVNativePaintStyle() == TPKSevenTVPaintStyleOff) hex = nil;
    if (!hex && !badgeID) return nil;
    static NSUInteger rewrites;
    if (++rewrites <= 3 || rewrites % 500 == 0)
        tpk_stvLog(@"coloured line #%lu (%@ colour=%@ badge=%@)", (unsigned long)rewrites, login ?: userID, hex ?: @"-", badgeID ?: @"-");
    return [NSString stringWithFormat:@"@%@ %@", tpk_rewriteTags(tagText, hex, badgeID), [line substringFromIndex:space.location + 1]];
}

id TPKSevenTVNativeChatReceive(id message) {
    if (!s_queue || !TPKSevenTVNativeEnabled()) return message;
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
        __block NSString *result = nil;
        TPKGuardRun(TPKGuardFeatureSevenTV, @"7TV chat line", ^{
            NSArray<NSString *> *lines = [text componentsSeparatedByString:@"\n"];
            NSMutableArray<NSString *> *output = nil;
            for (NSUInteger i = 0; i < lines.count; i++) {
                NSString *line = lines[i];
                BOOL cr = [line hasSuffix:@"\r"];
                NSString *content = cr ? [line substringToIndex:line.length - 1] : line;
                NSString *rewritten = tpk_rewriteLine(content);
                if (rewritten && !output) output = [lines mutableCopy];
                if (rewritten) output[i] = cr ? [rewritten stringByAppendingString:@"\r"] : rewritten;
            }
            if (output) result = [output componentsJoinedByString:@"\n"];
        });
        if (!result) return message;
        return binary ? [result dataUsingEncoding:NSUTF8StringEncoding] : result;
    }
}

NSString *TPKSevenTVNativeTestRewriteLine(NSString *line, NSString *hexColor, NSString *badgeID) {
    NSRange space = [line rangeOfString:@" "];
    if (![line hasPrefix:@"@"] || space.location == NSNotFound) return line;
    NSString *tags = [line substringWithRange:NSMakeRange(1, space.location - 1)];
    return [NSString stringWithFormat:@"@%@ %@", tpk_rewriteTags(tags, hexColor, badgeID), [line substringFromIndex:space.location + 1]];
}

// ── ChatBadges answer ─────────────────────────────────────────────────────────

static NSArray<NSDictionary *> *tpk_gqlOperations(NSURLRequest *request) {
    if (![request.URL.host.lowercaseString isEqualToString:@"gql.twitch.tv"] || !request.HTTPBody.length ||
        request.HTTPBody.length > 65536) return nil;
    if (!TPKDataContains(request.HTTPBody, "ChatBadges")) return nil;
    id body = [NSJSONSerialization JSONObjectWithData:request.HTTPBody options:0 error:nil];
    NSArray *operations = [body isKindOfClass:NSArray.class] ? body : body ? @[body] : nil;
    for (id operation in operations) if (![operation isKindOfClass:NSDictionary.class]) return nil;
    return operations;
}

BOOL TPKSevenTVNativeWantsGQLRequest(NSURLRequest *request) {
    if (!request || !s_queue || !TPKSevenTVNativeEnabled()) return NO;
    for (NSDictionary *operation in tpk_gqlOperations(request))
        if ([operation[@"operationName"] isEqual:@"ChatBadges"]) return YES;
    return NO;
}

NSData *TPKSevenTVNativeTransformGQL(NSData *data, NSURLRequest *request) {
    if (!data.length || data.length > 4 * 1024 * 1024 || !TPKSevenTVNativeWantsGQLRequest(request)) return data;
    __block NSData *result = data;
    TPKGuardRun(TPKGuardFeatureSevenTV, @"7TV ChatBadges", ^{
        NSArray *operations = tpk_gqlOperations(request);
        id json = [NSJSONSerialization JSONObjectWithData:data options:NSJSONReadingMutableContainers error:nil];
        NSArray *responses = [json isKindOfClass:NSArray.class] ? json : json ? @[json] : @[];
        if (responses.count != operations.count) return;
        os_unfair_lock_lock(&s_lock);
        NSDictionary<NSString *, NSDictionary *> *badges = [s_badges copy];
        os_unfair_lock_unlock(&s_lock);
        if (!badges.count) return;
        BOOL changed = NO;
        for (NSUInteger i = 0; i < responses.count; i++) {
            if (![operations[i][@"operationName"] isEqual:@"ChatBadges"]) continue;
            NSMutableDictionary *user = TPKJSONAs(TPKJSONAs(TPKJSONAs(responses[i], NSDictionary.class)[@"data"], NSDictionary.class)[@"user"], NSMutableDictionary.class);
            if (![user isKindOfClass:NSMutableDictionary.class]) continue;
            NSMutableArray *list = TPKJSONAs(user[@"broadcastBadges"], NSMutableArray.class);
            if (![list isKindOfClass:NSMutableArray.class]) { list = [NSMutableArray array]; user[@"broadcastBadges"] = list; }
            for (NSString *badgeID in badges) {
                NSDictionary *info = TPKJSONAs(badges[badgeID], NSDictionary.class);
                NSString *one = TPKJSONAs(info[@"1x"], NSString.class);
                if (!one.length) continue;   // a damaged saved entry: skip it rather than crash
                NSString *two = TPKJSONAs(info[@"2x"], NSString.class) ?: one;
                NSString *four = TPKJSONAs(info[@"4x"], NSString.class) ?: two;
                [list addObject:@{@"__typename": @"Badge",
                                  @"id": [NSString stringWithFormat:@"%@;%@", kBadgeSet, badgeID],
                                  @"setID": kBadgeSet, @"version": badgeID,
                                  @"title": TPKJSONAs(info[@"title"], NSString.class) ?: @"7TV",
                                  @"image1x": one, @"image2x": two, @"image4x": four}];
            }
            changed = YES;
        }
        if (!changed) return;
        NSData *encoded = [NSJSONSerialization dataWithJSONObject:json options:0 error:nil];
        if (encoded) {
            result = encoded;
            tpk_stvLog(@"added %lu badges to ChatBadges", (unsigned long)badges.count);
        }
    });
    return result;
}

// ── Setup ─────────────────────────────────────────────────────────────────────

void TPKSevenTVNativeSetEnabled(BOOL enabled) {
    TPKSetFlag(kEnabledKey, enabled);
    if (!s_queue) return;
    dispatch_async(s_queue, ^{
        if (enabled) { tpk_loadCatalog(); tpk_connect(); }
        else { tpk_closeSocket(); [s_pending removeAllObjects]; }
    });
    TPKHealthReport(TPKHealthSevenTV, enabled ? TPKHealthStatusUnknown : TPKHealthStatusOff, enabled ? @"starting" : @"turned off");
}

void TPKSevenTVNativeSetup(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        s_paintColors = [NSMutableDictionary dictionary];
        s_badges = [NSMutableDictionary dictionary];
        s_userPaint = [NSMutableDictionary dictionary];
        s_userBadge = [NSMutableDictionary dictionary];
        s_paintGradients = [NSMutableDictionary dictionary];
        s_loginPaint = [NSMutableDictionary dictionary];
        s_paintShadows = [NSMutableDictionary dictionary];
        s_paintRaw = [NSMutableDictionary dictionary];
        s_queried = [NSMutableSet set];
        s_pending = [NSMutableOrderedSet orderedSet];
        s_loginByID = [NSMutableDictionary dictionary];
        s_unreadablePaints = [NSMutableSet set];
        s_imagePaintsLoading = [NSMutableSet set];
        s_imagePaintsTried = [NSMutableSet set];
        s_imagePaintURLs = [NSMutableDictionary dictionary];
        s_queue = dispatch_queue_create("twitchplusk.7tv.native", DISPATCH_QUEUE_SERIAL);
        NSURLSessionConfiguration *config = NSURLSessionConfiguration.ephemeralSessionConfiguration;
        config.HTTPAdditionalHeaders = @{@"User-Agent": @"TwitchPlusK-iPad (+https://github.com/Knoks1111/TwitchPlusK)"};
        s_session = [NSURLSession sessionWithConfiguration:config];
        dispatch_async(s_queue, ^{
            tpk_load();
            if (!TPKSevenTVNativeEnabled()) {
                TPKHealthReport(TPKHealthSevenTV, TPKHealthStatusOff, @"turned off");
                return;
            }
            tpk_loadCatalog();
        });
        NSNotificationCenter *center = NSNotificationCenter.defaultCenter;
        [center addObserverForName:UIApplicationDidEnterBackgroundNotification object:nil queue:nil
                        usingBlock:^(__unused NSNotification *note) {
            dispatch_async(s_queue, ^{ s_backgrounded = YES; tpk_closeSocket(); });
        }];
        [center addObserverForName:UIApplicationWillEnterForegroundNotification object:nil queue:nil
                        usingBlock:^(__unused NSNotification *note) {
            dispatch_async(s_queue, ^{
                s_backgrounded = NO;
                tpk_connect();
                tpk_scheduleBridge();
            });
        }];
        dispatch_source_t timer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, s_queue);
        dispatch_source_set_timer(timer, dispatch_time(DISPATCH_TIME_NOW, 30 * NSEC_PER_SEC), 30 * NSEC_PER_SEC, 5 * NSEC_PER_SEC);
        dispatch_source_set_event_handler(timer, ^{ if (!s_backgrounded) tpk_reportCounts(); });
        dispatch_resume(timer);
        static dispatch_source_t keep;
        keep = timer;
        [center addObserverForName:TPKNetworkDidBecomeReachableNotification object:nil queue:nil
                        usingBlock:^(__unused NSNotification *note) {
            dispatch_async(s_queue, ^{ tpk_connect(); tpk_scheduleBridge(); });
        }];
    });
}
