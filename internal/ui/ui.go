package ui

/*
#cgo CFLAGS: -x objective-c -fobjc-arc
#cgo LDFLAGS: -framework Cocoa
#include <stdlib.h>
#include "ui_bridge.h"
*/
import "C"

import "unsafe"

// Metrics は1時刻のメトリクス一式（メニューバー＋ポップオーバー両方で使う）。
type Metrics struct {
	CPUTemp, GPUTemp, SoCTemp float64 // °C
	ECPU, PCPU, GPU           float64 // 使用率 %
	MemUsed, MemTotal         float64 // GB
	Power                     float64 // 総システム電力 W
	BatteryState              int     // 0=battery 1=charging 2=AC 3=unknown
	BatterySec                float64 // battery:残り秒 / charging:満充電まで秒（-1=不明）
	BatteryPct                float64 // 残量 %
}

// Start は NSApp(accessory)+status item を生成する（メインスレッドで Run の前に）。
func Start() { C.ui_start() }

// tempCallback は温度ソースのメニューが選ばれたときに呼ばれる（main が登録）。
var tempCallback func(string)

// OnTempSource は温度ソース変更時のハンドラを登録する。
func OnTempSource(f func(string)) { tempCallback = f }

// SetTempMode はメニューのチェックマークを現在モードに合わせる（起動時/変更時）。
func SetTempMode(mode string) {
	cs := C.CString(mode)
	defer C.free(unsafe.Pointer(cs))
	C.ui_set_temp_mode(cs)
}

// goTempSourceClicked は ObjC のメニュー項目クリックから呼ばれる（cgo //export）。
//
//export goTempSourceClicked
func goTempSourceClicked(mode *C.char) {
	if tempCallback != nil {
		tempCallback(C.GoString(mode))
	}
}

// barStyleCallback はメニューバー表示の切替時に呼ばれる（main が登録）。
var barStyleCallback func(string)

// OnBarStyle はメニューバー表示変更時のハンドラを登録する。
func OnBarStyle(f func(string)) { barStyleCallback = f }

// SetBarStyle はメニューのチェックマークと描画を現在のスタイルに合わせる。
func SetBarStyle(mode string) {
	cs := C.CString(mode)
	defer C.free(unsafe.Pointer(cs))
	C.ui_set_bar_style(cs)
}

// goBarStyleClicked は ObjC のメニュー項目クリックから呼ばれる（cgo //export）。
//
//export goBarStyleClicked
func goBarStyleClicked(mode *C.char) {
	if barStyleCallback != nil {
		barStyleCallback(C.GoString(mode))
	}
}

// rangeCallback はグラフ表示レンジの切替時に呼ばれる（main が登録）。
var rangeCallback func(int)

// OnRange はグラフ表示レンジ変更時のハンドラを登録する。
func OnRange(f func(int)) { rangeCallback = f }

// SetRange はグラフ表示レンジ(秒)を設定し、セグメントUIに反映する。
func SetRange(sec int) { C.ui_set_range(C.int(sec)) }

// SetTopProcs は上位プロセスの整形済み文字列を UI に渡す（"名前\t%CPU\n..."）。
func SetTopProcs(s string) {
	cs := C.CString(s)
	defer C.free(unsafe.Pointer(cs)) // ObjC側が同期コピーするので即freeで安全
	C.ui_set_top_procs(cs)
}

// --- 設定: 温度単位 / 更新間隔 / 電力しきい値プリセット ---

var (
	tempUnitCallback    func(string)
	intervalCallback    func(int)
	powerPresetCallback func(string)
)

// OnTempUnit / OnInterval / OnPowerPreset は各設定変更時のハンドラを登録する。
func OnTempUnit(f func(string))    { tempUnitCallback = f }
func OnInterval(f func(int))       { intervalCallback = f }
func OnPowerPreset(f func(string)) { powerPresetCallback = f }

// SetTempUnit / SetInterval / SetPowerPreset は起動時に保存値をメニューへ反映する。
func SetTempUnit(unit string) {
	cs := C.CString(unit)
	defer C.free(unsafe.Pointer(cs))
	C.ui_set_temp_unit(cs)
}
func SetInterval(ms int) { C.ui_set_interval(C.int(ms)) }
func SetPowerPreset(p string) {
	cs := C.CString(p)
	defer C.free(unsafe.Pointer(cs))
	C.ui_set_power_preset(cs)
}

//export goTempUnitChanged
func goTempUnitChanged(unit *C.char) {
	if tempUnitCallback != nil {
		tempUnitCallback(C.GoString(unit))
	}
}

//export goIntervalChanged
func goIntervalChanged(ms C.int) {
	if intervalCallback != nil {
		intervalCallback(int(ms))
	}
}

//export goPowerPresetChanged
func goPowerPresetChanged(preset *C.char) {
	if powerPresetCallback != nil {
		powerPresetCallback(C.GoString(preset))
	}
}

// goRangeChanged は ObjC のセグメント切替から呼ばれる（cgo //export）。
//
//export goRangeChanged
func goRangeChanged(sec C.int) {
	if rangeCallback != nil {
		rangeCallback(int(sec))
	}
}

// Run は AppKit のランループを回す（ブロッキング）。
func Run() { C.ui_run() }

// Update は最新のメトリクスを UI に渡す（任意 goroutine 可。内部で main queue に dispatch）。
func Update(m Metrics) {
	C.ui_update(C.MIMetrics{
		cpuTemp:      C.double(m.CPUTemp),
		gpuTemp:      C.double(m.GPUTemp),
		socTemp:      C.double(m.SoCTemp),
		ecpu:         C.double(m.ECPU),
		pcpu:         C.double(m.PCPU),
		gpu:          C.double(m.GPU),
		memUsed:      C.double(m.MemUsed),
		memTotal:     C.double(m.MemTotal),
		power:        C.double(m.Power),
		batteryState: C.int(m.BatteryState),
		batterySec:   C.double(m.BatterySec),
		batteryPct:   C.double(m.BatteryPct),
	})
}

// RenderDemoPNG はメニューバー widget のデモを PNG 保存する（検証用）。
func RenderDemoPNG(path string) {
	cs := C.CString(path)
	defer C.free(unsafe.Pointer(cs))
	C.ui_render_demo_png(cs)
}

// RenderDashPNG はポップオーバー dashboard のデモを PNG 保存する（検証用）。
func RenderDashPNG(path string) {
	cs := C.CString(path)
	defer C.free(unsafe.Pointer(cs))
	C.ui_render_dash_png(cs)
}

// RenderStylesPNG はゲージ表示スタイルの比較を PNG 保存する（検証用）。
func RenderStylesPNG(path string) {
	cs := C.CString(path)
	defer C.free(unsafe.Pointer(cs))
	C.ui_render_styles_png(cs)
}
