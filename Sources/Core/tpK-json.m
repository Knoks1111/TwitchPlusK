#import "Core/tpK-json.h"

id TPKJSONAs(id value, Class cls) {
    return [value isKindOfClass:cls] ? value : nil;
}

NSString *TPKJSONString(id value) {
    if ([value isKindOfClass:NSString.class]) return value;
    if ([value isKindOfClass:NSNumber.class]) return [value stringValue];
    return @"";
}

long long TPKJSONLongLong(id value) {
    return [value respondsToSelector:@selector(longLongValue)] ? [value longLongValue] : 0;
}

NSDate *TPKJSONDate(id value) {
    NSString *string = TPKJSONAs(value, NSString.class);
    if (!string.length) return nil;
    static NSISO8601DateFormatter *plain, *fractional;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        plain = [NSISO8601DateFormatter new];
        fractional = [NSISO8601DateFormatter new];
        fractional.formatOptions = NSISO8601DateFormatWithInternetDateTime | NSISO8601DateFormatWithFractionalSeconds;
    });
    return [fractional dateFromString:string] ?: [plain dateFromString:string];
}

BOOL TPKDataContains(NSData *data, const char *needle) {
    size_t length = strlen(needle);
    if (!length || data.length < length) return NO;
    return memmem(data.bytes, data.length, needle, length) != NULL;
}
