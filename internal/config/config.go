// Package config は設定（~/Library/Application Support/macos_indicator/config.json）の
// 読み書きを担う。今は温度ソースのみ（将来: 書体・閾値・更新間隔・メトリクス選択）。
package config

import (
	"encoding/json"
	"os"
	"path/filepath"
)

// Config は永続設定。
type Config struct {
	// 温度ソース: cpu_core(TCHP, 安定) | average | max | cpu_die
	TempSource string `json:"temp_source"`
	// メニューバー表示: compact(数字のみ) | gauge(ゲージ+数字)
	BarStyle string `json:"bar_style"`
	// ポップオーバーのグラフ表示レンジ(秒): 60|120|300|600|1200|3600
	RangeSec int `json:"range_sec"`
	// 温度単位: c | f
	TempUnit string `json:"temp_unit"`
	// 更新間隔(ミリ秒): 500|1000|2000|5000
	IntervalMs int `json:"interval_ms"`
	// 電力色しきい値プリセット: low | std | high
	PowerPreset string `json:"power_preset"`
}

// ValidTempSources は許容される温度ソース。
var ValidTempSources = []string{"cpu_core", "average", "max", "cpu_die"}

// ValidBarStyles は許容されるメニューバー表示。
var ValidBarStyles = []string{"compact", "gauge"}

// ValidRangeSecs は許容されるグラフ表示レンジ(秒)。
var ValidRangeSecs = []int{60, 120, 300, 600, 1200, 3600}

// ValidTempUnits / ValidIntervalMs / ValidPowerPresets は許容値。
var (
	ValidTempUnits    = []string{"c", "f"}
	ValidIntervalMs   = []int{500, 1000, 2000, 5000}
	ValidPowerPresets = []string{"low", "std", "high"}
)

func dir() string {
	h, _ := os.UserHomeDir()
	return filepath.Join(h, "Library", "Application Support", "macos_indicator")
}

// Path は config.json の絶対パス。
func Path() string { return filepath.Join(dir(), "config.json") }

// Load は設定を読む（無ければ既定 cpu_core）。
func Load() Config {
	c := Config{TempSource: "cpu_core", BarStyle: "compact", RangeSec: 120,
		TempUnit: "c", IntervalMs: 1000, PowerPreset: "std"}
	if b, err := os.ReadFile(Path()); err == nil {
		_ = json.Unmarshal(b, &c)
	}
	if !valid(c.TempSource) {
		c.TempSource = "cpu_core"
	}
	if !validIn(c.BarStyle, ValidBarStyles) {
		c.BarStyle = "compact"
	}
	if !validRange(c.RangeSec) {
		c.RangeSec = 120
	}
	if !validIn(c.TempUnit, ValidTempUnits) {
		c.TempUnit = "c"
	}
	if !validIntIn(c.IntervalMs, ValidIntervalMs) {
		c.IntervalMs = 1000
	}
	if !validIn(c.PowerPreset, ValidPowerPresets) {
		c.PowerPreset = "std"
	}
	return c
}

// Save は設定を書き出す（ディレクトリは自動作成）。
func (c Config) Save() error {
	if err := os.MkdirAll(dir(), 0o755); err != nil {
		return err
	}
	b, _ := json.MarshalIndent(c, "", "  ")
	return os.WriteFile(Path(), b, 0o644)
}

func valid(s string) bool { return validIn(s, ValidTempSources) }

func validIn(s string, set []string) bool {
	for _, v := range set {
		if v == s {
			return true
		}
	}
	return false
}

func validRange(n int) bool { return validIntIn(n, ValidRangeSecs) }

func validIntIn(n int, set []int) bool {
	for _, v := range set {
		if v == n {
			return true
		}
	}
	return false
}
