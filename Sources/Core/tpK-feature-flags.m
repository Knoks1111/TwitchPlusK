#import "Core/tpK-feature-flags.h"
#import "Core/tpK-locked-store.h"

static TPKLockedStore<NSString *, NSNumber *> *tpk_flagCache(void) {
    static TPKLockedStore *cache;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        cache = [TPKLockedStore new];
        // Some switches are read for every chat line, so they are cached; any settings write (including imports) clears the cache.
        [NSNotificationCenter.defaultCenter addObserverForName:NSUserDefaultsDidChangeNotification
                                                        object:nil queue:nil
                                                    usingBlock:^(__unused NSNotification *note) {
            [cache removeAllObjects];
        }];
    });
    return cache;
}

BOOL TPKFlag(NSString *key, BOOL defaultValue) {
    TPKLockedStore *cache = tpk_flagCache();
    NSNumber *cached = [cache objectForKey:key];
    if (cached) return cached.boolValue;
    id stored = [NSUserDefaults.standardUserDefaults objectForKey:key];
    BOOL value = [stored respondsToSelector:@selector(boolValue)] ? [stored boolValue] : defaultValue;
    [cache setObject:@(value) forKey:key];
    return value;
}

void TPKSetFlag(NSString *key, BOOL value) {
    [NSUserDefaults.standardUserDefaults setBool:value forKey:key];
    [tpk_flagCache() removeAllObjects];
}
