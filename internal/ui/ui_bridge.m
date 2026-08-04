#import <Cocoa/Cocoa.h>
#import <math.h>
#import <string.h>
#import "ui_bridge.h"

// ============================================================================
// macos_indicator の UI（Objective-C）。Go の学習用にコメント多め。
//  - メニューバー: 横1行（温度/E/P/GPU をゲージ＋数字、末尾に W）= グランス用
//  - ポップオーバー: 各メトリクスを折れ線グラフで表示 = トレンド確認用
// ============================================================================

static NSStatusItem *gItem    = nil;
static NSMenu       *gMenu    = nil;
static NSPopover    *gPopover = nil;
static NSImageView  *gDashView = nil;
static MIMetrics     gMetrics = {0};

// 履歴（ポップオーバーのグラフ用リングバッファ）。最大1時間ぶん。
#define HCAP 3600 // 最大3600秒(1時間)
#define NSER 7    // 系列: 0=ecpu 1=pcpu 2=gpu 3=mem% 4=cpuTemp 5=電池% 6=電力W
#define SER_PWR 6 // 電力系列のインデックス
static double gSeries[NSER][HCAP];
static int    gHN = 0;

// グラフ表示レンジ(秒)。ポップオーバー上部のセグメントUIで切替。
static int    gRangeSec = 120;
static const int   kRangeSec[6]    = { 60, 120, 300, 600, 1200, 3600 };
static const char *kRangeLabels[6] = { "1m", "2m", "5m", "10m", "20m", "1h" };

// バッテリー残り時間の文字色は「直近の使い方がパワーを食っているか」で変える。
// 残り時間自体が分単位の推定なので、判定窓も分オーダー(直近3分平均)に揃える。
#define COLOR_WINDOW 180 // 色判定の平均窓(秒)
static double gPowerAvg = 0; // 直近COLOR_WINDOW秒の平均電力(W)

// 上位プロセス（Go側が ps から整形した複数行文字列。各行 "名前\t%CPU"）。
static NSString *gTopProcs = @"";

// 設定（右クリックメニューから変更）。
static BOOL   gTempF   = NO;   // 温度を °F で表示（既定 °C）
static double gPwrMid  = 14.0; // 電力色しきい値: これ以上で橙
static double gPwrHigh = 18.0; // これ以上で赤

// 温度ソースのメニュー。選択時に cgo //export の Go 関数へ通知する。
extern void goTempSourceClicked(char *mode);
static NSMenu *gTempSubmenu = nil;
static const char *kTempModes[4]  = { "cpu_core", "average", "max", "cpu_die" };
static const char *kTempLabels[4] = { "CPU Core (TCHP・安定)", "全コア平均", "最大(ホットスポット)", "CPU Die" };

// メニューバー表示の切替（compact=数字のみ / gauge=ゲージ+数字）
extern void goBarStyleClicked(char *mode);
static NSMenu *gBarSubmenu = nil;
static BOOL gBarGauge = NO;
static const char *kBarModes[2]  = { "compact", "gauge" };
static const char *kBarLabels[2] = { "コンパクト（数字のみ）", "ゲージ＋数字" };

// 設定サブメニュー: 温度単位 / 更新間隔 / 電力しきい値プリセット
extern void goTempUnitChanged(char *unit);
extern void goIntervalChanged(int ms);
extern void goPowerPresetChanged(char *preset);
static NSMenu *gUnitSubmenu = nil, *gIntervalSubmenu = nil, *gPowerSubmenu = nil;
static const char *kUnitModes[2]   = { "c", "f" };
static const char *kUnitLabels[2]  = { "°C", "°F" };
static const int   kIntervalMs[4]     = { 500, 1000, 2000, 5000 };
static const char *kIntervalLabels[4] = { "0.5秒", "1秒", "2秒", "5秒" };
static const char *kPowerModes[3]  = { "low", "std", "high" };
static const char *kPowerLabels[3] = { "低 (敏感)", "標準", "高 (鈍感)" };
// プリセット → (橙しきい値, 赤しきい値) W
static void applyPowerPreset(const char *p) {
    if (!strcmp(p, "low"))       { gPwrMid = 12; gPwrHigh = 15; }
    else if (!strcmp(p, "high")) { gPwrMid = 17; gPwrHigh = 21; }
    else                         { gPwrMid = 14; gPwrHigh = 18; } // std
}

// グラフ表示レンジの永続化通知（cgo //export）+ ポップオーバーのセグメントUI。
extern void goRangeChanged(int sec);
static NSSegmentedControl *gRangeSeg = nil;
static void setRangeSeg(int sec); // 前方宣言（setupPopover から呼ぶ）
static void redraw(void);         // 前方宣言（barStyle: から呼ぶ）

// ---- 描画ヘルパ -------------------------------------------------------------

static NSFont *barFont(CGFloat size) {
    // macOS 標準のメニューバー文字（システムフォント SF Pro）に合わせる。
    // 数字だけ等幅(tabular figures)にして桁数による揺れを防ぐ（メニューバーの時計と同じ方式）。
    return [NSFont monospacedDigitSystemFontOfSize:size weight:NSFontWeightRegular];
}

// メニューバーの標準フォントサイズ（他のメニューバー項目と揃える。"大きいメニューバー"設定も反映）。
static CGFloat menuBarPointSize(void) {
    return [NSFont menuBarFontOfSize:0].pointSize;
}

// tmux のアクセント色（水色 #00c5b4）= 通常レベルのテーマ色。
static NSColor *themeColor(void) {
    return [NSColor colorWithSRGBRed:0x00/255.0 green:0xc5/255.0 blue:0xb4/255.0 alpha:1.0];
}

// 値レベルで色分け（低=水色(tmux) / 中=黄 / 高=赤）。黄・赤は維持。
static NSColor *levelColor(double nv) {
    if (nv < 0.5) return themeColor();
    if (nv < 0.8) return [NSColor systemOrangeColor];
    return [NSColor systemRedColor];
}

// システムがダークモードか（AppleInterfaceStyle を直読み。effectiveAppearance より確実）。
static BOOL systemIsDark(void) {
    NSString *s = [[NSUserDefaults standardUserDefaults] stringForKey:@"AppleInterfaceStyle"];
    return [s isEqualToString:@"Dark"];
}

