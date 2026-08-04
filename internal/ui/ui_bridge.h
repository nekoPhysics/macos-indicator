// メニューバー UI（生 cgo Objective-C ブリッジ）。
// 左クリック: ポップオーバーで詳細ダッシュボード / 右クリック: メニュー(終了)。
#ifndef MACOS_INDICATOR_UI_BRIDGE_H
#define MACOS_INDICATOR_UI_BRIDGE_H

// Go から渡すメトリクス一式（cgo の構造体渡し）。
typedef struct {
    double cpuTemp, gpuTemp, socTemp; // °C
    double ecpu, pcpu, gpu;           // 使用率 %
    double memUsed, memTotal;         // GB
    double power;                     // 総システム電力 W（ポップオーバー用に保持）
    int    batteryState;              // 0=battery 1=charging 2=AC 3=unknown
    double batterySec;                // battery:残り秒 / charging:満充電まで秒（-1=不明）
    double batteryPct;                // 残量 %（-1=不明）
} MIMetrics;

void ui_start(void);                       // NSApp(accessory)+status item を作る（メインで Run 前）
void ui_run(void);                         // [NSApp run]（ブロッキング）
void ui_update(MIMetrics m);               // 現在値を渡す（任意スレッド可。main queue へ dispatch）
void ui_set_temp_mode(const char *mode);   // 温度ソースのメニュー選択状態を設定
void ui_set_bar_style(const char *mode);   // メニューバー表示(compact/gauge)を設定
void ui_set_range(int sec);                // グラフ表示レンジ(秒)を設定
void ui_set_top_procs(const char *s);      // 上位プロセス文字列("名前\t%CPU\n...")を設定
void ui_set_temp_unit(const char *unit);   // 温度単位 c/f を設定
void ui_set_interval(int ms);              // 更新間隔(ms)のメニュー選択を設定
void ui_set_power_preset(const char *p);   // 電力しきい値プリセット low/std/high を設定
void ui_render_demo_png(const char *path); // 検証: メニューバー widget を PNG 保存
void ui_render_dash_png(const char *path); // 検証: ポップオーバー dashboard を PNG 保存
void ui_render_styles_png(const char *path);// 検証: ゲージ表示スタイル比較を PNG 保存

#endif
