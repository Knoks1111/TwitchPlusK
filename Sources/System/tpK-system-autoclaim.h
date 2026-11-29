#import <Foundation/Foundation.h>

void TPKAutoClaimObserveRequest(NSURLRequest *request);
void TPKAutoClaimObserveResponse(NSURLRequest *request, NSData *data);
void TPKAutoClaimReceiveData(NSURLSessionDataTask *task, NSData *data);
void TPKAutoClaimCompleteTask(NSURLSessionTask *task, NSError *error);
void TPKAutoClaimObserveFrame(NSString *frame);
