#!/bin/bash
# fix-bluetooth.command — version 1.1 (2026-12-26)
#
# For Intel Macs with a Broadcom Bluetooth chip on USB (iMac, MacBook, Mac mini,
# roughly 2013 to 2017) where Bluetooth is "not available" on macOS 12 (Monterey)
# or later, and the chip shows up in System Information > USB under the generic
# name "BCM2045A0" (vendor Broadcom) instead of "Bluetooth USB Host Controller"
# (vendor Apple).
#
# What the repair does (nothing is written to the chip):
#   1. creates two empty files in /etc/bluetool/ so that Apple's boot tool stops
#      waiting for a chip with the Apple name;
#   2. creates the NVRAM variable bluetoothInternalControllerInfo, without which
#      macOS does not look at "external" Broadcom Bluetooth chips;
#   3. turns Bluetooth on and restarts the Bluetooth service.
#
# Usage: double-click this file, or in Terminal:
#   bash fix-bluetooth.command --diagnose   (changes nothing)
#   bash fix-bluetooth.command --dry-run    (prints the commands, runs nothing)
#   bash fix-bluetooth.command --repair
#   bash fix-bluetooth.command --undo
#
# Tested on one iMac18,1 running macOS 13.7.8 only. Other models use the same
# mechanism but have not been tested. No warranty: use at your own risk.

set -u
export LC_ALL=C

DIR=/etc/bluetool
SKIP_UPDATE="$DIR/SkipBluetoothAutomaticFirmwareUpdate"
SKIP_BOOT="$DIR/SkipBluetoothFirmwareBoot"
BACKUP="$DIR/fix-bluetooth.backup"
VAR=bluetoothInternalControllerInfo
VAR_FAILED=bluetoothExternalDongleFailed
# Dummy address: it must differ from the chip's real address.
DUMMY_ADDRESS="%02%00%00%00%00%01"
DRY_RUN=0

say()   { printf '%s\n' "$*"; }
title() { printf '\n== %s ==\n' "$*"; }
is_yes() { case "$1" in y|Y|yes|Yes|YES) return 0 ;; *) return 1 ;; esac; }
finish() {
  say ""
  if [ -t 0 ] && [ "${NO_PAUSE:-0}" != 1 ]; then
    read -r -p "Press Return to close. " _
  fi
  exit "${1:-0}"
}
# Runs a command, or only prints it in dry-run mode.
run() {
  if [ "$DRY_RUN" = 1 ]; then say "   [dry-run] $*"; else "$@"; fi
}

# One line per USB device: name|vendor|product|location|built-in
list_usb() {
  ioreg -p IOUSB -l -w0 | awk '
    function emit() { if (name != "") print name "|" vid "|" pid "|" loc "|" internal }
    /\+-o / {
      emit(); name = $0
      sub(/^.*\+-o /, "", name); sub(/  <class.*$/, "", name); sub(/@[0-9a-fA-F]*$/, "", name)
      vid = ""; pid = ""; loc = ""; internal = "No"
    }
    /"idVendor" = /    { vid = $NF }
    /"idProduct" = /   { pid = $NF }
    /"locationID" = /  { loc = $NF }
    /"Built-In" = Yes/ { internal = "Yes" }
    END { emit() }'
}

# Normal Apple product ID of the chip for each logic board (table from Apple's BlueTool).
expected_pid() {
  case "$1" in
    Mac-35C1E88140C3E6CF|Mac-7DF21CB3ED6977E5|Mac-9F18E312C5C2BF0B|Mac-937CB26E2E02BB01) echo 828f ;;
    Mac-F60DEB81FF30ACF6|Mac-81E3E92DD6088272|Mac-42FD25EABCABB274|Mac-FA842E06C61E91C5) echo 828d ;;
    Mac-189A3D4F975D5FFC|Mac-3CBD00234E554E41|Mac-2BD1B31983FE1663|Mac-35C5E08120C7EEAF) echo 8289 ;;
    Mac-E43C1C25D4880AD6|Mac-06F11FD93F0323C5|Mac-06F11F11946D27C5) echo 8290 ;;
    Mac-A369DDC4E67F1C45|Mac-FFE5EF870D7BA81A|Mac-DB15BD556843C820|Mac-B809C3757DA9BB8D|Mac-65CE76090165799A) echo 8294 ;;
    Mac-4B682C642B45593E|Mac-77F17D7DA9285301|Mac-BE088AF8C5EB4FA2) echo 8296 ;;
    *) echo "" ;;
  esac
}

