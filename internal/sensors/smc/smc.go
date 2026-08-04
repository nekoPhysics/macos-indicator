// Package smc は AppleSMC から温度を読み取る（cgo）。
//
// 非root で IOServiceOpen("AppleSMC") → IOConnectCallStructMethod。
// 温度型は Apple Silicon の "flt "（4バイトLE float）。キーはハードコードせず
// #KEY で総数を取り READ_INDEX で全列挙し、接頭辞で CPU/GPU/SoC に分類する。
// 公開API情報から自前実装（mactop のバイナリ/ソースを移植しない, 設計書 §2.5）。
package smc

/*
#cgo LDFLAGS: -framework IOKit -framework CoreFoundation
#include <stdlib.h>
#include "smc.h"
*/
import "C"

import (
	"fmt"
	"strings"
	"unsafe"
)

// Reader は AppleSMC への接続を保持する。Open で生成し Close で閉じる。
type Reader struct {
	keys   []string            // 列挙済みキー
	groups map[string][]string // 分類結果（cpu_core/cpu_die/soc/gpu）
}

// Open は AppleSMC を開き、キーを列挙・分類して Reader を返す（非root）。
func Open() (*Reader, error) {
	if rc := C.smc_open(); rc != 0 {
		return nil, fmt.Errorf("smc_open failed: %d", int(rc))
	}
	r := &Reader{groups: map[string][]string{}}
	r.enumerate()
	return r, nil
}

// Close は接続を閉じる。
func (r *Reader) Close() { C.smc_close() }

// enumerate は全キーを列挙し、温度キーを分類する。
func (r *Reader) enumerate() {
	n := int(C.smc_key_count())
	if n <= 0 {
		return
	}
	buf := make([]C.char, 5)
	for i := 0; i < n; i++ {
		if C.smc_key_at_index(C.int(i), &buf[0]) != 0 {
			continue
		}
		key := C.GoString(&buf[0])
		r.keys = append(r.keys, key)
		if g := classify(key); g != "" {
			r.groups[g] = append(r.groups[g], key)
		}
	}
}

// classify は温度キーの接頭辞からカテゴリを推定する。
// 本 M4 実機の実キー: TCHP(CPU Core) / TCMb,TCMz(CPU Die) / TPD*,TPMP(SoC)。
// M1〜M3 の Tp*/Te*(CPU) / Tg*(GPU) も拾う。世代差吸収のため実行時分類する。
func classify(k string) string {
	switch {
	case k == "TCHP":
		return "cpu_core" // ラベル付き「CPU Core」代表センサー（安定）
	case strings.HasPrefix(k, "Tp"), strings.HasPrefix(k, "Te"):
		return "cpu_cores" // P/E 各コアの個別センサー（負荷で変動）
	case strings.HasPrefix(k, "TCM"): // TCMb/TCMz
		return "cpu_die"
	case strings.HasPrefix(k, "Tg"):
		return "gpu"
	case strings.HasPrefix(k, "TPD"), k == "TPMP":
		return "soc"
	}
	return ""
}

// ReadFloat は 'flt ' 型キーの値を読む。
func (r *Reader) ReadFloat(key string) (float64, bool) {
	ck := C.CString(key)
	defer C.free(unsafe.Pointer(ck))
	var v C.double
	if C.smc_read_flt(ck, &v) != 0 {
		return 0, false
	}
	return float64(v), true
}

// stat はグループのキー群を集計する（mode: "avg" | "max"）。妥当域(0,130)でフィルタ。
func (r *Reader) stat(group, mode string) (float64, bool) {
	var sum, mx float64
	var cnt int
	for _, k := range r.groups[group] {
		v, ok := r.ReadFloat(k)
		if !ok || v <= 0 || v >= 130 {
			continue
		}
		sum += v
		if v > mx {
			mx = v
		}
		cnt++
	}
	if cnt == 0 {
		return 0, false
	}
	if mode == "max" {
		return mx, true
	}
	return sum / float64(cnt), true
}

// cpuCoresStat は TCHP＋全 P/E コアセンサーをまとめて集計する。
func (r *Reader) cpuCoresStat(mode string) (float64, bool) {
	var sum, mx float64
	var cnt int
	keys := append([]string{"TCHP"}, r.groups["cpu_cores"]...)
	for _, k := range keys {
		v, ok := r.ReadFloat(k)
		if !ok || v <= 0 || v >= 130 {
			continue
		}
		sum += v
		if v > mx {
			mx = v
		}
		cnt++
	}
	if cnt == 0 {
		return 0, false
	}
	if mode == "max" {
		return mx, true
	}
	return sum / float64(cnt), true
}

// CPUTemp は設定 temp_source に応じた CPU 温度を返す。
//   "cpu_core" (既定): TCHP 単一センサー（安定。負荷でもあまり振れない）
//   "average":         TCHP＋全コアセンサー平均（負荷追従）
//   "max":             最も熱いコア（ホットスポット）
//   "cpu_die":         ダイ温度（TCMz 等の最大）
func (r *Reader) CPUTemp(mode string) (float64, bool) {
	switch mode {
	case "average":
		return r.cpuCoresStat("avg")
	case "max":
		return r.cpuCoresStat("max")
	case "cpu_die":
		return r.stat("cpu_die", "max")
	default: // "cpu_core"
		if v, ok := r.ReadFloat("TCHP"); ok && v > 0 {
			return v, true
		}
		return r.cpuCoresStat("avg") // TCHP の無い世代向けフォールバック
	}
}

// CPUCoreTemp は既定（"cpu_core" = TCHP, 安定）の CPU 温度を返す。
func (r *Reader) CPUCoreTemp() (float64, bool) { return r.CPUTemp("cpu_core") }

// GPUTemp は GPU 温度（Tg* 平均）を返す。
func (r *Reader) GPUTemp() (float64, bool) { return r.stat("gpu", "avg") }

// SoCTemp は SoC パッケージ温度（TPD* 平均）を返す。
func (r *Reader) SoCTemp() (float64, bool) { return r.stat("soc", "avg") }

// SystemPower は SMC PSTR（総システム電力, W・PMU実測寄り）を返す。
// IOReport Energy Model（モデル推定・SoC計算系）より広く、ディスプレイ/SSD等も含む。
func (r *Reader) SystemPower() (float64, bool) {
	if v, ok := r.ReadFloat("PSTR"); ok && v > 0 && v < 300 {
		return v, true
	}
	return 0, false
}

// Keys は列挙済みキー一覧を返す（診断用）。
func (r *Reader) Keys() []string { return r.keys }

// Groups は温度キーの分類結果を返す（診断用）。
func (r *Reader) Groups() map[string][]string { return r.groups }
