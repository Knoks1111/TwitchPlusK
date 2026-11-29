// TwitchPlusK settings pages and native Twitch integration.

#import <UIKit/UIKit.h>

FOUNDATION_EXPORT UIColor *TPKAccent(void);

@interface TPKGroupedSettingsController : UITableViewController
@end

// Main settings page.
@interface TPKSettingsController : TPKGroupedSettingsController

// YES when presented modally; controls the navigation-bar close button.
@property (nonatomic, assign) BOOL openedAsModal;

// Installs the settings section in native Twitch settings.
+ (void)installTwitchSettingsIntegration;

@end

// Settings pages.
@interface TPKAppearancePageController : TPKGroupedSettingsController @end  // Apparence
@interface TPKContentPageController    : TPKGroupedSettingsController @end  // Contenu
@interface TPKTabBarSettingsController : TPKGroupedSettingsController @end  // Onglets + écran de lancement
@interface TPKAdblockPageController    : TPKGroupedSettingsController @end  // Adblock vidéo + proxy
@interface TPKAdvancedPageController   : TPKGroupedSettingsController @end  // Avancé
@interface TPKFavoritesListController  : TPKGroupedSettingsController @end