static void drawStr(NSString *s, CGFloat x, CGFloat y, NSFont *f, NSColor *c) {
    [s drawAtPoint:NSMakePoint(x, y)
       withAttributes:@{ NSFontAttributeName: f, NSForegroundColorAttributeName: c }];
}
static CGFloat strW(NSString *s, NSFont *f) {
    return [s sizeWithAttributes:@{ NSFontAttributeName: f }].width;
}

static void drawGauge(CGFloat x, CGFloat y, CGFloat w, CGFloat h, double frac, NSColor *base) {
    CGFloat rad = h * 0.2; // 角丸を小さく＝長方形寄り
    [[base colorWithAlphaComponent:0.20] setFill];
    [[NSBezierPath bezierPathWithRoundedRect:NSMakeRect(x, y, w, h) xRadius:rad yRadius:rad] fill];
    if (frac < 0) frac = 0;
    if (frac > 1) frac = 1;
    CGFloat fw = w * frac;
    if (frac > 0 && fw < rad*2) fw = rad*2; // 低い値も細い長方形で見える
    if (fw > 0) {
        CGFloat fr = fmin(rad, fw / 2);
        [levelColor(frac) setFill];
        [[NSBezierPath bezierPathWithRoundedRect:NSMakeRect(x, y, fw, h) xRadius:fr yRadius:fr] fill];
    }
}

static double normTemp(double t) { double n=(t-30.0)/60.0; return n<0?0:(n>1?1:n); }
static double normPct(double p)  { double n=p/100.0; return n<0?0:(n>1?1:n); }

// 比較用: スタイル別ゲージ描画。0=横バー(太) / 1=縦バー / 2=セグメント(5段)。
static void drawGaugeStyle(int style, CGFloat x, CGFloat y, CGFloat w, CGFloat h, double frac, NSColor *c) {
    if (frac < 0) frac = 0; if (frac > 1) frac = 1;
    NSColor *track = [[NSColor whiteColor] colorWithAlphaComponent:0.22];
    if (style == 1) { // 縦バー（下から上）
        CGFloat rad = w / 2;
        [track setFill]; [[NSBezierPath bezierPathWithRoundedRect:NSMakeRect(x,y,w,h) xRadius:rad yRadius:rad] fill];
        CGFloat fh = h * frac; if (frac > 0 && fh < w) fh = w;
        [c setFill]; [[NSBezierPath bezierPathWithRoundedRect:NSMakeRect(x,y,w,fh) xRadius:rad yRadius:rad] fill];
    } else if (style == 2) { // セグメント（5段）
        int segs = 5; CGFloat sgap = w*0.05, sw = (w - sgap*(segs-1))/segs;
        int lit = (int)lround(frac*segs);
        for (int i = 0; i < segs; i++) {
            [(i < lit ? c : track) setFill];
            [[NSBezierPath bezierPathWithRoundedRect:NSMakeRect(x+i*(sw+sgap),y,sw,h) xRadius:sw*0.3 yRadius:sw*0.3] fill];
        }
    } else { // 横バー（太）
        CGFloat rad = h / 2;
        [track setFill]; [[NSBezierPath bezierPathWithRoundedRect:NSMakeRect(x,y,w,h) xRadius:rad yRadius:rad] fill];
        CGFloat fw = w * frac; if (frac > 0 && fw < h) fw = h;
        CGFloat fr = fmin(rad, fw/2);
        [c setFill]; [[NSBezierPath bezierPathWithRoundedRect:NSMakeRect(x,y,fw,h) xRadius:fr yRadius:fr] fill];
    }
}

// 充電/AC を示す稲妻アイコンを (x,y,w,h) に描く。
static void drawBolt(CGFloat x, CGFloat y, CGFloat w, CGFloat h, NSColor *c) {
    NSBezierPath *p = [NSBezierPath bezierPath];
    [p moveToPoint:NSMakePoint(x+0.55*w, y+1.00*h)];
    [p lineToPoint:NSMakePoint(x+0.15*w, y+0.45*h)];
    [p lineToPoint:NSMakePoint(x+0.45*w, y+0.45*h)];
    [p lineToPoint:NSMakePoint(x+0.30*w, y+0.00*h)];
    [p lineToPoint:NSMakePoint(x+0.85*w, y+0.58*h)];
    [p lineToPoint:NSMakePoint(x+0.55*w, y+0.58*h)];
    [p closePath];
    [c setFill]; [p fill];
}

// バッテリー欄を (x,ty) に描く。battery=残り時間(残量低下で赤)/charging=⚡満充電まで/AC=⚡AC/不明=--:--
// 直近の平均電力(gPowerAvg)で色を返す。低=base(通常) / 中=橙 / 高=赤。
// しきい値 gPwrMid/gPwrHigh はプリセット(低/標準/高)で可変。標準は Air M4 実測ベース。
static NSColor *powerColor(NSColor *base) {
    if (gPowerAvg >= gPwrHigh) return [NSColor systemRedColor];
    if (gPowerAvg >= gPwrMid)  return [NSColor systemOrangeColor];
    return base;
}
// 電力グラフの色付け用 0..1（levelColorの閾値0.5/0.8が ~14W/~18W に対応）。
static double normPower(double w) { double n = w / 22.5; return n < 0 ? 0 : (n > 1 ? 1 : n); }

// 温度の表示文字列（°C / °F 切替）。グラフ正規化は内部°Cのままなので形は不変、数字だけ換算。
static NSString *fmtTemp(double c) {
    return [NSString stringWithFormat:@"%.0f°", gTempF ? c*9.0/5.0 + 32.0 : c];
}

// バッテリー欄に表示する文字列（AC / --:-- / H:MM）。
static NSString *batteryText(void) {
    int st = gMetrics.batteryState;
    if (st == 2)                      return @"AC";
    if (gMetrics.batterySec < 0)      return @"--:--";
    int m = (int)(gMetrics.batterySec/60);
    return [NSString stringWithFormat:@"%d:%02d", m/60, m%60];
}

