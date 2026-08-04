// Package proctop は CPU使用率 上位プロセスを返す（ポップオーバーの「上位プロセス」表示用）。
// macOS の ps を使う（-r で %CPU 降順ソート済）。%CPU はマルチコアで100%超もあり得る
// （Activity Monitor と同じ流儀）。
package proctop

import (
	"os/exec"
	"strconv"
	"strings"
)

// Proc は1プロセスの表示用情報。
type Proc struct {
	Name string  // 実行ファイル名（-c で短い名前）
	CPU  float64 // %CPU（100%超あり）
}

// Top は %CPU 上位 n プロセスを返す。取得失敗時は nil。
func Top(n int) []Proc {
	out, err := exec.Command("ps", "-Aco", "pid=,pcpu=,comm=", "-r").Output()
	if err != nil {
		return nil
	}
	procs := make([]Proc, 0, n)
	for _, line := range strings.Split(string(out), "\n") {
		f := strings.Fields(line)
		if len(f) < 3 {
			continue
		}
		cpu, err := strconv.ParseFloat(f[1], 64)
		if err != nil {
			continue
		}
		procs = append(procs, Proc{Name: strings.Join(f[2:], " "), CPU: cpu})
		if len(procs) >= n {
			break
		}
	}
	return procs
}
