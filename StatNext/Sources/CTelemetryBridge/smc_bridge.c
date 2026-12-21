#include <IOKit/IOKitLib.h>
#include <pthread.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include "CTelemetryBridge.h"

#define KERNEL_INDEX_SMC 2
#define SMC_CMD_READ_BYTES 5
#define SMC_CMD_WRITE_BYTES 6
#define SMC_CMD_READ_KEYINFO 9

typedef struct {
    char major;
    char minor;
    char build;
    char reserved[1];
    uint16_t release;
} SMCKeyData_vers_t;

typedef struct {
    uint16_t version;
    uint16_t length;
    uint32_t cpuPLimit;
    uint32_t gpuPLimit;
    uint32_t memPLimit;
} SMCKeyData_pLimitData_t;

typedef struct {
    uint32_t dataSize;
    uint32_t dataType;
    char dataAttributes;
} SMCKeyData_keyInfo_t;

typedef uint8_t SMCBytes_t[32];

typedef struct {
    uint32_t key;
    SMCKeyData_vers_t vers;
    SMCKeyData_pLimitData_t pLimitData;
    SMCKeyData_keyInfo_t keyInfo;
    uint8_t result;
    uint8_t status;
    uint8_t data8;
    uint32_t data32;
    SMCBytes_t bytes;
} SMCKeyData_t;

typedef struct {
    uint32_t key;
    SMCKeyData_keyInfo_t keyInfo;
    bool valid;
} SMCKeyInfoCacheEntry;

#define SMC_CACHE_SIZE 256

static pthread_mutex_t gSMCLock = PTHREAD_MUTEX_INITIALIZER;
static io_connect_t gSMCConn = 0;
static SMCKeyInfoCacheEntry gKeyInfoCache[SMC_CACHE_SIZE];

static uint32_t smc_str_to_u32(const char *str) {
    uint32_t v = 0;
    for (int i = 0; i < 4 && str[i]; i++) {
        v = (v << 8) | (uint8_t)str[i];
    }
    return v;
}

static void smc_u32_to_str(uint32_t v, char out[5]) {
    out[0] = (char)((v >> 24) & 0xFF);
    out[1] = (char)((v >> 16) & 0xFF);
    out[2] = (char)((v >> 8) & 0xFF);
    out[3] = (char)(v & 0xFF);
    out[4] = '\0';
}

static bool smc_call_locked(SMCKeyData_t *input, SMCKeyData_t *output) {
    if (!gSMCConn) return false;
    size_t inSize = sizeof(SMCKeyData_t);
    size_t outSize = sizeof(SMCKeyData_t);
    kern_return_t kr = IOConnectCallStructMethod(gSMCConn, KERNEL_INDEX_SMC, input, inSize, output, &outSize);
    return kr == kIOReturnSuccess;
}

static bool smc_get_keyinfo_locked(uint32_t key, SMCKeyData_keyInfo_t *outInfo) {
    uint32_t slot = (key * 2654435761u) % SMC_CACHE_SIZE;
    if (gKeyInfoCache[slot].valid && gKeyInfoCache[slot].key == key) {
        *outInfo = gKeyInfoCache[slot].keyInfo;
        return true;
    }
    SMCKeyData_t inData, outData;
    memset(&inData, 0, sizeof(inData));
    memset(&outData, 0, sizeof(outData));
    inData.key = key;
    inData.data8 = SMC_CMD_READ_KEYINFO;
    if (!smc_call_locked(&inData, &outData) || outData.result != 0) {
        return false;
    }
    gKeyInfoCache[slot].key = key;
    gKeyInfoCache[slot].keyInfo = outData.keyInfo;
    gKeyInfoCache[slot].valid = true;
    *outInfo = outData.keyInfo;
    return true;
}

bool stat_smc_open(void) {
    pthread_mutex_lock(&gSMCLock);
    if (gSMCConn != 0) {
        pthread_mutex_unlock(&gSMCLock);
        return true;
    }
    io_service_t service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSMC"));
    if (!service) {
        pthread_mutex_unlock(&gSMCLock);
        return false;
    }
    io_connect_t conn = 0;
    kern_return_t kr = IOServiceOpen(service, mach_task_self(), 0, &conn);
    IOObjectRelease(service);
    if (kr != kIOReturnSuccess || !conn) {
        pthread_mutex_unlock(&gSMCLock);
        return false;
    }
    gSMCConn = conn;
    memset(gKeyInfoCache, 0, sizeof(gKeyInfoCache));
    pthread_mutex_unlock(&gSMCLock);
    return true;
}

void stat_smc_close(void) {
    pthread_mutex_lock(&gSMCLock);
    if (gSMCConn) {
        IOServiceClose(gSMCConn);
        gSMCConn = 0;
    }
    memset(gKeyInfoCache, 0, sizeof(gKeyInfoCache));
    pthread_mutex_unlock(&gSMCLock);
}