// バッテリー欄の実幅（稲妻は電源接続中のみ）。固定スロットにせず内容ぴったり＝右の余白を作らない。
// 時間表記の文字数は秒単位では変わらない（分が変わっても H:MM 桁数は不変）ので横幅は安定。
static CGFloat batteryFieldW(NSFont *font, CGFloat boltW, CGFloat sp) {
    CGFloat w = strW(batteryText(), font);
    int st = gMetrics.batteryState;
    if (st == 1 || st == 2) w += boltW + sp; // 稲妻ぶん
    return w;
}

static void drawBattery(CGFloat x, CGFloat ty, CGFloat fs, NSFont *font, CGFloat boltW, CGFloat sp) {
    int st = gMetrics.batteryState;
    NSString *txt = batteryText();
    CGFloat tx = x;
    if (st == 1 || st == 2) { // 電源接続中 → 稲妻
        CGFloat bh = fs*0.8;
        drawBolt(x, ty + (fs - bh)/2, boltW, bh, [NSColor whiteColor]);
        tx = x + boltW + sp;
    }
    // 残量<20%は赤で警告(優先)。それ以外は直近パワーで 通常→橙→赤。
    NSColor *c = (st == 0 && gMetrics.batteryPct >= 0 && gMetrics.batteryPct < 20)
        ? [NSColor systemRedColor] : powerColor([NSColor whiteColor]);
    drawStr(txt, tx, ty, font, c);
}

// ---- メニューバー widget（横1行） ------------------------------------------

static NSImage *renderWidgetCompact(CGFloat scale, BOOL withBG) {
    CGFloat fs = menuBarPointSize()*scale, h = 18*scale, pad = 3*scale, gap = 7*scale, sp = 2*scale;
    NSFont *font = barFont(fs);
    NSColor *labelC = [NSColor whiteColor]; // メニューバーは白固定
    CGFloat boltW = fs*0.55, batSp = 2*scale;

    NSString *lbl[4] = { @"", @"E", @"P", @"G" };
    NSString *val[4] = {
        fmtTemp(gMetrics.cpuTemp),
        [NSString stringWithFormat:@"%.0f%%", gMetrics.ecpu],
        [NSString stringWithFormat:@"%.0f%%", gMetrics.pcpu],
        [NSString stringWithFormat:@"%.0f%%", gMetrics.gpu],
    };
    double frac[4] = { normTemp(gMetrics.cpuTemp), normPct(gMetrics.ecpu), normPct(gMetrics.pcpu), normPct(gMetrics.gpu) };
    CGFloat slot[4] = { strW(@"100°",font), strW(@"100%",font), strW(@"100%",font), strW(@"100%",font) };
    CGFloat batW = batteryFieldW(font, boltW, batSp); // バッテリー欄(内容ぴったり=右に余白を作らない)

    CGFloat lw[4], totalW = pad;
    for (int i = 0; i < 4; i++) {
        lw[i] = lbl[i].length ? strW(lbl[i], font) : 0;
        totalW += (lw[i] ? lw[i] + sp : 0) + slot[i] + gap;
    }
    totalW += batW + pad;

    NSImage *img = [[NSImage alloc] initWithSize:NSMakeSize(totalW, h)];
    [img lockFocus];
    if (withBG) { [[NSColor colorWithWhite:0.15 alpha:1.0] setFill]; NSRectFill(NSMakeRect(0,0,totalW,h)); }
    CGFloat x = pad, ty = (h - fs) / 2 - scale;
    for (int i = 0; i < 4; i++) {
        if (lw[i]) { drawStr(lbl[i], x, ty, font, labelC); x += lw[i] + sp; }
        drawStr(val[i], x, ty, font, levelColor(frac[i]));
        x += slot[i] + gap;
    }
    drawBattery(x, ty, fs, font, boltW, batSp);
    [img unlockFocus];
    return img;
}

// ゲージ版（ラベル+ゲージ+値+W）。値は最大幅スロットで固定 → 桁が変わっても幅が揺れない。
static NSImage *renderWidgetGauge(CGFloat scale, BOOL withBG) {
    CGFloat fs = menuBarPointSize()*scale, h = 18*scale, pad = 3*scale;
    CGFloat barW = 22*scale, barH = 11*scale, gap = 6*scale, g2 = 3*scale;
    NSFont *font = barFont(fs);
    NSColor *fg = [NSColor whiteColor];
    CGFloat boltW = fs*0.55, batSp = 2*scale;

    // 幅を最小化: E/P/G は「ラベル＋ゲージ」のみ（数字はポップオーバーで）。
    // 温度の数字とバッテリー時間だけ残す。
    NSString *tempStr = fmtTemp(gMetrics.cpuTemp);
    CGFloat tempSlot = strW(@"100°", font);
    const char *glbl[3] = { "E", "P", "G" };
    double gfrac[3] = { normPct(gMetrics.ecpu), normPct(gMetrics.pcpu), normPct(gMetrics.gpu) };
    CGFloat batW = batteryFieldW(font, boltW, batSp);

    CGFloat glw[3], totalW = pad + tempSlot + gap;
    for (int i = 0; i < 3; i++) {
        glw[i] = strW([NSString stringWithUTF8String:glbl[i]], font);
        totalW += glw[i] + g2 + barW + gap;
    }
    totalW += batW + pad;

    NSImage *img = [[NSImage alloc] initWithSize:NSMakeSize(totalW, h)];
    [img lockFocus];
    if (withBG) { [[NSColor colorWithWhite:0.15 alpha:1.0] setFill]; NSRectFill(NSMakeRect(0,0,totalW,h)); }
    CGFloat x = pad, ty = (h - fs) / 2 - scale;
    drawStr(tempStr, x, ty, font, levelColor(normTemp(gMetrics.cpuTemp)));
    x += tempSlot + gap;
    for (int i = 0; i < 3; i++) {
        drawStr([NSString stringWithUTF8String:glbl[i]], x, ty, font, fg);
        x += glw[i] + g2;
        drawGauge(x, (h-barH)/2, barW, barH, gfrac[i], fg);
        x += barW + gap;
    }
    drawBattery(x, ty, fs, font, boltW, batSp);
    [img unlockFocus];
    return img;
}

// gBarGauge に応じて表示を切り替える。
static NSImage *renderWidget(CGFloat scale, BOOL withBG) {
    return gBarGauge ? renderWidgetGauge(scale, withBG) : renderWidgetCompact(scale, withBG);
}

// ---- 履歴とスパークライン ---------------------------------------------------

