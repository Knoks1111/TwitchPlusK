#import "Emote/tpK-emote-image-transport.h"

#import <ImageIO/ImageIO.h>
#import <UIKit/UIKit.h>
#import <objc/runtime.h>
#import "Adblock/Emote/tpK-adblock-emote-proxy.h"
#import "Core/tpK-core-manager.h"
#include <math.h>
#include <os/lock.h>
#include <stdatomic.h>

static const NSUInteger TPKImageMaximumBytes = 8 * 1024 * 1024;
static const NSUInteger TPKImageMaximumDimension = 4096;
static const NSUInteger TPKImageMaximumConnections = 8;
static NSString *const TPKImageInternalRequestKey = @"TPKEmoteImageTransportInternal";

@class TPKEmoteImageURLProtocol;

static os_unfair_lock tpkStateLock = OS_UNFAIR_LOCK_INIT;
static dispatch_queue_t tpkValidationQueue;
static dispatch_group_t tpkCacheInvalidations;
static NSMutableDictionary<NSNumber *, TPKEmoteImageURLProtocol *> *tpkRequests;
static NSMutableArray<dispatch_block_t> *tpkCacheClearCompletions;
static BOOL tpkClearingCache;
static NSURLSession *tpkInnerSession;
static NSURLSession *tpkPublicSession;
static IMP tpkOriginalSession;
static IMP tpkOriginalDelegateSession;

static NSError *TPKImageError(NSInteger code, NSString *description) {
    return [NSError errorWithDomain:NSURLErrorDomain
                               code:code
                           userInfo:description.length
                               ? @{NSLocalizedDescriptionKey: description}
                               : nil];
}

BOOL TPKEmoteImageProviderURL(NSURL *url) {
    if (![url isKindOfClass:NSURL.class] ||
        ![url.scheme.lowercaseString isEqualToString:@"https"] ||
        !url.host.length || url.user.length || url.password.length || url.port ||
        url.fragment.length || url.absoluteString.length > 2048 || url.path.length > 1024) return NO;

    static NSSet<NSString *> *hosts;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        hosts = [NSSet setWithObjects:
            @"cdn.7tv.app", @"cdn.7tv.io", @"cdn.betterttv.net",
            @"cdn.frankerfacez.com", nil];
    });
    return [hosts containsObject:url.host.lowercaseString];
}

static BOOL TPKPublicImageRequest(NSURLRequest *request) {
    if (!TPKEmoteImageProviderURL(request.URL) ||
        ![request.HTTPMethod.uppercaseString isEqualToString:@"GET"] ||
        request.HTTPBody.length || request.HTTPBodyStream) return NO;
    for (NSString *field in request.allHTTPHeaderFields) {
        NSString *name = field.lowercaseString;
        if ([name isEqualToString:@"authorization"] ||
            [name isEqualToString:@"cookie"] ||
            [name isEqualToString:@"range"]) return NO;
    }
    return YES;
}

BOOL TPKEmoteImageRequestIsInternal(NSURLRequest *request) {
    return request && [NSURLProtocol propertyForKey:TPKImageInternalRequestKey inRequest:request] != nil;
}

static BOOL TPKImageResponse(NSURLResponse *response) {
    if (![response isKindOfClass:NSHTTPURLResponse.class]) return NO;
    NSInteger status = [(NSHTTPURLResponse *)response statusCode];
    if (status < 200 || status >= 300) return NO;
    NSString *mime = response.MIMEType.lowercaseString;
    return !mime.length || [mime hasPrefix:@"image/"];
}

