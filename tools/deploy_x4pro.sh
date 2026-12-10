#!/usr/bin/env bash
set -euo pipefail

EMU_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
ROOT="${CROSSPOINT_DIR:-$(cd "$EMU_DIR/.." && pwd)/crosspoint-reader}"
FW="$ROOT/.pio/build/x4pro-gh_release/firmware.bin"
BOOT_APP0="$HOME/.platformio/packages/framework-arduinoespressif32/tools/partitions/boot_app0.bin"
FONTS_SRC="$ROOT/fs_/fonts"
DICTS_SRC="$ROOT/fs_/dictionaries"

if [[ -x "$HOME/.platformio/penv/bin/python" ]]; then
  ESPTOOL=("$HOME/.platformio/penv/bin/python" -m esptool)
else
  ESPTOOL=(uvx esptool)
fi

MODE="auto"
SD_VOL=""
PORT=""

while [[ $# -gt 0 ]]; do
  case "$1" in
    --sd)   MODE="sd"; [[ $# -ge 2 && "$2" != --* ]] && { SD_VOL="$2"; shift; }; shift ;;
    --usb)  MODE="usb"; [[ $# -ge 2 && "$2" != --* ]] && { PORT="$2"; shift; }; shift ;;
    -h|--help)
      echo "Usage: $0 [--sd [/Volumes/NAME]] [--usb [/dev/cu.usbmodem*]]"
      exit 0 ;;
    *) echo "Unknown option: $1" >&2; exit 1 ;;
  esac
done

log() { printf "\n==> %s\n" "$1"; }
die() { printf "\nERROR: %s\n" "$1" >&2; exit 1; }

[[ -f "$FW" ]] || die "Release firmware not found: $FW\nBuild it with: (cd \"$ROOT\" && uvx --python 3.12 --from platformio --with pip-system-certs pio run -e x4pro-gh_release)"
FW_SHA="$(shasum -a 256 "$FW" | awk '{print $1}')"
FW_SIZE="$(du -h "$FW" | awk '{print $1}')"

find_sd() {
  local v
  for v in /Volumes/*; do
    [[ -d "$v/.crosspoint" ]] && { echo "$v"; return 0; }
  done
  return 1
}

find_port() {
  local p
  for p in /dev/cu.usbmodem*; do
    [[ -e "$p" ]] && { echo "$p"; return 0; }
  done
  return 1
}

if [[ "$MODE" == "auto" ]]; then
  if SD_VOL="$(find_sd)"; then
    MODE="sd"
  elif PORT="$(find_port)"; then
    MODE="usb"
  else
    cat <<'EOF'
No Xteink X4 Pro detected.

Option A — Easiest & safest (updates firmware + fonts + dictionaries in one go):
  1. Connect X4 Pro via USB-C.
  2. On the X4 Pro, tap: File Transfer -> USB Drive.
  3. Re-run this script.

Option B — Direct USB firmware flash only:
  1. Connect X4 Pro via USB-C and wake/unlock it (not in USB Drive mode).
  2. Re-run with: --usb
EOF
    exit 1
  fi
fi

if [[ "$MODE" == "sd" ]]; then
  [[ -n "$SD_VOL" ]] || SD_VOL="$(find_sd)" || die "No mounted CrossPoint SD card found under /Volumes (tap File Transfer -> USB Drive on X4 Pro, or pass --sd /Volumes/NAME)."
  [[ -d "$SD_VOL" ]] || die "Volume not found: $SD_VOL"

  printf "Detected X4 Pro SD card : %s\n" "$SD_VOL"
  printf "Firmware binary         : %s (%s, sha256: %s)\n" "$(basename "$FW")" "$FW_SIZE" "${FW_SHA:0:12}..."
  printf "Fonts to install        : Georgia, ScheherazadeNew, GeorgiaScheherazade\n"
  printf "Dictionaries to install : EN-EN, EN-TR, TR-EN\n"
  read -r -p "Proceed with copy & eject? [Y/n] " ans
  [[ -z "$ans" || "$ans" =~ ^[Yy]$ ]] || { echo "Cancelled."; exit 0; }

  log "[1/4] Syncing fonts to $SD_VOL/fonts/"
  mkdir -p "$SD_VOL/fonts"
  rm -rf "$SD_VOL/fonts/UthmanicHafs" "$SD_VOL/fonts/AmiriQuran"
  for f in Georgia ScheherazadeNew GeorgiaScheherazade; do
    [[ -d "$FONTS_SRC/$f" ]] || die "Missing font folder: $FONTS_SRC/$f (run tools/setup_x4pro_assets.sh first)"
    rsync -rt --progress --delete "$FONTS_SRC/$f/" "$SD_VOL/fonts/$f/"
  done

  log "[2/4] Syncing offline dictionaries to $SD_VOL/dictionaries/"
  mkdir -p "$SD_VOL/dictionaries"
  for d in EN-EN EN-TR TR-EN; do
    [[ -d "$DICTS_SRC/$d" ]] || die "Missing dictionary folder: $DICTS_SRC/$d (run tools/setup_x4pro_assets.sh first)"
    rsync -rt --progress --delete "$DICTS_SRC/$d/" "$SD_VOL/dictionaries/$d/"
  done

  log "[3/4] Copying & verifying firmware image on SD root"
  DEST_BIN="$SD_VOL/crosspoint-x4pro-custom.bin"
  cp "$FW" "$DEST_BIN"
  sync
  DEST_SHA="$(shasum -a 256 "$DEST_BIN" | awk '{print $1}')"
  [[ "$DEST_SHA" == "$FW_SHA" ]] || die "SHA-256 mismatch on SD card! Expected $FW_SHA, got $DEST_SHA"
  echo "Verified SHA-256: $DEST_SHA"

  log "[4/4] Safely ejecting $SD_VOL"
  diskutil eject "$SD_VOL"

  cat <<'EOF'

============================================================
DONE! Safe to unplug USB-C now.

On your Xteink X4 Pro:
  1. Exit USB Drive mode.
  2. Go to: Settings -> System -> SD Firmware Update
  3. Select: crosspoint-x4pro-custom.bin -> Confirm
     (Do not power off until it reboots automatically.)
  4. After reboot:
     - Settings -> Reader -> Font Family -> GeorgiaScheherazade
     - Settings -> Reader -> Dictionary  -> EN-EN / EN-TR / TR-EN
============================================================
EOF
  exit 0
fi

if [[ "$MODE" == "usb" ]]; then
  [[ -n "$PORT" ]] || PORT="$(find_port)" || die "No /dev/cu.usbmodem* device found. Wake your X4 Pro and check your USB-C data cable."
  [[ -f "$BOOT_APP0" ]] || die "Missing boot_app0.bin: $BOOT_APP0"

  log "[1/3] Checking connected device on $PORT"
  CHIP_OUT="$("${ESPTOOL[@]}" --port "$PORT" chip-id 2>&1)" || die "esptool could not talk to $PORT:\n$CHIP_OUT"
  echo "$CHIP_OUT"
  grep -qi "ESP32-S3" <<<"$CHIP_OUT" || die "Device on $PORT is NOT an ESP32-S3! Aborting for safety."

  printf "\nTarget port     : %s (ESP32-S3 verified)\n" "$PORT"
  printf "Firmware binary : %s (%s, sha256: %s)\n" "$FW" "$FW_SIZE" "${FW_SHA:0:12}..."
  read -r -p "Flash firmware over USB now? [Y/n] " ans
  [[ -z "$ans" || "$ans" =~ ^[Yy]$ ]] || { echo "Cancelled."; exit 0; }

  log "[2/3] Flashing firmware (0xe000 boot_app0 + 0x10000 app0)"
  "${ESPTOOL[@]}" --chip esp32s3 --port "$PORT" --baud 921600 \
    --before default-reset --after hard-reset \
    write-flash -z --flash-mode dio --flash-freq 80m --flash-size 16MB \
    0xe000 "$BOOT_APP0" \
    0x10000 "$FW"

  log "[3/3] Firmware flashed and device rebooted!"
  echo "To copy fonts & dictionaries: enable File Transfer -> USB Drive and run: $0 --sd"
fi