static void pushHistory(void) {
    double memPct = gMetrics.memTotal > 0 ? 100.0*gMetrics.memUsed/gMetrics.memTotal : 0;
    double v[NSER] = { gMetrics.ecpu, gMetrics.pcpu, gMetrics.gpu, memPct, gMetrics.cpuTemp, gMetrics.batteryPct, gMetrics.power };
    if (gHN < HCAP) {
        for (int s = 0; s < NSER; s++) gSeries[s][gHN] = v[s];
        gHN++;
    } else {
        for (int s = 0; s < NSER; s++) {
            memmove(&gSeries[s][0], &gSeries[s][1], (HCAP-1)*sizeof(double));
            gSeries[s][HCAP-1] = v[s];
        }
    }
}

// 直近 COLOR_WINDOW 秒の平均電力(W)。データが少なければある分だけで平均。
static double recentPowerAvg(void) {
    if (gHN < 1) return 0;
    int n = gHN < COLOR_WINDOW ? gHN : COLOR_WINDOW;
    double sum = 0;
    for (int j = gHN - n; j < gHN; j++) sum += gSeries[SER_PWR][j];
    return sum / n;
}

// 系列 s の折れ線を [lo,hi] で正規化して (x,y,w,h) に描く。
// 右端=現在、左端=現在-gRangeSec秒。データが窓より短ければ右側だけ埋まる。
// 点数が多い時はwピクセルへリサンプルして間引く。
static void drawSpark(CGFloat x, CGFloat y, CGFloat w, CGFloat h, int s, double lo, double hi, NSColor *color) {
    if (gHN < 2) return;
    int range = gRangeSec > 0 ? gRangeSec : 60;
    int step = (int)(range / (w * 2.0)); if (step < 1) step = 1; // 描画点を ~2/px に間引く
    NSBezierPath *p = [NSBezierPath bezierPath];
    [p setLineWidth:1.5];
    BOOL started = NO;
    for (int j = gHN - 1; j >= 0; j -= step) { // 新しい順(右→左)。最新点を必ず含む
        int age = (gHN - 1) - j;               // 秒(1Hz)
        if (age > range) break;                // 窓より古い→打ち切り
        double nv = (gSeries[s][j] - lo) / (hi - lo);
        if (nv < 0) nv = 0; if (nv > 1) nv = 1;
        CGFloat px = x + w * (1.0 - (CGFloat)age / (CGFloat)range);
        CGFloat py = y + h * nv;
        NSPoint pt = NSMakePoint(px, py);
        if (!started) { [p moveToPoint:pt]; started = YES; } else [p lineToPoint:pt];
    }
    [color setStroke];
    [p stroke];
}

// ---- ポップオーバーの詳細ダッシュボード（各メトリクスを折れ線グラフ） ------

#define DASH_W    384.0
#define GRAPH_H   1000.0         // 折れ線画像の全高（タイトル+熱状態+7グラフ+上位プロセス）。スクロールで全部見せる
#define SWITCH_H  38.0           // 上部のレンジ切替バンド
#define VISIBLE_H 560.0          // スクロール可視領域の高さ（画面に収まる固定値→縮小されない）
#define DASH_H    (VISIBLE_H + SWITCH_H)

// 熱状態(thermal pressure)を NSProcessInfo から読み、ラベルと色を返す。
static NSString *thermalLabel(NSColor **outColor) {
    switch ([[NSProcessInfo processInfo] thermalState]) {
        case NSProcessInfoThermalStateFair:     *outColor = [NSColor systemYellowColor]; return @"fair";
        case NSProcessInfoThermalStateSerious:  *outColor = [NSColor systemOrangeColor]; return @"serious";
        case NSProcessInfoThermalStateCritical: *outColor = [NSColor systemRedColor];    return @"critical";
        default:                                *outColor = themeColor();                return @"nominal";
    }
}

// 上位プロセス節を描く（gTopProcs = "名前\t%CPU" の複数行）。topY は節の上端。
// 描いた高さを返す。
static CGFloat drawTopProcs(CGFloat topY, NSFont *font, NSFont *titleF, NSColor *fg) {
    drawStr(@"Top processes (CPU)", 10, topY - 14, titleF, fg);
    CGFloat y = topY - 36, lh = 22;
    NSArray<NSString *> *lines = [gTopProcs componentsSeparatedByString:@"\n"];
    int rank = 0;
    for (NSString *ln in lines) {
        NSRange tab = [ln rangeOfString:@"\t"];
        if (tab.location == NSNotFound) continue;
        NSString *name = [ln substringToIndex:tab.location];
        NSString *cpu  = [ln substringFromIndex:tab.location + 1];
        rank++;
        drawStr([NSString stringWithFormat:@"%d.", rank], 12, y, font, [fg colorWithAlphaComponent:0.5]);
        drawStr(name, 34, y, font, fg);                                   // 名前
        // %CPU を右寄せ（色は負荷で変化: levelColorに 100%=フルコア換算で渡す）
        NSColor *cc = levelColor(MIN(1.0, [cpu doubleValue] / 100.0 * 0.6));
        CGFloat cw = strW(cpu, font);
        drawStr(cpu, DASH_W - 12 - cw, y, font, cc);
        y -= lh;
    }
    return topY - y;
}

// グラフ行: ラベル + 縦長の折れ線グラフ + 現在値。gy はグラフ下端。
static void dashGraphRow(NSString *label, NSString *value, int series, double lo, double hi,
                         double curFrac, CGFloat gy, NSFont *font, NSColor *fg) {
    CGFloat gx = 66, gw = 214, gh = 92;
    CGFloat ty = gy + (gh - 14) / 2;                      // ラベル/値を縦中央へ
    drawStr(label, 10, ty, font, fg);
    [[fg colorWithAlphaComponent:0.15] setFill];          // グラフ領域の背景（視認性UP）
    [[NSBezierPath bezierPathWithRoundedRect:NSMakeRect(gx, gy, gw, gh) xRadius:4 yRadius:4] fill];
    drawSpark(gx+4, gy+3, gw-8, gh-6, series, lo, hi, levelColor(curFrac));
    drawStr(value, gx + gw + 10, ty, font, fg);
}

