#import <Foundation/Foundation.h>
#import <CoreGraphics/CoreGraphics.h>

@class UIImage;

NS_ASSUME_NONNULL_BEGIN

/// Installs the provider-image URL protocol and its shared URL cache.
FOUNDATION_EXPORT void TPKEmoteImageTransportSetup(void);
/// Public image session using the provider protocol. The inner session bypasses it.
FOUNDATION_EXPORT NSURLSession *TPKEmoteImageSession(void);
FOUNDATION_EXPORT BOOL TPKEmoteImageProviderURL(NSURL * _Nullable url);
/// Returns YES for the request used by the private cache session.  Runtime
/// request hooks must leave this request untouched to avoid a second proxy,
/// credential capture, or URL rewrite pass.
FOUNDATION_EXPORT BOOL TPKEmoteImageRequestIsInternal(NSURLRequest * _Nullable request);
/// Synthetic IDs used by the native Twitch image route. Keeping their codec
/// next to transport makes the redirect identical in chat, VOD and picker.
FOUNDATION_EXPORT NSString *TPKChatEmoteIdentifier(NSURL *url, CGSize size);
FOUNDATION_EXPORT NSURLRequest *TPKChatEmotesImageRequest(NSURLRequest *request);
FOUNDATION_EXPORT void TPKLoadEmotePreview(NSURL *url, void (^completion)(UIImage * _Nullable image));

@interface TPKURLProtocol : NSObject
+ (NSURLCache *)sharedEmoteCache;
+ (void)clearAllEmoteCachesWithCompletion:(nullable dispatch_block_t)completion;
@end

NS_ASSUME_NONNULL_END