static void TPKLogImageFailure(NSURL *url, BOOL proxy, NSURLResponse *response, NSError *error) {
    if (error.code == NSURLErrorCancelled) return;
    TPKManager *manager = TPKManager.sharedManager;
    if (!manager.logsEnabled || (!manager.logErrors && !manager.logEmoteProxy)) return;
    NSInteger status = [response isKindOfClass:NSHTTPURLResponse.class]
        ? ((NSHTTPURLResponse *)response).statusCode : 0;
    NSString *failure = [NSString stringWithFormat:@"provider=%@ route=%@ HTTP=%ld error=%ld",
        url.host.lowercaseString ?: @"unknown", proxy ? @"proxy" : @"direct", (long)status, (long)error.code];
    static NSString *lastFailure;
    os_unfair_lock_lock(&tpkStateLock);
    BOOL duplicate = [lastFailure isEqualToString:failure];
    if (!duplicate) lastFailure = failure;
    os_unfair_lock_unlock(&tpkStateLock);
    if (duplicate) return;
    [manager log:@"❌ [EmoteProxy] Image failed %@", failure];
}

static BOOL TPKImageDataWithinBounds(NSData *data) {
    if (!data.length || data.length > TPKImageMaximumBytes) return NO;
    CGImageSourceRef source = CGImageSourceCreateWithData((__bridge CFDataRef)data, NULL);
    if (!source) return NO;
    BOOL valid = CGImageSourceGetCount(source) > 0;
    if (valid) {
        NSDictionary *properties = (__bridge_transfer NSDictionary *)CGImageSourceCopyPropertiesAtIndex(source, 0, NULL);
        NSNumber *width = properties[(id)kCGImagePropertyPixelWidth];
        NSNumber *height = properties[(id)kCGImagePropertyPixelHeight];
        valid = width.unsignedIntegerValue > 0 && height.unsignedIntegerValue > 0 &&
            width.unsignedIntegerValue <= TPKImageMaximumDimension &&
            height.unsignedIntegerValue <= TPKImageMaximumDimension;
    }
    CFRelease(source);
    return valid;
}

static NSURLRequest *TPKSanitizedRequest(NSURLRequest *request, NSURL *url) {
    NSMutableURLRequest *copy = [request mutableCopy];
    copy.URL = url;
    copy.HTTPBody = nil;
    copy.HTTPBodyStream = nil;
    [copy setValue:nil forHTTPHeaderField:@"Authorization"];
    [copy setValue:nil forHTTPHeaderField:@"Cookie"];
    [copy setValue:nil forHTTPHeaderField:@"Range"];
    copy.HTTPShouldHandleCookies = NO;
    [NSURLProtocol setProperty:@YES forKey:TPKImageInternalRequestKey inRequest:copy];
    return copy.copy;
}

static NSURLSessionConfiguration *TPKWrappedConfiguration(NSURLSessionConfiguration *configuration) {
    if (!configuration || configuration.identifier.length) return configuration;
    for (Class protocolClass in configuration.protocolClasses) {
        if (protocolClass == NSClassFromString(@"TPKEmoteImageURLProtocol")) return configuration;
    }
    NSURLSessionConfiguration *copy = configuration.copy;
    NSMutableArray *classes = [NSMutableArray arrayWithObject:NSClassFromString(@"TPKEmoteImageURLProtocol")];
    [classes addObjectsFromArray:copy.protocolClasses ?: @[]];
    copy.protocolClasses = classes;
    return copy;
}

@interface TPKEmoteImageURLProtocol : NSURLProtocol {
@public
    os_unfair_lock _lock;
    os_unfair_lock _validationLock;
}
@property (atomic) BOOL stopped;
@property (nonatomic, strong) NSURLSessionDataTask *task;
@property (nonatomic, strong) NSMutableData *receivedData;
@property (nonatomic, strong) NSData *validatedData;
@property (nonatomic, strong) NSURLResponse *response;
@property (nonatomic) BOOL usesProxy;
@property (nonatomic) BOOL finished;
@property (nonatomic) NSInteger imageValidation; // 0 = pending, 1 = valid, -1 = invalid
- (BOOL)validateImageData:(NSData *)data cacheCandidate:(BOOL)cacheCandidate;
- (void)finishWithError:(NSError *)error;
@end

@interface TPKEmoteImageSessionDelegate : NSObject <NSURLSessionDataDelegate>
@property (atomic) BOOL clearingCache;
@end