# 14-byte record: product, Apple vendor, USB location, dummy address.
nvram_value() {
  local p=$1 l=$2
  printf '%%%s%%%s%%ac%%05%%%02x%%%02x%%%02x%%%02x%s' "${p:2:2}" "${p:0:2}" \
    $((l & 255)) $((l >> 8 & 255)) $((l >> 16 & 255)) $((l >> 24 & 255)) "$DUMMY_ADDRESS"
}

bluetooth_state() {
  BT=$(system_profiler SPBluetoothDataType 2>/dev/null)
  BT_STATE=$(printf '%s\n' "$BT" | awk -F': ' '/^ +State:/ { print $2; exit }')
  BT_CHIPSET=$(printf '%s\n' "$BT" | awk -F': ' '/^ +Chipset:/ { print $2; exit }')
}

examine() {
  ARCH=$(uname -m)
  OS=$(sw_vers -productVersion)
  OS_MAJOR=${OS%%.*}
  MODEL=$(sysctl -n hw.model)
  BOARD=$(ioreg -rd1 -c IOPlatformExpertDevice | sed -n 's/.*"board-id" = <"\([^"]*\)">.*/\1/p')
  USB=$(list_usb)
  APPLE_CHIP=$(printf '%s\n' "$USB" | awk -F'|' '$2 == 1452 && $1 ~ /Bluetooth USB Host Controller/ { print; exit }')
  GENERIC_CHIP=$(printf '%s\n' "$USB" | awk -F'|' '$2 == 2652 && $5 == "Yes" { print; exit }')
  PID=$(expected_pid "$BOARD")
  FILES=no; [ -e "$SKIP_UPDATE" ] && [ -e "$SKIP_BOOT" ] && FILES=yes
  RECORD=no; nvram "$VAR" >/dev/null 2>&1 && RECORD=yes
  FAILED=no; nvram "$VAR_FAILED" 2>/dev/null | grep -q '%01' && FAILED=yes
  bluetooth_state
}

show() {
  title "Diagnosis"
  say "Mac               : $MODEL ($BOARD), macOS $OS, $ARCH"
  if [ -n "$APPLE_CHIP" ]; then
    say "Bluetooth chip    : recognised normally (Bluetooth USB Host Controller)"
  elif [ -n "$GENERIC_CHIP" ]; then
    say "Bluetooth chip    : in generic Broadcom identity ($(printf '%s' "$GENERIC_CHIP" | cut -d'|' -f1))"
  else
    say "Bluetooth chip    : no built-in Broadcom chip found on USB"
  fi
  say "Bluetooth state   : ${BT_STATE:-unknown} (type ${BT_CHIPSET:-unknown})"
  say "Files in $DIR : $FILES"
  say "NVRAM record      : $RECORD"
  say "Failure flagged by macOS : $FAILED"
}

# Returns 0 if the repair applies to this Mac; otherwise explains why not.
applies() {
  if [ "$ARCH" != x86_64 ]; then
    say "This Mac has no Intel processor: this repair does not apply."; return 1
  fi
  if [ "$OS_MAJOR" -lt 12 ]; then
    say "macOS $OS uses the older Bluetooth system: this repair does not apply."; return 1
  fi
  if [ -n "$APPLE_CHIP" ]; then
    say "The Bluetooth chip is recognised normally: the problem lies elsewhere."; return 1
  fi
  if [ -z "$GENERIC_CHIP" ]; then
    say "No built-in Broadcom Bluetooth chip in generic identity: this repair does not apply."; return 1
  fi
  return 0
}

power_on_bluetooth() {
  /usr/bin/osascript -l JavaScript -e 'ObjC.import("IOBluetooth"); ObjC.bindFunction("IOBluetoothPreferenceSetControllerPowerState", ["void", ["int"]]); $.IOBluetoothPreferenceSetControllerPowerState(1);' >/dev/null 2>&1
}

wait_for_bluetooth() {
  local i
  for i in 1 2 3 4 5 6 7 8; do
    sleep 5
    bluetooth_state
    [ "$BT_STATE" = On ] && return 0
    printf '.'
  done
  return 1
}

