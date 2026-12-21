#include <CoreFoundation/CoreFoundation.h>
#include <IOKit/IOKitLib.h>
#include <sys/sysctl.h>
#include <ctype.h>
#include <stdlib.h>
#include <string.h>
#include <strings.h>
#include "CTelemetryBridge.h"

typedef struct IOReportSubscriptionRef *IOReportSubscriptionRef;

extern CFDictionaryRef IOReportCopyChannelsInGroup(CFStringRef a, CFStringRef b, uint64_t c, uint64_t d, uint64_t e);
extern void IOReportMergeChannels(CFDictionaryRef a, CFDictionaryRef b, CFTypeRef null);
extern IOReportSubscriptionRef IOReportCreateSubscription(void *a, CFMutableDictionaryRef b, CFMutableDictionaryRef *c, uint64_t d, CFTypeRef e);
extern CFDictionaryRef IOReportCreateSamples(IOReportSubscriptionRef a, CFMutableDictionaryRef b, CFTypeRef c);
extern CFDictionaryRef IOReportCreateSamplesDelta(CFDictionaryRef a, CFDictionaryRef b, CFTypeRef c);
extern CFStringRef IOReportChannelGetGroup(CFDictionaryRef a);
extern CFStringRef IOReportChannelGetSubGroup(CFDictionaryRef a);
extern CFStringRef IOReportChannelGetChannelName(CFDictionaryRef a);
extern CFStringRef IOReportChannelGetUnitLabel(CFDictionaryRef a);
extern int32_t IOReportChannelGetFormat(CFDictionaryRef a);
extern int64_t IOReportSimpleGetIntegerValue(CFDictionaryRef a, int32_t b);
extern int32_t IOReportStateGetCount(CFDictionaryRef a);
extern CFStringRef IOReportStateGetNameForIndex(CFDictionaryRef a, int32_t b);
extern int64_t IOReportStateGetResidency(CFDictionaryRef a, int32_t b);

#define MAX_FREQ_STATES 64

struct StatIOReportHandle {
    IOReportSubscriptionRef subscription;
    CFMutableDictionaryRef channels;
    CFDictionaryRef prevSample;
    double prevTime;

    double eFreqs[MAX_FREQ_STATES];
    int eFreqCount;
    double pFreqs[MAX_FREQ_STATES];
    int pFreqCount;
    double mFreqs[MAX_FREQ_STATES];
    int mFreqCount;
    double gpuFreqs[MAX_FREQ_STATES];
    int gpuFreqCount;

    int eCoreCount;
    int pCoreCount;
    int mCoreCount;
};

static int read_sysctl_int(const char *name) {
    int val = 0;
    size_t size = sizeof(val);
    if (sysctlbyname(name, &val, &size, NULL, 0) == 0 && val > 0) {
        return val;
    }
    return 0;
}

static bool read_sysctl_string(const char *name, char *buf, size_t bufSize) {
    if (!name || !buf || bufSize == 0) return false;
    buf[0] = '\0';
    size_t size = bufSize;
    if (sysctlbyname(name, buf, &size, NULL, 0) == 0 && buf[0] != '\0') {
        buf[bufSize - 1] = '\0';
        return true;
    }
    return false;
}

