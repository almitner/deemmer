#pragma once
#include <CoreGraphics/CoreGraphics.h>
#include <stdbool.h>

// Zero means there is no online, awake built-in display.
CGDirectDisplayID FindBuiltinDisplay(void);
bool ReadBuiltinBrightness(CGDirectDisplayID display, float *value);
bool SetBuiltinBrightness(CGDirectDisplayID display, float value);
