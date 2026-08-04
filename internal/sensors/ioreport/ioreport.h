// IOReport 購読・差分（cgo）。公開API情報から自前実装（mactop 非移植, 設計書 §2.5）。
#ifndef MACOS_INDICATOR_IOREPORT_H
#define MACOS_INDICATOR_IOREPORT_H

// CPU Stats / GPU Stats を購読し、初期サンプルを取る。成功で 0。非root。
int  ioreport_init(void);

// 前回サンプルとの差分から E/P クラスタ CPU 使用率・GPU 使用率(%)・総電力(W)を算出する。
// 呼び出し間隔がサンプリング窓になる（例: 1秒毎）。成功で 0。
int  ioreport_sample(double *ecpu, double *pcpu, double *gpu, double *power);

// 診断: 全 CPU/GPU チャネルの group/subgroup/name/state数を stdout に出す。
void ioreport_dump(void);

// 診断: GPU 各 state の residency 差分(ms窓)と算出される使用率を stdout に出す。
void ioreport_gpu_debug(int ms);

#endif