static int decode_voltage_states_mhz(CFDataRef data, double *outFreqs, int maxCount) {
    if (!data || !outFreqs || maxCount <= 0) return 0;
    CFIndex len = CFDataGetLength(data);
    if (len < 8) return 0;

    const uint8_t *bytes = CFDataGetBytePtr(data);
    int chunkCount = (int)(len / 8);
    uint32_t rawVals[MAX_FREQ_STATES];
    int rawCount = 0;
    uint32_t maxV = 0;
    int firstNonZero = -1;

    for (int i = 0; i < chunkCount && rawCount < maxCount; i++) {
        const uint8_t *c = bytes + (size_t)i * 8;
        uint32_t v = (uint32_t)c[0] |
                     ((uint32_t)c[1] << 8) |
                     ((uint32_t)c[2] << 16) |
                     ((uint32_t)c[3] << 24);
        if (v != 0 && firstNonZero < 0) {
            firstNonZero = i;
        }
        rawVals[rawCount++] = v;
        if (v > maxV) maxV = v;
    }

    if (firstNonZero < 0 || maxV == 0) return 0;

    // Self-scaling unit detection works across M1..M6+ without chip-ID tables:
    //   Hz -> MHz when max >= 50,000,000 (GPU voltage-states9)
    //   kHz -> MHz when max >= 50,000    (M4/M5/M6 CPU voltage-states*-sram)
    //   MHz otherwise                    (older/pre-scaled tables)
    double divisor = 1.0;
    if (maxV >= 50000000U) {
        divisor = 1e6;
    } else if (maxV >= 50000U) {
        divisor = 1e3;
    }

    // Preserve relative positions after any leading OFF/zero entries so intermediate slots never silently shift.
    int outCount = 0;
    for (int i = firstNonZero; i < rawCount && outCount < maxCount; i++) {
        if (rawVals[i] == 0) {
            outFreqs[outCount++] = 0.0;
            continue;
        }
        double mhz = (double)rawVals[i] / divisor;
        if (mhz >= 50.0 && mhz <= 10000.0) {
            outFreqs[outCount++] = mhz;
        } else {
            outFreqs[outCount++] = 0.0;
        }
    }
    return outCount;
}

static bool parse_pstate_index(CFStringRef stateName, int *outOneBasedIndex) {
    if (!stateName || !outOneBasedIndex) return false;
    char buf[32];
    if (!CFStringGetCString(stateName, buf, sizeof(buf), kCFStringEncodingUTF8)) return false;
    if ((buf[0] != 'P' && buf[0] != 'p') || !isdigit((unsigned char)buf[1])) return false;
    char *end = NULL;
    long idx = strtol(buf + 1, &end, 10);
    if (end == buf + 1 || (*end != '\0' && !isspace((unsigned char)*end)) || idx < 1 || idx > MAX_FREQ_STATES) {
        return false;
    }
    *outOneBasedIndex = (int)idx;
    return true;
}

static void load_freq_table_if_empty(io_registry_entry_t entry, CFStringRef propName, double *outFreqs, int *outCount) {
    if (*outCount > 0) return;
    CFTypeRef ref = IORegistryEntryCreateCFProperty(entry, propName, kCFAllocatorDefault, 0);
    if (!ref) return;
    if (CFGetTypeID(ref) == CFDataGetTypeID()) {
        int n = decode_voltage_states_mhz((CFDataRef)ref, outFreqs, MAX_FREQ_STATES);
        if (n > 0) {
            *outCount = n;
        }
    }
    CFRelease(ref);
}

static void load_pmgr_frequencies(StatIOReportHandle *h) {
    const char *names[2] = { "pmgr", "pmgr-child" };
    for (int ni = 0; ni < 2; ni++) {
        io_iterator_t iter = 0;
        CFMutableDictionaryRef matching = IOServiceNameMatching(names[ni]);
        if (!matching) continue;
        kern_return_t kr = IOServiceGetMatchingServices(kIOMainPortDefault, matching, &iter);
        if (kr != KERN_SUCCESS || iter == 0) continue;

        io_registry_entry_t child;
        while ((child = IOIteratorNext(iter)) != 0) {
            load_freq_table_if_empty(child, CFSTR("voltage-states1-sram"), h->eFreqs, &h->eFreqCount);
            load_freq_table_if_empty(child, CFSTR("voltage-states5-sram"), h->pFreqs, &h->pFreqCount);
            load_freq_table_if_empty(child, CFSTR("voltage-states22-sram"), h->mFreqs, &h->mFreqCount);
            load_freq_table_if_empty(child, CFSTR("voltage-states9"), h->gpuFreqs, &h->gpuFreqCount);
            load_freq_table_if_empty(child, CFSTR("voltage-states9-sram"), h->gpuFreqs, &h->gpuFreqCount);
            IOObjectRelease(child);
        }
        IOObjectRelease(iter);
    }
}

