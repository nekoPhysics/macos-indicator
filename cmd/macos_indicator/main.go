// Command macos_indicator は Apple Silicon 向けの macOS メニューバー
// システムモニター。温度 / CPU(E/P) / GPU% を1つの合成ウィジェットで表示する。
//
// 設計書: Obsidian 04_Technical/develop/macos_indicator/設計書.md
// 開発方針: 元の mactop をリバースエンジニアリングしない（クリーンルーム実装, §2.5）。
package main

import (
	"flag"
	"fmt"
	"log"
	"os"
	"runtime"
	"sort"
	"strings"
	"sync"
	"time"

	"macos_indicator/internal/config"
	"macos_indicator/internal/sensors/battery"
	"macos_indicator/internal/sensors/ioreport"
	"macos_indicator/internal/sensors/proctop"
	"macos_indicator/internal/sensors/psutil"
	"macos_indicator/internal/sensors/smc"
	"macos_indicator/internal/ui"
)

// version はビルド時に -ldflags "-X main.version=..." で注入する。
var version = "0.0.0-dev"

func main() {
	probe := flag.Bool("probe", false, "センサー値を一度読んで表示し終了（GUIなし・検証用）")
	renderTest := flag.String("render-test", "", "メニューバーwidgetのデモを指定PNGに保存し終了（検証用）")
	renderDash := flag.String("render-dash", "", "ポップオーバーdashboardのデモを指定PNGに保存し終了（検証用）")
	renderStyles := flag.String("render-styles", "", "ゲージ表示スタイル比較を指定PNGに保存し終了（検証用）")
	powerProbe := flag.Bool("power-probe", false, "SMC の電力候補キー(P*)を列挙し終了（電力ソース調査）")
	gpuDebug := flag.Bool("gpu-debug", false, "GPU residency の内訳を表示し終了（GPU使用率の調査）")
	flag.Parse()

	switch {
	case *probe:
		runProbe()
	case *powerProbe:
		runPowerProbe()
	case *gpuDebug:
		if ir, err := ioreport.Open(); err == nil {
			ir.GPUDebug(1000)
		} else {
			fmt.Println(err)
		}
	case *renderTest != "":
		ui.RenderDemoPNG(*renderTest)
		fmt.Printf("デモwidgetを保存: %s\n", *renderTest)
	case *renderDash != "":
		ui.RenderDashPNG(*renderDash)
		fmt.Printf("デモdashboardを保存: %s\n", *renderDash)
	case *renderStyles != "":
		ui.RenderStylesPNG(*renderStyles)
		fmt.Printf("スタイル比較を保存: %s\n", *renderStyles)
	default:
		runGUI()
	}
}

// runPowerProbe は SMC の P*（電力カテゴリ）キーを列挙する（純Go・cgoの薄いラッパのみ）。
// IOReport Energy Model 以外の電力データソースがあるかの調査用。
func runPowerProbe() {
	r, err := smc.Open()
	if err != nil {
		fmt.Printf("SMC open 失敗: %v\n", err)
		return
	}
	defer r.Close()
	fmt.Println("=== SMC P* キー（電力カテゴリ, flt型のみ）===")
	n := 0
	for _, k := range r.Keys() {
		if len(k) == 4 && k[0] == 'P' {
			if v, ok := r.ReadFloat(k); ok {
				fmt.Printf("  %s = %9.3f\n", k, v)
				n++
			}
		}
	}
	fmt.Printf("(%d 個の P* flt キー)\n", n)
}

// 温度ソースは設定で変わる。サンプラー goroutine とメニューのコールバックが
// 別スレッドから触るので mutex で保護する。
var (
	tempModeMu sync.Mutex
	tempMode   = "cpu_core"
)

func getTempMode() string  { tempModeMu.Lock(); defer tempModeMu.Unlock(); return tempMode }
func setTempMode(m string) { tempModeMu.Lock(); tempMode = m; tempModeMu.Unlock() }

// 更新間隔も設定で変わる。変更時は intervalCh で通知してサンプラーの ticker を貼り替える。
var (
	intervalMu sync.Mutex
	intervalMs = 1000
	intervalCh = make(chan struct{}, 1)
)

func getInterval() time.Duration {
	intervalMu.Lock()
	defer intervalMu.Unlock()
	return time.Duration(intervalMs) * time.Millisecond
}
func setIntervalMs(ms int) {
	intervalMu.Lock()
	intervalMs = ms
	intervalMu.Unlock()
	select { // サンプラーへ非ブロッキング通知
	case intervalCh <- struct{}{}:
	default:
	}
}

