# macos_indicator

Apple Silicon（M4）向けの macOS メニューバー システムモニター。
温度・CPU使用率(E/Pクラスタ別)・GPU% を、メニューバーに SF Mono の数字＋スパークラインを詰めた1つの合成ウィジェットで表示し、クリックで詳細ダッシュボードを出す。sudo不要・外部モニタバイナリ非依存で常駐する。

## 特徴 / 方針
- sudo不要: 温度=SMC / 使用率・電力・帯域=IOReport / メモリ=gopsutil。すべて非rootで取得（`powermetrics` は使わない）。
- 外部モニタバイナリに依存しない単体アプリ。
- クリーンルーム実装: 元の `mactop` をリバースエンジニアリングしない。Apple 公開API・macmon の公開解説記事・自分の理解から実装する。mactop/macmon(MIT) は概念参考に留め、コードを丸ごとコピーしない。

## 実装状況
- センサー取得: SMC 温度読み取り（cgo）、IOReport 購読（E/P-CPU% / GPU% / 電力, cgo/Objective-C ブリッジ）、gopsutil ラッパ（コア毎CPU%/メモリ）、バッテリー、プロセス別使用率（proctop）は実装済み。
- UI: NSStatusItem のメニューバー合成ウィジェット描画、NSPopover ダッシュボードは Objective-C ブリッジ（`ui_bridge.m`）+ cgo で実装済み。AppKit バインディングは生 cgo によるもので、外部 UI ライブラリ（DarwinKit 等）は使用していない。
- メトリクス集約層（`internal/core`、時系列 RingBuffer・閾値判定）はパッケージ雛形（doc.go のみ）で、実装は未着手。
- `main.go` に検証用フラグあり: `--probe`（センサー値を一度読んで表示）、`--render-test` / `--render-dash` / `--render-styles`（描画結果をPNG出力）、`--power-probe`（SMC電力候補キー列挙）、`--gpu-debug`（GPU residency内訳表示）。フラグなしでメニューバー常駐モードが起動する。

## 技術スタック
- Go 1.25 + cgo
- UI: AppKit（NSStatusItem/NSPopover/NSMenu）を Objective-C ブリッジ経由の生cgoで直接呼び出し
- データ: IOReport（E/P-CPU% / GPU% / 電力 / DRAM帯域）+ SMC（温度, `flt ` 型・キーは実行時 `#KEY` 列挙）+ gopsutil（コア毎CPU% / メモリ）

## 構成
```
cmd/macos_indicator/   エントリポイント（LockOSThread → NSApp.run）
internal/
  sensors/smc/         AppleSMC 温度読み取り（cgo）
  sensors/ioreport/    IOReport 購読・差分（cgo）
  sensors/psutil/      gopsutil ラッパ（コア毎CPU%/メモリ）
  sensors/battery/     バッテリー状態
  sensors/proctop/     プロセス別使用率
  core/                Sample 集約・RingBuffer・閾値判定（未実装、雛形のみ）
  ui/                  NSStatusItem / NSPopover / NSMenu
  ui/render/           メニューバー合成ウィジェット描画
  config/              config.json 読み書き
build/Info.plist       .app バンドル用（LSUIElement）
```

## ビルド
```bash
make build     # CGO_ENABLED=1 go build → build/macos_indicator.app/Contents/MacOS/
make bundle    # .app へ Info.plist を配置
make sign      # ad-hoc 署名（codesign -s -）
make run       # 直接実行
make install   # /Applications/ へ配置
```

動作要件: Apple Silicon Mac、macOS 14 以降（`LSMinimumSystemVersion`）。Xcode プロジェクトファイルは持たず、Go/cgo ツールチェインのみでビルドする。

## ライセンス / 帰属
本リポジトリのコードは独立実装。Apple のフレームワーク（IOKit/IOReport/AppleSMC）は private API を利用（非App Store・個人利用前提）。
