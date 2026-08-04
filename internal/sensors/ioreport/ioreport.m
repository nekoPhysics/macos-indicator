// IOReport（private framework）購読・差分。E/Pクラスタ CPU 使用率・GPU 使用率・
// 総電力(W) を算出する。非root。
// 公開情報として知られる IOReport API シグネチャから自前実装（mactop 非移植, §2.5）。
#import <CoreFoundation/CoreFoundation.h>
#import <stdint.h>
#import <string.h>
#import <stdio.h>
#import <unistd.h>
#import <math.h>
#import "ioreport.h"

// --- IOReport private API（公知シグネチャ） ---------------------------------
typedef struct IOReportSubscriptionRef *IOReportSubscriptionRef;
extern CFMutableDictionaryRef IOReportCopyChannelsInGroup(CFStringRef, CFStringRef, uint64_t, uint64_t, uint64_t);
extern void IOReportMergeChannels(CFMutableDictionaryRef, CFMutableDictionaryRef, CFTypeRef);
extern IOReportSubscriptionRef IOReportCreateSubscription(void *, CFMutableDictionaryRef, CFMutableDictionaryRef *, uint64_t, CFTypeRef);
extern CFDictionaryRef IOReportCreateSamples(IOReportSubscriptionRef, CFMutableDictionaryRef, CFTypeRef);
extern CFDictionaryRef IOReportCreateSamplesDelta(CFDictionaryRef, CFDictionaryRef, CFTypeRef);
extern CFStringRef IOReportChannelGetGroup(CFDictionaryRef);
extern CFStringRef IOReportChannelGetSubGroup(CFDictionaryRef);
extern CFStringRef IOReportChannelGetChannelName(CFDictionaryRef);
extern CFStringRef IOReportChannelGetUnitLabel(CFDictionaryRef);
extern int64_t  IOReportSimpleGetIntegerValue(CFDictionaryRef, int32_t);
extern int32_t  IOReportStateGetCount(CFDictionaryRef);
extern CFStringRef IOReportStateGetNameForIndex(CFDictionaryRef, int32_t);
extern int64_t  IOReportStateGetResidency(CFDictionaryRef, int32_t);

static IOReportSubscriptionRef gSub = NULL;
static CFMutableDictionaryRef  gChannels = NULL;
static CFDictionaryRef         gPrev = NULL;
static double                  gLastTime = 0;

static void cfstr(CFStringRef s, char *buf, int n) {
    buf[0] = '\0';
    if (s) CFStringGetCString(s, buf, n, kCFStringEncodingUTF8);
}

// エネルギーカウンタ(unit付き)をジュールに変換。
static double toJoule(int64_t e, const char *unit) {
    if (!strcmp(unit, "mJ")) return (double)e / 1e3;
    if (!strcmp(unit, "uJ")) return (double)e / 1e6;
    if (!strcmp(unit, "nJ")) return (double)e / 1e9;
    if (!strcmp(unit, "J"))  return (double)e;
    return (double)e / 1e6; // 既定 uJ
}

int ioreport_init(void) {
    CFMutableDictionaryRef cpu = IOReportCopyChannelsInGroup(CFSTR("CPU Stats"), NULL, 0, 0, 0);
    if (!cpu) return -1;
    CFMutableDictionaryRef gpu = IOReportCopyChannelsInGroup(CFSTR("GPU Stats"), NULL, 0, 0, 0);
    if (gpu) { IOReportMergeChannels(cpu, gpu, NULL); CFRelease(gpu); }
    CFMutableDictionaryRef eng = IOReportCopyChannelsInGroup(CFSTR("Energy Model"), NULL, 0, 0, 0);
    if (eng) { IOReportMergeChannels(cpu, eng, NULL); CFRelease(eng); }
    gChannels = cpu;

    CFMutableDictionaryRef subbed = NULL;
    gSub = IOReportCreateSubscription(NULL, gChannels, &subbed, 0, NULL);
    if (subbed) CFRelease(subbed);
    if (!gSub) return -2;

    gPrev = IOReportCreateSamples(gSub, gChannels, NULL);
    gLastTime = CFAbsoluteTimeGetCurrent();
    return gPrev ? 0 : -3;
}

