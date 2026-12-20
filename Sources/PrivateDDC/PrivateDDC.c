#include "PrivateDDC.h"
#include <IOKit/i2c/IOI2CInterface.h>
#include <dlfcn.h>
#include <pthread.h>
#include <stdlib.h>

// Private OS API declarations only; resolved at runtime so unsupported systems fail cleanly.
typedef CFTypeRef (*CreateAV)(CFAllocatorRef);
typedef CFTypeRef (*CreateWithService)(CFAllocatorRef, io_service_t);
typedef IOReturn (*Transfer)(CFTypeRef, uint32_t, uint32_t, void *, uint32_t);
typedef IOReturn (*CopyEDID)(CFTypeRef, CFDataRef *);
static CreateAV createAV;
static CreateWithService createWithService;
static Transfer readI2C, writeI2C;
static CopyEDID copyEDID;
static pthread_once_t once = PTHREAD_ONCE_INIT;
static void loadSymbols(void) {
    void *framework = dlopen("/System/Library/Frameworks/IOKit.framework/IOKit", RTLD_LAZY | RTLD_LOCAL);
    if (!framework) return;
    createAV = (CreateAV)dlsym(framework, "IOAVServiceCreate");
    createWithService = (CreateWithService)dlsym(framework, "IOAVServiceCreateWithService");
    readI2C = (Transfer)dlsym(framework, "IOAVServiceReadI2C");
    writeI2C = (Transfer)dlsym(framework, "IOAVServiceWriteI2C");
    copyEDID = (CopyEDID)dlsym(framework, "IOAVServiceCopyEDID");
    // Keep the framework loaded for the lifetime of these function pointers.
}
struct MMConnection { CFTypeRef av; io_service_t interface; uint32_t replyType; };
bool MMHasPrivateAPI(void) {
    pthread_once(&once, loadSymbols);
    return createWithService && readI2C && writeI2C && copyEDID;
}
static MMConnectionRef wrapAV(CFTypeRef av) {
    if (!av) return NULL;
    MMConnectionRef c = calloc(1, sizeof(*c));
    if (!c) { CFRelease(av); return NULL; }
    c->av = av;
    return c;
}
MMConnectionRef MMCreateAV(io_service_t service) {
    if (!MMHasPrivateAPI()) return NULL;
    return wrapAV(createWithService(kCFAllocatorDefault, service));
}
MMConnectionRef MMCreateDefaultAV(void) {
    if (!MMHasPrivateAPI() || !createAV) return NULL;
    return wrapAV(createAV(kCFAllocatorDefault));
}
uint32_t MMFramebufferBusCount(io_service_t framebuffer) {
    IOItemCount count = 0;
    return IOFBGetI2CInterfaceCount(framebuffer, &count) == kIOReturnSuccess ? count : 0;
}
MMConnectionRef MMCreateFramebuffer(io_service_t framebuffer, uint32_t bus) {
    io_service_t interface = IO_OBJECT_NULL;
    if (IOFBCopyI2CInterfaceForBus(framebuffer, bus, &interface) != kIOReturnSuccess) return NULL;
    uint32_t types = 0;
    CFTypeRef property = IORegistryEntryCreateCFProperty(interface, CFSTR(kIOI2CTransactionTypesKey), kCFAllocatorDefault, 0);
    if (property) {
        if (CFGetTypeID(property) == CFNumberGetTypeID()) CFNumberGetValue(property, kCFNumberSInt32Type, &types);
        CFRelease(property);
    }
    uint32_t reply = (types & (1 << kIOI2CDDCciReplyTransactionType)) ? kIOI2CDDCciReplyTransactionType : kIOI2CSimpleTransactionType;
    if (!(types & (1 << reply)) || !(types & (1 << kIOI2CSimpleTransactionType))) { IOObjectRelease(interface); return NULL; }
    MMConnectionRef c = calloc(1, sizeof(*c));
    if (!c) { IOObjectRelease(interface); return NULL; }
    c->interface = interface; c->replyType = reply;
    return c;
}
CFDataRef MMCopyEDID(MMConnectionRef c) {
    CFDataRef data = NULL;
    if (!c || !c->av || copyEDID(c->av, &data) != kIOReturnSuccess) {
        if (data) CFRelease(data);
        return NULL;
    }
    return data;
}
void MMDestroy(MMConnectionRef c) {
    if (!c) return;
    if (c->av) CFRelease(c->av);
    if (c->interface) IOObjectRelease(c->interface);
    free(c);
}
static IOReturn framebufferTransfer(MMConnectionRef c, void *bytes, uint32_t count, bool reading) {
    IOI2CConnectRef connect = NULL;
    IOReturn result = IOI2CInterfaceOpen(c->interface, 0, &connect);
    if (result != kIOReturnSuccess) return result;
    IOI2CRequest request = {0};
    if (reading) {
        request.replyAddress = 0x6f; request.replyTransactionType = c->replyType;
        request.replyBuffer = (vm_address_t)bytes; request.replyBytes = count;
    } else {
        request.sendAddress = 0x6e; request.sendTransactionType = kIOI2CSimpleTransactionType;
        request.sendBuffer = (vm_address_t)bytes; request.sendBytes = count;
    }
    result = IOI2CSendRequest(connect, 0, &request);
    IOI2CInterfaceClose(connect, 0);
    return result == kIOReturnSuccess ? request.result : result;
}
IOReturn MMWrite(MMConnectionRef c, const uint8_t *bytes, uint32_t count) {
    if (!c || !bytes || count < 2 || bytes[0] != 0x51) return kIOReturnBadArgument;
    // IOAV supplies the 7-bit chip address and the first wire byte as dataAddress.
    if (c->av) return writeI2C(c->av, 0x37, bytes[0], (void *)(bytes + 1), count - 1);
    return framebufferTransfer(c, (void *)bytes, count, false);
}
IOReturn MMRead(MMConnectionRef c, uint8_t *bytes, uint32_t count) {
    if (!c || !bytes || count == 0) return kIOReturnBadArgument;
    if (c->av) return readI2C(c->av, 0x37, 0, bytes, count);
    return framebufferTransfer(c, bytes, count, true);
}
