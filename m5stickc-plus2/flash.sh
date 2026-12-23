#!/usr/bin/env bash
# Flash Bruce onto an M5StickC PLUS2 (plug in via USB): ./flash.sh [port]
# The current flash is saved to BACKUP_DIR (default: here) first; NO_BACKUP=1 skips that.
set -euo pipefail

REPO="BruceDevices/firmware"
ASSET="Bruce-m5stack-cplus2.bin"
# Keep the release tag and trusted asset checksum together when updating firmware.
TAG="1.16.1"
ASSET_SHA256="1b99c588d57b5c33baf61a5ca2d24122cc3835a74a65553142ac3513f729efe0"
W="$(mktemp -d)"
trap 'rm -rf "$W"' EXIT
sha256() { if command -v sha256sum >/dev/null 2>&1; then sha256sum "$@"; else shasum -a 256 "$@"; fi; }

[ -n "$TAG" ] || { echo "!! TAG is unset — pin a release tag in flash.sh."; exit 1; }
[ -n "$ASSET_SHA256" ] || { echo "!! ASSET_SHA256 is unset — pin the release checksum in flash.sh."; exit 1; }

echo "==> downloading Bruce ($ASSET, $TAG)"
gh release download "$TAG" --repo "$REPO" --pattern "$ASSET" --dir "$W"
echo "==> verifying $ASSET"
[ "$(sha256 "$W/$ASSET" | awk '{print $1}')" = "$ASSET_SHA256" ] \
  || { echo "!! $ASSET checksum mismatch — aborting"; exit 1; }

if [ "$#" -ge 1 ]; then
  PORT="$1"
else
  PORTS="$(ls /dev/cu.usbserial* /dev/cu.wchusbserial* /dev/cu.SLAB_USBtoUART* /dev/ttyUSB* /dev/ttyACM* 2>/dev/null || true)"
  N="$(printf '%s\n' "$PORTS" | grep -c . || true)"
  if [ "$N" -eq 0 ]; then
    echo "!! No serial port found. Plug in the StickC and pass the port:"
    echo "   ./flash.sh /dev/cu.usbserial-XXXX"
    exit 1
  elif [ "$N" -gt 1 ]; then
    echo "!! Multiple serial ports found — pass the one you want explicitly:"
    printf '%s\n' "$PORTS" | sed 's/^/   /'
    echo "   ./flash.sh <port>"
    exit 1
  fi
  PORT="$PORTS"
fi

if command -v esptool.py >/dev/null 2>&1; then ESPTOOL=(esptool.py)
elif python3 -c 'import esptool' >/dev/null 2>&1; then ESPTOOL=(python3 -m esptool)
else echo "!! esptool not found — install: pip install esptool"; exit 1; fi

read -rp "==> Flash $ASSET to $PORT? [y/N] " reply || reply=""
case "$reply" in y | Y | yes | YES) ;; *) echo "aborted."; exit 1 ;; esac

# --chip makes esptool refuse a board that is a different chip. --after no_reset keeps the board in the
# bootloader for the write: a reset would start firmware that may not let esptool back in on its own.
if [ "${NO_BACKUP:-}" != 1 ]; then
  BACKUP="${BACKUP_DIR:-$PWD}/m5stickc-plus2-backup-$(date +%Y%m%d-%H%M%S).bin"
  mkdir -p "$(dirname "$BACKUP")"
  echo "==> saving the current flash to $BACKUP"
  "${ESPTOOL[@]}" --chip esp32 --port "$PORT" --baud 921600 --after no_reset read_flash 0 ALL "$BACKUP" \
    || { echo "!! backup failed — not flashing (NO_BACKUP=1 skips the backup)"; exit 1; }
fi

echo "==> flashing on $PORT (esp32, merged image @ 0x0)"
"${ESPTOOL[@]}" --chip esp32 --port "$PORT" --baud 921600 write_flash 0x0 "$W/$ASSET"

echo "==> done! The StickC reboots into Bruce's on-screen menu."
echo "    (If it hangs, press the reset/power button.)"
