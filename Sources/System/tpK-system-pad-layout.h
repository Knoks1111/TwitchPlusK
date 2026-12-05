#import <UIKit/UIKit.h>

void TPKPadLayoutSetup(void);
// Twitch keeps search, channel pages and similar screens in a centred column (the "readable" width) on
// iPad. When on, those screens use the full width instead. Takes effect for screens opened afterwards.
BOOL TPKPadFullWidthPagesEnabled(void);
void TPKPadSetFullWidthPages(BOOL enabled);
