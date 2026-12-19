---
title: Replicate the ADW AD-C05 Linux conversion from your own board
type: howto
status: draft
created: 2026-12-19
updated: 2026-12-19
tags: [rk3566, adw-ad-c05, armbian, firmware-extraction, touch, build]
summary: How to rebuild the Armbian kiosk on an ADW AD-C05-V1.2 using only files extracted from your own board, with no vendor firmware or prebuilt image redistributed.
audience: someone with the same board who wants to build it themselves
---

# Replicate the ADW AD-C05 Linux conversion from your own board

## Overview

A ready-to-flash OS image cannot be publicly shared: it contains vendor firmware, drivers, and packages that are not ours to redistribute. This guide explains how to reach the same result without a prebuilt image by extracting the vendor-owned pieces from **your own** board and combining them with the open device tree, patches, Armbian build profile, and kiosk software.

This is a build guide, not legal advice. Keep the files you extract for your own use, and do not publish images built from them.

What you extract, and what this repository supplies:

| You extract from your own board | This repository supplies |
|---|---|
| Wi-Fi and Bluetooth firmware / NVRAM (3 files) | Device tree source (`board/rk3566-adw-ad-c05.dts`) and kernel patch (`patches/`) |
| Silead touch firmware (1 file, picked from 7 candidates) | Touch driver fix (`patches/0002-...` and `patches/silead-module/Makefile`) |
| Your Android backup (needs `boot.img` at minimum) | Armbian build profile and image customization (`build/userpatches/`) |
| | Kiosk software and its installers (`kiosk-src/`) |
| | Tools that find and cut the touch firmware out of the stock kernel (`tools/gsl_*`) |

How far each step has been checked:

| Step | Status |
|---|---|
| Touch firmware extraction (step 3) | **Reproduced on 2026-12-19.** Running the tools on the reference board's stock kernel gave all seven firmwares and the fingerprint file byte for byte. |
| Device tree patch (step 4) | The patch applies cleanly to a stand-in kernel tree. It has not been compiled here. |
| Wi-Fi/BT active driver & paths (step 1) | Cross-checked against the running board's `hardware/info/dmesg-boot.txt` and `hardware/modules/lsmod.txt` (see driver note in step 1). |
| Armbian build, module build, installer order | Reconstructed from the project notes and scripts. **Not re-run for this guide.** Each is marked below. |

## Prerequisites

- The same board: ADW AD-C05-V1.2. Confirm it with step 1 of [ANDROID-TO-LINUX-HOWTO.md](ANDROID-TO-LINUX-HOWTO.md).
- A verified Android backup. Do step 2 of [ANDROID-TO-LINUX-HOWTO.md](ANDROID-TO-LINUX-HOWTO.md) first. This guide only reads from the board (and the SD card), and writes to the eMMC only if you choose step 9. You need `boot.img` from the backup.
- A Linux machine or WSL for the scripts, with `python3`, `git`, `dtc`, and `openssl`.
- For the Armbian build: Ubuntu 22.04 or 24.04 (or WSL2 with the same), Docker, about 30 GB free disk, and several hours the first time. The build profile sets `PREFER_DOCKER=yes`.
- An SD card of 8 GB or more from a reputable brand, and an SSH key pair for yourself.

> **Warning:** Put everything you extract in a folder named `local/` at the root of your copy of the repository. The repository's `.gitignore` already excludes `local/` (as well as the personal backup and vendor binary directories). Check `git status` before every commit so extracted vendor blobs are never committed.

## Steps

### 1. Pull the Wi-Fi and Bluetooth firmware

The board's module is an AP6212A (Broadcom BCM43430A1, 2.4 GHz only). First confirm yours is the same:

```text
adb shell "cat /sys/bus/sdio/devices/*/uevent"
```

The reference board reported SDIO device `02d0:a9a6`. If yours differs, stop here: the firmware names below will not match.

The files live in the stock Android `/vendor/etc/firmware` folder. Pull the three files:

```text
mkdir -p local/firmware
adb pull /vendor/etc/firmware/fw_bcm43438a1.bin local/firmware/
adb pull /vendor/etc/firmware/nvram_ap6212a.txt local/firmware/
adb pull /vendor/etc/firmware/bcm43438a1.hcd local/firmware/
```

