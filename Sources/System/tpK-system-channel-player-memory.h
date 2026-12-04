#import <Foundation/Foundation.h>

BOOL TPKChannelPlayerMemoryEnabled(void);
void TPKChannelPlayerMemorySetEnabled(BOOL enabled);
void TPKChannelPlayerMemorySetup(void);
// Loads the player's last stream again the same way and plays it. NO if that load wasn't seen.
BOOL TPKPlayerReloadStream(id player);
