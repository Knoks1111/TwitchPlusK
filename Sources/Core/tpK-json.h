#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

id _Nullable TPKJSONAs(id _Nullable value, Class cls);
NSString *TPKJSONString(id _Nullable value);
long long TPKJSONLongLong(id _Nullable value);
NSDate *_Nullable TPKJSONDate(id _Nullable value);
BOOL TPKDataContains(NSData *data, const char *needle);

NS_ASSUME_NONNULL_END