static bool smc_read_key_locked(const char *key, StatSMCVal *outVal) {
    if (!key || strlen(key) < 4 || !outVal || !gSMCConn) return false;
    uint32_t k = smc_str_to_u32(key);
    SMCKeyData_keyInfo_t info;
    if (!smc_get_keyinfo_locked(k, &info)) return false;
    if (info.dataSize > 32) return false;

    SMCKeyData_t inData, outData;
    memset(&inData, 0, sizeof(inData));
    memset(&outData, 0, sizeof(outData));
    inData.key = k;
    inData.keyInfo.dataSize = info.dataSize;
    inData.data8 = SMC_CMD_READ_BYTES;
    if (!smc_call_locked(&inData, &outData) || outData.result != 0) {
        return false;
    }

    memset(outVal, 0, sizeof(*outVal));
    strlcpy(outVal->key, key, 5);
    smc_u32_to_str(info.dataType, outVal->type);
    outVal->dataSize = info.dataSize;
    memcpy(outVal->bytes, outData.bytes, info.dataSize);
    return true;
}

bool stat_smc_read_key(const char *key, StatSMCVal *outVal) {
    pthread_mutex_lock(&gSMCLock);
    if (!gSMCConn) {
        pthread_mutex_unlock(&gSMCLock);
        if (!stat_smc_open()) return false;
        pthread_mutex_lock(&gSMCLock);
    }
    bool ok = smc_read_key_locked(key, outVal);
    pthread_mutex_unlock(&gSMCLock);
    return ok;
}

static bool smc_decode_double(const StatSMCVal *v, double *outValue) {
    if (!v || !outValue || v->dataSize == 0) return false;
    const uint8_t *b = v->bytes;
    if (strcmp(v->type, "flt ") == 0 && v->dataSize == 4) {
        float f = 0.0f;
        memcpy(&f, b, 4);
        *outValue = (double)f;
        return true;
    }
    if (strcmp(v->type, "sp78") == 0 && v->dataSize == 2) {
        int16_t raw = (int16_t)((b[0] << 8) | b[1]);
        *outValue = (double)raw / 256.0;
        return true;
    }
    if (strcmp(v->type, "fpe2") == 0 && v->dataSize == 2) {
        uint16_t raw = (uint16_t)((b[0] << 8) | b[1]);
        *outValue = (double)raw / 4.0;
        return true;
    }
    if (strcmp(v->type, "ui8 ") == 0 && v->dataSize == 1) {
        *outValue = (double)b[0];
        return true;
    }
    if (strcmp(v->type, "ui16") == 0 && v->dataSize == 2) {
        uint16_t raw = (uint16_t)((b[0] << 8) | b[1]);
        *outValue = (double)raw;
        return true;
    }
    if (strcmp(v->type, "ui32") == 0 && v->dataSize == 4) {
        uint32_t raw = ((uint32_t)b[0] << 24) | ((uint32_t)b[1] << 16) | ((uint32_t)b[2] << 8) | b[3];
        *outValue = (double)raw;
        return true;
    }
    if (strcmp(v->type, "ioft") == 0 && v->dataSize == 8) {
        uint64_t raw = 0;
        memcpy(&raw, b, 8);
        *outValue = (double)raw / 65536.0;
        return true;
    }
    return false;
}

bool stat_smc_read_double(const char *key, double *outValue) {
    StatSMCVal v;
    if (!stat_smc_read_key(key, &v)) return false;
    return smc_decode_double(&v, outValue);
}

int stat_smc_read_fans(StatFanInfo *outFans, int maxCount) {
    if (!outFans || maxCount <= 0) return 0;
    double countVal = 0.0;
    if (!stat_smc_read_double("FNum", &countVal)) return 0;
    int fanCount = (int)countVal;
    if (fanCount <= 0) return 0;
    if (fanCount > maxCount) fanCount = maxCount;
    if (fanCount > 8) fanCount = 8;

    int written = 0;
    for (int i = 0; i < fanCount; i++) {
        StatFanInfo info;
        memset(&info, 0, sizeof(info));
        info.id = i;
        info.mode = -1;
        snprintf(info.name, sizeof(info.name), "Fan %d", i + 1);

        char key[5];
        snprintf(key, sizeof(key), "F%dAc", i);
        stat_smc_read_double(key, &info.rpm);

        snprintf(key, sizeof(key), "F%dMn", i);
        stat_smc_read_double(key, &info.minRPM);

        snprintf(key, sizeof(key), "F%dMx", i);
        stat_smc_read_double(key, &info.maxRPM);

        snprintf(key, sizeof(key), "F%dMd", i);
        double modeVal = -1.0;
        if (stat_smc_read_double(key, &modeVal)) {
            info.mode = (int)modeVal;
        } else {
            snprintf(key, sizeof(key), "F%dmd", i);
            if (stat_smc_read_double(key, &modeVal)) {
                info.mode = (int)modeVal;
            } else {
                StatSMCVal fs;
                if (stat_smc_read_key("FS! ", &fs) && fs.dataSize == 2) {
                    uint16_t mask = (uint16_t)((fs.bytes[0] << 8) | fs.bytes[1]);
                    info.mode = (mask & (1u << i)) ? 1 : 0;
                } else {
                    info.mode = -1;
                }
            }
        }

        outFans[written++] = info;
    }
    return written;
}

