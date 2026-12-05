#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

// 7TV name paints and badges for Twitch's own (React Native) chat.
//
// Twitch draws a chat line from the IRC message: the name in the `color=` tag's colour and the
// badges listed in `badges=`, looked up in the badge list from the ChatBadges GraphQL query.
// So instead of drawing anything ourselves we
//   - rewrite `color=` to the colour of the sender's 7TV paint,
//   - add `tpk7tv/<badge id>` to `badges=`, and
//   - add those 7TV badges (with their image links) to every ChatBadges answer.
// Paints with a gradient show as one colour (the brightest stop); Twitch's chat has no gradient text.

FOUNDATION_EXPORT NSNotificationName const TPKSevenTVNativeDidChangeNotification;

BOOL TPKSevenTVNativeEnabled(void);

// How painted names look: full (with the paint's glow), without glow (lighter), or off (Twitch colours).
typedef NS_ENUM(NSInteger, TPKSevenTVPaintStyle) {
    TPKSevenTVPaintStyleFull = 0,
    TPKSevenTVPaintStyleNoGlow = 1,
    TPKSevenTVPaintStyleOff = 2,
};
TPKSevenTVPaintStyle TPKSevenTVNativePaintStyle(void);
void TPKSevenTVNativeSetPaintStyle(TPKSevenTVPaintStyle style);
NSString *TPKSevenTVNativePaintStyleName(TPKSevenTVPaintStyle style);
void TPKSevenTVNativeSetEnabled(BOOL enabled);
void TPKSevenTVNativeSetup(void);

// Chat socket frame (one or more IRC lines) → the same frame with 7TV colours and badges.
// Returns the input unchanged (same object) when there is nothing to change.
id TPKSevenTVNativeChatReceive(id message);

// GraphQL: whether a Twitch request is one whose answer we change (ChatBadges), and the change.
BOOL TPKSevenTVNativeWantsGQLRequest(NSURLRequest *_Nullable request);
NSData *TPKSevenTVNativeTransformGQL(NSData *data, NSURLRequest *_Nullable request);

// Paint of a chatter by login, as JSON for the name adapter (nil when none).
FOUNDATION_EXPORT NSString *_Nullable TPKSevenTVNativePaintJSONForLogin(NSString *login);

FOUNDATION_EXPORT void TPKSevenTVNativeSetNameAdapterActive(BOOL active);

// For self-tests.
NSString *TPKSevenTVNativeTestRewriteLine(NSString *line, NSString *_Nullable hexColor,
                                         NSString *_Nullable badgeID);
NSString *_Nullable TPKSevenTVNativeTestPaintColor(NSDictionary *paintData);

NS_ASSUME_NONNULL_END
