// Package ioreport は IOReport（private framework）を購読し、E/Pクラスタ CPU
// 使用率・GPU使用率・電力・DRAM帯域を差分から算出する（cgo）。
//
// 非root。起動時に CreateSubscription、毎周期 CreateSamples の差分(SamplesDelta)を
// 取り、group/channel 名で集計する（Energy Model→W, CPU/GPU Stats→残差%）。
// 公開API情報から自前実装（§2.5）。
package ioreport
