// Package psutil は gopsutil/v4 をラップし、コア毎CPU%・メモリ・スワップ・負荷を
// 取得する（非root・private API不要）。温度・GPU・電力は扱わない（cgo層が担当）。
package psutil
