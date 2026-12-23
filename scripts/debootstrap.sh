#!/bin/sh -e

CHROOT=${CHROOT=$(pwd)/rootfs}
RELEASE=${RELEASE=stable}
HOST_NAME=${HOST_NAME=openstick-debian}

rm -rf ${CHROOT}

DEBIAN_KEYRING_DIR=$(mktemp -d)
trap 'rm -rf "$DEBIAN_KEYRING_DIR"' 0
mkdir -m 700 "${DEBIAN_KEYRING_DIR}/gnupg"
gpg --homedir "${DEBIAN_KEYRING_DIR}/gnupg" --batch --import \
    /usr/share/keyrings/debian-archive-keyring.gpg

add_debian_archive_key() {
    KEY_NAME=$1
    EXPECTED_FINGERPRINT=$2
    KEY_FILE="${DEBIAN_KEYRING_DIR}/${KEY_NAME}.asc"

    wget -q "https://ftp-master.debian.org/keys/${KEY_NAME}.asc" -O "${KEY_FILE}"
    ACTUAL_FINGERPRINT=$(gpg --show-keys --with-colons "${KEY_FILE}" \
        | awk -F: '$1 == "fpr" { print $10; exit }')
    if [ "${ACTUAL_FINGERPRINT}" != "${EXPECTED_FINGERPRINT}" ]; then
        echo "Unexpected fingerprint for Debian key ${KEY_NAME}" >&2
        exit 1
    fi

    gpg --homedir "${DEBIAN_KEYRING_DIR}/gnupg" --batch --import "${KEY_FILE}"
}

add_debian_archive_key archive-key-13 04B54C3CDCA79751B16BC6B5225629DF75B188BD
add_debian_archive_key release-13 41587F7DB8C774BCCF131416762F67A0B2C39DE4
gpg --homedir "${DEBIAN_KEYRING_DIR}/gnupg" --batch --export \
    > "${DEBIAN_KEYRING_DIR}/debian-archive-keyring.gpg"

debootstrap --foreign --arch arm64 \
    --keyring "${DEBIAN_KEYRING_DIR}/debian-archive-keyring.gpg" ${RELEASE} ${CHROOT}

cp $(which qemu-aarch64-static) ${CHROOT}/usr/bin

chroot ${CHROOT} qemu-aarch64-static /bin/bash /debootstrap/debootstrap --second-stage

cat << EOF > ${CHROOT}/etc/apt/sources.list
deb http://deb.debian.org/debian ${RELEASE} main contrib non-free-firmware
deb http://deb.debian.org/debian-security/ ${RELEASE}-security main contrib non-free-firmware
deb http://deb.debian.org/debian ${RELEASE}-updates main contrib non-free-firmware
EOF

mount -t proc proc ${CHROOT}/proc/
mount -t sysfs sys ${CHROOT}/sys/
mount -o bind /dev/ ${CHROOT}/dev/
mount -o bind /dev/pts/ ${CHROOT}/dev/pts/
mount -o bind /run ${CHROOT}/run/

cp scripts/setup.sh ${CHROOT}
chroot ${CHROOT} qemu-aarch64-static /bin/sh -c /setup.sh

# cleanup
for a in proc sys dev/pts dev run; do
    umount ${CHROOT}/${a}
done;

rm -f ${CHROOT}/setup.sh
echo -n > ${CHROOT}/root/.bash_history

echo ${HOST_NAME} > ${CHROOT}/etc/hostname
sed -i "/localhost/ s/$/ ${HOST_NAME}/" ${CHROOT}/etc/hosts

# setup systemd services
cp -a configs/system/* ${CHROOT}/etc/systemd/system

cp -a scripts/msm-firmware-loader.sh ${CHROOT}/usr/sbin

# setup NetworkManager
cp configs/*.nmconnection ${CHROOT}/etc/NetworkManager/system-connections
chmod 0600 ${CHROOT}/etc/NetworkManager/system-connections/*
sed -i '/\[main\]/a dns=dnsmasq' ${CHROOT}/etc/NetworkManager/NetworkManager.conf

# setup Wi-Fi hotspot (hostapd instead of NetworkManager's wpa_supplicant AP mode)
mkdir -p ${CHROOT}/etc/NetworkManager/conf.d
cp configs/NetworkManager/conf.d/* ${CHROOT}/etc/NetworkManager/conf.d
mkdir -p ${CHROOT}/etc/default ${CHROOT}/etc/hostapd ${CHROOT}/etc/dnsmasq.d
mkdir -p ${CHROOT}/etc/systemd/network ${CHROOT}/etc/sysctl.d
cp configs/default/hostapd ${CHROOT}/etc/default/hostapd
cp configs/hostapd/* ${CHROOT}/etc/hostapd
cp configs/dnsmasq/* ${CHROOT}/etc/dnsmasq.d
cp configs/systemd/network/* ${CHROOT}/etc/systemd/network
cp configs/sysctl.d/* ${CHROOT}/etc/sysctl.d

# enable hotspot services and networkd in the image
systemctl --root="${CHROOT}" enable systemd-networkd.service hostapd.service \
    dnsmasq-hotspot.service hotspot-nat.service

# enable autoconnect for usb0
cat << EOF > ${CHROOT}/etc/udev/rules.d/99-nm-usb0.rules
SUBSYSTEM=="net", ACTION=="add|change|move", ENV{DEVTYPE}=="gadget", ENV{NM_UNMANAGED}="0"
EOF

# install kernel
wget -O - https://mirror.nura.eco/postmarketos/v26.12/aarch64/linux-postmarketos-qcom-msm8916-6.12.1-r7.apk \
    | tar xkzf - -C ${CHROOT} --exclude=.PKGINFO --exclude=.SIGN* 2>/dev/null

mkdir -p ${CHROOT}/boot/extlinux
cp configs/extlinux.conf ${CHROOT}/boot/extlinux

# compile custom device trees
mkdir -p "${CHROOT}/boot/dtbs/qcom"
for DTS in dtbs/*.dts; do
    [ -f "${DTS}" ] || continue
    DTB="${CHROOT}/boot/dtbs/qcom/$(basename "${DTS%.dts}").dtb"
    dtc -I dts -O dtb -o "${DTB}" "${DTS}"
done

# create missing directory
mkdir -p ${CHROOT}/lib/firmware/msm-firmware-loader

# update fstab
echo "PARTUUID=80780b1d-0fe1-27d3-23e4-9244e62f8c46\t/boot\text2\tdefaults\t0 2" > ${CHROOT}/etc/fstab

# backup rootfs
tar cpzf rootfs.tgz --exclude="usr/bin/qemu-aarch64-static" -C rootfs .
