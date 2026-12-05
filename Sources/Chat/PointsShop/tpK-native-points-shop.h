#import <Foundation/Foundation.h>

// Channel points shop layout on iPad (Twitch's React Native ChannelPointsTray).
typedef NS_ENUM(NSInteger, TPKPointsShopLayout) {
    TPKPointsShopLayoutTwitch = 0,     // as Twitch draws it: full width, 6 big tiles per row
    TPKPointsShopLayoutChatWidth = 1,  // only as wide as the chat, on the chat's side
    TPKPointsShopLayoutSmallTiles = 2, // full width, smaller tiles (about 10 per row)
};

FOUNDATION_EXPORT TPKPointsShopLayout TPKPointsShopCurrentLayout(void);
FOUNDATION_EXPORT void TPKPointsShopSetLayout(TPKPointsShopLayout layout);
FOUNDATION_EXPORT NSString *TPKPointsShopLayoutName(TPKPointsShopLayout layout);

#ifdef __cplusplus
#define JSI_EXPORT __attribute__((visibility("hidden")))
#include <jsi/jsi.h>
bool TPKNativePointsShopInstall(facebook::jsi::Runtime &runtime);
#endif