static NSImage *renderDashboard(CGFloat scale, BOOL withBG) {
    NSFont *titleF = barFont(16);
    NSFont *font   = barFont(14);
    // ライト=黒 / ダーク=白（システム設定を直読みして確実に追従）。
    NSColor *fg = systemIsDark() ? [NSColor whiteColor] : [NSColor blackColor];

    NSImage *img = [[NSImage alloc] initWithSize:NSMakeSize(DASH_W*scale, GRAPH_H*scale)];
    [img lockFocus];
    if (scale != 1.0) { // demo PNG 用に座標系を拡大（行レイアウトは等倍値で書ける）
        NSAffineTransform *t = [NSAffineTransform transform];
        [t scaleBy:scale];
        [t concat];
    }
    if (withBG) { [[NSColor windowBackgroundColor] setFill]; NSRectFill(NSMakeRect(0,0,DASH_W,GRAPH_H)); }

    drawStr(@"macos_indicator", 10, GRAPH_H - 28, titleF, fg);
    // 熱状態(thermal pressure)を1行表示
    NSColor *thC; NSString *thL = thermalLabel(&thC);
    drawStr(@"Thermal", 10, GRAPH_H - 52, font, fg);
    [thC setFill];
    [[NSBezierPath bezierPathWithOvalInRect:NSMakeRect(78, GRAPH_H - 50, 9, 9)] fill];
    drawStr(thL, 92, GRAPH_H - 52, font, thC);

    CGFloat rh = 112, gy = GRAPH_H - 176; // 最初の行のグラフ下端（タイトル+熱状態ぶん下げる）

    double memPct = gMetrics.memTotal>0 ? 100*gMetrics.memUsed/gMetrics.memTotal : 0;
    dashGraphRow(@"CPU E", [NSString stringWithFormat:@"%.0f%%", gMetrics.ecpu], 0, 0,100, normPct(gMetrics.ecpu), gy, font, fg); gy -= rh;
    dashGraphRow(@"CPU P", [NSString stringWithFormat:@"%.0f%%", gMetrics.pcpu], 1, 0,100, normPct(gMetrics.pcpu), gy, font, fg); gy -= rh;
    dashGraphRow(@"GPU",   [NSString stringWithFormat:@"%.0f%%", gMetrics.gpu],  2, 0,100, normPct(gMetrics.gpu),  gy, font, fg); gy -= rh;
    dashGraphRow(@"MEM", [NSString stringWithFormat:@"%.1f/%.0fGB", gMetrics.memUsed, gMetrics.memTotal], 3, 0,100, normPct(memPct), gy, font, fg); gy -= rh;
    dashGraphRow(@"TEMP", fmtTemp(gMetrics.cpuTemp), 4, 30,90, normTemp(gMetrics.cpuTemp), gy, font, fg); gy -= rh;
    // POWER行: 総システム電力(W)。Air M4 想定で 0..24W 正規化。色は normPower 基準。
    dashGraphRow(@"POWER", [NSString stringWithFormat:@"%.1fW", gMetrics.power], SER_PWR, 0,24, normPower(gMetrics.power), gy, font, fg); gy -= rh;
    // BAT行: バッテリー%をグラフ、値は残り時間。色は残量が低いほど赤(curFracを反転)。
    NSString *batVal;
    if (gMetrics.batteryState == 2)        batVal = [NSString stringWithFormat:@"AC %.0f%%", gMetrics.batteryPct];
    else if (gMetrics.batterySec < 0)      batVal = [NSString stringWithFormat:@"%.0f%%", gMetrics.batteryPct];
    else { int mm=(int)(gMetrics.batterySec/60); batVal = [NSString stringWithFormat:@"%d:%02d (%.0f%%)", mm/60, mm%60, gMetrics.batteryPct]; }
    dashGraphRow(@"BAT", batVal, 5, 0,100, 1.0 - normPct(gMetrics.batteryPct), gy, font, fg);

    // 上位プロセス節（BATグラフ下端の少し下から）
    drawTopProcs(gy - 8, font, titleF, fg);

    [img unlockFocus];
    return img;
}

// ---- ポップオーバーの生成・開閉 --------------------------------------------

@class MIController;
static MIController *gCtrl = nil; // 前方宣言（setupPopover でセグメントの target に使う）

static void setupPopover(void) {
    gPopover = [[NSPopover alloc] init];
    gPopover.behavior = NSPopoverBehaviorTransient;
    NSViewController *vc = [[NSViewController alloc] init];
    NSView *root = [[NSView alloc] initWithFrame:NSMakeRect(0, 0, DASH_W, DASH_H)];

    // グラフ画像（全高 GRAPH_H）。スクロールビューに入れて可視領域 VISIBLE_H で見せる。
    // → ポップオーバー総高は画面に収まる固定値なので macOS に縮小されない（文字サイズ維持）。
    gDashView = [[NSImageView alloc] initWithFrame:NSMakeRect(0, 0, DASH_W, GRAPH_H)];
    gDashView.imageScaling = NSImageScaleNone;

    NSScrollView *scroll = [[NSScrollView alloc] initWithFrame:NSMakeRect(0, 0, DASH_W, VISIBLE_H)];
    scroll.hasVerticalScroller = YES;
    scroll.scrollerStyle = NSScrollerStyleOverlay;
    scroll.drawsBackground = NO;
    scroll.documentView = gDashView;
    [root addSubview:scroll];
    // 初期表示は画像の最上部（タイトル+CPU E）を見せる。
    [scroll.contentView scrollToPoint:NSMakePoint(0, GRAPH_H - VISIBLE_H)];
    [scroll reflectScrolledClipView:scroll.contentView];

    // 最上部: 表示レンジのセグメント切替（60/120/300/600/1200/3600 秒）
    NSSegmentedControl *seg = [[NSSegmentedControl alloc] initWithFrame:
        NSMakeRect(8, VISIBLE_H + 7, DASH_W - 16, 24)];
    seg.segmentCount = 6;
    seg.segmentStyle = NSSegmentStyleRounded;
    seg.trackingMode = NSSegmentSwitchTrackingSelectOne;
    for (int i = 0; i < 6; i++) {
        [seg setLabel:[NSString stringWithUTF8String:kRangeLabels[i]] forSegment:i];
        [seg setWidth:(DASH_W - 16) / 6.0 forSegment:i];
    }
    seg.target = gCtrl;
    seg.action = @selector(rangeChanged:);
    [root addSubview:seg];
    gRangeSeg = seg;
    setRangeSeg(gRangeSec); // 現在値を選択

    vc.view = root;
    gPopover.contentViewController = vc;
    gPopover.contentSize = NSMakeSize(DASH_W, DASH_H);
}

