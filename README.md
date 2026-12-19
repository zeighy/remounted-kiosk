# ADW AD-C05-V1.2 (RK3566) Linux Kiosk Conversion Kit

Source files, device tree, kernel patches, Armbian build profile, kiosk software, and documentation for replacing the stock Android 11 on an **ADW AD-C05-V1.2** board (found inside the Indiegogo "Mount" smart digital photo frame) with **Armbian (Debian 13 "trixie", arm64)** running a touch-enabled Chromium kiosk.

> **No prebuilt OS images or vendor firmware blobs are included in this repository.** Those images are private backups and contain proprietary vendor blobs (Wi-Fi/Bluetooth firmware, Silead touch firmware, and vendor bootloader/kernel binaries) that may not be redistributed due to licensing. However, the provided documentation—starting with [docs/REPLICATE-CONVERSION.md](docs/REPLICATE-CONVERSION.md)—walks you through extracting the exact same files from **your own** board, provided it still has the preinstalled Android OS that came with the device.

## Quick Start

1. Read [docs/CONVERSION-REPORT.md](docs/CONVERSION-REPORT.md) for hardware findings, gotchas, and what was built.
2. Follow [docs/ANDROID-TO-LINUX-HOWTO.md](docs/ANDROID-TO-LINUX-HOWTO.md) (steps 1–2) to verify your board matches and take a full Android backup over `adb`.
3. Follow [docs/REPLICATE-CONVERSION.md](docs/REPLICATE-CONVERSION.md) to extract your own Wi-Fi/BT and Silead touch firmware, build the Armbian image, compile the patched touch driver, and install the kiosk layer.

## Repository Contents

| Path | What it is |
|---|---|
| `README.md` | This file: board overview, repo layout, and licensing |
| `LICENSE` | MIT License for this repository's scripts, configs, and docs |
| `board/` | Handwritten SPDX-licensed device tree source (`rk3566-adw-ad-c05.dts`, `GPL-2.0+ OR MIT`) |
| `build/` | Armbian build profile (`userpatches/config-adw.conf`, `adw-ad-c05.csc`, `customize-image.sh`, Wi-Fi provisioning overlay) and `build-image.sh` |
| `patches/` | Kernel patches (`0001` device tree + `0002` Silead touch NACK fix) and out-of-tree `silead` module `Makefile` |
| `kiosk-src/` | Kiosk software and installer scripts (`kioskd.py`, `adminweb.py`, `adw-rotate`, `adw-update`, `adw-fbsplash.c`, `make-chime.py`, `nftables.conf`, audio/splash/watchdog installers, generic setup page) |
| `tools/` | Touch firmware extraction tools (`gsl_extract.sh`, `gsl_fw_*.py`, `gsl_fingerprint.reference.json`), DT comparison helpers (`dtcmp.py`, `dtph.py`), Windows SD writer (`write-sd.ps1`), and backup/restore scripts |
| `docs/` | [CONVERSION-REPORT.md](docs/CONVERSION-REPORT.md), [ANDROID-TO-LINUX-HOWTO.md](docs/ANDROID-TO-LINUX-HOWTO.md), [REPLICATE-CONVERSION.md](docs/REPLICATE-CONVERSION.md), and `scrub.log` |
| `hardware/` | Reference hardware inventory (`info/` dmesg, kernel config, I2C, DRM, sound, eMMC, package lists; `dt/` & `modules/` metadata). Binary firmware, `.ko` modules, `.dtb`/decompiled `.dts`, `.deb` packages, and raw eMMC dumps are intentionally excluded via `.gitignore`. |

## Target Hardware

The board is sold by Shenzhen Sunchip Technology as the **AD-C05-V1.2** (brand ADW), an RK3566 embedded board built into the Indiegogo "[Mount: The Ultimate Smart Digital Frame](https://www.indiegogo.com/en/projects/aminekaddari-28606723/mount-the-ultimate-smart-digital-frame--2)" (stock Android 11 build `M1_15FHD_EN_20231024`).

