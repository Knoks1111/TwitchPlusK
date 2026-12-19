#pragma once

#ifdef __cplusplus
namespace facebook {
namespace jsi {
class Runtime;
}
}
bool TPKSevenTVPaintNamesInstall(facebook::jsi::Runtime &runtime);
extern "C" {
#endif

void TPKSevenTVPaintNamesPurge(void);

#ifdef __cplusplus
}
#endif