NSString *TPKChatEmoteIdentifier(NSURL *url, CGSize size) {
    NSString *encoded = [[url.absoluteString dataUsingEncoding:NSUTF8StringEncoding]
        base64EncodedStringWithOptions:0];
    encoded = [[encoded stringByReplacingOccurrencesOfString:@"+" withString:@"-"]
        stringByReplacingOccurrencesOfString:@"/" withString:@"_"];
    CGFloat ratio = size.height > 0 ? size.width / size.height : 1;
    if (!isfinite(ratio) || ratio <= 0) ratio = 1;
    return [NSString stringWithFormat:@"tpk_r%ld_%@",
        (long)lround(MIN(5, MAX(.125, ratio)) * 1000),
        [encoded stringByReplacingOccurrencesOfString:@"=" withString:@""]];
}

NSURLRequest *TPKChatEmotesImageRequest(NSURLRequest *request) {
    NSURL *url = request.URL;
    if (![url.host.lowercaseString isEqualToString:@"static-cdn.jtvnw.net"] ||
        ![request.HTTPMethod.uppercaseString isEqualToString:@"GET"]) return request;
    NSArray<NSString *> *parts = url.pathComponents;
    BOOL nativeRoute = (parts.count == 7 && [parts[2] isEqualToString:@"v2"]) ||
        (parts.count == 5 && [parts[2] isEqualToString:@"v1"]);
    if (!nativeRoute || ![parts[1] isEqualToString:@"emoticons"] ||
        ![parts[3] hasPrefix:@"tpk_"] || parts[3].length > 1400) return request;
    NSString *payload = [parts[3] substringFromIndex:4];
    if ([payload hasPrefix:@"r"]) {
        NSRange separator = [payload rangeOfString:@"_"];
        if (separator.location == NSNotFound) return request;
        NSString *digits = [payload substringWithRange:NSMakeRange(1, separator.location - 1)];
        if (!digits.length || digits.length > 4 ||
            [digits rangeOfCharacterFromSet:NSCharacterSet.decimalDigitCharacterSet.invertedSet].location != NSNotFound ||
            digits.integerValue < 125 || digits.integerValue > 5000) return request;
        payload = [payload substringFromIndex:separator.location + 1];
    }
    NSString *encoded = [payload stringByReplacingOccurrencesOfString:@"-" withString:@"+"];
    encoded = [encoded stringByReplacingOccurrencesOfString:@"_" withString:@"/"];
    while (encoded.length % 4) encoded = [encoded stringByAppendingString:@"="];
    NSData *data = [[NSData alloc] initWithBase64EncodedString:encoded options:0];
    NSString *text = data ? [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] : nil;
    NSURL *image = text ? [NSURL URLWithString:text] : nil;
    if (!TPKEmoteImageProviderURL(image)) return request;
    return [NSURLRequest requestWithURL:image
        cachePolicy:request.cachePolicy timeoutInterval:request.timeoutInterval];
}

static NSURLSession *TPKInnerSession(void);

@implementation TPKEmoteImageURLProtocol

+ (BOOL)canInitWithRequest:(NSURLRequest *)request {
    return !TPKEmoteImageRequestIsInternal(request) && TPKPublicImageRequest(request);
}

+ (NSURLRequest *)canonicalRequestForRequest:(NSURLRequest *)request {
    return request;
}

- (instancetype)initWithRequest:(NSURLRequest *)request
                 cachedResponse:(NSCachedURLResponse *)cachedResponse
                         client:(id<NSURLProtocolClient>)client {
    if ((self = [super initWithRequest:request cachedResponse:cachedResponse client:client])) {
        _lock = OS_UNFAIR_LOCK_INIT;
        _validationLock = OS_UNFAIR_LOCK_INIT;
    }
    return self;
}

