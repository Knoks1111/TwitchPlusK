#pragma once
// 7TV paints drawn as gradients on chatter names in Twitch's own chat (JS adapter, approved bundle only).
#ifdef __cplusplus
#define JSI_EXPORT __attribute__((visibility("hidden")))
#include <jsi/jsi.h>
bool TPKSevenTVPaintNamesInstall(facebook::jsi::Runtime &runtime);
#endif