If `adb pull` is denied, copy the files with root first, then pull from the temporary folder:

```text
adb shell "su 0 sh -c 'mkdir -p /data/local/tmp/fw && cp /vendor/etc/firmware/fw_bcm43438a1.bin /vendor/etc/firmware/nvram_ap6212a.txt /vendor/etc/firmware/bcm43438a1.hcd /data/local/tmp/fw/'"
adb pull /data/local/tmp/fw/ local/firmware/
```

**Important note on the active Wi-Fi/BT driver and firmware paths:**

The Armbian board config (`adw-ad-c05.csc`) originally placed those three files at:

| Your file | Location placed by `adw-ad-c05.csc` |
|---|---|
| `fw_bcm43438a1.bin` | `/usr/lib/firmware/ap6212-adw/fw_bcm43438a1.bin` |
| `nvram_ap6212a.txt` | `/usr/lib/firmware/ap6212-adw/nvram_ap6212a.txt` |
| `bcm43438a1.hcd` | `/usr/lib/firmware/brcm/BCM43430A1.adw,ad-c05.hcd` |

However, the live boot log on the reference board (`hardware/info/dmesg-boot.txt`) shows that the running system actually uses the in-tree **`brcmfmac`** driver (not `bcmdhd`, which fails to bind after `brcmfmac` claims the SDIO device) and **`hci_uart`/`btbcm`** for Bluetooth, loading from `/lib/firmware/brcm/`:

| Active driver | Firmware loaded on the running board |
|---|---|
| `brcmfmac` (Wi-Fi) | `/lib/firmware/brcm/brcmfmac43430-sdio.bin`, `brcmfmac43430-sdio.clm_blob`, `brcmfmac43430-sdio.txt` |
| `hci_uart` / `btbcm` (BT) | `/lib/firmware/brcm/BCM43430A1.hcd` |

`brcmfmac43430-sdio.bin` and `.clm_blob` are supplied by `armbian-firmware` (or upstream `linux-firmware` under `LICENCE.cypress`). If your build does not include the AP6212A NVRAM or Bluetooth patch in `/lib/firmware/brcm/`, install your extracted `nvram_ap6212a.txt` as `/lib/firmware/brcm/brcmfmac43430-sdio.txt` and `bcm43438a1.hcd` as `/lib/firmware/brcm/BCM43430A1.hcd`.

### 2. Get the stock kernel out of your backup

