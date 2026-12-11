#!/usr/bin/env bash
set -euo pipefail

EMU_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
FW_DIR="${CROSSPOINT_DIR:-$(cd "$EMU_DIR/.." && pwd)/crosspoint-reader}"
CTRL="ssd1677"
SCALE=""
PORT=""
KEEP_ARTIFACTS=0

usage() {
  cat <<'EOF'
Usage: tools/x4pro.sh <setup|build|run|smoke|clean-cache> [options]
  --fw <dir>             CrossPoint firmware checkout (default: ../crosspoint-reader)
  --controller <name>    ssd1677 (default) | uc8179 | uc8279
  --scale <factor>       SDL window scale for run (CROSSPOINT_SIM_WINDOW_SCALE)
  --port <port>          HTTP port for run/smoke (CROSSPOINT_SIM_HTTP_PORT)
  --keep-artifacts       Keep smoke BMP screenshots in ./qa-artifacts
EOF
  exit 1
}

CMD="${1:-}"
[[ -n "$CMD" ]] || usage
shift

while [[ $# -gt 0 ]]; do
  case "$1" in
    --fw) FW_DIR="$2"; shift 2 ;;
    --controller) CTRL="$2"; shift 2 ;;
    --scale) SCALE="$2"; shift 2 ;;
    --port) PORT="$2"; shift 2 ;;
    --keep-artifacts) KEEP_ARTIFACTS=1; shift ;;
    -h|--help) usage ;;
    *) echo "Unknown option: $1" >&2; usage ;;
  esac
done

case "$CTRL" in
  ssd1677) PIO_ENV="simulator_x4_pro" ;;
  uc8179)  PIO_ENV="simulator_x4_pro_uc8179" ;;
  uc8279)  PIO_ENV="simulator_x4_pro_uc8279" ;;
  *) echo "Unsupported controller: $CTRL" >&2; exit 1 ;;
esac

BIN="$FW_DIR/.pio/build/$PIO_ENV/program"

do_setup() {
  [[ -d "$FW_DIR" ]] || { echo "Firmware directory not found: $FW_DIR" >&2; exit 1; }
  if [[ ! -f "$FW_DIR/freeink-sdk/README.md" ]]; then
    git -C "$FW_DIR" submodule update --init --recursive
  fi
  mkdir -p "$FW_DIR/fs_/books"
  REL_EMU="$(python3 -c 'import os,sys; print(os.path.relpath(sys.argv[1], sys.argv[2]))' "$EMU_DIR" "$FW_DIR")"
  cat > "$FW_DIR/platformio.local.ini" <<EOF
[env:simulator]
platform = native
lib_ldf_mode = deep+
lib_compat_mode = off
build_src_filter =
  +<*>
  -<network/FirmwareFlasher.cpp>
  -<network/OtaBootSwitch.cpp>
  -<network/OtaUpdater.cpp>
  -<platform/skip_efuse_blk_check.c>
  -<platform/S31NimbleMemory.cpp>
build_flags =
  -std=gnu++2a
  !sdl2-config --cflags --libs
  -Wno-c++11-narrowing
  -D_LIBCPP_DISABLE_AVAILABILITY
  -DSIMULATOR
  -DFREEINK_DEVICE_X4=1
  -DCROSSPOINT_SIMULATOR_PROJECT_WEBSERVER
  -DCROSSPOINT_VERSION=\"dev-simulator\"
  -DENABLE_SERIAL_LOG
  -DLOG_LEVEL=2
  -DEINK_DISPLAY_SINGLE_BUFFER_MODE=1
  -DMINIZ_NO_ZLIB_COMPATIBLE_NAMES=1
  -DXML_GE=0
  -DXML_CONTEXT_BYTES=1024
  -DUSE_UTF8_LONG_NAMES=1
  -DPNG_MAX_BUFFERED_PIXELS=16416
  -DDISABLE_FS_H_WARNING=1
  -DDESTRUCTOR_CLOSES_FILE=1
  -DFREEINK_FONT_ENABLE_AUTOHINT=1
  -DFREEINK_FONT_ENABLE_CFF=1
  -Isrc
  -Ifreeink-sdk/libs/network/BleKeyboardHost/include
lib_ignore = hal, PNGdec, JPEGDEC, WebSockets, SecureNet
extra_scripts =
  pre:${REL_EMU}/skip_device_content_protection.py
  pre:scripts/gen_i18n.py
  pre:scripts/git_branch.py
  pre:scripts/build_html.py
lib_deps =
  simulator=symlink://${REL_EMU}
  JsonSax=symlink://freeink-sdk/libs/network/JsonSax
  Opds=symlink://freeink-sdk/libs/network/Opds
  SecureNet=symlink://freeink-sdk/libs/network/SecureNet
  CatalogList=symlink://freeink-sdk/libs/network/CatalogList
  FreeInkUI=symlink://freeink-sdk/libs/ui/FreeInkUI
  Icons=symlink://freeink-sdk/libs/assets/Icons
  FreeInkFont=symlink://freeink-sdk/libs/font/FreeInkFont
  bblanchon/ArduinoJson @ 7.4.2
  ricmoo/QRCode @ ^0.0.1
  https://github.com/bitbank2/AnimatedGIF.git#d01888f0255fd0781fc2b8600b9111b14c999584
  links2004/WebSockets @ 2.7.3

[env:simulator_x4_pro]
extends = env:simulator
build_flags =
  \${env:simulator.build_flags}
  -DSIMULATOR_DEVICE_X4_PRO
  -UFREEINK_DEVICE_X4
  -DFREEINK_DEVICE_X4PRO=1
  -DBOARD_HAS_PSRAM

[env:simulator_x4_pro_uc8179]
extends = env:simulator_x4_pro
build_flags =
  \${env:simulator_x4_pro.build_flags}
  -DSIMULATOR_DISPLAY_UC8179

[env:simulator_x4_pro_uc8279]
extends = env:simulator_x4_pro
build_flags =
  \${env:simulator_x4_pro.build_flags}
  -DSIMULATOR_DISPLAY_UC8279
EOF
  echo "Configured $FW_DIR/platformio.local.ini -> $REL_EMU"
}

