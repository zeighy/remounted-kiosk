---
title: ADW AD-C05 Android-to-Linux conversion report
type: notes
status: draft
created: 2026-12-03
updated: 2026-12-03
tags: [rk3566, adw-ad-c05, armbian, embedded, kiosk]
summary: What was found on the ADW AD-C05-V1.2 board, what was built to replace its Android 11, and what is still open before the result can be shared.
---

# ADW AD-C05 Android-to-Linux conversion report

## Summary

The ADW AD-C05-V1.2 (Rockchip RK3566) board no longer runs its stock Android 11. It runs Armbian (Debian 13 "trixie") with a vendor 6.1 kernel and a custom device tree, installed on the internal eMMC. On top of that sits a purpose-built Chromium kiosk: page rotation, touch, offline fallback, scheduled screen-off, self-healing, and nightly updates with automatic rollback.

A full Android backup exists, and the board can be restored to stock from it. Two flashable images were saved on 2026-11-16.

The work is complete for the original owner's board. It is **not yet ready to hand to someone else**, because the "generic" image still carries the owner's access (see [Sharing blockers](#sharing-blockers)).

This document is written to be shareable: it contains no passwords, addresses or keys.

## Details

### The board

| Item | Finding |
|---|---|
| Model | ADW AD-C05-V1.2 (brand ADW, Shenzhen Sunchip listing) |
| SoC / memory | RK3566, 4x Cortex-A55, 2 GB LPDDR4X |
| Storage | 32 GB eMMC, Longsys/FORESEE `A3A551` (`mmcblk2` under Android, `mmcblk0` under Linux) |
| Display | 1920x1080 eDP panel, 148 MHz pixel clock; backlight enable GPIO0_C1 |
| Stock OS | Android 11, build `M1_15FHD_EN_20231024`, userdebug, rooted with `su 0` |
| Bootloader | Vendor U-Boot 2017.09, **unlocked** (`flash.locked=0`, verified boot state orange) |
| Debug UART | uart2 at 0xfe660000 (`ttyFIQ0`), typically 1,500,000 baud |

Peripherals identified from the running Android system:

| Function | Part | Bus | Linux driver |
|---|---|---|---|
| PMIC and audio codec | RK809 | i2c0 0x20 | rk808, rk817_codec |
| CPU regulator | TCS4525 | i2c0 0x1c | fan53555 |
| Wi-Fi and Bluetooth | AP6212A (BCM43430A1), 2.4 GHz only | SDIO; BT on UART | brcmfmac / bcmdhd, hci_bcm |
| Touch | Silead GSL3680 (GSL1680 family) | i2c1 0x40 | silead, needs patch and firmware |
| RTC | HYM8563 (coin cell) | i2c1 0x51 | rtc-hym8563 |
| Accelerometer | MiraMEMS DA223 | i2c1 0x27 | vendor da223 module |
| Ethernet | GMAC with RTL8201F 10/100 PHY | fe010000 | stmmac |
| GPU | Mali-G52 | none | panfrost |

### Boot flow

The stock U-Boot checks the SD card before the eMMC (`boot_targets=mmc1 mmc0 ...`) and supports extlinux. An SD card carrying a Rockchip-style image with the bootloader at sector 64 therefore boots without touching the eMMC. This made safe testing possible.

### Android backup

All backups were taken over adb from the running Android system.

- Individual partition images: security, uboot, trust, misc, dtbo, vbmeta, boot, recovery, backup, cache, metadata, baseparameter, super.
- Extra areas: `mmcblk2boot0`, `mmcblk2boot1`, and the first 4 MiB of the disk (loader area).
- A full-disk image (`mmcblk2-full.img`, about 31 GB), with SHA-256 sums for everything.
- There is **no separate `userdata` image**: the user data partition exists only inside the full-disk image.
- The first pass hit hash mismatches on `super` and the full-disk image. Both were re-pulled in 64 MiB chunks with per-chunk verification (two chunks needed a retry), and the final sums were recorded.
- The full-disk image was taken while Android was running, so its user data region is a live copy. A restore may need a filesystem check on first boot.
- The tool that did the chunked pull was not saved in the project folder.

### What was built

- **Operating system:** Armbian, Debian 13, vendor kernel 6.1.x, btrfs root with zstd compression, FAT32 `/boot` (editable from Windows).
- **Device tree:** `rk3566-adw-ad-c05.dts`, derived from the stock board's own device tree. Hard-won fixes include:
  - `vdd_npu` minimum raised to 0.9 V, because mainline U-Boot leaves it at 0.5 V and the kernel panics otherwise.
  - Two reference-board regulators deleted because they sit on this board's backlight and panel-power pins.
  - Battery-backed RTC set as `rtc0`.
  - Accelerometer polled instead of interrupt-driven, because interrupt mode floods the I2C bus the touch chip shares.
  - Headphone-jack detect given a pull-up and active-high polarity.
- **Touch:** the mainline `silead` driver aborts because the chip NACKs a control-register write that it actually acts on. A small patch tolerates this. The correct firmware is one of seven embedded in the stock kernel, identified by reading the chip under Android (`fw-196dbac2c85d.fw`, 6 of 6 words matched). A 9-point calibration is applied through a libinput matrix.
- **Wi-Fi and Bluetooth:** firmware and NVRAM extracted from the stock Android vendor partition.
- **Audio:** the speaker amplifier hangs off the codec's headphone output and needs GPIO3_A7 high. A small service switches it off while the headphone jack is in use. The `use-ext-amplifier` device-tree property makes the speaker silent with this kernel, so do not add it.
- **Kiosk layer:** Chromium under the `cage` Wayland compositor, a controller daemon (rotation, schedule, touch, offline mode), an admin web page on port 8080, auto-rotate from the accelerometer, a custom framebuffer boot splash, a hardware watchdog and network watchdog, and daily eMMC wear reporting.
- **Updates:** a nightly run takes a btrfs snapshot, installs Debian updates, reboots, health-checks, and rolls back automatically on failure. Rollback was tested twice. Kernel, device tree and bootloader packages are held back because they are board-specific.

### Current state of the owner's board

- Boots from eMMC in about 19 seconds, with the splash visible from about 8 seconds.
- A maintenance SD card carries a full copy. A bootable card in the slot is tried first, which doubles as the recovery path.
- Android restore: write `mmcblk2-full.img` back to the eMMC from the maintenance SD.

### Saved images

| Image | Compressed | Purpose |
|---|---|---|
| `adw-kiosk-final.img.gz` | about 2.4 GB | The owner's kiosk exactly as configured |
| `adw-kiosk-generic.img.gz` | about 1.2 GB | Same system with personal configuration removed, plus a first-boot setup screen |

Both are 6 GB when unpacked and were rebuilt from the live eMMC system on 2026-11-16 with `build-image.sh`. After flashing, the root partition has to be grown manually.

The generic image's unpacked SHA-256 was re-checked on 2026-12-03 and matches the recorded value (`621797de9af8db49d8dee2f90ec203cf312547b2fc496fb3393375d8b4325332`). The final image was not re-checked.

### Gotchas learned the hard way

- Never enable Plymouth (`bootlogo=true`): it hangs early boot on this board.
- Never let Windows change partition types on a kiosk SD card. `Set-Partition` once moved the GPT entries into the bootloader area and corrupted the primary GPT.
- One 128 GB SD card (manufacturer ID 0x9F) silently lost FAT writes. Use a reputable card.
- A kernel update would need the patched `silead` module rebuilt, which is why the kernel is held.

## Sharing blockers

These must be fixed before the generic image goes to anyone else.

1. **Console password is the owner's.** The notes say the console password is "unchanged" in the generic image. Anyone with the image has the hash.
2. **SSH key is the owner's.** The `admin` user's `authorized_keys` is not removed by the generic scrub step. Everyone who flashes it would trust the owner's key.
3. **The admin page password is a fixed default.** It ships in a text file next to the image, so every copy has the same one.
4. **The firewall only allows the owner's network.** SSH, the admin page and Cockpit are accepted only from `10.10.0.0/16`, Tailscale and IPv6 link-local. On any other network, a new user cannot reach the admin page, and cannot fix the firewall without the console password.
5. **Local settings baked in:** timezone America/Toronto, the 23:00-07:00 screen schedule, and the monitoring agent program (installed but unconfigured).
6. **Hardware-specific:** the device tree, touch firmware and calibration match this panel and this touch chip. A different AD-C05 revision or panel may not work.
7. **Redistribution:** the Wi-Fi and Bluetooth firmware and the stock device tree come from the vendor's Android image. Check the licensing before publishing them.

## Open questions

- Which bootloader sits in sectors 64 and up of the saved images (stock Android U-Boot or the mainline one)? `build-image.sh` copies that area from the eMMC, and the notes do not say.
- Has the generic image been boot-tested on a fresh board, including the setup screen and first-boot Wi-Fi provisioning? The notes record tests of the maintenance SD and the eMMC system, not of a freshly written generic image.
- Is the Android restore path (`mmcblk2-full.img` written back) tested? The notes describe it but do not record a trial.

## Next steps

- Fix the sharing blockers in `build-image.sh`'s generic scrub step:
  - delete `/home/admin/.ssh/authorized_keys`
  - lock the `admin` console password
  - generate a random admin page password on first boot
  - widen or replace the firewall source range
- Rebuild the generic image, boot-test it on a spare board or a wiped card, then add it to the kit with its checksum.
- Decide on firmware and device-tree redistribution before any public release.