The touch firmware tables are embedded in the Android kernel inside `boot.img`. Unpack it with `unpack_bootimg.py` from the AOSP [mkbootimg](https://android.googlesource.com/platform/system/tools/mkbootimg) repository:

```text
python3 unpack_bootimg.py --boot_img backup/boot.img --out local/boot
```

You should get `kernel`, `ramdisk`, `second`, and `dtb` in `local/boot/`. On the reference board the kernel was Linux 4.19.232 and `local/boot/kernel` was a raw, uncompressed arm64 image: the bytes `ARMd` appear at offset 56. If your file starts with `1f 8b` it is gzip-compressed, so run `gunzip` on it first. Status: the file names match what the reference session produced; the unpack command itself was not re-run.

### 3. Extract and choose the touch firmware

The touch controller is a Silead GSL3680 at I2C address `0x40`. It has no firmware of its own, so the driver must upload one at boot. Android's driver carries seven candidate tables inside the kernel. The mainline `silead` driver wants one of them as a standalone file.

Run the extraction script from the repository root:

```text
bash tools/gsl_extract.sh local/boot/kernel local/gsl
```

It scans the kernel for tables, keeps only candidates that contain page-select entries, trims and splits them, and writes `local/gsl/fw/fw-<hash>.fw` for each unique firmware plus `local/gsl/fw/fingerprint.json`. On the reference kernel it found 143 raw candidates, 6 real regions, and 7 firmwares.

Check that your stock kernel is the same build:

```text
cmp local/gsl/fw/fingerprint.json tools/gsl_fingerprint.reference.json
```

- **No output (identical):** you have the same seven firmwares and the same fingerprint addresses as the reference board. Carry on.
- **They differ:** your Android build is different. The script still works, but you cannot rely on the reference results below, so use the identification method that follows.

Pick the right one. The firmware must match the panel's touch controller variant. The reference board needed `fw-196dbac2c85d.fw`, and a unit from the same batch will probably need the same one, but that is not guaranteed.

- **Method A, the reliable one.** While Android is running, the stock driver has loaded one table into the chip's memory. The chip's pages can be read back over I2C (bus 1, address `0x40`, page-select register `0xF0`, data registers `0x00` to `0x7C`). Read the eight `(page, offset)` addresses listed in `fingerprint.json` and compare them with each firmware's expected words. The firmware whose values all match is the one your unit uses. The tool that did this on the reference board was not saved; it needs root and raw I2C access while the stock driver owns the bus.
- **Method B, the fallback.** Install each candidate in turn as the touch firmware (step 7), reboot, and test touch in Linux. A wrong table gives no touch or wild coordinates. This was not tried on the reference board, so treat it as untested.

Copy the chosen file to `local/firmware/gsl1680-adw-ad-c05.fw`. That file name is what the device tree asks for.

### 4. Check the device tree and patches

The board's device tree source is `board/rk3566-adw-ad-c05.dts` (`SPDX-License-Identifier: GPL-2.0+ OR MIT`). It is built on Rockchip's own reference-board tree and holds every fix found on the hardware. The ones that matter most:

- **NPU and GPU supplies, and a 0.9 V minimum on `vdd_npu`.** Without them the kernel panics during early boot, because mainline U-Boot leaves that rail at 0.5 V.
- **Two reference-board regulators deleted**, because they sit on this board's backlight and panel-power pins.
- **The battery-backed RTC as `rtc0`.**
- **The accelerometer in polled mode** (`irq_enable = <0>`), because interrupt mode floods the I2C bus the touch chip shares.
- **The headphone-jack detect fix** (`&hp_det` pull-up, `&rk809_sound` active-high). These two labels were applied and tested on the compiled device tree only, and have not been compiled from source against a kernel tree. If the build complains about them, check the label names in your kernel's Rockchip device tree first.

The patches in `patches/`:

| File | What it does |
|---|---|
| `0001-arm64-dts-rockchip-add-adw-ad-c05.patch` | Adds the device tree and its Makefile entry to the vendor kernel. **Regenerated on 2026-12-19** from the final `.dts`. An earlier copy of this patch lacked the NPU/GPU fix and would panic at boot. |
| `0002-input-silead-tolerate-nack-on-ctrl-register.patch` | Makes the Silead driver accept the GSL3680's NACK on its control register, which it otherwise treats as a fatal error. |
| `silead-module/Makefile` | One line (`obj-m += silead.o`) for building the patched driver out of tree. |

If your board's panel, touch chip, or Wi-Fi module differs, compare against the stock device tree rather than editing blind. Decompile it with `dtc -I dtb -O dts local/boot/dtb -o local/board/stock.dts`, then use `tools/dtcmp.py A.dts B.dts` to list nodes that differ and `tools/dtph.py FILE.dts 0x80 ...` to turn phandle numbers into node paths.

### 5. Build the base OS with Armbian

This builds Debian 13 ("trixie") with the vendor 6.1 kernel, a btrfs root, and a FAT `/boot`. Status: the profile and scripts were reviewed, but the build was not re-run for this guide. The reference system used kernel `6.1.172` from the Armbian vendor branch (`linux-image-vendor-rk35xx`, git revision `0029d453192e352e4bd10391a2c32d4a8decc21a`), and the Armbian build commit that built it was not recorded, so a newer Armbian may need the patch adjusted.

```text
git clone --depth=1 https://github.com/armbian/build armbian-build
cd armbian-build

# build profile, board config, image customization, Wi-Fi provisioning overlay
cp -r <repo>/build/userpatches/* userpatches/

# the device tree patch goes where the board config says
mkdir -p userpatches/kernel/rk35xx-vendor-6.1
cp <repo>/patches/0001-arm64-dts-rockchip-add-adw-ad-c05.patch userpatches/kernel/rk35xx-vendor-6.1/

# your Wi-Fi/BT firmware from step 1
mkdir -p userpatches/adw-ad-c05/firmware
cp <repo>/local/firmware/{fw_bcm43438a1.bin,nvram_ap6212a.txt,bcm43438a1.hcd} userpatches/adw-ad-c05/firmware/
```

Now supply your own login. `customize-image.sh` reads two files from the overlay and creates the `admin` user with them. They are deliberately not in the repository:

```text
openssl passwd -6 > userpatches/overlay/adw/admin_password_hash
cp ~/.ssh/id_ed25519.pub userpatches/overlay/adw/admin_authorized_keys
```

`openssl passwd -6` prompts for the console password you want and writes its hash into the file. SSH is key-only and root is locked, so that password is only for a keyboard on the board.

Then build:

```text
./compile.sh adw
```

The result is a raw `.img` and a checksum under `output/images/`. Armbian marks the FAT `/boot` partition as "Linux extended boot", which Windows hides, and one earlier attempt to change this from Windows corrupted the card's partition table. Do not use Windows partition tools on the card. If you need to edit `adw-wifi.txt` from Windows, set the type on the image file first, before writing it, with `sfdisk --part-type <image> 1 EBD0A0A2-B9E5-4433-87C0-68B6B72699C7`. That type is the one the reference images use, but the command itself was not run here.

### 6. Boot it from an SD card

Write the image to the SD card with `tools/write-sd.ps1` (or `dd` on Linux), as in step 4 of [ANDROID-TO-LINUX-HOWTO.md](ANDROID-TO-LINUX-HOWTO.md), and boot from it. The stock U-Boot on the eMMC tries the SD card first, so Android stays untouched. The Armbian U-Boot in the build only takes over if you later write the image to the eMMC.

Set up Wi-Fi by putting your network name and password into `adw-wifi.txt` on the card's boot partition. First boot moves them into NetworkManager and blanks the password.

Log in over SSH as `admin` with your key. At this point you have a plain Armbian system, not yet the kiosk.

### 7. Install the touch driver and firmware

The reference board ran the patched driver as an out-of-tree module, installed over the stock one. The tested route is:

1. Install the kernel headers for the running kernel (the Armbian build produces a `linux-headers` package for it).
2. Take `drivers/input/touchscreen/silead.c` from the matching vendor 6.1 kernel source and apply `patches/0002-input-silead-tolerate-nack-on-ctrl-register.patch` to it.
3. Put the patched file next to `patches/silead-module/Makefile` (`obj-m += silead.o`) and build against the headers (`make -C /lib/modules/$(uname -r)/build M=$(pwd) modules`).
4. Install the result as `/lib/modules/$(uname -r)/updates/silead.ko` and run `sudo depmod -a`.
5. Install the firmware you chose in step 3: `sudo install -D -m 0644 gsl1680-adw-ad-c05.fw /lib/firmware/silead/gsl1680-adw-ad-c05.fw`.
6. Reboot.

Steps 2 to 4 follow the standard kernel module build and were not run with a recorded command here. The project notes say the patch was also kept as a kernel patch (`0002`) for folding into the build later, but only the out-of-tree module was ever tested on the board.

The kiosk's `adw-rotate` service already applies the touch calibration matrix (the panel's raw Y axis is inverted and X is about 9% short), so you do not calibrate by hand.

