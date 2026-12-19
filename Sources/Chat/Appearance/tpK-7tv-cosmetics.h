#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

FOUNDATION_EXPORT NSNotificationName const TPKSevenTVCosmeticsDidChangeNotification;

typedef NS_ENUM(NSInteger, TPKSevenTVPaintStyle) {
    TPKSevenTVPaintStyleFull = 0,
    TPKSevenTVPaintStyleNoGlow = 1,
    TPKSevenTVPaintStyleOff = 2,
};

FOUNDATION_EXPORT BOOL TPKSevenTVBadgesEnabled(void);
FOUNDATION_EXPORT void TPKSevenTVBadgesSetEnabled(BOOL enabled);
FOUNDATION_EXPORT TPKSevenTVPaintStyle TPKSevenTVCosmeticsPaintStyle(void);
FOUNDATION_EXPORT void TPKSevenTVCosmeticsSetPaintStyle(TPKSevenTVPaintStyle style);
FOUNDATION_EXPORT NSString *TPKSevenTVCosmeticsPaintStyleName(TPKSevenTVPaintStyle style);
FOUNDATION_EXPORT void TPKSevenTVCosmeticsSetup(void);
FOUNDATION_EXPORT id TPKSevenTVCosmeticsChatReceive(id message);
FOUNDATION_EXPORT BOOL TPKSevenTVCosmeticsWantsGQLRequest(NSURLRequest *_Nullable request);
FOUNDATION_EXPORT NSData *TPKSevenTVCosmeticsTransformGQL(NSData *data, NSURLRequest *_Nullable request);
FOUNDATION_EXPORT NSString *_Nullable TPKSevenTVCosmeticsPaintJSONForLogin(NSString *login);
FOUNDATION_EXPORT void TPKSevenTVCosmeticsSetNameAdapterActive(BOOL active);

NS_ASSUME_NONNULL_END