static bool smc_write_key_locked(const char *key, const uint8_t *bytes, uint32_t size) {
    if (!key || strlen(key) < 4 || !bytes || size == 0 || size > 32 || !gSMCConn) return false;
    uint32_t k = smc_str_to_u32(key);
    SMCKeyData_keyInfo_t info;
    if (!smc_get_keyinfo_locked(k, &info)) return false;
    if (info.dataSize != size) return false;

    SMCKeyData_t inData, outData;
    memset(&inData, 0, sizeof(inData));
    memset(&outData, 0, sizeof(outData));
    inData.key = k;
    inData.keyInfo.dataSize = info.dataSize;
    inData.data8 = SMC_CMD_WRITE_BYTES;
    memcpy(inData.bytes, bytes, size);
    return smc_call_locked(&inData, &outData) && outData.result == 0;
}

bool stat_smc_set_fan_mode(int fanID, int mode) {
    if (fanID < 0 || fanID > 7 || (mode != 0 && mode != 1)) return false;
    if (!stat_smc_open()) return false;

    pthread_mutex_lock(&gSMCLock);
    // Unlock diagnostic fan control on Apple Silicon when entering forced mode
    if (mode == 1) {
        uint8_t unlock = 1;
        smc_write_key_locked("Ftst", &unlock, 1);
    }
    char key[5];
    snprintf(key, sizeof(key), "F%dMd", fanID);
    uint8_t byteMode = (uint8_t)mode;
    bool ok = smc_write_key_locked(key, &byteMode, 1);
    if (!ok) {
        snprintf(key, sizeof(key), "F%dmd", fanID);
        ok = smc_write_key_locked(key, &byteMode, 1);
    }
    if (!ok) {
        // Fallback to FS! bitmask
        StatSMCVal fs;
        if (smc_read_key_locked("FS! ", &fs) && fs.dataSize == 2) {
            uint16_t mask = (uint16_t)((fs.bytes[0] << 8) | fs.bytes[1]);
            if (mode == 1) mask |= (uint16_t)(1u << fanID);
            else mask &= (uint16_t)~(1u << fanID);
            uint8_t outBytes[2] = { (uint8_t)((mask >> 8) & 0xFF), (uint8_t)(mask & 0xFF) };
            ok = smc_write_key_locked("FS! ", outBytes, 2);
        }
    }
    pthread_mutex_unlock(&gSMCLock);
    return ok;
}

bool stat_smc_set_fan_speed(int fanID, double rpm) {
    if (fanID < 0 || fanID > 7 || !(rpm >= 0.0 && rpm <= 12000.0)) return false;
    if (!stat_smc_open()) return false;

    char key[5];
    snprintf(key, sizeof(key), "F%dTg", fanID);
    pthread_mutex_lock(&gSMCLock);
    SMCKeyData_keyInfo_t info;
    if (!smc_get_keyinfo_locked(smc_str_to_u32(key), &info)) {
        pthread_mutex_unlock(&gSMCLock);
        return false;
    }
    char typeStr[5];
    smc_u32_to_str(info.dataType, typeStr);
    bool ok = false;
    if (strcmp(typeStr, "flt ") == 0 && info.dataSize == 4) {
        float f = (float)rpm;
        uint8_t bytes[4];
        memcpy(bytes, &f, 4);
        ok = smc_write_key_locked(key, bytes, 4);
    } else if (strcmp(typeStr, "fpe2") == 0 && info.dataSize == 2) {
        uint16_t raw = (uint16_t)(rpm * 4.0);
        uint8_t bytes[2] = { (uint8_t)((raw >> 8) & 0xFF), (uint8_t)(raw & 0xFF) };
        ok = smc_write_key_locked(key, bytes, 2);
    }
    pthread_mutex_unlock(&gSMCLock);
    return ok;
}

bool stat_smc_reset_all_fans(void) {
    double countVal = 0.0;
    if (!stat_smc_read_double("FNum", &countVal)) return false;
    int fanCount = (int)countVal;
    if (fanCount < 0) fanCount = 0;
    if (fanCount > 8) fanCount = 8;
    bool allOK = true;
    for (int i = 0; i < fanCount; i++) {
        if (!stat_smc_set_fan_mode(i, 0)) {
            allOK = false;
        }
    }
    pthread_mutex_lock(&gSMCLock);
    SMCKeyData_keyInfo_t ftstInfo;
    if (smc_get_keyinfo_locked(smc_str_to_u32("Ftst"), &ftstInfo)) {
        uint8_t lock = 0;
        if (!smc_write_key_locked("Ftst", &lock, 1)) {
            allOK = false;
        }
    }
    pthread_mutex_unlock(&gSMCLock);
    return allOK;
}