### 8. Install the kiosk layer

The kiosk software is not part of the Armbian build. It goes on top of the running board, and the installer scripts live in `kiosk-src/`. Copy `kiosk-src/` to the board and run the installers as root from inside it.

First install what the scripts expect. The package list below was worked out by reading the scripts, not from an install log:

```text
sudo apt install -y --no-install-recommends cage chromium wlr-randr python3 python3-websocket \
  alsa-utils jq gpiod curl btrfs-progs unattended-upgrades nftables network-manager \
  initramfs-tools gcc
```

Then run the installers. The scripts look independent of each other apart from `install.sh` coming first, but the order was never written down. This is the order they were developed in:

1. `./install.sh`: the display session (`cage` and Chromium), the controller daemon, backlight and virtual-mouse rules. It installs the generic `kiosk.json`, which shows a setup screen until you add pages.
2. `./selfheal-install.sh`: hardware watchdog and network watchdog.
3. `./update-install.sh` (add `--enable` to switch the nightly timer on): nightly snapshot, update, health check, and rollback.
4. `./admin-install.sh < pwfile`: the admin page on port 8080. Put your chosen admin password on the first line of `pwfile`, and delete the file afterwards.
5. `./rotate-install.sh`: auto-rotate from the accelerometer. It loads the `da223` module, so the kernel must provide it.
6. `./storage-health-install.sh`: daily eMMC wear report.
7. `./audio/audio-install.sh`: speaker setup and headphone-jack switching.
8. `./fbsplash-install.sh`: the boot splash. It compiles a small program (`fbsplash/adw-fbsplash.c`) and rebuilds the initramfs, so run it last, and read it first. Never enable Plymouth on this board.