// runGUI はメニューバー常駐モード。メインスレッドで AppKit を回し、
// 別 goroutine で 1Hz サンプリングしてウィジェットを更新する。
func runGUI() {
	runtime.LockOSThread() // AppKit はメインスレッド固定

	cfg := config.Load()
	setTempMode(cfg.TempSource)

	ui.Start()
	ui.SetTempMode(cfg.TempSource) // メニューのチェックマークを現在モードに
	ui.OnTempSource(func(mode string) {
		setTempMode(mode)
		c := config.Load()
		c.TempSource = mode
		_ = c.Save()
		log.Printf("温度ソース変更: %s", mode)
	})
	ui.SetBarStyle(cfg.BarStyle) // メニューバー表示(compact/gauge)を反映
	ui.OnBarStyle(func(mode string) {
		c := config.Load()
		c.BarStyle = mode
		_ = c.Save()
		log.Printf("メニューバー表示: %s", mode)
	})
	ui.SetRange(cfg.RangeSec) // グラフ表示レンジを反映
	ui.OnRange(func(sec int) {
		c := config.Load()
		c.RangeSec = sec
		_ = c.Save()
		log.Printf("グラフ表示レンジ: %ds", sec)
	})
	setIntervalMs(cfg.IntervalMs)        // サンプラー周期
	ui.SetTempUnit(cfg.TempUnit)         // 温度単位 °C/°F
	ui.OnTempUnit(func(u string) {
		c := config.Load()
		c.TempUnit = u
		_ = c.Save()
		log.Printf("温度単位: %s", u)
	})
	ui.SetInterval(cfg.IntervalMs) // 更新間隔メニューの選択反映
	ui.OnInterval(func(ms int) {
		setIntervalMs(ms)
		c := config.Load()
		c.IntervalMs = ms
		_ = c.Save()
		log.Printf("更新間隔: %dms", ms)
	})
	ui.SetPowerPreset(cfg.PowerPreset) // 電力しきい値プリセット
	ui.OnPowerPreset(func(p string) {
		c := config.Load()
		c.PowerPreset = p
		_ = c.Save()
		log.Printf("電力しきい値プリセット: %s", p)
	})

	go func() {
		sr, err := smc.Open()
		if err != nil {
			log.Printf("SMC open 失敗（温度なしで継続）: %v", err)
		}
		ir, err := ioreport.Open()
		if err != nil {
			log.Printf("IOReport open 失敗（使用率なしで継続）: %v", err)
		}
		sample := func() {
			var m ui.Metrics
			if sr != nil {
				if v, ok := sr.CPUTemp(getTempMode()); ok {
					m.CPUTemp = v
				}
				if v, ok := sr.GPUTemp(); ok {
					m.GPUTemp = v
				}
				if v, ok := sr.SoCTemp(); ok {
					m.SoCTemp = v
				}
				if v, ok := sr.SystemPower(); ok { // W = SMC PSTR（総システム電力）
					m.Power = v
				}
			}
			if ir != nil {
				m.ECPU, m.PCPU, m.GPU, _, _ = ir.Sample() // 使用率（電力は PSTR を使用）
			}
			if u, t, ok := psutil.Memory(); ok {
				m.MemUsed, m.MemTotal = u, t
			}
			b := battery.Read()
			m.BatteryState = int(b.State)
			m.BatteryPct = b.Percent
			if b.State == battery.Charging {
				m.BatterySec = b.ToFullSec // 充電中は満充電までの時間
			} else {
				m.BatterySec = b.RemainingSec
			}
			ui.Update(m)
		}
		// 上位プロセスは ps 実行コストがあるので隔回（約2秒）に間引く。
		updateProcs := func() {
			var b strings.Builder
			for _, p := range proctop.Top(5) {
				fmt.Fprintf(&b, "%s\t%.0f%%\n", p.Name, p.CPU)
			}
			ui.SetTopProcs(b.String())
		}
		sample()      // 初回（IOReport の初回差分はほぼ0、次tickから実値）
		updateProcs() // 初回プロセス
		tick := 0
		ticker := time.NewTicker(getInterval())
		defer ticker.Stop()
		for {
			select {
			case <-ticker.C:
				sample()
				if tick++; tick%2 == 0 { // プロセスは隔回（実時間で約2×間隔毎）
					updateProcs()
				}
			case <-intervalCh: // 間隔変更 → ticker貼り替え
				ticker.Reset(getInterval())
			}
		}
	}()

	ui.Run() // ブロッキング
}

// runProbe は SMC を開いて温度を読み、診断情報を表示する。
func runProbe() {
	fmt.Printf("=== macos_indicator probe (%s) ===\n", version)
	r, err := smc.Open()
	if err != nil {
		fmt.Fprintf(os.Stderr, "SMC open 失敗: %v\n", err)
		os.Exit(1)
	}
	defer r.Close()

	fmt.Printf("SMC キー総数: %d\n", len(r.Keys()))

	fmt.Println("\n-- 温度キー分類 --")
	groups := r.Groups()
	cats := make([]string, 0, len(groups))
	for c := range groups {
		cats = append(cats, c)
	}
	sort.Strings(cats)
	for _, c := range cats {
		fmt.Printf("  [%s] (%d キー)\n", c, len(groups[c]))
	}

	fmt.Println("\n-- CPU 温度 各モード --")
	for _, m := range []string{"cpu_core", "average", "max", "cpu_die"} {
		if v, ok := r.CPUTemp(m); ok {
			fmt.Printf("  %-9s %.1f°C\n", m, v)
		} else {
			fmt.Printf("  %-9s 取得できず\n", m)
		}
	}
	if v, ok := r.GPUTemp(); ok {
		fmt.Printf("  gpu(temp) %.1f°C\n", v)
	}
	fmt.Println("→ メニューバー既定は cpu_core (TCHP, 安定重視)")

	// --- IOReport: E/Pクラスタ CPU% + GPU% ---
	fmt.Println("\n-- IOReport チャネル一覧 --")
	ior, err := ioreport.Open()
	if err != nil {
		fmt.Printf("  IOReport open 失敗: %v\n", err)
		return
	}
	ior.Dump()
	time.Sleep(700 * time.Millisecond)
	e, p, g, w, err := ior.Sample()
	if err != nil {
		fmt.Printf("  sample 失敗: %v\n", err)
		return
	}
	fmt.Printf("\n-- IOReport 使用率・電力（700ms窓）--\n  CPU E: %.1f%%   CPU P: %.1f%%   GPU: %.1f%%   Power: %.2fW\n", e, p, g, w)
}
