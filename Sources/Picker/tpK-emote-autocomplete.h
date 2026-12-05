#import <Foundation/Foundation.h>

// Typing ":bu" in the chat box shows matching emotes (7TV, BTTV, FFZ, Twitch) in a strip above it;
// tapping one replaces ":bu" with the emote name.
void TPKEmoteAutocompleteSetup(void);
BOOL TPKEmoteAutocompleteEnabled(void);
void TPKEmoteAutocompleteSetEnabled(BOOL enabled);
