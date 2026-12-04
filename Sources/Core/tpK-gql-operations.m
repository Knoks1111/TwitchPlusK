#import "Core/tpK-gql-operations.h"
#import "Core/tpK-json.h"
#import "Core/tpK-locked-store.h"

static NSString *const kTPKGQLHashesKey = @"tpk_cache_gql_operation_hashes";
static const NSUInteger kTPKGQLMaxOperations = 600;

@interface TPKGQLOperationStore : NSObject
@property (nonatomic, strong) TPKLockedStore<NSString *, NSString *> *hashes;
@property (atomic, assign) BOOL saveScheduled;
+ (instancetype)shared;
@end

@implementation TPKGQLOperationStore

+ (instancetype)shared {
    static TPKGQLOperationStore *store;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ store = [TPKGQLOperationStore new]; });
    return store;
}

- (instancetype)init {
    self = [super init];
    if (self) {
        _hashes = [TPKLockedStore new];
        NSDictionary *stored = [NSUserDefaults.standardUserDefaults dictionaryForKey:kTPKGQLHashesKey];
        [stored enumerateKeysAndObjectsUsingBlock:^(id name, id hash, BOOL *stop) {
            if ([name isKindOfClass:NSString.class] && [hash isKindOfClass:NSString.class]) {
                [self->_hashes setObject:hash forKey:name];
            }
        }];
    }
    return self;
}

- (void)scheduleSave {
    if (self.saveScheduled) return;
    self.saveScheduled = YES;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        self.saveScheduled = NO;
        [NSUserDefaults.standardUserDefaults setObject:[self.hashes snapshot] forKey:kTPKGQLHashesKey];
    });
}

- (void)noteOperation:(NSDictionary *)operation {
    NSString *name = TPKJSONAs(operation[@"operationName"], NSString.class);
    NSDictionary *extensions = TPKJSONAs(operation[@"extensions"], NSDictionary.class);
    NSString *hash = TPKJSONAs(TPKJSONAs(extensions[@"persistedQuery"], NSDictionary.class)[@"sha256Hash"], NSString.class);
    if (name.length == 0 || name.length > 120 || hash.length != 64) return;
    BOOL changed = [[self.hashes withDictionary:^id(NSMutableDictionary *hashes) {
        if ([hashes[name] isEqualToString:hash]) return @NO;
        if (hashes.count > kTPKGQLMaxOperations) [hashes removeAllObjects];
        hashes[name] = hash;
        return @YES;
    }] boolValue];
    if (changed) [self scheduleSave];
}

@end

void TPKGQLNoteRequestBody(NSData *body) {
    if (body.length < 20 || body.length > 512 * 1024 || !TPKDataContains(body, "sha256Hash")) return;
    id root = [NSJSONSerialization JSONObjectWithData:body options:0 error:NULL];
    NSArray *operations = [root isKindOfClass:NSArray.class] ? root : (root ? @[root] : @[]);
    for (id item in operations) {
        NSDictionary *operation = TPKJSONAs(item, NSDictionary.class);
        if (operation) [[TPKGQLOperationStore shared] noteOperation:operation];
    }
}

NSString *TPKGQLLearnedHash(NSString *operationName) {
    return [[TPKGQLOperationStore shared].hashes objectForKey:operationName];
}

NSDictionary<NSString *, NSString *> *TPKGQLLearnedOperationContaining(NSString *fragment) {
    NSDictionary *hashes = [[TPKGQLOperationStore shared].hashes snapshot];
    for (NSString *name in [hashes.allKeys sortedArrayUsingSelector:@selector(compare:)]) {
        if ([name rangeOfString:fragment options:NSCaseInsensitiveSearch].location != NSNotFound) {
            return @{@"name": name, @"hash": hashes[name]};
        }
    }
    return nil;
}

NSUInteger TPKGQLLearnedOperationCount(void) {
    return [TPKGQLOperationStore shared].hashes.count;
}

NSArray<NSString *> *TPKGQLLearnedOperationNamesContaining(NSString *fragment) {
    NSMutableArray *names = [NSMutableArray array];
    for (NSString *name in [[TPKGQLOperationStore shared].hashes snapshot]) {
        if ([name rangeOfString:fragment options:NSCaseInsensitiveSearch].location != NSNotFound) [names addObject:name];
    }
    [names sortUsingSelector:@selector(compare:)];
    return names.count > 6 ? [names subarrayWithRange:NSMakeRange(0, 6)] : names;
}
