#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

void TPKSettingsAutoBackupSetup(void);

BOOL TPKSettingsAutoBackupEnabled(void);
void TPKSettingsAutoBackupSetEnabled(BOOL enabled);

void TPKSettingsAutoBackupSaveNow(void);

NS_ASSUME_NONNULL_END
