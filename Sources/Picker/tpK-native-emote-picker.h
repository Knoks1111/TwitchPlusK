#import <Foundation/Foundation.h>

@class TPKChannelContext;

NS_ASSUME_NONNULL_BEGIN

FOUNDATION_EXPORT NSString *const TPKEmoteProviderSettingsDidChangeNotification;

@interface TPKEmoteProviderSettings : NSObject
+ (BOOL)mixedPickerEnabled;
+ (void)setMixedPickerEnabled:(BOOL)enabled;
+ (BOOL)moveNativeRecents;
+ (void)setMoveNativeRecents:(BOOL)enabled;
@end

NS_ASSUME_NONNULL_END

#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wnullability-completeness"
FOUNDATION_EXPORT BOOL TPKNativePickerEnabled(void);
BOOL TPKNativePickerRequestMatches(NSURLRequest *request);
BOOL TPKNativePickerOperationMatches(id operation);
BOOL TPKNativePickerFill(NSMutableDictionary *result, id operation, TPKChannelContext *context);
BOOL TPKNativePickerWaitsForCatalog(NSArray *operations, TPKChannelContext *context);
BOOL TPKNativePickerDeferCatalogWait(NSArray *operations, TPKChannelContext *context,
                                     NSOperationQueue *queue, dispatch_block_t finish);
NSData *TPKNativePickerTransform(NSData *data, NSURLRequest *request, TPKChannelContext *context);
FOUNDATION_EXPORT const char *TPKNativePickerSectionsScript(void);
FOUNDATION_EXPORT NSArray<NSString *> *TPKNativePickerCatalogAction(NSArray<NSString *> *ids, NSString *action, NSString *value);
FOUNDATION_EXPORT void TPKNativePickerPrompt(NSString *query, void (^reply)(NSString *));
#pragma clang diagnostic pop
