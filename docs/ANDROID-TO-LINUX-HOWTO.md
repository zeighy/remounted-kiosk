---
title: Replace Android on the ADW AD-C05-V1.2 with Armbian
type: howto
status: draft
created: 2026-12-03
updated: 2026-12-19
tags: [rk3566, adw-ad-c05, armbian, flashing, sd-card]
summary: How to back up the stock Android, test a Linux image from an SD card, and install it to the eMMC on the ADW AD-C05-V1.2 board.
audience: someone with the same board
---

# Replace Android on the ADW AD-C05-V1.2 with Armbian

## Overview

This kit documents the method used to replace the stock Android 11 on an ADW AD-C05-V1.2 (RK3566, 2 GB RAM, 32 GB eMMC, 1920x1080 eDP touch panel) with Armbian (Debian 13). Read [CONVERSION-REPORT.md](CONVERSION-REPORT.md) first for what was found and built.

> **Building without a prebuilt image:** Because the saved OS image contains non-redistributable vendor firmware, follow [REPLICATE-CONVERSION.md](REPLICATE-CONVERSION.md) to extract Wi-Fi/Bluetooth and touch firmware from your own board and build the image yourself.

What is in the kit:

| Folder | Contents |
|---|---|
| `REPORT.md` | Findings, what was built, open questions |
| `board/` | Device tree source (`rk3566-adw-ad-c05.dts`), the compiled board DTB, and the decompiled stock Android device tree for reference |
| `patches/` | Kernel patches: the board device tree and the Silead touch fix |
| `firmware/` | Wi-Fi/Bluetooth firmware (AP6212A) and the touch firmware, extracted from the stock Android image |
| `build/` | Armbian build profile, board config, image customization, and `build-image.sh` |
| `kiosk-src/` | The kiosk software installed on top of Armbian |
| `tools/` | `write-sd.ps1`, a Windows SD writer with safety checks and read-back verification |

## Prerequisites

