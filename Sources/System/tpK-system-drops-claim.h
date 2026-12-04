#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

BOOL TPKDropsAutoClaimEnabled(void);
void TPKDropsAutoClaimSetEnabled(BOOL enabled);
void TPKDropsAutoClaimSetup(void);
void TPKDropsNoteGQLRequest(NSURLRequest *request);
void TPKDropsInspectGQLResponse(NSData *data);
void TPKDropsInspectWebSocketText(NSString *text);
NSArray<NSString *> *TPKDropsTestClaimableIDs(NSData *data);

NS_ASSUME_NONNULL_END
