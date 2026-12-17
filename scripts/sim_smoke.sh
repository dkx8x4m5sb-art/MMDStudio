#!/usr/bin/env bash
# 在 iOS 模拟器里跑一遍冒烟测试：
# 用公开的 MMD 样例模型（初音ミク）与样例动作（test.vmd）打开画布，
# 依次切换五套画风并截图，同时收集 App 内渲染统计与日志。
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

APP="${APP:-$ROOT/build/sim/Build/Products/Debug-iphonesimulator/MMDStudio.app}"
BUNDLE="${BUNDLE:-com.mmdstudio.app}"
OUT="$ROOT/build/sim-smoke"
ASSETS="$OUT/assets"
SHOTS="$OUT/shots"
mkdir -p "$ASSETS" "$SHOTS"

if [ ! -d "$APP" ]; then
  echo "错误：找不到模拟器构建产物 $APP" >&2
  exit 1
fi

RAW="https://raw.githubusercontent.com/MMD-Blender/blender_mmd_tools/main/samples"
if [ ! -f "$ASSETS/model.pmx" ]; then
  curl -fsSL -o "$ASSETS/model.pmx" "$RAW/pmx/%E5%88%9D%E9%9F%B3%E3%83%9F%E3%82%AF.pmx"
fi
if [ ! -f "$ASSETS/eye2.bmp" ]; then
  curl -fsSL -o "$ASSETS/eye2.bmp" "$RAW/pmx/eye2.bmp"
fi
if [ ! -f "$ASSETS/test.vmd" ]; then
  curl -fsSL -o "$ASSETS/test.vmd" "$RAW/vmd/test.vmd"
fi
ls -lh "$ASSETS"

# 选择一台可用的 iPhone 模拟器。
if [ -z "${DEVICE:-}" ]; then
  xcrun simctl list devices available -j > "$OUT/devices.json"
  DEVICE="$(python3 - "$OUT/devices.json" <<'PY'
import json, sys
data = json.load(open(sys.argv[1]))["devices"]
picked = None
for runtime, devices in sorted(data.items()):
    for device in devices:
        if not device.get("isAvailable", True):
            continue
        name = device.get("name", "")
        if "iPhone" in name:
            print(device["udid"])
            raise SystemExit
        if picked is None:
            picked = device["udid"]
if picked:
    print(picked)
PY
)"
fi
if [ -z "${DEVICE:-}" ]; then
  echo "错误：没有可用的模拟器设备" >&2
  xcrun simctl list devices >&2
  exit 1
fi
echo "使用模拟器：$DEVICE"
xcrun simctl list devices | grep -F "$DEVICE" || true

xcrun simctl boot "$DEVICE" >/dev/null 2>&1 || true
xcrun simctl bootstatus "$DEVICE" -b
xcrun simctl install "$DEVICE" "$APP"

CONTAINER="$(xcrun simctl get_app_container "$DEVICE" "$BUNDLE" data)"
ASSET_DIR="$CONTAINER/Documents/SmokeAssets"
mkdir -p "$ASSET_DIR"
cp "$ASSETS"/* "$ASSET_DIR/"

for STYLE in 0 1 2 3 4; do
  echo "=== 画风 $STYLE ==="
  xcrun simctl terminate "$DEVICE" "$BUNDLE" >/dev/null 2>&1 || true
  rm -f "$CONTAINER/Documents/smoke-report.txt"
  xcrun simctl launch "$DEVICE" "$BUNDLE" \
    -MMDSmokeModel "$ASSET_DIR/model.pmx" \
    -MMDSmokeMotion "$ASSET_DIR/test.vmd" \
    -MMDSmokeStyle "$STYLE" \
    -MMDSmokeFrame 45 \
    -MMDSmokeHold 8
  # 等 App 写完报告（模拟器冷启动偶尔要十几秒），再截图。
  for _ in $(seq 1 30); do
    [ -f "$CONTAINER/Documents/smoke-report.txt" ] && break
    sleep 2
  done
  sleep 3
  xcrun simctl io "$DEVICE" screenshot "$SHOTS/style_$STYLE.png" 2>&1 || true
  sleep 3
  # 再截一张：区分渲染瑕疵是持续存在还是偶发的一帧。
  xcrun simctl io "$DEVICE" screenshot "$SHOTS/style_${STYLE}_b.png" 2>&1 || true
  if [ -f "$CONTAINER/Documents/smoke-report.txt" ]; then
    cp "$CONTAINER/Documents/smoke-report.txt" "$SHOTS/report_$STYLE.txt"
    cat "$SHOTS/report_$STYLE.txt"
  else
    echo "没有拿到 style_$STYLE 的报告" >&2
  fi
done

LOG="$CONTAINER/Documents/MMDStudio/Logs/MMDStudio.log"
if [ -f "$LOG" ]; then
  cp "$LOG" "$SHOTS/app.log"
  echo "--- 日志末尾 ---"
  tail -60 "$SHOTS/app.log"
fi
xcrun simctl terminate "$DEVICE" "$BUNDLE" >/dev/null 2>&1 || true
ls -lh "$SHOTS"