- The same board: ADW AD-C05-V1.2. Check it first (see step 1).
- A reputable SD card of 8 GB or more. The image is 6 GB unpacked. Avoid unbranded cards: one 128 GB card silently lost writes during this project.
- A Windows PC with adb ([Android platform-tools](https://developer.android.com/tools/releases/platform-tools)), PowerShell 7 (`pwsh`), and 7-Zip.
- A USB cable from the PC to the board's device port.
- A keyboard on the board, for console access if something goes wrong.
- Enough disk space for a full backup: about 35 GB.

## Steps

### 1. Check that your board matches

Enable Developer options and USB debugging on the Android side, connect the cable, and run:

```text
adb devices
adb shell getprop ro.build.display.id
adb shell "su 0 cat /proc/device-tree/model"
adb shell "cat /proc/partitions"
```

The reference board reported build `M1_15FHD_EN_20231024`, an RK3566 with a 1920x1080 eDP panel, a Silead GSL3680 touch controller at I2C address 0x40, and a roughly 30 GB eMMC with 14 partitions. A different build string is not automatically a problem, but a different panel, touch chip or Wi-Fi module means the device tree in `board/` will not fit as it is.

### 2. Back up Android first

> **Warning:** Do not write anything to the board until the backup exists and its checksums match. The eMMC cannot be recovered from nothing.

Android lists its partitions under `/dev/block/by-name`. The partitions on the reference board were `security`, `uboot`, `trust`, `misc`, `dtbo`, `vbmeta`, `boot`, `recovery`, `backup`, `cache`, `metadata`, `baseparameter`, `super` and `userdata`. Also back up `mmcblk2boot0`, `mmcblk2boot1`, and the first 4 MiB of `mmcblk2`.

The safest method is to write each partition to a file on the device, hash it there, pull it, and compare:

```text
adb shell "su 0 sh -c 'dd if=/dev/block/by-name/uboot of=/data/local/tmp/uboot.img bs=1M && sha256sum /data/local/tmp/uboot.img'"
adb pull /data/local/tmp/uboot.img .
Get-FileHash .\uboot.img -Algorithm SHA256
```

The two hashes must match. Repeat for each partition. For the full 30 GB disk, the reference run pulled it in 64 MiB chunks, hashing each on both sides and retrying mismatches, because Android was still writing to user data. That tool was not saved. If you pull the whole disk, expect the result to be a live copy, and keep the individual partition images as well.

These commands follow the method that was logged on the reference board. They have not been re-run for this kit, so check each result before relying on it.

### 3. Get an image

Place the image here, next to this file: `adw-kiosk-generic.img.gz`. It is not included yet. Once you have it, unpack it with 7-Zip and verify the unpacked file against the checksum published with it:

```text
Get-FileHash .\adw-kiosk-generic.img -Algorithm SHA256
```

The reference generic image should hash to `621797de9af8db49d8dee2f90ec203cf312547b2fc496fb3393375d8b4325332` when unpacked.

### 4. Write the image to an SD card

Find your card's disk number and exact size:

```text
Get-Disk | Format-Table Number, FriendlyName, BusType, Size
```

Then, from an elevated PowerShell 7 window:

```text
pwsh -File tools\write-sd.ps1 -Image .\adw-kiosk-generic.img -DiskNumber <n> -ExpectedSize <exact bytes>
```

The script refuses to run if the disk is not on USB, if its size differs from the one you pass, if it is a boot or system disk, or if the image is larger than the disk. It verifies the card by reading it back. Wait for `RESULT: VERIFIED OK`.

> **Warning:** Never use Windows `Set-Partition`, Disk Management, or any partition-type change on this card afterwards. It once corrupted the GPT. Editing files on the FAT boot partition is fine.

### 5. Boot from the SD card

The stock U-Boot tries the SD card before the eMMC, so inserting the card and powering on boots Linux without touching Android on the eMMC. Remove the card to boot Android again.

For Wi-Fi, edit `adw-wifi.txt` on the card's boot partition (it shows up as a drive in Windows) and put your network name and password in it. The password is blanked after first use. The board's Wi-Fi is 2.4 GHz only. Ethernet also works.

### 6. Install to the eMMC (optional)

Boot from the SD card, then stream the unpacked image to the eMMC from your PC. This destroys everything on the eMMC, including Android. Run this from WSL or a Linux machine: PowerShell's `cat` pipe corrupts binary data.

```text
cat adw-kiosk-generic.img | ssh admin@<board-ip> "sudo dd of=/dev/mmcblk0 bs=4M iflag=fullblock oflag=direct"
```

Verify the write, then give the eMMC its own disk and filesystem IDs so the SD card and eMMC do not share UUIDs. The reference procedure was:

1. Compare `sudo head -c <image bytes> /dev/mmcblk0 | sha256sum` with the image hash.
2. Run `sfdisk --relocate gpt-bak-std` on the eMMC, grow partition 2, and set a new `--disk-id` and `--part-uuid`.
3. Run `btrfstune -f -U <new uuid>` on partition 2 and `fatlabel -i` on partition 1.
4. Update the root and `/boot` UUIDs in `/etc/fstab` and the `rootdev=` line in `/boot/armbianEnv.txt` on the eMMC.
5. Run `btrfs filesystem resize max` to use the whole partition.

Do this only when the SD card is already working and your Android backup is verified.

## Verification

- The board shows a dark "Starting..." splash within about 8 seconds, and the kiosk page or setup screen within about 20 seconds.
- Touch responds, and the screen backlight comes on.
- The admin page answers on port 8080 from a computer on a network the firewall allows.
- `lsblk` on the board shows `mmcblk0` as the root device after an eMMC install.

## Troubleshooting

- **Black screen, no network:** Plymouth hangs early boot on this board. Do not set `bootlogo=true` in `armbianEnv.txt`.
- **Kernel panic early in boot:** the NPU regulator must be raised to at least 0.9 V. The device tree in `board/` already does this. A device tree from another board will not.
- **Touch does nothing:** it needs the patched `silead` module and `gsl1680-adw-ad-c05.fw` in `/lib/firmware/silead/`. A kernel update would need the module rebuilt.
- **Speaker silent:** do not add `use-ext-amplifier` to the codec node. The speaker amplifier is enabled through GPIO3_A7.
- **Admin page unreachable:** the firewall in `kiosk-src/nftables.conf` only accepts the builder's home network range. Edit the `home4` set, then run `sudo systemctl restart nftables`.
- **Card not detected or files vanish after boot:** try a different, reputable SD card.
- **Restore Android:** boot from a Linux SD card, then write your `mmcblk2-full.img` back to `/dev/mmcblk0` the same way as step 6, and check that the checksums match first.

## Building your own image

For the full end-to-end procedure—extracting the Wi-Fi/Bluetooth and Silead touch firmware from your own stock Android system, applying the device tree and touch driver patches, running `./compile.sh adw`, and installing the kiosk layer in order—see **[REPLICATE-CONVERSION.md](REPLICATE-CONVERSION.md)**.

In summary, the Armbian build profile in `build/` expects:

- the device tree patch (`0001-arm64-dts-rockchip-add-adw-ad-c05.patch`) in `userpatches/kernel/rk35xx-vendor-6.1/`
- your extracted Wi-Fi/Bluetooth firmware (`fw_bcm43438a1.bin`, `nvram_ap6212a.txt`, `bcm43438a1.hcd`) in `userpatches/adw-ad-c05/firmware/` (note: the running board's `dmesg` shows `brcmfmac` and `btbcm` actually load from `/lib/firmware/brcm/`; see step 1 of [REPLICATE-CONVERSION.md](REPLICATE-CONVERSION.md))
- your own `admin_password_hash` and `admin_authorized_keys` files in `userpatches/overlay/adw/`, which `customize-image.sh` reads and which are deliberately excluded from the repository

After booting the built Armbian image on an SD card, build and install the patched `silead.ko` touch module and your extracted `gsl1680-adw-ad-c05.fw`, then install the kiosk layer on the running board (starting with `install.sh` and ending with `fbsplash-install.sh`, plus `/etc/nftables.conf`). See steps 7–8 of [REPLICATE-CONVERSION.md](REPLICATE-CONVERSION.md) for the exact sequence and package prerequisites.
