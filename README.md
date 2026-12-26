# fix-bluetooth

A small script that brings Bluetooth back on Intel Macs where it is "not available" after a macOS update, because the built-in Broadcom chip shows up under its generic name `BCM2045A0` instead of `Bluetooth USB Host Controller`.

It writes nothing to the chip, installs no driver, and can be fully undone.

**Tested on one machine only:** an iMac 21.5-inch 2017 (iMac18,1) on macOS Ventura 13.7.8, where Bluetooth has worked since, including after a restart. Other models use the same mechanism but are untested. No warranty: use at your own risk.

## Is this your problem?

Open **System Information > USB** and look for the Bluetooth chip.

| What you see | Meaning |
| --- | --- |
| `Bluetooth USB Host Controller`, vendor Apple (0x05ac) | The chip is recognised normally. This script does not apply. |
| `BCM2045A0`, vendor Broadcom (0x0a5c) | The chip is running its generic identity. This is the case the script handles. |
| No Bluetooth chip at all | Probably hardware. This script does not apply. |

Typical symptoms: the Bluetooth icon is crossed out, the switch in Settings does nothing, and SMC/NVRAM resets, deleting the Bluetooth plists or reinstalling macOS change nothing. Bluetooth works again if you downgrade to an older macOS.

## Why it happens

On macOS 12 and later, two things block a chip that enumerates as `BCM2045A0`:

1. At boot, Apple's `BlueTool` waits for a USB device named `Bluetooth USB Host Controller`, times out, and the Bluetooth stack never starts.
2. `bluetoothd` only considers a non-Apple Broadcom chip if the NVRAM variable `bluetoothInternalControllerInfo` exists and is exactly 14 bytes long.

Once both are dealt with, macOS drives the chip as a "third-party dongle" and Bluetooth turns on.

## How to use it

Download `fix-bluetooth.command`, then in Terminal:

```bash
bash ~/Downloads/fix-bluetooth.command --diagnose
```

This changes nothing and tells you whether the repair applies. If it does:

```bash
bash ~/Downloads/fix-bluetooth.command --repair
```

You will be asked for your administrator password. Then pair your devices again and restart once to check that it holds.

Other options:

- `--dry-run` prints the exact commands without running them.
- `--undo` removes everything the repair created.

## What the repair changes

- Creates two empty files: `/etc/bluetool/SkipBluetoothAutomaticFirmwareUpdate` and `/etc/bluetool/SkipBluetoothFirmwareBoot`.
- Writes the NVRAM variable `bluetoothInternalControllerInfo` (product ID, Apple vendor ID, the chip's USB location, and a dummy address that must differ from the chip's real one).
- Turns Bluetooth on and restarts `bluetoothd`.

On the test iMac the equivalent manual commands were the ones below. The NVRAM value depends on the model and on the chip's USB location, so use `--dry-run` to get the right one for your Mac.

```bash
sudo mkdir -p /etc/bluetool
sudo touch /etc/bluetool/SkipBluetoothAutomaticFirmwareUpdate /etc/bluetool/SkipBluetoothFirmwareBoot
sudo nvram bluetoothInternalControllerInfo=%96%82%ac%05%00%00%80%14%02%00%00%00%00%01
sudo pkill -x bluetoothd
```

## Known limits

- An NVRAM reset erases the variable: run the repair again.
- A macOS update may remove `/etc/bluetool`: run the repair again.
- If Bluetooth stops turning on, macOS may have flagged a failure. Clear it with `sudo nvram -d bluetoothExternalDongleFailed`, then restart.
- Because the chip runs as a third-party dongle, some Apple features (AirDrop, Handoff, Apple Watch unlock) may not work. Keyboard, mouse and audio devices are what was verified.
- Devices paired before the fix may need to be paired again.

## Feedback

If you try it on another model or macOS version, please report the output of `--diagnose` and whether the repair worked.
