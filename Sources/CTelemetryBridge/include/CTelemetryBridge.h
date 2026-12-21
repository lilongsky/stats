#ifndef C_TELEMETRY_BRIDGE_H
#define C_TELEMETRY_BRIDGE_H

#include <stdint.h>
#include <stdbool.h>
#include <stddef.h>
#include <CoreFoundation/CoreFoundation.h>

#ifdef __cplusplus
extern "C" {
#endif

// MARK: - HID Sensors (Apple Silicon)

typedef struct {
    char name[96];
    double value;
} StatHIDSensorEntry;

/// Read Apple Silicon HID sensors for a given page/usage/eventType.
/// Uses a cached IOHIDEventSystemClient and service list (refreshed every 120s).
/// Returns number of entries written (up to maxCount).
int stat_hid_read_sensors(int page, int usage, int32_t eventType, StatHIDSensorEntry *outEntries, int maxCount);

/// Read a single named Apple Silicon HID sensor (O(1) lookup after caching).
/// Returns true if found and written to *outValue.
bool stat_hid_read_single_sensor(int page, int usage, int32_t eventType, const char *productName, double *outValue);

/// Force reset of cached HID clients (e.g., after wake or hardware change).
void stat_hid_reset(void);

// MARK: - Shared IOReport Subscription

typedef struct StatIOReportHandle StatIOReportHandle;

typedef struct {
    double cpuPowerWatts;
    double gpuPowerWatts;
    double anePowerWatts;
    double dramPowerWatts;
    double packagePowerWatts;
    double cpuFreqMHz;
    double gpuFreqMHz;
    double gpuActiveRatio;
    bool hasPower;
    bool hasCPUFreq;
    bool hasGPUFreq;
    bool hasGPUActive;
} StatIOReportMetrics;

/// Creates a single shared IOReport subscription covering Energy Model + CPU/GPU Stats.
/// Returns NULL if unavailable on the host.
StatIOReportHandle *stat_ioreport_create(void);

/// Computes delta metrics since the previous call. First call initializes baseline and returns false.
bool stat_ioreport_sample_delta(StatIOReportHandle *handle, StatIOReportMetrics *outMetrics);

/// Frees the subscription and cached sample dictionary.
void stat_ioreport_destroy(StatIOReportHandle *handle);

// MARK: - SMC (Read-Only Core + Separate Write Entrypoints for StatFanHelper)

typedef struct {
    char key[5];
    char type[5];
    uint32_t dataSize;
    uint8_t bytes[32];
} StatSMCVal;

typedef struct {
    int id;
    char name[64];
    double rpm;
    double minRPM;
    double maxRPM;
    int mode; // 0 = auto, 1 = forced, -1 = unknown
} StatFanInfo;

bool stat_smc_open(void);
void stat_smc_close(void);
bool stat_smc_read_key(const char *key, StatSMCVal *outVal);
bool stat_smc_read_double(const char *key, double *outValue);
int stat_smc_read_fans(StatFanInfo *outFans, int maxCount);

// Write operations (intended exclusively for privileged StatFanHelper).
bool stat_smc_set_fan_mode(int fanID, int mode);
bool stat_smc_set_fan_speed(int fanID, double rpm);
bool stat_smc_reset_all_fans(void);

// MARK: - Low-Overhead Process Sampling (libproc, zero fork/exec)

typedef struct {
    int32_t pid;
    int32_t ppid;
    char name[64];
    char appBundlePath[256]; // outermost *.app bundle path from proc_pidpath, or empty
    uint64_t residentBytes; // phys_footprint when available, else resident RSS
    uint64_t totalCPUNanos; // user + system nanoseconds
    uint64_t diskReadBytes;
    uint64_t diskWriteBytes;
} StatRawProcess;

/// Collects raw process telemetry via libproc without spawning ps/top/nettop.
/// Returns number of entries written (up to maxCount).
int stat_list_processes(StatRawProcess *outProcs, int maxCount);

// MARK: - Read-Only NVMe SMART

typedef struct {
    bool valid;
    char productName[96];
    double temperatureC;
    int healthPercent;
    int powerCycles;
    int powerOnHours;
    int availableSparePercent;
    uint64_t totalReadBytes;
    uint64_t totalWrittenBytes;
} StatNVMeSmartInfo;

/// Reads read-only NVMe SMART attributes from the first capable IOBlockStorageDevice.
/// Returns true if valid data was written to *outInfo.
bool stat_read_primary_nvme_smart(StatNVMeSmartInfo *outInfo);

/// Reads read-only NVMe SMART attributes for the specific BSD media name (e.g. "disk0"),
/// walking its IOKit parent ancestry to the owning IOBlockStorageDevice.
/// Falls back to the first capable device when bsdName is NULL or empty.
bool stat_read_nvme_smart_for_bsd(const char *bsdName, StatNVMeSmartInfo *outInfo);

// MARK: - Private Disk Helper / Dynamic Storage Info

/// Calls mach_absolute_time converted to seconds using cached timebase.
double stat_monotonic_seconds(void);

#ifdef __cplusplus
}
#endif

#endif /* C_TELEMETRY_BRIDGE_H */
