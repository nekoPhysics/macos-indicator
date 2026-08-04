// Package ioreport は IOReport（private framework）を購読し、E/Pクラスタ CPU
// 使用率・GPU使用率を差分から算出する（cgo・非root）。
//
// 起動時に CreateSubscription、毎周期 CreateSamples の差分(SamplesDelta)を取り、
// group/subgroup/channel 名で集計する（CPU Core Performance States の ECPU/PCPU、
// GPU Performance States の GPU* の residency → 使用率%）。
// 公開API情報から自前実装（設計書 §2.5）。
package ioreport

/*
#cgo LDFLAGS: -framework CoreFoundation -framework IOKit -lIOReport
#include "ioreport.h"
*/
import "C"

import "fmt"

// Reader は IOReport 購読を保持する。
type Reader struct{}

// Open は CPU/GPU Stats を購読し初期サンプルを取る（非root）。
func Open() (*Reader, error) {
	if rc := C.ioreport_init(); rc != 0 {
		return nil, fmt.Errorf("ioreport_init failed: %d", int(rc))
	}
	return &Reader{}, nil
}

// Sample は前回サンプルとの差分から E/P CPU%・GPU%・総電力(W)を返す。
// 呼び出し間隔がサンプリング窓になる。
func (r *Reader) Sample() (ecpu, pcpu, gpu, power float64, err error) {
	var e, p, g, w C.double
	if rc := C.ioreport_sample(&e, &p, &g, &w); rc != 0 {
		return 0, 0, 0, 0, fmt.Errorf("ioreport_sample failed: %d", int(rc))
	}
	return float64(e), float64(p), float64(g), float64(w), nil
}

// Dump は全 CPU/GPU チャネルを stdout に出す（診断用）。
func (r *Reader) Dump() { C.ioreport_dump() }

// GPUDebug は GPU 各 state の residency 差分を stdout に出す（診断用）。
func (r *Reader) GPUDebug(ms int) { C.ioreport_gpu_debug(C.int(ms)) }
