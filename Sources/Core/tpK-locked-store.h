#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

@interface TPKLockedStore<KeyType, ObjectType> : NSObject
- (nullable ObjectType)objectForKey:(KeyType)key;
- (void)setObject:(nullable ObjectType)object forKey:(KeyType)key;
- (void)removeAllObjects;
- (NSDictionary<KeyType, ObjectType> *)snapshot;
- (NSUInteger)count;
- (id _Nullable)withDictionary:(id _Nullable (NS_NOESCAPE ^)(NSMutableDictionary *dictionary))block;
@end

NS_ASSUME_NONNULL_END