- (void)startLoading {
    if (self.stopped) return;
    NSURLRequest *request = self.request;
    NSURL *url = TPKEmoteProxyRewriteURL(request.URL) ?: request.URL;
    self.usesProxy = ![url isEqual:request.URL];
    NSURLRequest *sanitized = TPKSanitizedRequest(request, url);

    os_unfair_lock_lock(&tpkStateLock);
    if (self.stopped || self.task || self.finished) {
        os_unfair_lock_unlock(&tpkStateLock);
        return;
    }
    if (tpkClearingCache) {
        os_unfair_lock_unlock(&tpkStateLock);
        [self finishWithError:TPKImageError(NSURLErrorCancelled, nil)];
        return;
    }
    NSURLSessionDataTask *task = [TPKInnerSession() dataTaskWithRequest:sanitized];
    if (!task) {
        os_unfair_lock_unlock(&tpkStateLock);
        [self finishWithError:TPKImageError(NSURLErrorCannotLoadFromNetwork, nil)];
        return;
    }
    os_unfair_lock_lock(&_lock);
    self.task = task;
    os_unfair_lock_unlock(&_lock);
    tpkRequests[@(task.taskIdentifier)] = self;
    os_unfair_lock_unlock(&tpkStateLock);
    [task resume];
}

- (void)stopLoading {
    self.stopped = YES;
    os_unfair_lock_lock(&tpkStateLock);
    os_unfair_lock_lock(&_lock);
    NSURLSessionDataTask *task = self.task;
    if (task && tpkRequests[@(task.taskIdentifier)] == self)
        [tpkRequests removeObjectForKey:@(task.taskIdentifier)];
    self.task = nil;
    self.finished = YES;
    self.receivedData = nil;
    self.validatedData = nil;
    self.response = nil;
    os_unfair_lock_unlock(&_lock);
    os_unfair_lock_unlock(&tpkStateLock);
    [task cancel];
}

- (BOOL)validateImageData:(NSData *)data cacheCandidate:(BOOL)cacheCandidate {
    os_unfair_lock_lock(&_validationLock);
    os_unfair_lock_lock(&_lock);
    NSInteger existing = self.imageValidation;
    if (existing > 0 && cacheCandidate && !self.validatedData && !self.finished && !self.stopped)
        self.validatedData = data;
    os_unfair_lock_unlock(&_lock);
    if (existing) {
        os_unfair_lock_unlock(&_validationLock);
        return existing > 0;
    }

    BOOL valid = TPKImageDataWithinBounds(data);
    os_unfair_lock_lock(&_lock);
    if (!self.imageValidation) {
        self.imageValidation = valid ? 1 : -1;
        if (valid && cacheCandidate && !self.finished && !self.stopped)
            self.validatedData = data;
    }
    BOOL result = self.imageValidation > 0;
    os_unfair_lock_unlock(&_lock);
    os_unfair_lock_unlock(&_validationLock);
    return result;
}

- (void)finishWithError:(NSError *)error {
    os_unfair_lock_lock(&tpkStateLock);
    os_unfair_lock_lock(&_lock);
    if (self.finished) {
        os_unfair_lock_unlock(&_lock);
        os_unfair_lock_unlock(&tpkStateLock);
        return;
    }
    self.finished = YES;
    if (self.task && tpkRequests[@(self.task.taskIdentifier)] == self)
        [tpkRequests removeObjectForKey:@(self.task.taskIdentifier)];
    self.task = nil;
    NSData *data = self.validatedData ?: self.receivedData;
    NSURLResponse *response = self.response;
    self.receivedData = nil;
    self.validatedData = nil;
    self.response = nil;
    os_unfair_lock_unlock(&_lock);
    os_unfair_lock_unlock(&tpkStateLock);
    if (self.stopped) return;

    id<NSURLProtocolClient> client = self.client;
    if (error) {
        TPKLogImageFailure(self.request.URL, self.usesProxy, response, error);
        [client URLProtocol:self didFailWithError:error];
    } else {
        [client URLProtocol:self didReceiveResponse:response cacheStoragePolicy:NSURLCacheStorageNotAllowed];
        if (!self.stopped) [client URLProtocol:self didLoadData:data];
        if (!self.stopped) [client URLProtocolDidFinishLoading:self];
    }
}

