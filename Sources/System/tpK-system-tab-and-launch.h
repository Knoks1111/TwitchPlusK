// Masquage d'onglets au niveau modèle (viewControllers).
#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

// Ordre des onglets.
typedef NS_ENUM(NSInteger, TPKTabItem) {
    TPKTabItemHome = 0,   // Accueil
    TPKTabItemExplore,    // Parcourir
    TPKTabItemCreate,     // Création (bouton sans titre)
    TPKTabItemActivity,   // Activité
    TPKTabItemProfile,    // Profil
};

#define TPK_TAB_ITEM_COUNT 5

typedef NS_ENUM(NSInteger, TPKLaunchDestination) {
    TPKLaunchDestinationDefault = 0,
    TPKLaunchDestinationHomeFollowing,
    TPKLaunchDestinationHomeLive,
    TPKLaunchDestinationHomeClips,
    TPKLaunchDestinationBrowseCategories,
    TPKLaunchDestinationBrowseLiveChannels,
    TPKLaunchDestinationActivity,
    TPKLaunchDestinationProfile,
};

void tpk_registerTabVisibilityDefaults(void);

TPKLaunchDestination tpk_launchDestination(void);
void tpk_setLaunchDestination(TPKLaunchDestination destination);
NSInteger tpk_launchDestinationTab(TPKLaunchDestination destination);

BOOL tpk_tabLiquidGlassAvailable(void);
BOOL tpk_tabLiquidGlassEnabled(void);
void tpk_setTabLiquidGlassEnabled(BOOL enabled);
void tpk_applyTabLiquidGlassAtLaunch(void);

// YES = masqué.
BOOL tpk_tabItemHidden(TPKTabItem item);
void tpk_setTabItemHidden(TPKTabItem item, BOOL hidden);

NSInteger tpk_tabVisibleCount(void);
NSArray<NSNumber *> *tpk_tabItemOrder(void);
void tpk_setTabItemOrder(NSArray<NSNumber *> *order);

void tpk_tabVisibilityApply(UITabBarController *controller);

void tpk_installTabAndLaunchHooks(void);

// Applique maintenant (barre sous écrans présentés).
void tpk_tabVisibilityApplyNow(void);

// Index d'origine → index réel. NSNotFound si masqué.
NSUInteger tpk_tabVisibilityIndexForStockIndex(NSUInteger stockIndex);

NS_ASSUME_NONNULL_END