// 1チャネルの residency を active/total に積算（IDLE/DOWN/OFF を非アクティブ）。
static void accChannel(CFDictionaryRef ch, int64_t *active, int64_t *total) {
    int32_t cnt = IOReportStateGetCount(ch);
    for (int32_t i = 0; i < cnt; i++) {
        int64_t res = IOReportStateGetResidency(ch, i);
        if (res < 0) res = 0;
        *total += res;
        char nm[48]; cfstr(IOReportStateGetNameForIndex(ch, i), nm, sizeof nm);
        if (strcmp(nm, "IDLE") && strcmp(nm, "DOWN") && strcmp(nm, "OFF"))
            *active += res;
    }
}

// GPU の使用率は「状態レベル重み付け」で算出する。
// 単純な active/total だと表示コンポジット程度(P1)でも30%等になり体感より高い。
// state index i (OFF=0 .. P15=15) を i/(cnt-1) の重みにし、Σ(res*重み)/total を使う。
// → アイドル(低Pステート)は数%、実負荷(高Pステート)で高く出る。
static void accGpuWeighted(CFDictionaryRef ch, double *weighted, double *total) {
    int32_t cnt = IOReportStateGetCount(ch);
    if (cnt < 2) return;
    for (int32_t i = 0; i < cnt; i++) {
        int64_t res = IOReportStateGetResidency(ch, i);
        if (res < 0) res = 0;
        *total    += (double)res;
        *weighted += (double)res * (double)i / (double)(cnt - 1);
    }
}

int ioreport_sample(double *ecpu, double *pcpu, double *gpu, double *power) {
    *ecpu = *pcpu = *gpu = *power = 0;
    if (!gSub || !gPrev) return -1;
    CFDictionaryRef now = IOReportCreateSamples(gSub, gChannels, NULL);
    if (!now) return -2;
    double t = CFAbsoluteTimeGetCurrent();
    double dt = t - gLastTime;
    gLastTime = t;
    CFDictionaryRef delta = IOReportCreateSamplesDelta(gPrev, now, NULL);
    CFRelease(gPrev);
    gPrev = now;
    if (!delta) return -3;

    CFArrayRef chans = (CFArrayRef)CFDictionaryGetValue(delta, CFSTR("IOReportChannels"));
    int64_t eA = 0, eT = 0, pA = 0, pT = 0;
    double gW = 0, gTot = 0, energyJ = 0;
    if (chans) {
        for (CFIndex i = 0, n = CFArrayGetCount(chans); i < n; i++) {
            CFDictionaryRef ch = (CFDictionaryRef)CFArrayGetValueAtIndex(chans, i);
            char grp[48], sub[48], nm[48];
            cfstr(IOReportChannelGetGroup(ch), grp, sizeof grp);
            cfstr(IOReportChannelGetSubGroup(ch), sub, sizeof sub);
            cfstr(IOReportChannelGetChannelName(ch), nm, sizeof nm);
            if (!strcmp(grp, "CPU Stats") && !strcmp(sub, "CPU Core Performance States")) {
                if (!strncmp(nm, "ECPU", 4))      accChannel(ch, &eA, &eT);
                else if (!strncmp(nm, "PCPU", 4)) accChannel(ch, &pA, &pT);
            } else if (!strcmp(grp, "GPU Stats") && !strcmp(sub, "GPU Performance States")) {
                if (!strncmp(nm, "GPU", 3)) accGpuWeighted(ch, &gW, &gTot);
            } else if (!strcmp(grp, "Energy Model") &&
                       (!strcmp(nm, "CPU Energy") || !strcmp(nm, "GPU Energy") ||
                        !strcmp(nm, "GPU SRAM") || !strcmp(nm, "ANE") || !strcmp(nm, "DRAM") ||
                        !strcmp(nm, "DCS") || !strcmp(nm, "SOC_AON") || !strcmp(nm, "SOC_REST"))) {
                // 上位の非重複レールのみ合計（内訳 ECPU0-5/SRAM/DTL 等を足すと多重カウント）。
                char unit[16]; cfstr(IOReportChannelGetUnitLabel(ch), unit, sizeof unit);
                energyJ += toJoule(IOReportSimpleGetIntegerValue(ch, 0), unit);
            }
        }
    }
    CFRelease(delta);
    if (eT > 0) *ecpu = 100.0 * (double)eA / (double)eT;
    if (pT > 0) *pcpu = 100.0 * (double)pA / (double)pT;
    if (gTot > 0) *gpu = 100.0 * gW / gTot;
    if (dt > 0) *power = energyJ / dt; // W = J / s
    return 0;
}

