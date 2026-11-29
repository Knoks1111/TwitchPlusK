#import <Foundation/Foundation.h>


typedef NS_ENUM(NSInteger, TPKChatHighlight) {
    TPKChatHighlightPinned,
    TPKChatHighlightHypeTrain,
    TPKChatHighlightPrediction,
    TPKChatHighlightPoll,
    TPKChatHighlightGoal,
    TPKChatHighlightDrops,
    TPKChatHighlightCount,
};

BOOL TPKChatHighlightSetting(TPKChatHighlight option);
void TPKSetChatHighlightSetting(TPKChatHighlight option, BOOL enabled);
void TPKChatHighlightsSetup(void);
BOOL TPKShouldHideHypeTrainFrame(NSString *frame);