repair() {
  examine; show
  title "Repair"
  applies || finish 1
  if [ "$BT_STATE" = On ] && [ "$DRY_RUN" != 1 ]; then
    say "Bluetooth is already on: nothing to do."; finish 0
  fi
  if [ -z "$PID" ]; then
    say "Warning: this model is not in the known list. The repair is attempted with a default value."
    PID=8296
  fi
  LOCATION=$(printf '%s' "$GENERIC_CHIP" | cut -d'|' -f4)
  VALUE=$(nvram_value "$PID" "${LOCATION:-0}")

  say "This repair will:"
  say " - create two empty files in $DIR;"
  say " - write the NVRAM variable $VAR;"
  say " - turn Bluetooth on and restart the Bluetooth service."
  say "Nothing is written to the chip. Everything can be reverted with the \"Undo\" option."
  if [ "$DRY_RUN" != 1 ]; then
    if [ "${YES:-0}" != 1 ]; then
      read -r -p "Continue? (y/N) " answer
      is_yes "$answer" || { say "Cancelled, nothing was changed."; finish 0; }
    fi
    say "This Mac's administrator password will be requested."
    sudo -v || { say "Administrator rights refused: nothing was changed."; finish 1; }
  fi

  run sudo mkdir -p "$DIR"
  # Keeps the previous value of the variable so it can be restored.
  if [ ! -e "$BACKUP" ]; then
    if [ "$RECORD" = yes ]; then
      run sudo sh -c "nvram $VAR > '$BACKUP'"
    else
      run sudo sh -c "echo absent > '$BACKUP'"
    fi
  fi
  run sudo touch "$SKIP_UPDATE" "$SKIP_BOOT"
  run sudo nvram "$VAR=$VALUE"
  [ "$FAILED" = yes ] && run sudo nvram -d "$VAR_FAILED"
  run power_on_bluetooth
  run sudo pkill -x bluetoothd
  if [ "$DRY_RUN" = 1 ]; then say "Dry run finished: nothing was changed."; finish 0; fi

  printf 'Waiting for Bluetooth'
  if ! wait_for_bluetooth; then
    # macOS sometimes flags a failure and stops trying: clear the flag and retry once.
    if nvram "$VAR_FAILED" 2>/dev/null | grep -q '%01'; then
      sudo nvram -d "$VAR_FAILED"
    fi
    power_on_bluetooth
    sudo pkill -x bluetoothd
    wait_for_bluetooth
  fi
  say ""
  if [ "$BT_STATE" = On ]; then
    say "SUCCESS: Bluetooth is on (type ${BT_CHIPSET:-unknown})."
    say "Pair your devices in Settings > Bluetooth, then restart once to check."
    finish 0
  fi
  say "Bluetooth did not turn on. Try turning Bluetooth on in Settings,"
  say "then restart the Mac. If nothing changes, run the \"Undo\" option."
  finish 1
}

undo() {
  title "Undo"
  say "This option removes the two files and the NVRAM variable created by the repair."
  if [ "${YES:-0}" != 1 ]; then
    read -r -p "Continue? (y/N) " answer
    is_yes "$answer" || { say "Cancelled, nothing was changed."; finish 0; }
  fi
  sudo -v || { say "Administrator rights refused: nothing was changed."; finish 1; }
  previous=""
  [ -f "$BACKUP" ] && previous=$(sed -n "s/^$VAR[[:space:]]//p" "$BACKUP")
  if [ -n "$previous" ]; then
    sudo nvram "$VAR=$previous"
  else
    sudo nvram -d "$VAR" 2>/dev/null
  fi
  sudo nvram -d "$VAR_FAILED" 2>/dev/null
  sudo rm -f "$SKIP_UPDATE" "$SKIP_BOOT" "$BACKUP"
  sudo rmdir "$DIR" 2>/dev/null
  sudo pkill -x bluetoothd
  say "Undo done. Restart the Mac."
  finish 0
}

diagnose() {
  examine; show; title "Conclusion"
  if applies; then
    if [ "$BT_STATE" = On ]; then
      say "Repair already in place: Bluetooth is on."
    else
      say "This Mac has the fault: the repair applies."
    fi
  fi
  finish 0
}

case "${1:-}" in
  --diagnose) diagnose ;;
  --dry-run)  DRY_RUN=1; repair ;;
  --repair)   repair ;;
  --undo)     undo ;;
  "")
    say "Fix Bluetooth — version 1.1"
    say ""
    say "  1) Repair"
    say "  2) Diagnosis only (changes nothing)"
    say "  3) Undo the repair"
    say "  q) Quit"
    read -r -p "Your choice: " choice
    case "$choice" in
      1) repair ;;
      2) diagnose ;;
      3) undo ;;
      *) exit 0 ;;
    esac ;;
  *)
    say "Options: --diagnose, --dry-run, --repair, --undo"
    exit 2 ;;
esac
