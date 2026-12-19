// Provider-neutral emote registry used by chat, the native picker and settings.
// The old section/snapshot picker model is intentionally not part of this API.

#import <Foundation/Foundation.h>
#import <CoreGraphics/CoreGraphics.h>

NS_ASSUME_NONNULL_BEGIN

FOUNDATION_EXPORT NSString *const TPKFavoritesDidChangeNotification;
FOUNDATION_EXPORT NSString *const TPKProviderCatalogDidUpdateNotification;

typedef NS_ENUM(NSInteger, TPKEmoteProviderID) {
    TPKEmoteProviderIDTPK = 0,
    TPKEmoteProviderIDBTTV,
    TPKEmoteProviderIDFFZ,
};

typedef NS_ENUM(NSInteger, TPKEmoteScope) {
    TPKEmoteScopeChannel = 0,
    TPKEmoteScopeGlobal = 1,
};

typedef NS_ENUM(NSInteger, TPKEmoteProviderState) {
    TPKEmoteProviderStateIdle = 0,
    TPKEmoteProviderStateLoading,
    TPKEmoteProviderStateLoaded,
    TPKEmoteProviderStateError,
};

FOUNDATION_EXPORT TPKEmoteProviderID TPKEmoteProviderFromIdentifier(NSString * _Null_unspecified identifier);
FOUNDATION_EXPORT NSString *TPKEmoteProviderName(TPKEmoteProviderID provider);
FOUNDATION_EXPORT NSString *TPKEmoteProviderKey(TPKEmoteProviderID provider);
FOUNDATION_EXPORT NSString *TPKEmoteFavoriteKey(TPKEmoteProviderID provider, NSString *emoteID);

@interface TPKEmoteDescriptor : NSObject <NSCopying>
@property (nonatomic, assign, readonly) TPKEmoteProviderID provider;
@property (nonatomic, copy, readonly) NSString *providerIdentifier;
@property (nonatomic, copy, readonly) NSString *providerName;
@property (nonatomic, copy, readonly) NSString *emoteID;
@property (nonatomic, copy, readonly) NSString *name;
@property (nonatomic, copy, readonly) NSArray<NSString *> *aliases;
@property (nonatomic, assign, readonly) TPKEmoteScope scope;
@property (nonatomic, copy, readonly, nullable) NSString *setID;
@property (nonatomic, assign, readonly) CGSize nativeSize;
@property (nonatomic, assign, readonly) BOOL animated;
@property (nonatomic, assign, readonly) BOOL zeroWidth;
@property (nonatomic, copy, readonly) NSDictionary<NSString *, id> *modifierMetadata;
@property (nonatomic, copy, readonly) NSDictionary<NSNumber *, NSString *> *imageURLs;

- (instancetype)initWithProvider:(TPKEmoteProviderID)provider
                          emoteID:(NSString *)emoteID
                             name:(NSString *)name
                          aliases:(NSArray<NSString *> *)aliases
                            scope:(TPKEmoteScope)scope
                            setID:(nullable NSString *)setID
                       nativeSize:(CGSize)nativeSize
                         animated:(BOOL)animated
                        zeroWidth:(BOOL)zeroWidth
                 modifierMetadata:(NSDictionary<NSString *, id> *)modifierMetadata
                        imageURLs:(NSDictionary<NSNumber *, NSString *> *)imageURLs;
- (nullable NSURL *)imageURLForResolution:(NSInteger)resolution;
@end

// A coherent, immutable read of the registry. Consumers that need to inject
// more than one provider use one view and compare its revision after building
// their payload; no visual sections or mutable snapshots are involved.
@interface TPKEmoteCatalogView : NSObject <NSCopying>
@property (nonatomic, assign, readonly) NSUInteger revision;
@property (nonatomic, copy, readonly) NSString *activeChannelID;
- (NSArray<TPKEmoteDescriptor *> *)allEmotesForProvider:(TPKEmoteProviderID)provider;
- (TPKEmoteProviderState)stateForProvider:(TPKEmoteProviderID)provider;
- (NSString *)channelIDForProvider:(TPKEmoteProviderID)provider;
- (nullable NSString *)errorMessageForProvider:(TPKEmoteProviderID)provider;
- (BOOL)hasLoadedScope:(TPKEmoteScope)scope
             provider:(TPKEmoteProviderID)provider
              channel:(nullable NSString *)channelID;
- (nullable TPKEmoteDescriptor *)resolveEmoteNamed:(NSString *)name
                                          provider:(TPKEmoteProviderID)provider;
- (nullable TPKEmoteDescriptor *)resolveEmoteNamed:(NSString *)name;
@end

@interface TPKEmoteCatalog : NSObject
+ (instancetype)sharedCatalog;
@property (nonatomic, copy, readonly) NSArray<NSNumber *> *providerPriority;
@property (nonatomic, assign, readonly) NSUInteger catalogRevision;
- (TPKEmoteCatalogView *)view;
- (NSArray<TPKEmoteDescriptor *> *)allEmotesForProvider:(TPKEmoteProviderID)provider;
- (nullable TPKEmoteDescriptor *)resolveEmoteNamed:(NSString *)name
                                          provider:(TPKEmoteProviderID)provider;
- (nullable TPKEmoteDescriptor *)resolveEmoteNamed:(NSString *)name;
- (BOOL)hasLoadedScope:(TPKEmoteScope)scope
             provider:(TPKEmoteProviderID)provider
              channel:(nullable NSString *)channelID;
- (nullable NSString *)errorMessageForProvider:(TPKEmoteProviderID)provider;

- (void)loadGlobalProviders;
- (void)loadChannelProvidersForTwitchID:(NSString *)twitchID;
- (void)clearActiveChannelScope;
- (void)clearCachedDataWithCompletion:(nullable dispatch_block_t)completion;

- (BOOL)isEmoteFavorited:(TPKEmoteDescriptor *)emote;
- (void)setEmote:(TPKEmoteDescriptor *)emote favorited:(BOOL)favorited;
// Compatibility import/export entry points. Daily reads use the canonical
// ordered key store; these methods only bridge old preference formats.
- (void)replaceLegacyTPKFavoriteIDs:(NSArray<NSString *> *)emoteIDs;
- (void)setFavoriteKey:(NSString *)favoriteKey favorited:(BOOL)favorited;
- (NSArray<NSString *> *)favoriteKeysSnapshot;
- (NSArray<NSString *> *)legacyTPKFavoriteIDsSnapshot;
- (void)reloadFavoritesFromDefaults;
- (NSArray<TPKEmoteDescriptor *> *)favoriteDescriptorsSnapshot;
@end

NS_ASSUME_NONNULL_END
