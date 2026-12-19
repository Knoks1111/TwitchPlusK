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
void TPKChatHighlightsInstallApollo(Class transport);
BOOL TPKShouldHideHypeTrainFrame(NSString *frame);
BOOL TPKChatResponseReceive(NSURLSessionDataTask *task, NSData *data, BOOL pickerOnly, void (^flush)(NSData *));
BOOL TPKChatResponseComplete(NSURLSession *session, NSURLSessionTask *task, NSError *error, BOOL pickerOnly,
                             void (^deliver)(NSData *), dispatch_block_t completion);
