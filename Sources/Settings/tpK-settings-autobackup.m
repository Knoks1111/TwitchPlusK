#import "Core/tpK-health.h"
#import "Core/tpK-feature-flags.h"
#import "Settings/tpK-settings-autobackup.h"
#import "Settings/tpK-settings-transfer.h"
#import "Core/tpK-core-manager.h"
#import <Security/Security.h>
#import <UIKit/UIKit.h>
#import <CommonCrypto/CommonDigest.h>

@interface TPKSettingsBackupState : NSObject
@property (nonatomic, copy) NSString *lastSavedDigest;
@property (nonatomic, assign) NSUInteger restoredCount;
@end

@implementation TPKSettingsBackupState
@end

static TPKSettingsBackupState *tpk_TPKSettingsBackupStateShared(void) {
    static TPKSettingsBackupState *state;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ state = [TPKSettingsBackupState new]; });
    return state;
}

static NSString *const kTPKAutoBackupEnabledKey = @"tpk_settings_autobackup";
static NSString *const kTPKAutoBackupService = @"TwitchPlusK.SettingsBackup";
static NSString *const kTPKAutoBackupAccount = @"settings-v1";
// Written by the first-launch defaults: missing means a fresh install, so restore from the keychain, which survives deleting the app.
static NSString *const kTPKSeededKey = @"tpk_build_defaults_v1_seeded";


static NSDictionary *tpk_abQuery(void) {
    return @{(__bridge id)kSecClass: (__bridge id)kSecClassGenericPassword,
             (__bridge id)kSecAttrService: kTPKAutoBackupService,
             (__bridge id)kSecAttrAccount: kTPKAutoBackupAccount};
}

static NSData *tpk_abRead(void) {
    NSMutableDictionary *query = [tpk_abQuery() mutableCopy];
    query[(__bridge id)kSecReturnData] = @YES;
    query[(__bridge id)kSecMatchLimit] = (__bridge id)kSecMatchLimitOne;
    CFTypeRef result = NULL;
    OSStatus status = SecItemCopyMatching((__bridge CFDictionaryRef)query, &result);
    if (status != errSecSuccess || !result) return nil;
    return (__bridge_transfer NSData *)result;
}

static OSStatus tpk_abWrite(NSData *data) {
    NSDictionary *update = @{(__bridge id)kSecValueData: data,
                             (__bridge id)kSecAttrAccessible: (__bridge id)kSecAttrAccessibleAfterFirstUnlock};
    OSStatus status = SecItemUpdate((__bridge CFDictionaryRef)tpk_abQuery(), (__bridge CFDictionaryRef)update);
    if (status == errSecItemNotFound) {
        NSMutableDictionary *add = [tpk_abQuery() mutableCopy];
        [add addEntriesFromDictionary:update];
        status = SecItemAdd((__bridge CFDictionaryRef)add, NULL);
    }
    return status;
}

static NSString *tpk_abDigest(NSData *data) {
    unsigned char digest[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256(data.bytes, (CC_LONG)data.length, digest);
    NSMutableString *hex = [NSMutableString string];
    for (int i = 0; i < 8; i++) [hex appendFormat:@"%02x", digest[i]];
    return hex;
}

BOOL TPKSettingsAutoBackupEnabled(void) {
    return TPKFlag(kTPKAutoBackupEnabledKey, YES);
}

void TPKSettingsAutoBackupSetEnabled(BOOL enabled) {
    TPKSetFlag(kTPKAutoBackupEnabledKey, enabled);
    if (enabled) {
        TPKSettingsAutoBackupSaveNow();
    } else {
        SecItemDelete((__bridge CFDictionaryRef)tpk_abQuery());
        tpk_TPKSettingsBackupStateShared().lastSavedDigest = nil;
    }
}

void TPKSettingsAutoBackupSaveNow(void) {
    if (!TPKSettingsAutoBackupEnabled()) return;
    @try {
        NSData *data = TPKSettingsExportData(NULL);
        if (!data.length || data.length > 2 * 1024 * 1024) return;
        NSString *digest = tpk_abDigest(data);
        if ([digest isEqualToString:tpk_TPKSettingsBackupStateShared().lastSavedDigest]) return;
        OSStatus status = tpk_abWrite(data);
        if (status == errSecSuccess) {
            tpk_TPKSettingsBackupStateShared().lastSavedDigest = digest;
            TPKHealthReport(TPKHealthSettingsBackup, TPKHealthStatusOK, @"settings backed up");
            [[TPKManager sharedManager] log:@"[Chat] 💾 settings backed up (%lu bytes)",
                (unsigned long)data.length];
        } else {
            [[TPKManager sharedManager] log:@"[Chat] 💾 settings backup failed (OSStatus %d)", (int)status];
            TPKHealthReport(TPKHealthSettingsBackup, TPKHealthStatusFailed,
                            [NSString stringWithFormat:@"keychain save failed (%d)", (int)status]);
        }
    } @catch (NSException *exception) {
        NSLog(@"[TwitchPlusK] settings backup error: %@", exception);
    }
}

void TPKSettingsAutoBackupSetup(void) {
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    BOOL freshInstall = ![defaults boolForKey:kTPKSeededKey];
    if (freshInstall && TPKSettingsAutoBackupEnabled()) {
        @try {
            NSData *backup = tpk_abRead();
            if (backup.length) {
                NSUInteger count = TPKSettingsImportData(backup, NULL);
                if (count != NSNotFound) {
                    tpk_TPKSettingsBackupStateShared().restoredCount = count;
                    tpk_TPKSettingsBackupStateShared().lastSavedDigest = tpk_abDigest(backup);
                    NSLog(@"[TwitchPlusK] settings restored from keychain backup: %lu value(s)",
                          (unsigned long)count);
                }
            }
        } @catch (NSException *exception) {
            NSLog(@"[TwitchPlusK] settings restore error: %@", exception);
        }
    }
    NSNotificationCenter *center = NSNotificationCenter.defaultCenter;
    for (NSNotificationName name in @[UIApplicationDidEnterBackgroundNotification,
                                      UIApplicationWillTerminateNotification]) {
        [center addObserverForName:name object:nil queue:NSOperationQueue.mainQueue
                        usingBlock:^(__unused NSNotification *note) {
            TPKSettingsAutoBackupSaveNow();
        }];
    }
    [center addObserverForName:UIApplicationDidBecomeActiveNotification object:nil
                         queue:NSOperationQueue.mainQueue usingBlock:^(__unused NSNotification *note) {
        static BOOL once;
        if (once) return;
        once = YES;
        if (!TPKSettingsAutoBackupEnabled()) {
            TPKHealthReport(TPKHealthSettingsBackup, TPKHealthStatusOff, @"turned off");
        } else if (tpk_TPKSettingsBackupStateShared().restoredCount) {
            TPKHealthReport(TPKHealthSettingsBackup, TPKHealthStatusOK,
                [NSString stringWithFormat:@"restored %lu settings after reinstall", (unsigned long)tpk_TPKSettingsBackupStateShared().restoredCount]);
        }
        if (tpk_TPKSettingsBackupStateShared().restoredCount) {
            [[TPKManager sharedManager] log:@"[Chat] 💾 settings restored after reinstall (%lu values)",
                (unsigned long)tpk_TPKSettingsBackupStateShared().restoredCount];
        }
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(10 * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{ TPKSettingsAutoBackupSaveNow(); });
    }];
}