static double energy_to_watts(int64_t value, CFStringRef unit, double dt) {
    if (dt <= 0.0 || value <= 0) return 0.0;
    double scale = 1e-9;
    if (unit) {
        char buf[32];
        if (CFStringGetCString(unit, buf, sizeof(buf), kCFStringEncodingUTF8)) {
            char *start = buf;
            while (*start && isspace((unsigned char)*start)) start++;
            size_t len = strlen(start);
            while (len > 0 && isspace((unsigned char)start[len - 1])) {
                start[--len] = '\0';
            }
            if (strcasecmp(start, "mj") == 0) {
                scale = 1e-3;
            } else if (strcasecmp(start, "uj") == 0 ||
                       strcmp(start, "\xC2\xB5j") == 0 ||
                       strcmp(start, "\xC2\xB5J") == 0) {
                scale = 1e-6;
            } else if (strcasecmp(start, "nj") == 0) {
                scale = 1e-9;
            } else if (strcasecmp(start, "pj") == 0) {
                scale = 1e-12;
            } else if (strcasecmp(start, "j") == 0) {
                scale = 1.0;
            }
        }
    }
    return ((double)value * scale) / dt;
}

static bool is_inactive_state(CFStringRef stateName) {
    if (!stateName) return true;
    return CFStringCompare(stateName, CFSTR("OFF"), kCFCompareCaseInsensitive) == kCFCompareEqualTo ||
           CFStringCompare(stateName, CFSTR("IDLE"), kCFCompareCaseInsensitive) == kCFCompareEqualTo ||
           CFStringCompare(stateName, CFSTR("DOWN"), kCFCompareCaseInsensitive) == kCFCompareEqualTo ||
           CFStringCompare(stateName, CFSTR("NON_IDLE"), kCFCompareCaseInsensitive) == kCFCompareEqualTo;
}

static bool parse_mhz_from_state(CFStringRef stateName, double *outMHz) {
    if (!stateName || !outMHz || is_inactive_state(stateName)) return false;
    char buf[64];
    if (!CFStringGetCString(stateName, buf, sizeof(buf), kCFStringEncodingUTF8)) {
        return false;
    }
    const char *p = buf;
    while (*p && !(*p >= '0' && *p <= '9')) p++;
    if (!*p) return false;
    double number = strtod(p, NULL);
    if (number < 50.0 || number > 10000.0) return false;
    *outMHz = number;
    return true;
}

static bool cfstring_contains(CFStringRef s, CFStringRef needle) {
    if (!s || !needle) return false;
    return CFStringFind(s, needle, kCFCompareCaseInsensitive).location != kCFNotFound;
}

StatIOReportHandle *stat_ioreport_create(void) {
    CFDictionaryRef energy = IOReportCopyChannelsInGroup(CFSTR("Energy Model"), NULL, 0, 0, 0);
    CFDictionaryRef gpuStats = IOReportCopyChannelsInGroup(CFSTR("GPU Stats"), CFSTR("GPU Performance States"), 0, 0, 0);
    CFDictionaryRef cpuStats = IOReportCopyChannelsInGroup(CFSTR("CPU Stats"), CFSTR("CPU Complex Performance States"), 0, 0, 0);
    if (!cpuStats) {
        cpuStats = IOReportCopyChannelsInGroup(CFSTR("CPU Stats"), CFSTR("CPU Core Performance States"), 0, 0, 0);
    }

    CFMutableDictionaryRef merged = NULL;
    if (energy) {
        merged = CFDictionaryCreateMutableCopy(kCFAllocatorDefault, 0, energy);
        CFRelease(energy);
    }
    if (gpuStats) {
        if (!merged) {
            merged = CFDictionaryCreateMutableCopy(kCFAllocatorDefault, 0, gpuStats);
        } else {
            IOReportMergeChannels(merged, gpuStats, NULL);
        }
        CFRelease(gpuStats);
    }
    if (cpuStats) {
        if (!merged) {
            merged = CFDictionaryCreateMutableCopy(kCFAllocatorDefault, 0, cpuStats);
        } else {
            IOReportMergeChannels(merged, cpuStats, NULL);
        }
        CFRelease(cpuStats);
    }
    if (!merged) return NULL;

    CFMutableDictionaryRef subscribedChannels = NULL;
    IOReportSubscriptionRef sub = IOReportCreateSubscription(NULL, merged, &subscribedChannels, 0, NULL);
    CFRelease(merged);
    if (!sub || !subscribedChannels) {
        if (subscribedChannels) CFRelease(subscribedChannels);
        return NULL;
    }

    StatIOReportHandle *h = (StatIOReportHandle *)calloc(1, sizeof(StatIOReportHandle));
    if (!h) {
        CFRelease(subscribedChannels);
        CFRelease(sub);
        return NULL;
    }
    h->subscription = sub;
    h->channels = subscribedChannels;
    h->prevSample = NULL;
    h->prevTime = 0.0;
    int levels = read_sysctl_int("hw.nperflevels");
    if (levels >= 2) {
        for (int i = 0; i < levels; i++) {
            char nameKey[64];
            char countKey[64];
            char levelName[64];
            snprintf(nameKey, sizeof(nameKey), "hw.perflevel%d.name", i);
            snprintf(countKey, sizeof(countKey), "hw.perflevel%d.logicalcpu", i);
            int cnt = read_sysctl_int(countKey);
            if (cnt <= 0) continue;
            bool hasName = read_sysctl_string(nameKey, levelName, sizeof(levelName));
            if (hasName && strcasestr(levelName, "efficiency") != NULL) {
                h->eCoreCount += cnt;
            } else if (levels >= 3 && i > 0) {
                h->mCoreCount += cnt;
            } else {
                h->pCoreCount += cnt;
            }
        }
    } else {
        h->pCoreCount = read_sysctl_int("hw.perflevel0.logicalcpu");
        h->eCoreCount = read_sysctl_int("hw.perflevel1.logicalcpu");
    }
    load_pmgr_frequencies(h);
    return h;
}

