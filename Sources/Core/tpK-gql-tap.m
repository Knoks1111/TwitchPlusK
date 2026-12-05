#import "Core/tpK-gql-tap.h"
#import "Core/tpK-gql-operations.h"
#import "System/tpK-system-drops-claim.h"
#import "System/tpK-system-account-switcher.h"
#import <objc/runtime.h>

// Parts of the app (React Native screens, the Kotlin chat module) read GraphQL through
// NSURLSession delegates instead of completion handlers, which the request hooks never see.
// Taps the delegate callbacks of every session to collect full gql.twitch.tv responses.

static char kTPKTapBufferKey;
static NSString *const kTPKTapInsideKey = @"tpk.gqltap.inside";
static const NSUInteger kTPKTapMaxBytes = 4 * 1024 * 1024;

static BOOL tpk_tapIsGQL(NSURLSessionTask *task) {
    NSURL *url = task.originalRequest.URL ?: task.currentRequest.URL;
    return [url.host caseInsensitiveCompare:@"gql.twitch.tv"] == NSOrderedSame;
}

static void tpk_tapAppend(NSURLSessionTask *task, NSData *data) {
    if (!data.length || !tpk_tapIsGQL(task)) return;
    NSMutableData *buffer = objc_getAssociatedObject(task, &kTPKTapBufferKey);
    if (!buffer) {
        buffer = [NSMutableData data];
        objc_setAssociatedObject(task, &kTPKTapBufferKey, buffer, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    if (buffer.length + data.length <= kTPKTapMaxBytes) [buffer appendData:data];
}

static void tpk_tapFinish(NSURLSessionTask *task, NSError *error) {
    NSMutableData *buffer = objc_getAssociatedObject(task, &kTPKTapBufferKey);
    if (!buffer) return;
    objc_setAssociatedObject(task, &kTPKTapBufferKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    if (error || buffer.length < 30) return;
    NSData *response = [buffer copy];
    NSData *requestBody = task.originalRequest.HTTPBody;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        TPKDropsInspectGQLResponse(response);
        TPKAccountsInspectGQLRequest(requestBody);
        TPKAccountsInspectGQLResponse(response);
    });
}

// Nested taps (a subclass and its superclass both tapped) must only record once.
static BOOL tpk_tapEnter(void) {
    NSMutableDictionary *thread = NSThread.currentThread.threadDictionary;
    if ([thread[kTPKTapInsideKey] boolValue]) return NO;
    thread[kTPKTapInsideKey] = @YES;
    return YES;
}

static void tpk_tapLeave(void) {
    [NSThread.currentThread.threadDictionary removeObjectForKey:kTPKTapInsideKey];
}

static void tpk_tapInstall(Class cls, SEL selector, IMP replacement, const char *defaultTypes) {
    Method method = class_getInstanceMethod(cls, selector);
    const char *types = method ? method_getTypeEncoding(method) : defaultTypes;
    if (!class_addMethod(cls, selector, replacement, types)) method_setImplementation(method, replacement);
}

static void tpk_tapDelegateClass(Class cls) {
    if (!cls) return;
    static NSMutableSet<NSString *> *tapped;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ tapped = [NSMutableSet set]; });
    SEL receive = @selector(URLSession:dataTask:didReceiveData:);
    if (![cls instancesRespondToSelector:receive]) return;
    @synchronized (tapped) {
        NSString *name = NSStringFromClass(cls);
        if ([tapped containsObject:name]) return;
        [tapped addObject:name];
    }
    IMP originalReceive = method_getImplementation(class_getInstanceMethod(cls, receive));
    IMP newReceive = imp_implementationWithBlock(^(id delegate, NSURLSession *session, NSURLSessionDataTask *task, NSData *data) {
        BOOL outer = tpk_tapEnter();
        ((void (*)(id, SEL, id, id, id))originalReceive)(delegate, receive, session, task, data);
        if (outer) { tpk_tapLeave(); tpk_tapAppend(task, data); }
    });
    tpk_tapInstall(cls, receive, newReceive, "v@:@@@");

    SEL complete = @selector(URLSession:task:didCompleteWithError:);
    Method completeMethod = class_getInstanceMethod(cls, complete);
    IMP originalComplete = completeMethod ? method_getImplementation(completeMethod) : NULL;
    IMP newComplete = imp_implementationWithBlock(^(id delegate, NSURLSession *session, NSURLSessionTask *task, NSError *error) {
        BOOL outer = tpk_tapEnter();
        if (originalComplete) ((void (*)(id, SEL, id, id, id))originalComplete)(delegate, complete, session, task, error);
        if (outer) { tpk_tapLeave(); tpk_tapFinish(task, error); }
    });
    tpk_tapInstall(cls, complete, newComplete, "v@:@@@");
}

static IMP s_originalSessionFactory;

static NSURLSession *tpk_sessionWithConfiguration(id self, SEL _cmd, NSURLSessionConfiguration *configuration,
                                                  id delegate, NSOperationQueue *queue) {
    // Tap before the session exists: sessions may cache which delegate methods are implemented.
    if (delegate) tpk_tapDelegateClass(object_getClass(delegate));
    return ((NSURLSession *(*)(id, SEL, id, id, id))s_originalSessionFactory)(self, _cmd, configuration, delegate, queue);
}

void TPKGQLTapSetup(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        Method factory = class_getClassMethod(NSURLSession.class,
                                              @selector(sessionWithConfiguration:delegate:delegateQueue:));
        if (factory) s_originalSessionFactory = method_setImplementation(factory, (IMP)tpk_sessionWithConfiguration);
    });
}