do_build() {
  [[ -f "$FW_DIR/platformio.local.ini" ]] || do_setup
  [[ -d "$FW_DIR/.cache" ]] && find "$FW_DIR/.cache" -type f -size 0 -delete
  local pio_cmd=(pio)
  if [[ -x "$HOME/.platformio/penv/bin/pio" ]]; then
    pio_cmd=("$HOME/.platformio/penv/bin/pio")
  elif command -v uvx >/dev/null 2>&1; then
    pio_cmd=(uvx --python 3.12 --from platformio pio)
  fi
  (cd "$FW_DIR" && "${pio_cmd[@]}" run -e "$PIO_ENV")
}

do_run() {
  [[ -x "$BIN" ]] || do_build
  mkdir -p "$FW_DIR/fs_/books"
  local env_args=()
  [[ -n "$SCALE" ]] && env_args+=("CROSSPOINT_SIM_WINDOW_SCALE=$SCALE")
  [[ -n "$PORT" ]] && env_args+=("CROSSPOINT_SIM_HTTP_PORT=$PORT")
  (cd "$FW_DIR" && env ${env_args[@]+"${env_args[@]}"} "$BIN")
}

do_smoke() {
  [[ -x "$BIN" ]] || do_build
  local tmp_sd
  tmp_sd="$(mktemp -d)"
  trap 'rm -rf "$tmp_sd"' RETURN
  mkdir -p "$tmp_sd/books"

  local shot_dir="$tmp_sd/shots"
  if [[ "$KEEP_ARTIFACTS" -eq 1 ]]; then
    shot_dir="$EMU_DIR/qa-artifacts"
  fi
  mkdir -p "$shot_dir"

  SDL_VIDEODRIVER=dummy \
  CROSSPOINT_SIM_SD="$tmp_sd" \
  CROSSPOINT_SIM_SCREEN_TEXT=1 \
  CROSSPOINT_SIM_WAIT_TIMEOUT_MS=10000 \
  CROSSPOINT_SIM_INPUT_SCRIPT="0:WAIT:Entering activity: Home;200:SHOT:${shot_dir}/home.bmp;350:TAP:240,530;500:WAIT:Entering activity: Settings;200:SHOT:${shot_dir}/settings.bmp;350:HOME:100;500:WAIT:Entering activity: Home;200:QUIT" \
    "$BIN"

  [[ -s "$shot_dir/home.bmp" && -s "$shot_dir/settings.bmp" ]] || {
    echo "Missing X4 Pro smoke screenshots" >&2
    exit 1
  }
  echo "PASS X4 Pro touch + Home key + screenshots"

  local port_args=()
  [[ -n "$PORT" ]] && port_args=(--port "$PORT")
  python3 "$EMU_DIR/test/web_manager_smoke.py" "$BIN" ${port_args[@]+"${port_args[@]}"}
}

do_clean_cache() {
  rm -rf "$FW_DIR/fs_/.crosspoint"
  echo "Cleared $FW_DIR/fs_/.crosspoint"
}

case "$CMD" in
  setup) do_setup ;;
  build) do_build ;;
  run) do_run ;;
  smoke) do_smoke ;;
  clean-cache) do_clean_cache ;;
  *) usage ;;
esac
