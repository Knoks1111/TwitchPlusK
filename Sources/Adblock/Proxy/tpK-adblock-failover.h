#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

// When a stream gets stuck behind an ad-block proxy, that proxy is skipped for a while:
// the next default proxy is used instead, and if none is left, streams load without a proxy.

// The proxy list to actually use, with skipped proxies left out.
NSArray<NSString *> *TPKAdblockFailoverFilter(NSArray<NSString *> *addresses, BOOL customList);
// Skips this proxy host (15 min, or a day if it failed again within a day). Returns the host now in use (nil = no proxy).
NSString *_Nullable TPKAdblockFailoverSkipHost(NSString *host);
NSString *_Nullable TPKAdblockFailoverCurrentHost(void);
// Tests every proxy at launch (and when the app returns after 30 min) and prefers the fastest working one.
void TPKAdblockProbeSetup(void);

NS_ASSUME_NONNULL_END
