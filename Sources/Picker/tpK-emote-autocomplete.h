#import <Foundation/Foundation.h>

typedef NS_ENUM(NSInteger, TPKEmoteAutocompleteMode) {
    TPKEmoteAutocompleteModeOff = 0,
    TPKEmoteAutocompleteModeColon,
    TPKEmoteAutocompleteModeAlways,
};

void TPKEmoteAutocompleteSetup(void);
TPKEmoteAutocompleteMode TPKEmoteAutocompleteCurrentMode(void);
void TPKEmoteAutocompleteSetMode(TPKEmoteAutocompleteMode mode);