// 診断: 全 CPU/GPU/Energy チャネルの group/subgroup/name を stdout に出す。
void ioreport_dump(void) {
    if (!gSub || !gPrev) { printf("(ioreport 未初期化)\n"); return; }
    CFDictionaryRef now = IOReportCreateSamples(gSub, gChannels, NULL);
    if (!now) return;
    CFArrayRef chans = (CFArrayRef)CFDictionaryGetValue(now, CFSTR("IOReportChannels"));
    if (chans) {
        for (CFIndex i = 0, n = CFArrayGetCount(chans); i < n; i++) {
            CFDictionaryRef ch = (CFDictionaryRef)CFArrayGetValueAtIndex(chans, i);
            char grp[48], sub[48], nm[48], unit[16];
            cfstr(IOReportChannelGetGroup(ch), grp, sizeof grp);
            cfstr(IOReportChannelGetSubGroup(ch), sub, sizeof sub);
            cfstr(IOReportChannelGetChannelName(ch), nm, sizeof nm);
            cfstr(IOReportChannelGetUnitLabel(ch), unit, sizeof unit);
            if (!strcmp(grp, "Energy Model"))
                printf("  [Energy Model] %-14s unit=%s\n", nm, unit);
        }
    }
    fflush(stdout);
    CFRelease(now);
}

void ioreport_gpu_debug(int ms) {
    if (!gSub) { printf("(ioreport 未初期化)\n"); return; }
    CFDictionaryRef s1 = IOReportCreateSamples(gSub, gChannels, NULL);
    usleep(ms * 1000);
    CFDictionaryRef s2 = IOReportCreateSamples(gSub, gChannels, NULL);
    CFDictionaryRef d = IOReportCreateSamplesDelta(s1, s2, NULL);
    CFRelease(s1); CFRelease(s2);
    if (!d) return;
    CFArrayRef chans = (CFArrayRef)CFDictionaryGetValue(d, CFSTR("IOReportChannels"));
    for (CFIndex i = 0, n = chans ? CFArrayGetCount(chans) : 0; i < n; i++) {
        CFDictionaryRef ch = (CFDictionaryRef)CFArrayGetValueAtIndex(chans, i);
        char grp[48], sub[48], nm[48];
        cfstr(IOReportChannelGetGroup(ch), grp, sizeof grp);
        cfstr(IOReportChannelGetSubGroup(ch), sub, sizeof sub);
        cfstr(IOReportChannelGetChannelName(ch), nm, sizeof nm);
        if (strcmp(grp, "GPU Stats") || strcmp(sub, "GPU Performance States") || strncmp(nm, "GPU", 3)) continue;
        int32_t cnt = IOReportStateGetCount(ch);
        int64_t total = 0, active = 0;
        printf("GPU チャネル %s (states=%d, 窓=%dms):\n", nm, cnt, ms);
        for (int32_t k = 0; k < cnt; k++) {
            int64_t res = IOReportStateGetResidency(ch, k); if (res < 0) res = 0;
            char sn[40]; cfstr(IOReportStateGetNameForIndex(ch, k), sn, sizeof sn);
            int idle = !strcmp(sn, "OFF") || !strcmp(sn, "IDLE") || !strcmp(sn, "DOWN");
            total += res; if (!idle) active += res;
            printf("  %-6s %12lld %s\n", sn, res, idle ? "(idle)" : "");
        }
        if (total > 0)
            printf("  => active/total = %lld/%lld = %.1f%%\n", active, total, 100.0 * active / total);
    }
    fflush(stdout);
    CFRelease(d);
}
