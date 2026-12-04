#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

void TPKGQLNoteRequestBody(NSData *_Nullable body);

NSString *_Nullable TPKGQLLearnedHash(NSString *operationName);

NSDictionary<NSString *, NSString *> *_Nullable TPKGQLLearnedOperationContaining(NSString *fragment);

NSUInteger TPKGQLLearnedOperationCount(void);

NSArray<NSString *> *TPKGQLLearnedOperationNamesContaining(NSString *fragment);

NS_ASSUME_NONNULL_END
