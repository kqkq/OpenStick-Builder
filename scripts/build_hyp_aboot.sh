#!/bin/sh -e

make -C src/qhypstub CROSS_COMPILE=aarch64-linux-gnu-

# UZ801 v3 has no volume keys; ignore key input so floating GPIO/PMIC lines
# cannot divert automatic boot into recovery or fastboot.
LK2ND_PATCH="$(pwd)/patches/lk2nd/0001-ignore-uz801-boot-keys.patch"
if ! git -C src/lk2nd apply --reverse --check "${LK2ND_PATCH}" >/dev/null 2>&1; then
    git -C src/lk2nd apply "${LK2ND_PATCH}"
fi

# patch to reduce mmc speed as some boards have intermittent failures when
# inititalizing the mmc (maybe due to using old/recycled flash chips)
echo 'DEFINES += USE_TARGET_HS200_CAPS=1' >> src/lk2nd/project/lk1st-msm8916.mk

make -C src/lk2nd LK2ND_BUNDLE_DTB="msm8916-512mb-mtp.dtb" LK2ND_COMPATIBLE="yiming,uz801-v3" \
    LK1ST_IGNORE_KEYS=1 TOOLCHAIN_PREFIX=arm-none-eabi- lk1st-msm8916

# test sign
mkdir -p files
src/qtestsign/qtestsign.py hyp src/qhypstub/qhypstub.elf \
    -o files/hyp.mbn
src/qtestsign/qtestsign.py aboot src/lk2nd/build-lk1st-msm8916/emmc_appsboot.mbn \
    -o files/aboot.mbn
