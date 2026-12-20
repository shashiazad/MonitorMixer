#pragma once
#include <CoreFoundation/CoreFoundation.h>
#include <IOKit/IOKitLib.h>

typedef struct MMConnection *MMConnectionRef;
// The returned connection owns its service. Destroy exactly once.
MMConnectionRef MMCreateAV(io_service_t service);
MMConnectionRef MMCreateDefaultAV(void);
MMConnectionRef MMCreateFramebuffer(io_service_t framebuffer, uint32_t bus);
uint32_t MMFramebufferBusCount(io_service_t framebuffer);
CFDataRef MMCopyEDID(MMConnectionRef connection) CF_RETURNS_RETAINED;
void MMDestroy(MMConnectionRef connection);
IOReturn MMWrite(MMConnectionRef connection, const uint8_t *bytes, uint32_t count);
IOReturn MMRead(MMConnectionRef connection, uint8_t *bytes, uint32_t count);
bool MMHasPrivateAPI(void);
