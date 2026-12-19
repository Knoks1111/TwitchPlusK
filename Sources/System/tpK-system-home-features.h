// Fil Live de l’accueil.

#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

void tpk_registerHomeFeatureDefaults(void);

BOOL tpk_keepLiveFeedPlayingEnabled(void);
void tpk_setKeepLiveFeedPlayingEnabled(BOOL enabled);

BOOL tpk_hideFollowedRecapsEnabled(void);
void tpk_setHideFollowedRecapsEnabled(BOOL enabled);

// Installe les hooks. Watch limit : voir tpK-adblock-data.m.
void tpk_installHomeFeatureRuntimeHooks(void);

typedef NS_ENUM(NSInteger, TPKAutoOrientationLockMode) {
    TPKAutoOrientationLockModeDisabled = 0,
    TPKAutoOrientationLockModeLandscapeLeft,
    TPKAutoOrientationLockModeLandscapeRight,
    TPKAutoOrientationLockModeBothLandscapes,
};

// Disabled by default. Disabling removes the custom button and stops auto-lock.
BOOL tpk_orientationLockButtonEnabled(void);
void tpk_setOrientationLockButtonEnabled(BOOL enabled);
TPKAutoOrientationLockMode tpk_autoOrientationLockMode(void);
void tpk_setAutoOrientationLockMode(TPKAutoOrientationLockMode mode);

// Current state of the custom player button.
BOOL tpk_isOrientationLocked(void);

void tpk_togglePlayerOrientationLock(UIView *sender);
void tpk_trackPlayerHostViewLifecycle(UIView *view);
void tpk_swizzle_orientation_lock(void);

NS_ASSUME_NONNULL_END
