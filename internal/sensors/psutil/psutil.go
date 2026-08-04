// Package psutil は gopsutil/v4 をラップし、メモリ等を取得する（純Go・非root）。
// 温度・GPU・電力は扱わない（cgo の smc/ioreport が担当）。
package psutil

import "github.com/shirou/gopsutil/v4/mem"

// Memory は使用中・総メモリを GB で返す。失敗時は (0,0,false)。
func Memory() (usedGB, totalGB float64, ok bool) {
	v, err := mem.VirtualMemory()
	if err != nil {
		return 0, 0, false
	}
	const gib = 1024 * 1024 * 1024
	return float64(v.Used) / gib, float64(v.Total) / gib, true
}
