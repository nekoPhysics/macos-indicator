// Package render はメニューバーの合成ウィジェット（案A）を描く。温度/E%/P%/GPU%
// の SF Mono 数字＋スパークラインを1枚の NSImage に詰める。
//
// 描画ルートは Phase 0 で確定: DarwinKit の描画ハンドラ内でテキストも描けるか検証し、
// 不可なら生cgo（widget.m）で NSAttributedString/CoreText + NSBezierPath により合成する。
package render
