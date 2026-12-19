#import <Foundation/Foundation.h>

typedef NS_ENUM(NSInteger, TPKDefaultQualityValue) {
    TPKDefaultQualityValueTwitch = 0,
    TPKDefaultQualityValueCellularTwitch = 1,
    TPKDefaultQualityValueSource = 99999,
};

FOUNDATION_EXPORT NSInteger TPKDefaultQuality(void);
FOUNDATION_EXPORT void TPKSetDefaultQuality(NSInteger value);
FOUNDATION_EXPORT NSInteger TPKDefaultQualityCellular(void);
FOUNDATION_EXPORT void TPKSetDefaultQualityCellular(NSInteger value);
FOUNDATION_EXPORT void TPKDefaultQualitySetup(void);
