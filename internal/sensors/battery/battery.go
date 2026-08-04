// Package battery は IOKit の IOPowerSources（公開API・非root）でバッテリー状態と
// 残り稼働時間／満充電までの時間を取得する。
package battery

/*
#cgo LDFLAGS: -framework IOKit -framework CoreFoundation
#include <CoreFoundation/CoreFoundation.h>
#include <IOKit/ps/IOPowerSources.h>
#include <IOKit/ps/IOPSKeys.h>

// state: 0=battery駆動 / 1=充電中 / 2=AC(満充電・非充電) / 3=不明(バッテリー無し等)
// remainSec=バッテリー残り秒, toFullSec=満充電まで秒, pct=残量%（不明は -1）
static int battery_status(double *remainSec, double *toFullSec, double *pct) {
    *remainSec = -1; *toFullSec = -1; *pct = -1;
    CFTypeRef info = IOPSCopyPowerSourcesInfo();
    if (!info) return 3;
    CFArrayRef list = IOPSCopyPowerSourcesList(info);
    int state = 3;
    if (list && CFArrayGetCount(list) > 0) {
        CFDictionaryRef d = IOPSGetPowerSourceDescription(info, CFArrayGetValueAtIndex(list, 0));
        CFNumberRef cur = (CFNumberRef)CFDictionaryGetValue(d, CFSTR(kIOPSCurrentCapacityKey));
        CFNumberRef mx  = (CFNumberRef)CFDictionaryGetValue(d, CFSTR(kIOPSMaxCapacityKey));
        if (cur && mx) {
            int c = 0, m = 100;
            CFNumberGetValue(cur, kCFNumberIntType, &c);
            CFNumberGetValue(mx, kCFNumberIntType, &m);
            if (m > 0) *pct = 100.0 * c / m;
        }
        CFStringRef st = (CFStringRef)CFDictionaryGetValue(d, CFSTR(kIOPSPowerSourceStateKey));
        CFBooleanRef chg = (CFBooleanRef)CFDictionaryGetValue(d, CFSTR(kIOPSIsChargingKey));
        int onAC = st && CFStringCompare(st, CFSTR(kIOPSACPowerValue), 0) == kCFCompareEqualTo;
        int isCharging = chg && CFBooleanGetValue(chg);
        if (!onAC) {
            state = 0;
            CFNumberRef te = (CFNumberRef)CFDictionaryGetValue(d, CFSTR(kIOPSTimeToEmptyKey));
            if (te) { int mm = -1; CFNumberGetValue(te, kCFNumberIntType, &mm); if (mm >= 0) *remainSec = mm * 60.0; }
        } else if (isCharging) {
            state = 1;
            CFNumberRef tf = (CFNumberRef)CFDictionaryGetValue(d, CFSTR(kIOPSTimeToFullChargeKey));
            if (tf) { int mm = -1; CFNumberGetValue(tf, kCFNumberIntType, &mm); if (mm >= 0) *toFullSec = mm * 60.0; }
        } else {
            state = 2;
        }
    }
    CFTimeInterval est = IOPSGetTimeRemainingEstimate();
    if (state == 0 && est > 0) *remainSec = est; // 高レベル推定で上書き（滑らか）
    if (list) CFRelease(list);
    CFRelease(info);
    return state;
}
*/
import "C"

// State はバッテリーの状態。
type State int

const (
	OnBattery State = 0 // バッテリー駆動
	Charging  State = 1 // 充電中
	AC        State = 2 // AC（満充電・非充電）
	Unknown   State = 3 // 不明（バッテリー無し等）
)

// Info は1時点のバッテリー情報。
type Info struct {
	State        State
	RemainingSec float64 // バッテリー残り秒（-1=不明）
	ToFullSec    float64 // 満充電まで秒（-1=不明）
	Percent      float64 // 残量 %（-1=不明）
}

// Read は現在のバッテリー情報を返す。
func Read() Info {
	var r, f, p C.double
	s := C.battery_status(&r, &f, &p)
	return Info{State: State(s), RemainingSec: float64(r), ToFullSec: float64(f), Percent: float64(p)}
}
