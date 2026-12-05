#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

// Measures how long each stream takes to start playing, for the Health check.
void TPKStreamStartBegan(id player);
// Quality memory switched the quality; noted when it happens while the stream is still starting.
void TPKStreamStartNoteQualitySwitch(void);

// For self-tests: the Health text for a measured start (times in seconds, < 0 = not seen).
NSString *TPKStreamStartSummary(NSString *channel, NSTimeInterval total, NSTimeInterval listReady,
                                NSTimeInterval qualitySwitch, NSString *_Nullable proxy);

NS_ASSUME_NONNULL_END
