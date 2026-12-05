#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

// Switch Twitch accounts without logging out.
// While an account is logged in, a copy of Twitch's own login entries (keychain) is saved for it.
// Switching puts another account's copy back and closes Twitch so it starts with that login.
// Twitch's own "Log out" cancels the login on Twitch's side, so saved copies are never logged out that way.

FOUNDATION_EXPORT NSNotificationName const TPKAccountsDidChangeNotification;

void TPKAccountSwitcherSetup(void);
// Re-checks the logged-in account (the Accounts page calls this when it opens).
void TPKAccountsRefresh(void);
// Watches Twitch's notification registration (to turn off the other accounts' notifications).
void TPKAccountsInspectGQLResponse(NSData *data);
void TPKAccountsInspectGQLRequest(NSData *_Nullable body);
// Whether a saved account keeps getting notifications on this iPad while another account is in use.
void TPKAccountSetNotifications(NSString *accountID, BOOL enabled);

// Each: @{@"id", @"login", @"name", @"avatar" (URL string), @"savedAt" (NSDate), @"current", @"notify" (NSNumber BOOL)}.
NSArray<NSDictionary *> *TPKSavedAccounts(void);
NSString *_Nullable TPKCurrentAccountID(void);
BOOL TPKAccountIsLoggedIn(void);
// Why the logged-in account isn't saved yet, or nil.
NSString *_Nullable TPKAccountProblem(void);

// On success, tell the user and then call TPKAccountsCloseTwitch: Twitch reads its login only at launch.
// On failure nothing was changed and reason is one of: loading, not_found, write_failed, already, missing.
BOOL TPKSwitchToAccount(NSString *accountID, NSString *_Nullable *_Nullable reason);
BOOL TPKPrepareAddAccount(NSString *_Nullable *_Nullable reason);
void TPKAccountsCloseTwitch(void);
void TPKForgetAccount(NSString *accountID);

// For self-tests.
NSSet<NSString *> *TPKAccountLoginServices(NSArray<NSDictionary *> *items, NSString *token);
NSData *_Nullable TPKAccountArchive(NSDictionary *record);
NSDictionary *_Nullable TPKAccountUnarchive(NSData *data);

NS_ASSUME_NONNULL_END