@end

static TPKEmoteImageURLProtocol *TPKRequestForTask(NSURLSession *session, NSURLSessionTask *task) {
    os_unfair_lock_lock(&tpkStateLock);
    TPKEmoteImageURLProtocol *request = (session == tpkInnerSession)
        ? tpkRequests[@(task.taskIdentifier)] : nil;
    os_unfair_lock_unlock(&tpkStateLock);
    if (!request || request.stopped) return nil;
    os_unfair_lock_lock(&request->_lock);
    BOOL valid = request.task == task && !request.finished;
    os_unfair_lock_unlock(&request->_lock);
    return valid ? request : nil;
}

@implementation TPKEmoteImageSessionDelegate

- (void)URLSession:(NSURLSession *)session dataTask:(NSURLSessionDataTask *)task
    didReceiveResponse:(NSURLResponse *)response
    completionHandler:(void (^)(NSURLSessionResponseDisposition))completionHandler {
    TPKEmoteImageURLProtocol *request = TPKRequestForTask(session, task);
    if (!request) {
        completionHandler(NSURLSessionResponseCancel);
        return;
    }
    os_unfair_lock_lock(&request->_lock);
    BOOL active = !request.finished && !request.stopped;
    if (active) request.response = response;
    os_unfair_lock_unlock(&request->_lock);
    if (!active) {
        completionHandler(NSURLSessionResponseCancel);
        return;
    }
    BOOL tooLarge = response.expectedContentLength > (long long)TPKImageMaximumBytes;
    if (tooLarge || !TPKImageResponse(response)) {
        completionHandler(NSURLSessionResponseCancel);
        [request finishWithError:tooLarge
            ? TPKImageError(NSURLErrorDataLengthExceedsMaximum, @"Emote image is too large")
            : TPKImageError(NSURLErrorBadServerResponse, @"Provider returned a non-image response")];
        return;
    }
    completionHandler(NSURLSessionResponseAllow);
}

- (void)URLSession:(NSURLSession *)session dataTask:(NSURLSessionDataTask *)task
    didReceiveData:(NSData *)data {
    TPKEmoteImageURLProtocol *request = TPKRequestForTask(session, task);
    if (!request || !data.length) return;
    os_unfair_lock_lock(&request->_lock);
    if (request.finished || request.stopped) {
        os_unfair_lock_unlock(&request->_lock);
        return;
    }
    BOOL overflow = data.length > TPKImageMaximumBytes - request.receivedData.length;
    if (!overflow) {
        if (!request.receivedData) request.receivedData = [NSMutableData data];
        [request.receivedData appendData:data];
    }
    os_unfair_lock_unlock(&request->_lock);
    if (overflow) {
        [task cancel];
        [request finishWithError:TPKImageError(NSURLErrorDataLengthExceedsMaximum, @"Emote image is too large")];
    }
}

- (void)URLSession:(NSURLSession *)session dataTask:(NSURLSessionDataTask *)task
    willCacheResponse:(NSCachedURLResponse *)proposedResponse
    completionHandler:(void (^)(NSCachedURLResponse *))completionHandler {
    TPKEmoteImageURLProtocol *request = TPKRequestForTask(session, task);
    NSData *data = proposedResponse.data;
    if (!request || !TPKImageResponse(proposedResponse.response)) {
        completionHandler(nil);
        return;
    }
    os_unfair_lock_lock(&request->_lock);
    BOOL ready = !request.finished && !request.stopped && request.response &&
        data.length == request.receivedData.length;
    os_unfair_lock_unlock(&request->_lock);
    if (!ready) {
        completionHandler(nil);
        return;
    }
    // Validate ImageIO off the session delegate queue; deliver the exact validated NSData.
    dispatch_async(tpkValidationQueue, ^{
        BOOL valid = !request.stopped && [request validateImageData:data cacheCandidate:YES];
        completionHandler(valid ? proposedResponse : nil);
    });
}

