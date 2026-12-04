#import "Core/tpK-json.h"

id TPKJSONAs(id value, Class cls) {
    return [value isKindOfClass:cls] ? value : nil;
}

NSString *TPKJSONString(id value) {
    if ([value isKindOfClass:NSString.class]) return value;
    if ([value isKindOfClass:NSNumber.class]) return [value stringValue];
    return @"";
}

BOOL TPKDataContains(NSData *data, const char *needle) {
    size_t length = strlen(needle);
    if (!length || data.length < length) return NO;
    return memmem(data.bytes, data.length, needle, length) != NULL;
}