| Component | Details (measured on reference unit) |
|---|---|
| SoC / GPU | Rockchip RK3566 (4x Cortex-A55), Mali-G52 (`panfrost`) + RKNPU |
| RAM / Storage | 2 GB LPDDR4, 32 GB eMMC (Longsys/FORESEE `A3A551`), microSD slot |
| Display | 1920x1080 eDP panel (`eDP-1`), HDMI out present |
| Touch | Silead GSL3680 (`GSL1680` family) on I2C1 `0x40` |
| Wi-Fi / BT | AP6212A (BCM43430A1), 2.4 GHz SDIO Wi-Fi + UART Bluetooth |
| Ethernet | RJ45 10/100 (GMAC + RTL8201F PHY) |
| Audio | RK809 codec; speaker amplifier enabled by `GPIO3_A7` |
| RTC / Sensor | HYM8563 RTC on I2C1 `0x51` (`rtc0`), MiraMEMS DA223 accelerometer on I2C1 `0x27` |
| Debug UART | UART2 (`ttyS2`), 1,500,000 baud |

> The device tree, touch firmware, and libinput calibration matrix are specific to this board revision, panel, and touch controller. A different AD-C05 revision, panel, or Wi-Fi module may require adjustments—see [docs/REPLICATE-CONVERSION.md](docs/REPLICATE-CONVERSION.md).

## Operating System & Kiosk Architecture

- **Base OS:** Armbian (Debian 13 "trixie", arm64), vendor kernel `6.1.x` (`rk35xx-vendor`), btrfs root (`@` subvolume with `@snapshots/`), FAT32 `/boot` (editable from Windows), mainline U-Boot `v2025.10` (`generic-rk3568_defconfig`).
- **Recovery-friendly boot:** U-Boot checks `mmc1` (SD card) before `mmc0` (eMMC), so you can test Linux from an SD card without touching Android on eMMC.
- **Kiosk layer (`kiosk-src/`):**
  - `adw-kiosk.service` / `adw-kioskd.service` — Chromium under the `cage` Wayland compositor with page rotation, zoom, screen on/off schedule, brightness, touch wake/swipe, offline fallback, and nightly browser restart.
  - `adw-admin.service` — Web admin UI on port 8080 (PBKDF2-protected).
  - `adw-rotate.service` — Auto-rotation from the DA223 accelerometer + touch calibration matrix.
  - `adw-audio.service` — Speaker amplifier control (`GPIO3_A7`) with headphone-jack switching.
  - `adw-wifi-provision.service` — Provisions Wi-Fi from `/boot/adw-wifi.txt` and blanks the password after first use.
  - `adw-update.timer` / `adw-update-verify.service` — Nightly btrfs snapshot, Debian updates, health check, and automatic rollback.
  - `adw-netwatch.timer`, `adw-storage-health.timer`, and custom framebuffer splash (`adw-fbsplash.c`; do **not** enable Plymouth on this board).
  - `nftables.conf` — Restricts management ports (22, 8080, 9090) to your LAN subnet (`# CHANGE ME` in `kiosk-src/nftables.conf`), Tailscale, and IPv6 link-local.

## Licensing

- **Repository scripts, kiosk software, build configs, and documentation:** [MIT License](LICENSE).
- **Device tree & kernel patches:**
  - `board/rk3566-adw-ad-c05.dts` and `patches/0001-arm64-dts-rockchip-add-adw-ad-c05.patch` are dual-licensed `GPL-2.0+ OR MIT` (SPDX).
  - `patches/0002-input-silead-tolerate-nack-on-ctrl-register.patch` is a patch against the Linux kernel's `silead` driver (`GPL-2.0`).
- **Vendor firmware:** Not distributed here. Extract from your own board's stock Android OS for personal use only.
