#!/bin/bash
# 给官网用的新界面截图（0.3.0）。只用示例账本：Mac 和 iPhone 都带 -XiaxiaDemo，是内存里现造的示例数据，不打开、不读任何真的账本文件。
#
# 用法：bash scripts/screenshots-v3.sh <输出目录> [mac|ios|all]
#   Mac：  app 自己把窗口画成图（-XiaxiaSnapshot），不用「屏幕录制」权限。每张会开一个窗口几秒钟再自己关掉，
#          所以别在有人正用这台 Mac 的时候跑。先 swift build --product XiaxiaLedgerApp（脚本会自己编）。
#   iPhone：在模拟器里截。要先编好模拟器版（App/build 下，见 docs/DISTRIBUTE.md），用单独一台模拟器，别用别人正在用的那台：
#          DEVICE=<模拟器 ID> bash scripts/screenshots-v3.sh out ios
# 截完的是 png；放官网前转成宽 1200–1600 的 webp（见 Changelog.json 开头的说明），alt 写清图里是什么。
set -u
OUT="${1:-screenshots-v3}"
WHAT="${2:-all}"
mkdir -p "$OUT"
OUT="$(cd "$OUT" && pwd)"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

# 再保险一次：命令里必须带示例账本的开关，绝不带 -XiaxiaReal
guard() { case " $* " in *" -XiaxiaReal"*) echo "不能用真账本截图"; exit 2;; esac; case " $* " in *" -XiaxiaDemo "*) ;; *) echo "少了 -XiaxiaDemo，不截"; exit 2;; esac; }

if [ "$WHAT" = "mac" ] || [ "$WHAT" = "all" ]; then
  swift build --product XiaxiaLedgerApp >/dev/null || { echo "Mac 版没编过"; exit 1; }
  BIN="$(swift build --show-bin-path)/XiaxiaLedgerApp"
  mac() {
    local name="$1"; shift
    guard "$@"
    rm -f "$OUT/mac-$name.png"
    # 开关都写成「-键 值」成对的；窗口 1280×800（设计稿的大小），数字不滚动（-XiaxiaV3Still）
    "$BIN" -AppleLanguages "(zh-Hans)" -AppleLocale es_ES -XiaxiaNewLook 1 -XiaxiaV3Still 1 -XiaxiaWindowSize 1280x800 \
      -XiaxiaSnapshot "$OUT/mac-$name.png" "$@" >"$OUT/mac-$name.log" 2>&1 &
    local pid=$!
    for _ in $(seq 1 45); do [ -f "$OUT/mac-$name.png" ] && break; kill -0 $pid 2>/dev/null || break; sleep 1; done
    sleep 1; kill -9 $pid 2>/dev/null
    if [ -f "$OUT/mac-$name.png" ]; then echo "mac-$name 截好了"; rm -f "$OUT/mac-$name.log"; else echo "mac-$name 没截到"; tail -3 "$OUT/mac-$name.log" 2>/dev/null; fi
  }
  # 生活这一边
  mac 1-overview       -XiaxiaDemo 1 -XiaxiaV3Page overview
  mac 2-goals          -XiaxiaDemo 1 -XiaxiaV3Page goals
  mac 3-spending       -XiaxiaDemo 1 -XiaxiaV3Page spending
  mac 4-wealth         -XiaxiaDemo 1 -XiaxiaV3Page wealth
  mac 5-monthly        -XiaxiaDemo 1 -XiaxiaV3Page monthly
  # 生意这一边
  mac 6-biz-home       -XiaxiaDemo 1 -XiaxiaV3Page bizHome
  mac 7-biz-payback    -XiaxiaDemo 1 -XiaxiaV3Page payback
  mac 8-biz-wealth     -XiaxiaDemo 1 -XiaxiaV3Page shopWealth
fi

if [ "$WHAT" = "ios" ] || [ "$WHAT" = "all" ]; then
  IOS_APP="$(find "$ROOT/App/build/Build/Products" -path '*iphonesimulator*' -name '*.app' -maxdepth 2 2>/dev/null | grep -v Runner | head -1)"
  BUNDLE=com.srmming.xiaxia-ledger
  if [ -z "$IOS_APP" ]; then echo "没找到模拟器版（App/build 下），iPhone 的先不截"; exit 0; fi
  DEVICE="${DEVICE:-}"
  if [ -z "$DEVICE" ]; then echo "先说用哪台模拟器：DEVICE=<ID>（xcrun simctl list devices available 里挑一台没人在用的）"; exit 1; fi
  xcrun simctl boot "$DEVICE" 2>/dev/null || true
  xcrun simctl bootstatus "$DEVICE" -b >/dev/null
  xcrun simctl status_bar "$DEVICE" override --time "9:41" --batteryState charged --batteryLevel 100 2>/dev/null || true
  xcrun simctl install "$DEVICE" "$IOS_APP"
  ios() {
    local name="$1"; shift
    guard "$@"
    xcrun simctl terminate "$DEVICE" "$BUNDLE" >/dev/null 2>&1 || true
    xcrun simctl launch "$DEVICE" "$BUNDLE" -AppleLanguages "(zh-Hans)" -AppleLocale es_ES -XiaxiaV3 0 -XiaxiaNewLook 1 "$@" >/dev/null
    sleep 8
    xcrun simctl io "$DEVICE" screenshot "$OUT/ios-$name.png" >/dev/null 2>&1 && echo "ios-$name 截好了" || echo "ios-$name 没截到"
  }
  # 手机新界面的直达开关见 Sources/LedgerUI/Phone3/P3State.swift：-P3Tab home|flow|goals|xia、-P3Side biz、-P3Page spending|wealth|…
  ios 1-home      -XiaxiaDemo -P3Tab home
  ios 2-goals     -XiaxiaDemo -P3Tab goals
  ios 3-flow      -XiaxiaDemo -P3Tab flow
  ios 4-spending  -XiaxiaDemo -P3Page spending
  ios 5-biz-home  -XiaxiaDemo -P3Side biz -P3Tab home
  xcrun simctl terminate "$DEVICE" "$BUNDLE" >/dev/null 2>&1 || true
  xcrun simctl status_bar "$DEVICE" clear 2>/dev/null || true
fi
echo "图在：$OUT"