static void updateDashboard(void) {
    if (gDashView) gDashView.image = renderDashboard(1.0, NO);
}

static void togglePopover(void) {
    if (gPopover.shown) { [gPopover close]; return; }
    updateDashboard();
    [gPopover showRelativeToRect:gItem.button.bounds ofView:gItem.button preferredEdge:NSRectEdgeMinY];
    [NSApp activateIgnoringOtherApps:YES];
}

// 温度ソース サブメニューのチェックマークを idx に合わせる。
static void setTempChecks(int idx) {
    if (!gTempSubmenu) return;
    NSArray *items = gTempSubmenu.itemArray;
    for (NSUInteger i = 0; i < items.count; i++)
        [items[i] setState:(i == (NSUInteger)idx) ? NSControlStateValueOn : NSControlStateValueOff];
}

static void setBarChecks(int idx) {
    if (!gBarSubmenu) return;
    NSArray *items = gBarSubmenu.itemArray;
    for (NSUInteger i = 0; i < items.count; i++)
        [items[i] setState:(i == (NSUInteger)idx) ? NSControlStateValueOn : NSControlStateValueOff];
}

// レンジのセグメント選択を sec(秒) に合わせる。
static void setRangeSeg(int sec) {
    if (!gRangeSeg) return;
    for (int i = 0; i < 6; i++)
        if (kRangeSec[i] == sec) { [gRangeSeg setSelectedSegment:i]; return; }
}

// 任意サブメニューの idx 番目だけチェック。
static void setMenuChecks(NSMenu *menu, int idx) {
    if (!menu) return;
    NSArray *items = menu.itemArray;
    for (NSUInteger i = 0; i < items.count; i++)
        [items[i] setState:(i == (NSUInteger)idx) ? NSControlStateValueOn : NSControlStateValueOff];
}

// ---- クリックを捌くコントローラ -------------------------------------------
@interface MIController : NSObject
@end
@implementation MIController
- (void)clicked:(id)sender {
    NSEvent *ev = NSApp.currentEvent;
    BOOL right = (ev.type == NSEventTypeRightMouseUp) ||
                 (ev.modifierFlags & NSEventModifierFlagControl);
    if (right) {
        gItem.menu = gMenu;
        [gItem.button performClick:nil];
        dispatch_async(dispatch_get_main_queue(), ^{ gItem.menu = nil; });
    } else {
        togglePopover();
    }
}
// 温度ソースのメニュー項目が選ばれたとき。
- (void)tempSource:(NSMenuItem *)sender {
    NSInteger i = sender.tag;
    goTempSourceClicked((char *)kTempModes[i]); // Go へ通知（設定保存＋サンプラー反映）
    setTempChecks((int)i);                       // チェックマーク更新
}
// メニューバー表示の切替。
- (void)barStyle:(NSMenuItem *)sender {
    NSInteger i = sender.tag;
    gBarGauge = (i == 1);
    goBarStyleClicked((char *)kBarModes[i]); // Go へ通知（設定保存）
    setBarChecks((int)i);
    redraw();                                 // 即反映
}
// グラフ表示レンジのセグメントが選ばれたとき。
- (void)rangeChanged:(NSSegmentedControl *)sender {
    NSInteger i = sender.selectedSegment;
    if (i < 0 || i >= 6) return;
    gRangeSec = kRangeSec[i];
    goRangeChanged(gRangeSec);  // Go へ通知（設定保存）
    updateDashboard();          // グラフを即再描画
}
// 温度単位 °C/°F。
- (void)tempUnit:(NSMenuItem *)sender {
    NSInteger i = sender.tag;
    gTempF = (i == 1);
    goTempUnitChanged((char *)kUnitModes[i]);
    setMenuChecks(gUnitSubmenu, (int)i);
    redraw();
}
// 更新間隔。
- (void)interval:(NSMenuItem *)sender {
    NSInteger i = sender.tag;
    goIntervalChanged(kIntervalMs[i]); // Go がサンプラー周期を変更＋保存
    setMenuChecks(gIntervalSubmenu, (int)i);
}
// 電力しきい値プリセット。
- (void)powerPreset:(NSMenuItem *)sender {
    NSInteger i = sender.tag;
    applyPowerPreset(kPowerModes[i]);
    goPowerPresetChanged((char *)kPowerModes[i]);
    setMenuChecks(gPowerSubmenu, (int)i);
    redraw();
}
@end

static void redraw(void) {
    if (gItem) { gItem.button.image = renderWidget(1.0, NO); gItem.button.title = @""; }
    if (gPopover && gPopover.shown) updateDashboard();
}

// ---- 公開関数 --------------------------------------------------------------