- (void)URLSession:(NSURLSession *)session task:(NSURLSessionTask *)task
    didCompleteWithError:(NSError *)error {
    TPKEmoteImageURLProtocol *request = TPKRequestForTask(session, task);
    if (!request) return;
    if (error) {
        [request finishWithError:error];
        return;
    }
    os_unfair_lock_lock(&request->_lock);
    BOOL hasResponse = request.response != nil;
    NSInteger validation = request.imageValidation;
    NSData *data = validation ? nil : (request.validatedData ?: [request.receivedData copy]);
    os_unfair_lock_unlock(&request->_lock);
    if (!hasResponse) {
        [request finishWithError:TPKImageError(NSURLErrorBadServerResponse, @"Provider returned invalid image data")];
        return;
    }
    if (validation) {
        [request finishWithError:(validation > 0
            ? nil : TPKImageError(NSURLErrorBadServerResponse, @"Provider returned invalid image data"))];
        return;
    }
    dispatch_async(tpkValidationQueue, ^{
        if (request.stopped) return;
        BOOL valid = [request validateImageData:data cacheCandidate:NO];
        [request finishWithError:(valid
            ? nil : TPKImageError(NSURLErrorBadServerResponse, @"Provider returned invalid image data"))];
    });
}

- (void)URLSession:(NSURLSession *)session didBecomeInvalidWithError:(NSError *)error {
    if (self.clearingCache) dispatch_group_leave(tpkCacheInvalidations);
}

@end

static NSURLSession *TPKInnerSession(void) {
    if (tpkInnerSession) return tpkInnerSession;
    NSURLSessionConfiguration *configuration = NSURLSessionConfiguration.defaultSessionConfiguration;
    configuration.protocolClasses = @[];
    configuration.URLCache = [TPKURLProtocol sharedEmoteCache];
    configuration.requestCachePolicy = NSURLRequestUseProtocolCachePolicy;
    configuration.HTTPMaximumConnectionsPerHost = TPKImageMaximumConnections;
    configuration.timeoutIntervalForRequest = 15.0;
    configuration.timeoutIntervalForResource = 30.0;
    configuration.HTTPCookieStorage = nil;
    configuration.HTTPShouldSetCookies = NO;
    configuration.URLCredentialStorage = nil;
    // Keep delegate callbacks serial per session so chunk order is preserved;
    // ImageIO validation and preview decoding run concurrently on tpkValidationQueue.
    NSOperationQueue *delegateQueue = [NSOperationQueue new];
    delegateQueue.maxConcurrentOperationCount = 1;
    delegateQueue.qualityOfService = NSQualityOfServiceUserInitiated;
    tpkInnerSession = ((NSURLSession *(*)(id, SEL, NSURLSessionConfiguration *, id, NSOperationQueue *))tpkOriginalDelegateSession)
        (NSURLSession.class, @selector(sessionWithConfiguration:delegate:delegateQueue:), configuration,
         [TPKEmoteImageSessionDelegate new], delegateQueue);
    return tpkInnerSession;
}

static NSURLSession *TPKWrappedSession(id cls, SEL selector,
                                      NSURLSessionConfiguration *configuration) {
    NSURLSessionConfiguration *wrapped = TPKWrappedConfiguration(configuration);
    return ((NSURLSession *(*)(id, SEL, NSURLSessionConfiguration *))tpkOriginalSession)
        (cls, selector, wrapped);
}

static NSURLSession *TPKWrappedDelegateSession(id cls, SEL selector,
                                              NSURLSessionConfiguration *configuration,
                                              id delegate,
                                              NSOperationQueue *queue) {
    NSURLSessionConfiguration *wrapped = TPKWrappedConfiguration(configuration);
    return ((NSURLSession *(*)(id, SEL, NSURLSessionConfiguration *, id, NSOperationQueue *))tpkOriginalDelegateSession)
        (cls, selector, wrapped, delegate, queue);
}

