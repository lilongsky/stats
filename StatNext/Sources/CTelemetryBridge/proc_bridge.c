#include <libproc.h>
#include <mach/mach_time.h>
#include <stdlib.h>
#include <string.h>
#include <sys/resource.h>
#include "CTelemetryBridge.h"

static mach_timebase_info_data_t gTimebase = {0, 0};

static void extract_outermost_app_path(const char *execPath, char *outBuf, size_t outSize) {
    if (!outBuf || outSize == 0) return;
    outBuf[0] = '\0';
    if (!execPath || execPath[0] == '\0') return;

    const char *match = strstr(execPath, ".app/");
    size_t copyLen = 0;
    if (match) {
        copyLen = (size_t)(match - execPath) + 4; // include ".app"
    } else {
        size_t len = strlen(execPath);
        if (len >= 4 && strcmp(execPath + len - 4, ".app") == 0) {
            copyLen = len;
        }
    }
    if (copyLen == 0) return;
    if (copyLen >= outSize) {
        copyLen = outSize - 1;
    }
    memcpy(outBuf, execPath, copyLen);
    outBuf[copyLen] = '\0';
}

static void ensure_timebase(void) {
    if (gTimebase.denom == 0) {
        mach_timebase_info(&gTimebase);
    }
}

double stat_monotonic_seconds(void) {
    ensure_timebase();
    uint64_t ticks = mach_absolute_time();
    return (double)ticks * (double)gTimebase.numer / (double)gTimebase.denom * 1e-9;
}

int stat_list_processes(StatRawProcess *outProcs, int maxCount) {
    if (!outProcs || maxCount <= 0) return 0;

    int estimated = proc_listallpids(NULL, 0);
    if (estimated <= 0) return 0;
    int capacity = estimated + 64;
    pid_t *pids = (pid_t *)calloc((size_t)capacity, sizeof(pid_t));
    if (!pids) return 0;

    int pidCount = proc_listallpids(pids, capacity * (int)sizeof(pid_t));
    if (pidCount <= 0) {
        free(pids);
        return 0;
    }
    if (pidCount > capacity) {
        pidCount = capacity;
    }
    int written = 0;
    ensure_timebase();

    for (int i = 0; i < pidCount && written < maxCount; i++) {
        pid_t pid = pids[i];
        if (pid <= 0) continue;

        StatRawProcess entry;
        memset(&entry, 0, sizeof(entry));
        entry.pid = pid;

        struct proc_taskallinfo all;
        if (proc_pidinfo(pid, PROC_PIDTASKALLINFO, 0, &all, sizeof(all)) == (int)sizeof(all)) {
            entry.ppid = (int32_t)all.pbsd.pbi_ppid;
            entry.residentBytes = all.ptinfo.pti_resident_size;
            uint64_t totalTicks = all.ptinfo.pti_total_user + all.ptinfo.pti_total_system;
            entry.totalCPUNanos = (totalTicks * (uint64_t)gTimebase.numer) / (uint64_t)gTimebase.denom;
            if (all.pbsd.pbi_name[0] != '\0') {
                strlcpy(entry.name, all.pbsd.pbi_name, sizeof(entry.name));
            } else if (all.pbsd.pbi_comm[0] != '\0') {
                strlcpy(entry.name, all.pbsd.pbi_comm, sizeof(entry.name));
            }
        } else {
            struct proc_taskinfo ti;
            int ret = proc_pidinfo(pid, PROC_PIDTASKINFO, 0, &ti, sizeof(ti));
            if (ret != (int)sizeof(ti)) continue;
            entry.residentBytes = ti.pti_resident_size;
            uint64_t totalTicks = ti.pti_total_user + ti.pti_total_system;
            entry.totalCPUNanos = (totalTicks * (uint64_t)gTimebase.numer) / (uint64_t)gTimebase.denom;
        }

        if (entry.name[0] == '\0') {
            char nameBuf[PROC_PIDPATHINFO_MAXSIZE];
            if (proc_name(pid, nameBuf, sizeof(nameBuf)) > 0) {
                strlcpy(entry.name, nameBuf, sizeof(entry.name));
            } else {
                snprintf(entry.name, sizeof(entry.name), "pid %d", pid);
            }
        }

        char pathBuf[PROC_PIDPATHINFO_MAXSIZE];
        if (proc_pidpath(pid, pathBuf, sizeof(pathBuf)) > 0) {
            extract_outermost_app_path(pathBuf, entry.appBundlePath, sizeof(entry.appBundlePath));
        }

        struct rusage_info_v2 ri;
        if (proc_pid_rusage(pid, RUSAGE_INFO_V2, (rusage_info_t *)&ri) == 0) {
            if (ri.ri_phys_footprint > 0) {
                entry.residentBytes = ri.ri_phys_footprint;
            }
            entry.diskReadBytes = ri.ri_diskio_bytesread;
            entry.diskWriteBytes = ri.ri_diskio_byteswritten;
        }

        outProcs[written++] = entry;
    }

    free(pids);
    return written;
}