void ui_start(void) {
    [NSApplication sharedApplication];
    [NSApp setActivationPolicy:NSApplicationActivationPolicyAccessory];

    gItem = [[NSStatusBar systemStatusBar] statusItemWithLength:NSVariableStatusItemLength];
    // ⌘ドラッグで動かした位置を再起動後も保持する（位置の絶対指定APIは無いため、
    // ユーザーが好きな位置にドラッグ → autosaveName で永続化、が macOS 流）。
    gItem.autosaveName = @"com.nekoh.macos-indicator.status";
    gItem.button.title = @"…";

    gCtrl = [[MIController alloc] init];

    // 右クリックメニュー: 「温度ソース」サブメニュー + 終了
    gMenu = [[NSMenu alloc] init];
    gTempSubmenu = [[NSMenu alloc] init];
    for (int i = 0; i < 4; i++) {
        NSMenuItem *it = [[NSMenuItem alloc]
            initWithTitle:[NSString stringWithUTF8String:kTempLabels[i]]
                   action:@selector(tempSource:) keyEquivalent:@""];
        it.target = gCtrl;
        it.tag = i;
        [gTempSubmenu addItem:it];
    }
    NSMenuItem *tsItem = [[NSMenuItem alloc] initWithTitle:@"温度ソース" action:nil keyEquivalent:@""];
    [gMenu addItem:tsItem];
    [gMenu setSubmenu:gTempSubmenu forItem:tsItem];

    // メニューバー表示 サブメニュー
    gBarSubmenu = [[NSMenu alloc] init];
    for (int i = 0; i < 2; i++) {
        NSMenuItem *it = [[NSMenuItem alloc]
            initWithTitle:[NSString stringWithUTF8String:kBarLabels[i]]
                   action:@selector(barStyle:) keyEquivalent:@""];
        it.target = gCtrl;
        it.tag = i;
        [gBarSubmenu addItem:it];
    }
    NSMenuItem *bsItem = [[NSMenuItem alloc] initWithTitle:@"メニューバー表示" action:nil keyEquivalent:@""];
    [gMenu addItem:bsItem];
    [gMenu setSubmenu:gBarSubmenu forItem:bsItem];

    // 温度単位 サブメニュー
    gUnitSubmenu = [[NSMenu alloc] init];
    for (int i = 0; i < 2; i++) {
        NSMenuItem *it = [[NSMenuItem alloc] initWithTitle:[NSString stringWithUTF8String:kUnitLabels[i]]
                                                    action:@selector(tempUnit:) keyEquivalent:@""];
        it.target = gCtrl; it.tag = i; [gUnitSubmenu addItem:it];
    }
    NSMenuItem *uItem = [[NSMenuItem alloc] initWithTitle:@"温度単位" action:nil keyEquivalent:@""];
    [gMenu addItem:uItem]; [gMenu setSubmenu:gUnitSubmenu forItem:uItem];

    // 更新間隔 サブメニュー
    gIntervalSubmenu = [[NSMenu alloc] init];
    for (int i = 0; i < 4; i++) {
        NSMenuItem *it = [[NSMenuItem alloc] initWithTitle:[NSString stringWithUTF8String:kIntervalLabels[i]]
                                                    action:@selector(interval:) keyEquivalent:@""];
        it.target = gCtrl; it.tag = i; [gIntervalSubmenu addItem:it];
    }
    NSMenuItem *ivItem = [[NSMenuItem alloc] initWithTitle:@"更新間隔" action:nil keyEquivalent:@""];
    [gMenu addItem:ivItem]; [gMenu setSubmenu:gIntervalSubmenu forItem:ivItem];

    // 電力しきい値 サブメニュー
    gPowerSubmenu = [[NSMenu alloc] init];
    for (int i = 0; i < 3; i++) {
        NSMenuItem *it = [[NSMenuItem alloc] initWithTitle:[NSString stringWithUTF8String:kPowerLabels[i]]
                                                    action:@selector(powerPreset:) keyEquivalent:@""];
        it.target = gCtrl; it.tag = i; [gPowerSubmenu addItem:it];
    }
    NSMenuItem *pwItem = [[NSMenuItem alloc] initWithTitle:@"電力しきい値（色）" action:nil keyEquivalent:@""];
    [gMenu addItem:pwItem]; [gMenu setSubmenu:gPowerSubmenu forItem:pwItem];

    [gMenu addItem:[NSMenuItem separatorItem]];
    [gMenu addItemWithTitle:@"Quit macos_indicator" action:@selector(terminate:) keyEquivalent:@"q"];

    gItem.button.target = gCtrl;
    gItem.button.action = @selector(clicked:);
    [gItem.button sendActionOn:(NSEventMaskLeftMouseUp | NSEventMaskRightMouseUp)];

    setupPopover();
    redraw();
}

void ui_run(void) { [NSApp run]; }

void ui_set_temp_mode(const char *mode) {
    for (int i = 0; i < 4; i++)
        if (!strcmp(mode, kTempModes[i])) { setTempChecks(i); return; }
}

void ui_set_bar_style(const char *mode) {
    gBarGauge = !strcmp(mode, "gauge");
    setBarChecks(gBarGauge ? 1 : 0);
    redraw();
}

void ui_set_temp_unit(const char *unit) {
    gTempF = !strcmp(unit, "f");
    setMenuChecks(gUnitSubmenu, gTempF ? 1 : 0);
    redraw();
}

void ui_set_interval(int ms) {
    for (int i = 0; i < 4; i++)
        if (kIntervalMs[i] == ms) { setMenuChecks(gIntervalSubmenu, i); return; }
}

void ui_set_power_preset(const char *preset) {
    applyPowerPreset(preset);
    int idx = !strcmp(preset, "low") ? 0 : (!strcmp(preset, "high") ? 2 : 1);
    setMenuChecks(gPowerSubmenu, idx);
    redraw();
}

void ui_set_range(int sec) {
    for (int i = 0; i < 6; i++)
        if (kRangeSec[i] == sec) { gRangeSec = sec; setRangeSeg(sec); return; }
}

// 上位プロセスの整形済み文字列を渡す（"名前\t%CPU\n..."）。
// [NSString stringWithUTF8String:] は同期コピーなので、Go 側は呼出直後に free 可。
void ui_set_top_procs(const char *s) {
    NSString *str = s ? [NSString stringWithUTF8String:s] : @"";
    dispatch_async(dispatch_get_main_queue(), ^{
        gTopProcs = str;
        if (gPopover && gPopover.shown) updateDashboard();
    });
}

void ui_update(MIMetrics m) {
    dispatch_async(dispatch_get_main_queue(), ^{
        gMetrics = m;
        pushHistory();                  // series[SER_PWR] に W を積む
        gPowerAvg = recentPowerAvg();   // 直近COLOR_WINDOW秒の平均で色判定
        redraw();
    });
}

// ---- 検証用 PNG 書き出し ----------------------------------------------------

static void savePNG(NSImage *img, const char *cpath) {
    NSData *tiff = [img TIFFRepresentation];
    NSBitmapImageRep *rep = [NSBitmapImageRep imageRepWithData:tiff];
    NSData *png = [rep representationUsingType:NSBitmapImageFileTypePNG properties:@{}];
    [png writeToFile:[NSString stringWithUTF8String:cpath] atomically:YES];
}

