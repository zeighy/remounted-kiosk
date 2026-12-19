# ADW AD-C05-V1.2: Rockchip RK3566, 2GB LPDDR4X, 32GB eMMC, 1920x1080 eDP, AP6212A Wi-Fi/BT
# Community/custom board config (userpatches). Device tree: userpatches/kernel/rk35xx-vendor-6.1/
BOARD_NAME="ADW AD-C05"
BOARD_VENDOR="adw"
BOARDFAMILY="rk35xx"
BOOT_SOC="rk3566"
BOARD_MAINTAINER=""
INTRODUCED="2026"
KERNEL_TARGET="vendor"
KERNEL_TEST_TARGET="vendor"
BOOT_FDT_FILE="rockchip/rk3566-adw-ad-c05.dtb"
IMAGE_PARTITION_TABLE="gpt"
BOOT_SCENARIO="spl-blobs"
BOOTCONFIG="generic-rk3568_defconfig"
PACKAGE_LIST_BOARD="rfkill bluetooth bluez bluez-tools"

# Mainline U-Boot (generic RK3568/RK3566 target), same approach as rk3566-box-demo.
# Note: while the stock Android U-Boot stays on eMMC, it is the one that boots the SD card;
# this U-Boot only runs once it is written to eMMC (or if eMMC has no bootloader).
function post_family_config__adw_ad_c05_use_mainline_uboot() {
	display_alert "$BOARD" "Using mainline U-Boot for $BOARD / $BRANCH" "info"
	declare -g BOOTSOURCE="https://github.com/u-boot/u-boot.git"
	declare -g BOOTBRANCH="tag:v2025.10"
	declare -g BOOTPATCHDIR="v2025.10"
	declare -g UBOOT_TARGET_MAP="BL31=${RKBIN_DIR}/${BL31_BLOB} ROCKCHIP_TPL=${RKBIN_DIR}/${DDR_BLOB};;u-boot-rockchip.bin"
	unset uboot_custom_postprocess write_uboot_platform write_uboot_platform_mtd
	function write_uboot_platform() {
		dd "if=$1/u-boot-rockchip.bin" "of=$2" bs=32k seek=1 conv=notrunc status=none
	}
}

# AP6212A is on SDIO; Armbian's shared vendor config builds bcmdhd for PCIe (AP6275P).
function custom_kernel_config__adw_ad_c05_bcmdhd_sdio() {
	opts_y+=("BCMDHD_SDIO")
	opts_n+=("BCMDHD_PCIE")
	opts_val["BCMDHD_FW_PATH"]='"/lib/firmware/ap6212-adw/fw_bcm43438a1.bin"'
	opts_val["BCMDHD_NVRAM_PATH"]='"/lib/firmware/ap6212-adw/nvram_ap6212a.txt"'
}

# Board firmware taken from the stock Android /vendor/etc/firmware (AP6212A, BCM43430A1)
function post_family_tweaks_bsp__adw_ad_c05_firmware() {
	display_alert "$BOARD" "Installing AP6212A Wi-Fi/BT firmware" "info"
	local fw="${SRC}/userpatches/adw-ad-c05/firmware"
	install -d "${destination}/usr/lib/firmware/ap6212-adw" "${destination}/usr/lib/firmware/brcm"
	install -m 0644 "${fw}/fw_bcm43438a1.bin" "${fw}/nvram_ap6212a.txt" "${destination}/usr/lib/firmware/ap6212-adw/"
	# hci_bcm tries the board-specific name first, so this cannot clash with armbian-firmware
	install -m 0644 "${fw}/bcm43438a1.hcd" "${destination}/usr/lib/firmware/brcm/BCM43430A1.adw,ad-c05.hcd"
	install -d "${destination}/etc/modules-load.d" "${destination}/etc/modprobe.d"
	echo "bcmdhd" > "${destination}/etc/modules-load.d/adw-ad-c05-wifi.conf"
	# The Kconfig default path (/vendor/etc/firmware) survives the config hook, so set it explicitly.
	# bcmdhd keeps this directory and picks fw_bcm43438a1.bin / nvram_ap6212a.txt by chip ID.
	cat > "${destination}/etc/modprobe.d/adw-ad-c05-bcmdhd.conf" <<- 'EOT'
		options bcmdhd firmware_path=/lib/firmware/ap6212-adw/fw_bcm43438a1.bin nvram_path=/lib/firmware/ap6212-adw/nvram_ap6212a.txt
	EOT
}
