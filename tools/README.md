# Tools

This folder contains both the **backup/restore scripts** (used to make the 2026-12-03 backup) and the **conversion-kit scripts** (for extracting touch firmware from your own Android kernel, comparing device trees, and writing SD cards).

## Conversion & firmware extraction tools

| File | Runs on | Purpose |
|---|---|---|
| `gsl_extract.sh` (+ `gsl_fw_scan.py`, `gsl_fw_trim.py`, `gsl_fw_split.py`, `gsl_fw_fingerprint.py`) | Linux / WSL | Scans a stock Android kernel image for embedded Silead touch firmware tables, extracts unique `.fw` candidates, and generates `fingerprint.json` |
| `gsl_fingerprint.reference.json` | reference data | 8 verification `(page, offset)` words per candidate touch firmware from the reference board's stock kernel (for matching only; contains no firmware images) |
| `dtcmp.py`, `dtph.py` | Linux / WSL | Compares decompiled `.dts` trees and resolves phandle numbers to node paths |
| `write-sd.ps1` | Windows (PowerShell 7, elevated) | Writes a raw `.img` to a USB SD card with safety checks and read-back verification |

## Backup & restore tools

| File | Runs on | Purpose |
|---|---|---|
| `10-stage-and-scrub.sh` | board, root | Writable btrfs snapshot of `@` plus a copy of `/boot` in `adw-backup-work` (btrfs top level), then removal of personal data |
| `20-collect-hardware.sh` | board, root | Bootloader and raw areas, device trees, firmware, modules, repacked held packages, hardware inventory into `adw-backup-work/hw` |
| `30-build-image.sh` | board, root | Builds the 6 GiB flashable image from the staged system on a loop device (new UUIDs) |
| `restore-helpers/adw-access-provision` (+ `.service`, `adw-access.txt.template`) | inside the image | Applies `/boot/adw-access.txt` (SSH key, console and admin page passwords) on boot |
| `restore-helpers/adw-post-restore` | inside the image (`/usr/local/sbin`) | Grows root to fill the disk, new machine-id, SSH host keys |
| `restore-helpers/adw-new-uuids.sh` | board or Linux PC, root | Gives a written copy of the image its own GPT GUIDs and filesystem UUIDs (SD + eMMC clash) |

To take a new backup the same way, from a Linux machine with SSH access to the board:

```bash
ssh adwkiosk 'sudo bash -s' < 10-stage-and-scrub.sh
ssh adwkiosk 'sudo bash -s' < 20-collect-hardware.sh
# copy restore-helpers into the stage before building the image
ssh adwkiosk 'sudo bash -s' < 30-build-image.sh
ssh adwkiosk 'sudo gzip -6 -c /run/adwbak/top/adw-backup-work/adw-kiosk-backup.img' > adw-kiosk-backup-YYYYMMDD.img.gz
# afterwards, on the board: delete the work area
ssh adwkiosk 'sudo btrfs subvolume delete /run/adwbak/top/adw-backup-work/stage; sudo rm -rf /run/adwbak/top/adw-backup-work; sudo umount /run/adwbak/top'
```

Review the scrub list in `10-stage-and-scrub.sh` first if the board's configuration has changed since. New secrets, such as another VPN or agent, must be added to it.
