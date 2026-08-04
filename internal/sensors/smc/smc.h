// AppleSMC 読み取り（公開されている SMC プロトコルから自前実装）。
// 参考: 公知の SMC ユーザクライアント プロトコル（2010年代から広く公開）。
// mactop のバイナリ/ソースは移植していない（設計書 §2.5 クリーンルーム方針）。
#ifndef MACOS_INDICATOR_SMC_H
#define MACOS_INDICATOR_SMC_H

// AppleSMC への接続を開く。成功で 0、失敗で負。非root で成功する。
int  smc_open(void);
void smc_close(void);

// "#KEY" を読んで登録キー総数を返す（失敗で負）。
int  smc_key_count(void);

// index 番目のキー名（4文字）を out[5] に書き込む（NUL終端）。成功で 0。
int  smc_key_at_index(int index, char *out);

// 4文字キーの 'flt ' 型値を *val に読む。成功で 0、型不一致/失敗で負。
int  smc_read_flt(const char *key, double *val);

#endif
