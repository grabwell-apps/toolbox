// Our own small bridge to the NVMe SMART interface that IOKit publishes in its SDK headers
// (IOKit/storage/nvme/NVMeSMARTLibExternal.h). Swift can't call the COM-style plug-in table directly, so this file
// finds the drive's controller, opens the interface, copies the bytes out and releases everything again.
// It only reads: no command here changes the drive.
#include "CNVMe.h"
#include <string.h>
#include <IOKit/IOKitLib.h>
#include <IOKit/IOCFPlugIn.h>
#include <IOKit/storage/nvme/NVMeSMARTLibExternal.h>

/// Walks up from the disk's IOMedia to the first entry that says it can answer NVMe SMART requests.
static io_service_t smart_service(const char *bsdName) {
    CFMutableDictionaryRef match = IOBSDNameMatching(kIOMainPortDefault, 0, bsdName);
    if (!match) return IO_OBJECT_NULL;
    io_service_t media = IOServiceGetMatchingService(kIOMainPortDefault, match);
    if (!media) return IO_OBJECT_NULL;
    io_registry_entry_t e = media;
    IOObjectRetain(e);
    for (int depth = 0; depth < 12 && e; depth++) {
        CFTypeRef cap = IORegistryEntryCreateCFProperty(e, CFSTR(kIOPropertyNVMeSMARTCapableKey), kCFAllocatorDefault, 0);
        if (cap) {
            Boolean ok = CFGetTypeID(cap) == CFBooleanGetTypeID() && CFBooleanGetValue((CFBooleanRef)cap);
            CFRelease(cap);
            if (ok) { IOObjectRelease(media); return e; }
        }
        io_registry_entry_t parent = IO_OBJECT_NULL;
        kern_return_t kr = IORegistryEntryGetParentEntry(e, kIOServicePlane, &parent);
        IOObjectRelease(e);
        e = (kr == KERN_SUCCESS) ? parent : IO_OBJECT_NULL;
    }
    if (e) IOObjectRelease(e);
    IOObjectRelease(media);
    return IO_OBJECT_NULL;
}

typedef int (^smart_body)(IONVMeSMARTInterface **smart);

static int with_interface(const char *bsdName, smart_body body) {
    io_service_t svc = smart_service(bsdName);
    if (!svc) return 1;
    IOCFPlugInInterface **plugin = NULL;
    SInt32 score = 0;
    kern_return_t kr = IOCreatePlugInInterfaceForService(svc, kIONVMeSMARTUserClientTypeID, kIOCFPlugInInterfaceID, &plugin, &score);
    IOObjectRelease(svc);
    if (kr != KERN_SUCCESS || !plugin) return 1;
    IONVMeSMARTInterface **smart = NULL;
    HRESULT hr = (*plugin)->QueryInterface(plugin, CFUUIDGetUUIDBytes(kIONVMeSMARTInterfaceID), (LPVOID *)&smart);
    int result = 2;
    if (hr == S_OK && smart) {
        result = body(smart);
        (*smart)->Release(smart);
    }
    IODestroyPlugInInterface(plugin);
    return result;
}

int gw_nvme_read(const char *bsdName, uint8_t *log512, uint8_t *identify4096) {
    return with_interface(bsdName, ^int(IONVMeSMARTInterface **smart) {
        NVMeSMARTData data;
        memset(&data, 0, sizeof data);
        if ((*smart)->SMARTReadData(smart, &data) != kIOReturnSuccess) return 2;
        memcpy(log512, &data, sizeof data < 512 ? sizeof data : 512);
        if (identify4096) {
            NVMeIdentifyControllerStruct ident;
            memset(&ident, 0, sizeof ident);
            if ((*smart)->GetIdentifyData(smart, &ident, 0) == kIOReturnSuccess) memcpy(identify4096, &ident, sizeof ident < 4096 ? sizeof ident : 4096);
        }
        return 0;
    });
}

int gw_nvme_log_page(const char *bsdName, uint32_t page, uint32_t dwords, uint8_t *out) {
    return with_interface(bsdName, ^int(IONVMeSMARTInterface **smart) {
        return (*smart)->GetLogPage(smart, out, page, dwords) == kIOReturnSuccess ? 0 : 2;
    });
}
