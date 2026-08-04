#include "smc.h"
#include <string.h>
#include <stdint.h>
#include <IOKit/IOKitLib.h>

// --- 公知の SMC プロトコル定数・構造体 -------------------------------------
#define KERNEL_INDEX_SMC      2
#define SMC_CMD_READ_BYTES    5
#define SMC_CMD_READ_INDEX    8
#define SMC_CMD_READ_KEYINFO  9
#define DATATYPE_FLT          0x666c7420u  // 'flt ' (4バイトLE float, Apple Silicon)
#define DATATYPE_UI32         0x75693332u  // 'ui32'

typedef struct {
    char   major, minor, build, reserved[1];
    uint16_t release;
} SMCVers_t;

typedef struct {
    uint16_t version, length;
    uint32_t cpuPLimit, gpuPLimit, memPLimit;
} SMCPLimit_t;

typedef struct {
    uint32_t dataSize;
    uint32_t dataType;
    char     dataAttributes;
} SMCKeyInfo_t;

typedef struct {
    uint32_t      key;
    SMCVers_t     vers;
    SMCPLimit_t   pLimit;
    SMCKeyInfo_t  keyInfo;
    char          result, status, data8;
    uint32_t      data32;
    uint8_t       bytes[32];
} SMCKeyData_t;

static io_connect_t g_conn = 0;

static uint32_t fourcc(const char *k) {
    return ((uint32_t)(uint8_t)k[0] << 24) | ((uint32_t)(uint8_t)k[1] << 16)
         | ((uint32_t)(uint8_t)k[2] << 8)  |  (uint32_t)(uint8_t)k[3];
}

int smc_open(void) {
    if (g_conn) return 0;
    io_iterator_t it;
    if (IOServiceGetMatchingServices(kIOMainPortDefault,
            IOServiceMatching("AppleSMC"), &it) != kIOReturnSuccess)
        return -1;
    io_object_t dev = IOIteratorNext(it);
    IOObjectRelease(it);
    if (!dev) return -2;
    kern_return_t kr = IOServiceOpen(dev, mach_task_self(), 0, &g_conn);
    IOObjectRelease(dev);
    return (kr == kIOReturnSuccess) ? 0 : -3;
}

void smc_close(void) {
    if (g_conn) { IOServiceClose(g_conn); g_conn = 0; }
}

static int call_smc(SMCKeyData_t *in, SMCKeyData_t *out) {
    size_t isz = sizeof(SMCKeyData_t), osz = sizeof(SMCKeyData_t);
    return IOConnectCallStructMethod(g_conn, KERNEL_INDEX_SMC,
                                     in, isz, out, &osz) == kIOReturnSuccess ? 0 : -1;
}

// keyinfo を引き、dataSize/dataType を返す。
static int read_keyinfo(uint32_t key, uint32_t *size, uint32_t *type) {
    SMCKeyData_t in, out;
    memset(&in, 0, sizeof in); memset(&out, 0, sizeof out);
    in.key = key; in.data8 = SMC_CMD_READ_KEYINFO;
    if (call_smc(&in, &out)) return -1;
    *size = out.keyInfo.dataSize; *type = out.keyInfo.dataType;
    return 0;
}

int smc_read_flt(const char *key, double *val) {
    if (!g_conn) return -10;
    uint32_t k = fourcc(key), size = 0, type = 0;
    if (read_keyinfo(k, &size, &type)) return -1;
    if (type != DATATYPE_FLT || size < 4) return -2;
    SMCKeyData_t in, out;
    memset(&in, 0, sizeof in); memset(&out, 0, sizeof out);
    in.key = k; in.keyInfo.dataSize = size; in.data8 = SMC_CMD_READ_BYTES;
    if (call_smc(&in, &out)) return -3;
    float f; memcpy(&f, out.bytes, 4);  // 'flt ' は little-endian float32
    *val = (double)f;
    return 0;
}

int smc_key_count(void) {
    if (!g_conn) return -10;
    uint32_t k = fourcc("#KEY"), size = 0, type = 0;
    if (read_keyinfo(k, &size, &type)) return -1;
    SMCKeyData_t in, out;
    memset(&in, 0, sizeof in); memset(&out, 0, sizeof out);
    in.key = k; in.keyInfo.dataSize = size; in.data8 = SMC_CMD_READ_BYTES;
    if (call_smc(&in, &out)) return -2;
    // #KEY は big-endian uint32。
    return (int)(((uint32_t)out.bytes[0] << 24) | ((uint32_t)out.bytes[1] << 16)
               | ((uint32_t)out.bytes[2] << 8)  |  (uint32_t)out.bytes[3]);
}

int smc_key_at_index(int index, char *out_key) {
    if (!g_conn) return -10;
    SMCKeyData_t in, out;
    memset(&in, 0, sizeof in); memset(&out, 0, sizeof out);
    in.data8 = SMC_CMD_READ_INDEX; in.data32 = (uint32_t)index;
    if (call_smc(&in, &out)) return -1;
    out_key[0] = (char)((out.key >> 24) & 0xff);
    out_key[1] = (char)((out.key >> 16) & 0xff);
    out_key[2] = (char)((out.key >> 8)  & 0xff);
    out_key[3] = (char)( out.key        & 0xff);
    out_key[4] = '\0';
    return 0;
}