Before enabling `adw-update.timer`, verify that the board-specific packages are held (`customize-image.sh` holds them automatically during the Armbian build, so an update cannot overwrite the custom DTB or break `silead.ko`):

```text
apt-mark showhold
```

You should see `linux-image-vendor-rk35xx`, `linux-dtb-vendor-rk35xx`, and `linux-u-boot-adw-ad-c05-vendor`. If any are missing, hold them with `sudo apt-mark hold <package>`. Held packages keep showing as upgradable, which is expected.

Two things the installers do not do:

- **The firewall.** `nftables.conf` is not installed by any script. Edit the `home4` set to your own network, then install it as `/etc/nftables.conf` and enable the `nftables` service. As shipped it only accepts `10.10.0.0/16`, Tailscale, and IPv6 link-local for SSH, the admin page, and Cockpit. If you skip this step, those ports are open to the whole network.
- **Optional extras the owner added by hand:** Tailscale, Cockpit, and a private monitoring agent (`servmon-agent`). They are not needed for the kiosk, and Tailscale is the only reason the firewall file mentions `iptables`.

Set the timezone and hostname yourself if you are not in Toronto. `customize-image.sh` sets `America/Toronto` and `adw-kiosk`.

### 9. Optional: install to the eMMC

Only after you have run from the SD card for a while and your Android backup is verified, follow step 6 of [ANDROID-TO-LINUX-HOWTO.md](ANDROID-TO-LINUX-HOWTO.md) to write the system to the eMMC.

## Verification

- **Wi-Fi:** `nmcli device status` shows `wlan0` connected on a 2.4 GHz network. Bluetooth shows up in `bluetoothctl list`.
- **Touch:** `dmesg | grep -i silead` shows the firmware loaded without errors, and a tap on the panel lands under your finger.
- **Display:** the splash shows within about 8 seconds, then the kiosk or setup screen by about 20 seconds.
- **Services:** `systemctl status adw-kiosk adw-kioskd adw-admin` all show active.
- **Updates:** `sudo adw-update --status` reports the timer and rollback state.

## Troubleshooting

- **Kernel panic mentioning the `npu` domain during boot:** the device tree is missing the NPU/GPU supply fix. You are probably using the old copy of patch `0001`. Use the current one.
- **Build error on `hp_det` or `rk809_sound`:** the headphone-jack labels were not compiled from source before. Check the label names in your kernel tree, or remove that block and live without jack detection.
- **Touch dead, `dmesg` shows a Silead error:** either the module is the unpatched one (a NACK on the control register is fatal in the stock driver) or the firmware file is missing from `/lib/firmware/silead/`. If it loads but coordinates are wrong, try another candidate firmware.
- **Touch works but is mirrored or offset:** the calibration matrix is applied by `adw-rotate`. Check `sudo systemctl status adw-rotate` and `/etc/udev/rules.d/92-adw-touch-rotation.rules`.
- **No Wi-Fi:** confirm the firmware files are in `/lib/firmware/brcm/` (`brcmfmac43430-sdio.{bin,txt,clm_blob}` and `BCM43430A1.hcd`) — or `/usr/lib/firmware/ap6212-adw/` if your kernel uses `bcmdhd` — and that you are on a 2.4 GHz network.
- **Black screen with no network after adding a boot splash:** you enabled Plymouth. Remove `bootlogo=true` from `/boot/armbianEnv.txt`.
- **Admin page unreachable:** your network is not in the firewall's `home4` set. Fix `/etc/nftables.conf`, then run `sudo systemctl restart nftables`.
- **Speaker silent:** do not add `use-ext-amplifier` to the codec node. The amplifier is switched through GPIO3_A7 by `adw-audio`.