void TPKEmoteImageTransportSetup(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        tpkValidationQueue = dispatch_queue_create("tpk.emote-image-validation.rewrite", DISPATCH_QUEUE_CONCURRENT);
        tpkRequests = [NSMutableDictionary dictionary];
        tpkCacheClearCompletions = [NSMutableArray array];
        tpkCacheInvalidations = dispatch_group_create();
        Method plain = class_getClassMethod(NSURLSession.class, @selector(sessionWithConfiguration:));
        Method delegate = class_getClassMethod(NSURLSession.class,
                                               @selector(sessionWithConfiguration:delegate:delegateQueue:));
        tpkOriginalSession = method_getImplementation(plain);
        tpkOriginalDelegateSession = method_getImplementation(delegate);
        method_setImplementation(plain, (IMP)TPKWrappedSession);
        method_setImplementation(delegate, (IMP)TPKWrappedDelegateSession);
    });
}

NSURLSession *TPKEmoteImageSession(void) {
    TPKEmoteImageTransportSetup();
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSURLSessionConfiguration *configuration = NSURLSessionConfiguration.defaultSessionConfiguration;
        configuration.requestCachePolicy = NSURLRequestUseProtocolCachePolicy;
        tpkPublicSession = [NSURLSession sessionWithConfiguration:configuration];
    });
    return tpkPublicSession;
}

#pragma mark - Settings previews

typedef void (^TPKPreviewCompletion)(UIImage *image);

static NSCache<NSURL *, UIImage *> *PreviewImages;
static NSMutableSet<NSURLSessionDataTask *> *PreviewTasks;
static _Atomic(NSUInteger) PreviewGeneration;

static dispatch_queue_t PreviewQueue(void) {
    static dispatch_queue_t queue;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        queue = dispatch_queue_create("tpk.emote-previews", DISPATCH_QUEUE_SERIAL);
        PreviewImages = [NSCache new];
        PreviewImages.totalCostLimit = 12 * 1024 * 1024;
        PreviewTasks = [NSMutableSet set];
    });
    return queue;
}

static UIImage *DecodePreview(NSData *data) {
    if (!data.length) return nil;
    CGImageSourceRef source = CGImageSourceCreateWithData((__bridge CFDataRef)data, NULL);
    if (!source) return nil;
    NSDictionary *options = @{
        (__bridge NSString *)kCGImageSourceCreateThumbnailFromImageAlways: @YES,
        (__bridge NSString *)kCGImageSourceCreateThumbnailWithTransform: @YES,
        (__bridge NSString *)kCGImageSourceThumbnailMaxPixelSize: @256,
        (__bridge NSString *)kCGImageSourceShouldCacheImmediately: @YES,
    };
    CGImageRef frame = CGImageSourceCreateThumbnailAtIndex(source, 0, (__bridge CFDictionaryRef)options);
    CFRelease(source);
    if (!frame) return nil;
    UIImage *image = [UIImage imageWithCGImage:frame];
    CGImageRelease(frame);
    return image;
}

static void DeliverPreview(UIImage *image, NSUInteger generation, TPKPreviewCompletion completion) {
    dispatch_async(dispatch_get_main_queue(), ^{
        completion(generation == atomic_load(&PreviewGeneration) ? image : nil);
    });
}

