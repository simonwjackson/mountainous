#!/usr/bin/env bash
# Put the Galaxy Tab S9 Ultra into a linux-perpetua tree.
#
# Usage: prepare.sh KERNEL_TREE PORT
#
# PORT is the gts9u Ubuntu port. Its drivers and the patches that fit Perpetua
# come from there unchanged. ./patches holds the rest: patches that needed a
# change for Perpetua, and the Kconfig and Makefile entries. perpetua.md lists
# each patch of the port with the reason why it is here or not.
set -euo pipefail
tree=$1 port=$2 here=$(cd "$(dirname "$0")" && pwd)

port_patches=(
  # The console that TWRP reads as /proc/last_kmsg.
  add-samsung-sec-log-console
  keep-sec-log-previous-index-current
  # USB 2.0 PHY and repeater.
  match-samsung-sm8550-eusb2-phy-init
  configure-nxp-ptn3222-from-dt
  # UFS PHY.
  qmp-ufs-reset-serdes-before-power-down-gts9u
  qmp-ufs-assert-pcs-reset-before-calibration-gts9u
  # The pogo keyboard's bus.
  match-samsung-geni-i2c-100khz-timing
  # USB Type-C roles and DisplayPort through the SM5714.
  tcpm-adopt-retained-source-ufp-role
  tcpm-use-retained-sink-data-role
  msm-dp-allow-unresolved-usbc-bridge
  msm-dp-associate-bridge-of-node
  msm-dp-defer-oob-hpd-until-resume
  drm-bridge-oob-ignore-unchanged-status
  # Audio.
  set-mi2s-codec-dai-format
  # The rear ultra-wide camera, with ./patches/0007.
  hi847-libcamera-compliance
  # qcom_spss adds its device node at run time.
  ipcc-reserve-gts9u-runtime-channels
)

# Without fuzz, a hunk that moved to a wrong place fails here.
apply() { patch -d "$tree" -p1 --batch --forward --fuzz="$2" --no-backup-if-mismatch < "$1"; }

for name in "${port_patches[@]}"; do
  echo "port: $name"
  apply "$port/kernel/patches/$name.patch" 2
done

driver() { install -m 0644 "$port/kernel/drivers/$1" "$tree/drivers/$2"; }
driver panel-samsung-ana38407.c gpu/drm/panel/panel-samsung-ana38407.c
driver sm5714_battery.c power/supply/sm5714_battery.c
driver sm5440_direct.c power/supply/sm5440_direct.c
driver sm5714_usbpd.c usb/typec/tcpm/sm5714_usbpd.c
# Perpetua has a ps5169.c, for boards that switch the chip's supply.
driver ps5169.c usb/typec/mux/ps5169-gts9u.c
driver samsung_stm32_pogo.c input/keyboard/samsung_stm32_pogo.c
driver samsung_wacom_w90xx.c input/touchscreen/samsung_wacom_w90xx.c
driver hi1337_gts9u.c media/i2c/hi1337_gts9u.c
driver hi1337_gts9u_tables.h media/i2c/hi1337_gts9u_tables.h
driver dw9808_vcm.c media/i2c/dw9808_vcm.c
install -m 0644 "$port/kernel/include/linux/samsung_wacom.h" "$tree/include/linux/samsung_wacom.h"
# The fingerprint sensor, the secure element with the key of its data (snvm) and
# the secure processor that uses it (spss).
driver egis_el721.c misc/egis_el721.c
cp -r "$port/kernel/drivers/snvm" "$tree/drivers/misc/"
chmod -R u+w "$tree/drivers/misc/snvm"
driver qcom_spss.c remoteproc/qcom_spss.c
driver qcom_glink_spss.c rpmsg/qcom_glink_spss.c
for name in spcom spss_utils qcom_sp_hlos_heap qcom_spss_irq; do driver $name.c soc/qcom/$name.c; done
mkdir -p "$tree/include/linux/remoteproc"
install -m 0644 "$port/kernel/include/linux/remoteproc/qcom_spss.h" "$tree/include/linux/remoteproc/"
install -m 0644 "$port"/kernel/include/uapi/linux/{spcom,spss_utils}.h "$tree/include/uapi/linux/"

for patch in "$here"/patches/*.patch; do
  echo "own: ${patch##*/}"
  apply "$patch" 0
done

install -m 0644 "$here"/sm8550-samsung-gts9uwifi{,-slow-ufs}.dts "$tree/arch/arm64/boot/dts/qcom/"
mkdir -p "$tree/devices/gts9uwifi"
install -m 0644 "$here/device" "$here/kernel.config" "$tree/devices/gts9uwifi/"
