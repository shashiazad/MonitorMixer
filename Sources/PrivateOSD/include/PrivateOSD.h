#pragma once
#include <stdint.h>
#include <stdbool.h>

#ifdef __cplusplus
extern "C" {
#endif

/// Show the native macOS volume OSD (the same bezel the system uses for its own
/// volume keys) on the given display. `filled`/`total` draw the segmented bar.
/// Returns false when the private OSD API is unavailable on this macOS version;
/// the caller should then fall back to its own overlay.
bool MMShowVolumeOSD(uint32_t displayID, uint32_t filled, uint32_t total, bool muted);

#ifdef __cplusplus
}
#endif
