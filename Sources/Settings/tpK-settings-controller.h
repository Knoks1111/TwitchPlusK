// TwitchPlusK settings pages and native Twitch integration.

#import <UIKit/UIKit.h>

FOUNDATION_EXPORT UIColor *TPKAccent(void);

@interface TPKSettingsPage : UITableViewController
@end

// Main settings page.
@interface TPKSettingsController : TPKSettingsPage

// YES when presented modally; controls the navigation-bar close button.
@property (nonatomic, assign) BOOL openedAsModal;

// Installs the settings section in native Twitch settings.
+ (void)installTwitchSettingsIntegration;

@end
