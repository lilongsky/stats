#include <CoreFoundation/CoreFoundation.h>
#include <IOKit/IOCFPlugIn.h>
#include <IOKit/IOKitLib.h>
#include <IOKit/storage/nvme/NVMeSMARTLibExternal.h>
#include <ctype.h>
#include <limits.h>
#include <string.h>
#include "CTelemetryBridge.h"

static void copy_trimmed_product_name(io_service_t service, char *outBuf, size_t outSize) {
    if (!outBuf || outSize == 0) return;
    outBuf[0] = '\0';

    CFTypeRef ref = IORegistryEntryCreateCFProperty(service, CFSTR("Device Characteristics"), kCFAllocatorDefault, 0);
    if (!ref) return;
    if (CFGetTypeID(ref) == CFDictionaryGetTypeID()) {
        CFTypeRef prod = CFDictionaryGetValue((CFDictionaryRef)ref, CFSTR("Product Name"));
        if (prod && CFGetTypeID(prod) == CFStringGetTypeID()) {
            char tmp[128];
            if (CFStringGetCString((CFStringRef)prod, tmp, sizeof(tmp), kCFStringEncodingUTF8)) {
                char *start = tmp;
                while (*start && isspace((unsigned char)*start)) start++;
                size_t len = strlen(start);
                while (len > 0 && isspace((unsigned char)start[len - 1])) {
                    start[--len] = '\0';
                }
                strlcpy(outBuf, start, outSize);
            }
        }
    }
    CFRelease(ref);
}

static uint64_t safe_mul_data_units(uint64_t units) {
    const uint64_t bytesPerUnit = 512000ULL;
    if (units > UINT64_MAX / bytesPerUnit) {
        return UINT64_MAX;
    }
    return units * bytesPerUnit;
}

static bool read_nvme_smart_from_service(io_service_t service, StatNVMeSmartInfo *outInfo) {
    CFTypeRef capable = IORegistryEntryCreateCFProperty(
        service,
        CFSTR(kIOPropertyNVMeSMARTCapableKey),
        kCFAllocatorDefault,
        0
    );
    bool isCapable = (capable != NULL &&
                      CFGetTypeID(capable) == CFBooleanGetTypeID() &&
                      CFBooleanGetValue((CFBooleanRef)capable));
    if (capable) CFRelease(capable);
    if (!isCapable) {
        return false;
    }

    IOCFPlugInInterface **pluginInterface = NULL;
    IONVMeSMARTInterface **smartInterface = NULL;
    SInt32 score = 0;

    IOReturn ret = IOCreatePlugInInterfaceForService(
        service,
        kIONVMeSMARTUserClientTypeID,
        kIOCFPlugInInterfaceID,
        &pluginInterface,
        &score
    );
    if (ret != kIOReturnSuccess || !pluginInterface || !*pluginInterface) {
        if (pluginInterface) IODestroyPlugInInterface(pluginInterface);
        return false;
    }

    HRESULT hres = (*pluginInterface)->QueryInterface(
        pluginInterface,
        CFUUIDGetUUIDBytes(kIONVMeSMARTInterfaceID),
        (LPVOID *)&smartInterface
    );
    if (hres != S_OK || !smartInterface || !*smartInterface) {
        if (smartInterface && *smartInterface) {
            (*smartInterface)->Release(smartInterface);
        }
        IODestroyPlugInInterface(pluginInterface);
        return false;
    }

    bool ok = false;
    NVMeSMARTData logData;
    memset(&logData, 0, sizeof(logData));
    ret = (*smartInterface)->SMARTReadData(smartInterface, &logData);
    if (ret == kIOReturnSuccess) {
        const uint8_t *tBytes = (const uint8_t *)&logData.TEMPERATURE;
        uint16_t kelvin = (uint16_t)tBytes[0] | ((uint16_t)tBytes[1] << 8);
        double tempC = (double)kelvin - 273.15;

        outInfo->valid = true;
        outInfo->temperatureC = (tempC > 0.0 && tempC < 120.0) ? tempC : 0.0;
        outInfo->healthPercent = (logData.PERCENTAGE_USED <= 100) ? (100 - (int)logData.PERCENTAGE_USED) : 0;
        outInfo->availableSparePercent = (int)logData.AVAILABLE_SPARE;
        uint64_t cycles = logData.POWER_CYCLES[0];
        uint64_t hours = logData.POWER_ON_HOURS[0];
        outInfo->powerCycles = (cycles <= (uint64_t)INT_MAX) ? (int)cycles : INT_MAX;
        outInfo->powerOnHours = (hours <= (uint64_t)INT_MAX) ? (int)hours : INT_MAX;
        outInfo->totalReadBytes = safe_mul_data_units(logData.DATA_UNITS_READ[0]);
        outInfo->totalWrittenBytes = safe_mul_data_units(logData.DATA_UNITS_WRITTEN[0]);
        copy_trimmed_product_name(service, outInfo->productName, sizeof(outInfo->productName));
        if (outInfo->productName[0] == '\0') {
            strlcpy(outInfo->productName, "NVMe SSD", sizeof(outInfo->productName));
        }
        ok = true;
    }

    (*smartInterface)->Release(smartInterface);
    IODestroyPlugInInterface(pluginInterface);
    return ok;
}

bool stat_read_nvme_smart_for_bsd(const char *bsdName, StatNVMeSmartInfo *outInfo) {
    if (!outInfo) return false;
    memset(outInfo, 0, sizeof(*outInfo));

    if (bsdName && bsdName[0] != '\0') {
        CFMutableDictionaryRef matching = IOBSDNameMatching(kIOMainPortDefault, 0, bsdName);
        if (matching) {
            io_service_t media = IOServiceGetMatchingService(kIOMainPortDefault, matching);
            if (media != 0) {
                io_iterator_t parentIter = 0;
                kern_return_t kr = IORegistryEntryCreateIterator(
                    media,
                    kIOServicePlane,
                    kIORegistryIterateRecursively | kIORegistryIterateParents,
                    &parentIter
                );
                if (kr == KERN_SUCCESS && parentIter != 0) {
                    io_registry_entry_t parent;
                    bool found = false;
                    while (!found && (parent = IOIteratorNext(parentIter)) != 0) {
                        if (IOObjectConformsTo(parent, "IOBlockStorageDevice")) {
                            found = read_nvme_smart_from_service(parent, outInfo);
                        }
                        IOObjectRelease(parent);
                    }
                    IOObjectRelease(parentIter);
                    if (found) {
                        IOObjectRelease(media);
                        return true;
                    }
                }
                IOObjectRelease(media);
            }
        }
        // When a specific BSD media name was requested, do NOT attribute another SSD's SMART data to it.
        return false;
    }

    io_iterator_t iterator = 0;
    CFMutableDictionaryRef matching = IOServiceMatching("IOBlockStorageDevice");
    if (!matching) return false;

    kern_return_t kr = IOServiceGetMatchingServices(kIOMainPortDefault, matching, &iterator);
    if (kr != KERN_SUCCESS || iterator == 0) return false;

    bool found = false;
    io_service_t service;
    while (!found && (service = IOIteratorNext(iterator)) != 0) {
        found = read_nvme_smart_from_service(service, outInfo);
        IOObjectRelease(service);
    }

    IOObjectRelease(iterator);
    return found;
}

bool stat_read_primary_nvme_smart(StatNVMeSmartInfo *outInfo) {
    return stat_read_nvme_smart_for_bsd(NULL, outInfo);
}
