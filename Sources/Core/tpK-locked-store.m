#import "Core/tpK-locked-store.h"
#import <os/lock.h>

@implementation TPKLockedStore {
    os_unfair_lock _lock;
    NSMutableDictionary *_dictionary;
}

- (instancetype)init {
    self = [super init];
    if (self) {
        _lock = OS_UNFAIR_LOCK_INIT;
        _dictionary = [NSMutableDictionary dictionary];
    }
    return self;
}

- (id)objectForKey:(id)key {
    os_unfair_lock_lock(&_lock);
    id object = _dictionary[key];
    os_unfair_lock_unlock(&_lock);
    return object;
}

- (void)setObject:(id)object forKey:(id)key {
    os_unfair_lock_lock(&_lock);
    _dictionary[key] = object;
    os_unfair_lock_unlock(&_lock);
}

- (void)removeAllObjects {
    os_unfair_lock_lock(&_lock);
    [_dictionary removeAllObjects];
    os_unfair_lock_unlock(&_lock);
}

- (NSDictionary *)snapshot {
    os_unfair_lock_lock(&_lock);
    NSDictionary *copy = [_dictionary copy];
    os_unfair_lock_unlock(&_lock);
    return copy;
}

- (NSUInteger)count {
    os_unfair_lock_lock(&_lock);
    NSUInteger count = _dictionary.count;
    os_unfair_lock_unlock(&_lock);
    return count;
}

- (id)withDictionary:(id _Nullable (NS_NOESCAPE ^)(NSMutableDictionary *dictionary))block {
    os_unfair_lock_lock(&_lock);
    id result = block(_dictionary);
    os_unfair_lock_unlock(&_lock);
    return result;
}

@end
