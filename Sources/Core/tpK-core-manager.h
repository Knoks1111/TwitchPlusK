/*
 * TwitchPlusK core coordinator (replacement implementation).
 *
 * This interface deliberately contains no provider or image-cache model.  The
 * emote catalogue owns those concerns; the manager only coordinates lifecycle,
 * preferences, credentials, diagnostics and the small floating settings UI.
 * The historical tpK-core-manager.h is kept in the tree for source/reference
 * compatibility while new build targets include this header.
 */

#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

FOUNDATION_EXPORT NSString *const TPKLogsDidUpdateNotification;
FOUNDATION_EXPORT NSString *const TPKTwitchCredentialsDidUpdateNotification;

// Shared swizzle helper used by a few independent runtime modules.
FOUNDATION_EXPORT BOOL tpk_swizzle(Class targetClass, Class sourceClass,
                                   SEL original, SEL swizzled);

@interface TPKManager : NSObject

+ (instancetype)sharedManager;

// General preferences.
@property (nonatomic, assign) BOOL showFloatingButton;
@property (nonatomic, assign) BOOL debugLogging;

// Diagnostics preferences.
@property (nonatomic, assign) BOOL logsEnabled;
@property (nonatomic, assign) BOOL logErrors;
@property (nonatomic, assign) BOOL logChat;
@property (nonatomic, assign) BOOL logChannelPoints;
@property (nonatomic, assign) BOOL logTap;
@property (nonatomic, assign) BOOL logChannelResolver;
@property (nonatomic, assign) BOOL logEmoteProxy;

// The resolver supplies these values; the manager never infers or stores an
// active channel from network payloads.  Both getters read the current
// immutable resolver context.
@property (nonatomic, copy, readonly, nullable) NSString *currentChannelName;
@property (nonatomic, copy, readonly, nullable) NSString *currentChannelTwitchID;

// Lifecycle and preference reload.
- (void)setup;
- (void)reloadPreferencesFromDefaults;

// Twitch credentials captured by the network hooks.  Values are memory-only;
// a consistent snapshot is returned for Helix callers.
@property (nonatomic, copy, readonly, nullable) NSString *twitchToken;
@property (nonatomic, copy, readonly, nullable) NSString *twitchClientID;
- (void)saveTwitchToken:(NSString *)token clientID:(NSString *)clientID;
- (NSDictionary<NSString *, NSString *> *)tpk_twitchCredentialsSnapshot;

// Floating settings button and diagnostics.
- (void)addSettingsButton;
- (void)presentSettingsMenu;
- (void)log:(NSString *)format, ...;
- (NSArray<NSString *> *)allLogs;
- (void)clearLogs;

// Invalidates image and catalogue caches.  The catalogue remains the sole
// owner of normalised provider metadata and favourites.
- (void)clearAllCaches;
- (void)clearAllCachesWithCompletion:(nullable void (^)(NSUInteger clearedDiskBytes))completion;

@end

NS_ASSUME_NONNULL_END