void ui_render_demo_png(const char *cpath) {
    gMetrics = (MIMetrics){ .cpuTemp=39, .gpuTemp=52, .socTemp=46,
                            .ecpu=16, .pcpu=62, .gpu=91, .memUsed=19.1, .memTotal=24, .power=16.3,
                            .batteryState=0, .batterySec=365*60, .batteryPct=100 };
    // 直近電力による時間色の3段階(通常/橙/赤)を縦に並べてプレビュー。
    double levels[3] = { 11.0, 16.0, 20.0 }; // W(Air M4実測基準): 通常 / 中 / 高
    NSImage *rows[3]; CGFloat maxW = 0, rowH = 0;
    for (int i = 0; i < 3; i++) {
        gPowerAvg = levels[i];
        rows[i] = renderWidgetGauge(3.0, YES);
        if (rows[i].size.width > maxW) maxW = rows[i].size.width;
        rowH = rows[i].size.height;
    }
    CGFloat g = 6;
    NSImage *out = [[NSImage alloc] initWithSize:NSMakeSize(maxW, rowH*3 + g*2)];
    [out lockFocus];
    [[NSColor colorWithWhite:0.15 alpha:1.0] setFill];
    NSRectFill(NSMakeRect(0, 0, maxW, rowH*3 + g*2));
    for (int i = 0; i < 3; i++) {
        CGFloat y = (2 - i) * (rowH + g); // 上から 通常→橙→赤
        [rows[i] drawAtPoint:NSMakePoint(0, y) fromRect:NSZeroRect
                   operation:NSCompositingOperationSourceOver fraction:1.0];
    }
    [out unlockFocus];
    gPowerAvg = 0; // リセット
    savePNG(out, cpath);
}

// 検証: ゲージ表示スタイルの比較画像を保存する。
void ui_render_styles_png(const char *cpath) {
    CGFloat s = 4.0; // 拡大
    double frac[4] = { normTemp(39), 0.16, 0.62, 0.91 };
    NSString *lbl[4] = { @"", @"E", @"P", @"G" };
    NSString *val[4] = { @"39°", @"16%", @"62%", @"91%" };
    const char *names[5] = { "1 横バー(太)", "2 縦バー", "3 セグメント", "4 背景塗り", "5 数字のみ" };
    int nStyle = 5;
    CGFloat fs = 12*s, rowH = 30*s, pad = 8*s;
    CGFloat W = 520*s, H = pad*2 + rowH*nStyle;
    NSFont *font = barFont(fs);
    NSColor *white = [NSColor whiteColor];

    NSImage *img = [[NSImage alloc] initWithSize:NSMakeSize(W, H)];
    [img lockFocus];
    [[NSColor colorWithWhite:0.12 alpha:1.0] setFill]; NSRectFill(NSMakeRect(0,0,W,H));

    for (int r = 0; r < nStyle; r++) {
        CGFloat rowY = H - pad - (r+1)*rowH;
        CGFloat ty = rowY + (rowH - fs)/2;
        drawStr([NSString stringWithUTF8String:names[r]], pad, ty, font, white);
        CGFloat x = pad + 130*s;
        for (int i = 0; i < 4; i++) {
            NSColor *c = levelColor(frac[i]);
            if (lbl[i].length) { drawStr(lbl[i], x, ty, font, white); x += strW(lbl[i],font) + 3*s; }
            if (r == 4) {                       // 数字のみ(色)
                drawStr(val[i], x, ty, font, c); x += strW(val[i],font) + 10*s;
            } else if (r == 3) {                // 背景塗り
                CGFloat vw = strW(val[i], font), bw = vw + 8*s, bh = fs + 5*s, bx = x - 4*s, by = ty - 3*s;
                [[white colorWithAlphaComponent:0.18] setFill];
                [[NSBezierPath bezierPathWithRoundedRect:NSMakeRect(bx,by,bw,bh) xRadius:3*s yRadius:3*s] fill];
                [[c colorWithAlphaComponent:0.6] setFill];
                [[NSBezierPath bezierPathWithRoundedRect:NSMakeRect(bx,by,bw*frac[i],bh) xRadius:3*s yRadius:3*s] fill];
                drawStr(val[i], x, ty, font, white); x += vw + 14*s;
            } else {                            // 0,1,2 ゲージ
                CGFloat gw = (r == 1 ? 7*s : 26*s), gh = (r == 1 ? 18*s : 12*s);
                CGFloat gy = rowY + (rowH - gh)/2;
                drawGaugeStyle(r, x, gy, gw, gh, frac[i], c);
                x += gw + 3*s;
                drawStr(val[i], x, ty, font, c); x += strW(val[i],font) + 10*s;
            }
        }
        drawStr(@"16W", x, ty, font, white);
    }
    [img unlockFocus];
    NSData *tiff = [img TIFFRepresentation];
    NSBitmapImageRep *rep = [NSBitmapImageRep imageRepWithData:tiff];
    NSData *png = [rep representationUsingType:NSBitmapImageFileTypePNG properties:@{}];
    [png writeToFile:[NSString stringWithUTF8String:cpath] atomically:YES];
}

void ui_render_dash_png(const char *cpath) {
    gMetrics = (MIMetrics){ .cpuTemp=42, .gpuTemp=52, .socTemp=46,
                            .ecpu=16, .pcpu=62, .gpu=91, .memUsed=19.1, .memTotal=24, .power=16.3,
                            .batteryState=0, .batterySec=365*60, .batteryPct=98 };
    gHN = HCAP; // demo 履歴（波形）
    for (int j = 0; j < HCAP; j++) {
        gSeries[0][j] = 16 + 10*sin(j*0.20);
        gSeries[1][j] = 55 + 25*sin(j*0.15 + 1);
        gSeries[2][j] = 60 + 30*sin(j*0.10);
        gSeries[3][j] = 78 + 4*sin(j*0.30);
        gSeries[4][j] = 42 + 6*sin(j*0.12);
        gSeries[5][j] = 98 - 3*sin(j*0.05);       // バッテリー%
        gSeries[SER_PWR][j] = 13 + 5*sin(j*0.09); // 電力W(8..18W)
    }
    gRangeSec = 120; // デモは2分窓
    gTopProcs = @"Google Chrome\t142%\nclaude\t36%\nWindowServer\t18%\nCode\t9%\nSpotify\t3%";
    savePNG(renderDashboard(2.0, YES), cpath);
}
