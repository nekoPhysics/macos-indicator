// Package smc は AppleSMC から温度を読み取る（cgo）。
//
// 非root で IOServiceOpen("AppleSMC") → IOConnectCallStructMethod。
// 温度型は Apple Silicon の "flt "（4バイトLE float）。キーはハードコードせず
// #KEY で総数を取り READ_INDEX で全列挙し、接頭辞で CPU/GPU/SoC に分類する。
// 公開API情報から自前実装（mactop のバイナリ/ソースを移植しない, §2.5）。
package smc