bool stat_ioreport_sample_delta(StatIOReportHandle *handle, StatIOReportMetrics *outMetrics) {
    if (!handle || !outMetrics) return false;
    memset(outMetrics, 0, sizeof(*outMetrics));

    double now = stat_monotonic_seconds();
    CFDictionaryRef sample = IOReportCreateSamples(handle->subscription, handle->channels, NULL);
    if (!sample) return false;

    if (!handle->prevSample) {
        handle->prevSample = sample;
        handle->prevTime = now;
        return false;
    }

    double dt = now - handle->prevTime;
    CFDictionaryRef delta = IOReportCreateSamplesDelta(handle->prevSample, sample, NULL);
    CFRelease(handle->prevSample);
    handle->prevSample = sample;
    handle->prevTime = now;

    if (!delta || dt <= 0.01) {
        if (delta) CFRelease(delta);
        return false;
    }

    CFArrayRef items = (CFArrayRef)CFDictionaryGetValue(delta, CFSTR("IOReportChannels"));
    if (items && CFGetTypeID(items) == CFArrayGetTypeID()) {
        CFIndex count = CFArrayGetCount(items);
        double explicitCPUPower = 0.0;
        double fallbackClusterCPUPower = 0.0;
        double eFreqSum = 0.0, eFreqWeight = 0.0;
        double pFreqSum = 0.0, pFreqWeight = 0.0;
        double mFreqSum = 0.0, mFreqWeight = 0.0;
        double cpuIdleFloorSum = 0.0;
        int cpuIdleFloorCount = 0;
        double gpuFreqSum = 0.0, gpuFreqWeight = 0.0;
        double gpuActiveRes = 0.0, gpuTotalRes = 0.0;

        for (CFIndex i = 0; i < count; i++) {
            CFDictionaryRef ch = (CFDictionaryRef)CFArrayGetValueAtIndex(items, i);
            if (!ch || CFGetTypeID(ch) != CFDictionaryGetTypeID()) continue;

            CFStringRef group = IOReportChannelGetGroup(ch);
            CFStringRef name = IOReportChannelGetChannelName(ch);
            CFStringRef unit = IOReportChannelGetUnitLabel(ch);
            if (!group || !name) continue;

            if (CFStringCompare(group, CFSTR("Energy Model"), 0) == kCFCompareEqualTo) {
                int64_t val = IOReportSimpleGetIntegerValue(ch, 0);
                double watts = energy_to_watts(val, unit, dt);
                if (watts <= 0.0 || watts > 500.0) continue;

                if (CFStringCompare(name, CFSTR("CPU Energy"), 0) == kCFCompareEqualTo) {
                    explicitCPUPower += watts;
                } else if (CFStringCompare(name, CFSTR("ECPU"), 0) == kCFCompareEqualTo ||
                           CFStringCompare(name, CFSTR("PCPU"), 0) == kCFCompareEqualTo ||
                           CFStringCompare(name, CFSTR("MCPU"), 0) == kCFCompareEqualTo ||
                           CFStringCompare(name, CFSTR("SCPU"), 0) == kCFCompareEqualTo) {
                    fallbackClusterCPUPower += watts;
                } else if (CFStringCompare(name, CFSTR("GPU Energy"), 0) == kCFCompareEqualTo) {
                    outMetrics->gpuPowerWatts += watts;
                } else if (CFStringHasPrefix(name, CFSTR("ANE")) && !cfstring_contains(name, CFSTR("_SRAM"))) {
                    outMetrics->anePowerWatts += watts;
                } else if (CFStringHasPrefix(name, CFSTR("DRAM")) && !cfstring_contains(name, CFSTR("_SRAM"))) {
                    outMetrics->dramPowerWatts += watts;
                }
            } else if (CFStringCompare(group, CFSTR("GPU Stats"), 0) == kCFCompareEqualTo) {
                int32_t sc = IOReportStateGetCount(ch);
                int32_t offset = -1;
                int32_t activeCount = 0;
                for (int32_t s = 0; s < sc; s++) {
                    CFStringRef sname = IOReportStateGetNameForIndex(ch, s);
                    if (!is_inactive_state(sname)) {
                        if (offset < 0) offset = s;
                        activeCount++;
                    }
                }
                bool exactTableMatch = (handle->gpuFreqCount > 0 && activeCount == handle->gpuFreqCount);
                for (int32_t s = 0; s < sc; s++) {
                    int64_t res = IOReportStateGetResidency(ch, s);
                    if (res <= 0) continue;
                    gpuTotalRes += (double)res;
                    CFStringRef sname = IOReportStateGetNameForIndex(ch, s);
                    if (!is_inactive_state(sname)) {
                        gpuActiveRes += (double)res;
                        double mhz = 0.0;
                        int pIdx = 0;
                        if (parse_pstate_index(sname, &pIdx) && pIdx - 1 < handle->gpuFreqCount && handle->gpuFreqs[pIdx - 1] > 0.0) {
                            mhz = handle->gpuFreqs[pIdx - 1];
                        } else if (exactTableMatch && offset >= 0) {
                            int idx = s - offset;
                            if (idx >= 0 && idx < handle->gpuFreqCount && handle->gpuFreqs[idx] > 0.0) {
                                mhz = handle->gpuFreqs[idx];
                            }
                        } else {
                            parse_mhz_from_state(sname, &mhz);
                        }
                        if (mhz > 0.0) {
                            gpuFreqSum += mhz * (double)res;
                            gpuFreqWeight += (double)res;
                        }
                    }
                }
            } else if (CFStringCompare(group, CFSTR("CPU Stats"), 0) == kCFCompareEqualTo) {
                if (cfstring_contains(name, CFSTR("CPM")) || cfstring_contains(name, CFSTR("_IDLE"))) {
                    continue;
                }
                const double *table = NULL;
                int tableCount = 0;
                double *clusterSum = NULL;
                double *clusterWeight = NULL;
                if (cfstring_contains(name, CFSTR("ECPU")) || cfstring_contains(name, CFSTR("EACC"))) {
                    table = handle->eFreqs;
                    tableCount = handle->eFreqCount;
                    clusterSum = &eFreqSum;
                    clusterWeight = &eFreqWeight;
                } else if (cfstring_contains(name, CFSTR("MCPU"))) {
                    table = (handle->mFreqCount > 0) ? handle->mFreqs : handle->pFreqs;
                    tableCount = (handle->mFreqCount > 0) ? handle->mFreqCount : handle->pFreqCount;
                    clusterSum = &mFreqSum;
                    clusterWeight = &mFreqWeight;
                } else if (cfstring_contains(name, CFSTR("PCPU")) || cfstring_contains(name, CFSTR("PACC")) || cfstring_contains(name, CFSTR("SCPU"))) {
                    table = handle->pFreqs;
                    tableCount = handle->pFreqCount;
                    clusterSum = &pFreqSum;
                    clusterWeight = &pFreqWeight;
                } else {
                    continue;
                }

                int32_t sc = IOReportStateGetCount(ch);
                int32_t offset = -1;
                int32_t activeCount = 0;
                for (int32_t s = 0; s < sc; s++) {
                    CFStringRef sname = IOReportStateGetNameForIndex(ch, s);
                    if (!is_inactive_state(sname)) {
                        if (offset < 0) offset = s;
                        activeCount++;
                    }
                }
                bool exactTableMatch = (tableCount > 0 && activeCount == tableCount);
                if (exactTableMatch && table[0] > 0.0) {
                    cpuIdleFloorSum += table[0];
                    cpuIdleFloorCount++;
                }

                for (int32_t s = 0; s < sc; s++) {
                    int64_t res = IOReportStateGetResidency(ch, s);
                    if (res <= 0) continue;
                    CFStringRef sname = IOReportStateGetNameForIndex(ch, s);
                    if (is_inactive_state(sname)) continue;

                    double mhz = 0.0;
                    if (exactTableMatch && offset >= 0) {
                        int idx = s - offset;
                        if (idx >= 0 && idx < tableCount && table[idx] > 0.0) {
                            mhz = table[idx];
                        }
                    } else {
                        parse_mhz_from_state(sname, &mhz);
                    }
                    if (mhz > 0.0) {
                        *clusterSum += mhz * (double)res;
                        *clusterWeight += (double)res;
                    }
                }
            }
        }

        outMetrics->cpuPowerWatts = (explicitCPUPower > 0.0) ? explicitCPUPower : fallbackClusterCPUPower;
        outMetrics->hasPower = (outMetrics->cpuPowerWatts > 0.0 ||
                                outMetrics->gpuPowerWatts > 0.0 ||
                                outMetrics->anePowerWatts > 0.0 ||
                                outMetrics->dramPowerWatts > 0.0);
        if (outMetrics->hasPower && outMetrics->cpuPowerWatts > 0.0) {
            outMetrics->packagePowerWatts = outMetrics->cpuPowerWatts + outMetrics->gpuPowerWatts + outMetrics->anePowerWatts + outMetrics->dramPowerWatts;
        } else {
            outMetrics->packagePowerWatts = 0.0;
        }

        // Core-count-weighted cluster average matching legacy Stats.
        double weightedFreq = 0.0;
        double totalClusterCores = 0.0;
        if (eFreqWeight > 0.0) {
            double eAvg = eFreqSum / eFreqWeight;
            double w = (handle->eCoreCount > 0) ? (double)handle->eCoreCount : 1.0;
            weightedFreq += eAvg * w;
            totalClusterCores += w;
        }
        if (pFreqWeight > 0.0) {
            double pAvg = pFreqSum / pFreqWeight;
            double w = (handle->pCoreCount > 0) ? (double)handle->pCoreCount : 1.0;
            weightedFreq += pAvg * w;
            totalClusterCores += w;
        }
        if (mFreqWeight > 0.0) {
            double mAvg = mFreqSum / mFreqWeight;
            double w = (handle->mCoreCount > 0) ? (double)handle->mCoreCount : ((handle->pCoreCount > 0) ? (double)handle->pCoreCount : 1.0);
            weightedFreq += mAvg * w;
            totalClusterCores += w;
        }
        if (totalClusterCores > 0.0) {
            outMetrics->cpuFreqMHz = weightedFreq / totalClusterCores;
            outMetrics->hasCPUFreq = true;
        } else if (cpuIdleFloorCount > 0) {
            outMetrics->cpuFreqMHz = cpuIdleFloorSum / (double)cpuIdleFloorCount;
            outMetrics->hasCPUFreq = true;
        }
        if (gpuFreqWeight > 0.0) {
            outMetrics->gpuFreqMHz = gpuFreqSum / gpuFreqWeight;
            outMetrics->hasGPUFreq = true;
        }
        if (gpuTotalRes > 0.0) {
            outMetrics->gpuActiveRatio = gpuActiveRes / gpuTotalRes;
            if (outMetrics->gpuActiveRatio < 0.0) outMetrics->gpuActiveRatio = 0.0;
            if (outMetrics->gpuActiveRatio > 1.0) outMetrics->gpuActiveRatio = 1.0;
            outMetrics->hasGPUActive = true;
        }
    }

    CFRelease(delta);
    return true;
}

void stat_ioreport_destroy(StatIOReportHandle *handle) {
    if (!handle) return;
    if (handle->prevSample) CFRelease(handle->prevSample);
    if (handle->channels) CFRelease(handle->channels);
    if (handle->subscription) CFRelease(handle->subscription);
    free(handle);
}