void TPKLoadEmotePreview(NSURL *url, TPKPreviewCompletion completion) {
    if (!completion) return;
    if (!TPKEmoteImageProviderURL(url)) {
        dispatch_async(dispatch_get_main_queue(), ^{ completion(nil); });
        return;
    }
    NSUInteger generation = atomic_load(&PreviewGeneration);
    UIImage *cached = [PreviewImages objectForKey:url];
    if (cached) {
        DeliverPreview(cached, generation, completion);
        return;
    }
    dispatch_queue_t queue = PreviewQueue();
    dispatch_async(queue, ^{
        NSUInteger activeGeneration = atomic_load(&PreviewGeneration);
        UIImage *hit = [PreviewImages objectForKey:url];
        if (hit) {
            DeliverPreview(hit, activeGeneration, completion);
            return;
        }
        __block __weak NSURLSessionDataTask *weakTask;
        NSURLSessionDataTask *task = [TPKEmoteImageSession() dataTaskWithURL:url
            completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
                BOOL ok = !error && TPKImageResponse(response) && data.length <= TPKImageMaximumBytes;
                dispatch_async(tpkValidationQueue, ^{
                    UIImage *image = (ok && activeGeneration == atomic_load(&PreviewGeneration))
                        ? DecodePreview(data) : nil;
                    dispatch_async(queue, ^{
                        if (activeGeneration == atomic_load(&PreviewGeneration) && image.CGImage) {
                            size_t cost = CGImageGetBytesPerRow(image.CGImage) * CGImageGetHeight(image.CGImage);
                            [PreviewImages setObject:image forKey:url cost:cost];
                        }
                        NSURLSessionDataTask *completed = weakTask;
                        if (completed) [PreviewTasks removeObject:completed];
                        DeliverPreview(image, activeGeneration, completion);
                    });
                });
            }];
        if (task) {
            weakTask = task;
            [PreviewTasks addObject:task];
            [task resume];
        } else {
            DeliverPreview(nil, activeGeneration, completion);
        }
    });
}

static void TPKClearEmotePreviews(void) {
    dispatch_sync(PreviewQueue(), ^{
        atomic_fetch_add(&PreviewGeneration, 1);
        for (NSURLSessionDataTask *task in PreviewTasks) [task cancel];
        [PreviewTasks removeAllObjects];
        [PreviewImages removeAllObjects];
    });
}

static void CancelImageTransfers(dispatch_block_t completion) {
    TPKEmoteImageTransportSetup();
    os_unfair_lock_lock(&tpkStateLock);
    if (completion) [tpkCacheClearCompletions addObject:[completion copy]];
    if (tpkClearingCache) {
        os_unfair_lock_unlock(&tpkStateLock);
        return;
    }
    tpkClearingCache = YES;
    NSURLSession *session = tpkInnerSession;
    tpkInnerSession = nil;
    NSArray<TPKEmoteImageURLProtocol *> *active = tpkRequests.allValues.copy;
    [tpkRequests removeAllObjects];
    os_unfair_lock_unlock(&tpkStateLock);

    if (session) {
        ((TPKEmoteImageSessionDelegate *)session.delegate).clearingCache = YES;
        dispatch_group_enter(tpkCacheInvalidations);
        [session invalidateAndCancel];
    }
    NSError *cancelled = TPKImageError(NSURLErrorCancelled, nil);
    for (TPKEmoteImageURLProtocol *request in active)
        [request finishWithError:cancelled];
    dispatch_group_notify(tpkCacheInvalidations, tpkValidationQueue, ^{
        [[TPKURLProtocol sharedEmoteCache] removeAllCachedResponses];
        os_unfair_lock_lock(&tpkStateLock);
        NSArray<dispatch_block_t> *completions = [tpkCacheClearCompletions copy];
        [tpkCacheClearCompletions removeAllObjects];
        tpkClearingCache = NO;
        os_unfair_lock_unlock(&tpkStateLock);
        for (dispatch_block_t callback in completions) callback();
    });
}

@implementation TPKURLProtocol

+ (NSURLCache *)sharedEmoteCache {
    static NSURLCache *cache;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
        for (NSString *key in @[@"tpk_cached_emote_urls", @"tpk_cached_emote_identities", @"tpk_cached_emote_ids"])
            if ([defaults objectForKey:key]) [defaults removeObjectForKey:key];
        // NSURLCache owns the response bytes; the preview cache holds decoded thumbnails.
        cache = [[NSURLCache alloc] initWithMemoryCapacity:24 * 1024 * 1024
                                             diskCapacity:384 * 1024 * 1024
                                                 diskPath:@"tpk_cdn_cache"];
    });
    return cache;
}

+ (void)clearAllEmoteCachesWithCompletion:(dispatch_block_t)completion {
    TPKClearEmotePreviews();
    CancelImageTransfers(^{
        if (completion) dispatch_async(dispatch_get_main_queue(), completion);
    });
}

@end
