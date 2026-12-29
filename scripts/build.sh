#!/usr/bin/env bash
set -euo pipefail

# Local macOS 12.7.6 CLT 14.2 fallback build script.
# Note: On this machine's CLT 14.2 install, /Library/Developer/CommandLineTools/usr/lib/swift/pm/ManifestAPI
# ships libPackageDescription.dylib without PackageDescription.swiftmodule, so `swift build` fails
# during manifest compilation. `swiftc` compiles all Swift 5.7 targets cleanly with zero external deps.

CONFIG="${1:-debug}"
ARCH="$(uname -m)"
TARGET="${ARCH}-apple-macosx12.0"

if [[ "$CONFIG" == "release" ]]; then
  OPT_FLAGS=(-O -whole-module-optimization)
else
  CONFIG="debug"
  OPT_FLAGS=(-Onone -g)
fi

OUT_DIR=".build/${CONFIG}"
MOD_DIR="${OUT_DIR}/modules"
mkdir -p "$MOD_DIR"

DISPLAY_FRAMEWORKS=(-framework AppKit -framework CoreGraphics -framework Carbon)
SENSOR_FRAMEWORKS=(-framework CoreAudio -framework CoreMediaIO)

echo "[build.sh] Building LumenRest (${CONFIG}, target=${TARGET})..."

# 1. LumenCore (pure Swift, zero AppKit)
swiftc "${OPT_FLAGS[@]}" \
  -parse-as-library -emit-module -emit-library -static \
  -module-name LumenCore \
  -emit-module-path "${MOD_DIR}/LumenCore.swiftmodule" \
  -o "${OUT_DIR}/libLumenCore.a" \
  -target "$TARGET" \
  Sources/LumenCore/*.swift

# 2. LumenDisplay
swiftc "${OPT_FLAGS[@]}" \
  -parse-as-library -emit-module -emit-library -static \
  -module-name LumenDisplay \
  -I "$MOD_DIR" \
  -emit-module-path "${MOD_DIR}/LumenDisplay.swiftmodule" \
  -o "${OUT_DIR}/libLumenDisplay.a" \
  -target "$TARGET" \
  Sources/LumenDisplay/*.swift

# 3. LumenSensors
swiftc "${OPT_FLAGS[@]}" \
  -parse-as-library -emit-module -emit-library -static \
  -module-name LumenSensors \
  -I "$MOD_DIR" \
  -emit-module-path "${MOD_DIR}/LumenSensors.swiftmodule" \
  -o "${OUT_DIR}/libLumenSensors.a" \
  -target "$TARGET" \
  Sources/LumenSensors/*.swift

# 4. LumenApp
swiftc "${OPT_FLAGS[@]}" \
  -I "$MOD_DIR" -L "$OUT_DIR" \
  -lLumenSensors -lLumenDisplay -lLumenCore \
  "${DISPLAY_FRAMEWORKS[@]}" "${SENSOR_FRAMEWORKS[@]}" -framework QuartzCore -framework ImageIO -framework LocalAuthentication \
  -target "$TARGET" \
  -o "${OUT_DIR}/LumenApp" \
  Sources/LumenApp/*.swift

# 5. CoreChecks (including display math and the app's file lock)
swiftc "${OPT_FLAGS[@]}" \
  -I "$MOD_DIR" -L "$OUT_DIR" \
  -lLumenDisplay -lLumenCore "${DISPLAY_FRAMEWORKS[@]}" \
  -target "$TARGET" \
  -o "${OUT_DIR}/CoreChecks" \
  Sources/CoreChecks/main.swift Sources/LumenApp/SingleInstanceGuard.swift

# 6. LumenSpike
swiftc "${OPT_FLAGS[@]}" \
  -I "$MOD_DIR" -L "$OUT_DIR" \
  -lLumenCore \
  -framework AppKit -framework CoreGraphics -framework CoreAudio -framework CoreMediaIO -framework QuartzCore \
  -target "$TARGET" \
  -o "${OUT_DIR}/LumenSpike" \
  Sources/LumenSpike/main.swift

echo "[build.sh] Build succeeded: ${OUT_DIR}/{LumenApp,CoreChecks,LumenSpike}"
