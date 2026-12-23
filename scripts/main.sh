function main_install() {
    install_stage3
    export_disk_uuids

    # After disk_format and stage3, ensure /mnt/gentoo/efi exists as a directory
    if [[ ! -d "$ROOT_MOUNTPOINT/efi" ]]; then
        die "EFI directory does not exist at $ROOT_MOUNTPOINT/efi!"
    fi

    gentoo_chroot "$ROOT_MOUNTPOINT" "$GENTOO_INSTALL_REPO_BIND/install" __install_gentoo_in_chroot
}

function install_stage3() {
    echo "Validating configuration..."
    validate_variable "EFI_DISK"
    validate_variable "ROOT_DISK"
    validate_variable "EFI_PART"
    validate_variable "ROOT_PART"
    validate_variable "SWAP_PART"

    validate_block_device "$EFI_DISK"
    validate_block_device "$ROOT_DISK"

    echo "Configuration loaded successfully."
    echo "EFI Disk: $EFI_DISK | Root Disk: $ROOT_DISK"
    echo "Swap Size: $SWAP_SIZE | Hostname: $HOSTNAME"

    setup_disk
    disk_format
    stage3
    config_system_outside_chroot
    config_portage
}

function main_install_gentoo_in_chroot() {
    einfo "we are in chroot"
    # Remove the root password, making the account accessible for automated
    # tasks during the period of installation.
    einfo "Clearing root password"
    passwd -d root \
		|| die "Could not change root password"

    einfo "mounting $EFI_PART to /efi"
    mount /dev/disk/by-uuid/"$CHROOT_EFI_UUID" /efi || die "Could not mount EFI by UUID"
    einfo "EFI mounted at /efi"
    mkdir -p /efi/EFI/BOOT || die "Could not create /efi/EFI/BOOT"
    einfo "/efi/Gentoo created"

    echo "Adding EFI UUID TO fstab"
    echo "UUID=$CHROOT_EFI_UUID  /efi    vfat   defaults,noatime                                                  0 2" >> /etc/fstab

    sleep 5
    einfo "Syncing portage tree using emerge --sync"
    try emerge --sync --quiet
	einfo "emerge --sync -quiet run done"

	sleep 5
    configure_system
	sleep 5
    einfo "Adding cpuflags"
    try emerge --oneshot app-portage/cpuid2cpuflags
    sleep 5

    einfo "Adding cpuflag to make.conf"
    CPU_FLAGS=$(cpuid2cpuflags | cut -d' ' -f2-)
    sed -i "s/^#CPU_FLAGS_X86=.*/CPU_FLAGS_X86=\"${CPU_FLAGS}\"/" /etc/portage/make.conf \
        || die "could not uncomment and set CPU_FLAGS_X86"
    echo "Uncommented and set CPU_FLAGS_X86 in make.conf"
    sleep 5

    einfo "Re-emerge ALL system apps"
    try emerge --emptytree -1 @installed

    echo "merging filesystem"
    try emerge --verbose app-arch/zstd app-crypt/gnupg sys-apps/util-linux \
	sys-fs/btrfs-progs sys-fs/cryptsetup sys-fs/dosfstools sys-fs/e2fsprogs

    install_kernel

    echo "Emerging tools"
    try emerge --verbose app-admin/sysklogd app-shells/bash-completion dev-vcs/git \
	net-misc/chrony net-misc/dhcpcd net-misc/netifrc net-wireless/wpa_supplicant \
    sys-apps/mlocate sys-auth/seatd sys-block/io-scheduler-udev-rules sys-process/cronie

    enable_service

    echo "Emerging graphics drivers and Vulkan support"
    try emerge --verbose dev-util/glslang dev-util/spirv-headers dev-util/spirv-tools \
	dev-util/vulkan-headers dev-util/vulkan-tools dev-util/vulkan-utility-libraries \
	media-libs/mesa media-libs/shaderc media-libs/vulkan-loader x11-drivers/xf86-video-nouveau

    # =============================================================================
    # CHANGE 1: foot moved from gui-apps to gui-terms. The old name makes
    # this whole emerge fail, so none of the DWL packages get installed.
    # =============================================================================
	echo "Installing for DWL"
	try emerge --verbose app-editors/neovim gui-terms/foot gui-apps/grim \
	gui-apps/slurp gui-apps/wl-clipboard gui-apps/wmenu gui-libs/wlroots \
	media-fonts/jetbrains-mono media-sound/pavucontrol media-video/pipewire \
	media-video/wireplumber www-client/firefox

	# For more info goto : https://packages.gentoo.org/categories/sec-policy
	echo "installing policy for selinux"
	try emerge --verbose sec-policy/selinux-alsa sec-policy/selinux-chronyd \
	sec-policy/selinux-dbus sec-policy/selinux-dhcp sec-policy/selinux-mozilla \
    sec-policy/selinux-openrc sec-policy/selinux-policykit sec-policy/selinux-qemu \
    sec-policy/selinux-seatd sec-policy/selinux-sudo sec-policy/selinux-tor \
    sec-policy/selinux-wayland

	# --- SELINUX INITIALIZATION & RELABELING ---
    einfo "Configuring SELinux settings"
    cat > /etc/selinux/config << 'EOF'
SELINUX=permissive
SELINUXTYPE=targeted
EOF

    # =============================================================================
    # CHANGE 2: set the password BEFORE relabeling
    # passwd rewrites /etc/shadow; done after rlpkg it can be left without a
    # label, which breaks login once SELinux is enforcing.
    # =============================================================================
    echo "Set root password"
    try passwd

	sleep 5
    einfo "Relabeling filesystem contexts for SELinux"
    try rlpkg -a -r
	sleep 5

    einfo "script completed"
}

function configure_system() {
    einfo "Generating locales"
	echo "$LOCALES" > /etc/locale.gen \
	    || die "Could not write /etc/locale.gen"
	locale-gen \
	    || die "Could not generate locales"

    # Set hostname
    einfo "Selecting hostname"
	sed -i "/hostname=/c\\hostname=\"$HOSTNAME\"" /etc/conf.d/hostname \
		|| die "Could not sed replace in /etc/conf.d/hostname"

    # Also update /etc/hosts with the hostname
    cat >> /etc/hosts << EOF
127.0.0.1   $HOSTNAME localhost
::1         $HOSTNAME localhost
EOF

    einfo "Selecting timezone"
    einfo "timezone set to ${TIMEZONE}"
    ln -sf ../usr/share/zoneinfo/"$TIMEZONE" /etc/localtime
	echo "$TIMEZONE" > /etc/timezone \
		|| die "Could not write /etc/timezone"
	chmod 644 /etc/timezone \
		|| die "Could not set correct permissions for /etc/timezone"
	try emerge -v --config sys-libs/timezone-data

    # Set keymap
	einfo "Selecting keymap"
	sed -i "/keymap=/c\\keymap=\"$KEYMAP\"" /etc/conf.d/keymaps \
		|| die "Could not sed replace in /etc/conf.d/keymaps"

	# Set locale
	einfo "Selecting locale"
	try eselect locale set "$LOCALE"

    env_update
}

function install_kernel() {
    echo "compile kernel"
    try emerge --oneshot --nodeps app-arch/cpio
    try emerge --verbose app-portage/gentoolkit sys-apps/pciutils sys-firmware/sof-firmware \
	sys-kernel/gentoo-sources sys-kernel/installkernel sys-kernel/linux-firmware

    echo "Selecting kernel to set 1"
    try eselect kernel set 1 \
        || die "Could not select kernel source"

    cd /usr/src/linux \
        || die "could not change to /usr/linux"

    sleep 3
    try make defconfig || die "make defconfig failed"
    echo "defconfig dubug message only"
    sleep 5

    # =============================================================================
    # CHANGE 3: iGPU passthrough switch for kernel-new.sh
    # "no": the host keeps the iGPU, so monitors on the board's USB4 ports work.
    # Set IGPU_PASSTHROUGH=yes (here or in gentoo.conf) only after the monitors
    # are on the RTX 3090's own outputs, then rebuild the kernel.
    # =============================================================================
    local IGPU_PASSTHROUGH="${IGPU_PASSTHROUGH:-no}"
    kernel_script

    sleep 5
    try make olddefconfig || die "make olddefconfig failed after scripts/config"
    sleep 5

    echo "Cleaning previous build"
    try make clean || die "make clean failed"

    echo "Compiling kernel with ${NPROC} jobs"
    sleep 5
    try make -j"${NPROC}" || die "Kernel compilation failed"
    sleep 5

    echo "Installing modules"
    try make modules_install || die "make modules_install failed"
    sleep 5

    install_postinst_hook

    generate_initramfs

    try make install || die "make install failed"
    sleep 10

    cd \
        || die "Could not change to root dir"
}

function install_postinst_hook() {
    echo "Installing kernel (triggers installkernel hooks -> ugrd -> uefi-mkconfig)"
    einfo "Deploying kernel postinst hook for USB fallback and initramfs"
    mkdir -p /etc/kernel/postinst.d
    # =============================================================================
    # CHANGE 4: safer fallback hook
    # Refuses to run if /efi is not mounted, builds both new files before
    # touching the old ones, and keeps the previous pair as *.old. To roll back,
    # plug the ESP into any machine and rename both .old files over the live ones.
    # =============================================================================
    cat > /etc/kernel/postinst.d/99-usb-fallback << 'EOF'
#!/bin/bash
# Update the UEFI removable-media fallback kernel and its ugrd initramfs.

KVER="$1"
KERNEL_IMAGE="$2"

ESP="/efi"
BOOTX64="${ESP}/EFI/BOOT/BOOTX64.EFI"
INITRAMFS="${ESP}/EFI/BOOT/ugrd.cpio"

fail() { echo "ERROR: $*" >&2; exit 1; }

[[ -n "$KERNEL_IMAGE" && -f "$KERNEL_IMAGE" ]] || fail "kernel image not found for ${KVER}"
mountpoint -q "$ESP" || fail "${ESP} is not mounted, nothing changed"
command -v ugrd >/dev/null 2>&1 || fail "ugrd not found, nothing changed"
mkdir -p "${BOOTX64%/*}" || fail "cannot create ${BOOTX64%/*}"

trap 'rm -f "${BOOTX64}.new" "${INITRAMFS}.new"' EXIT
rm -f "${BOOTX64}.new" "${INITRAMFS}.new"

# 1. Build both new files
ugrd --kver "$KVER" "${INITRAMFS}.new" || fail "initramfs build failed, nothing changed"
cp -f "$KERNEL_IMAGE" "${BOOTX64}.new" || fail "cannot copy kernel (ESP full?)"

# 2. Keep the current pair
if [[ -f "$BOOTX64" && -f "$INITRAMFS" ]]; then
    cp -f "$BOOTX64" "${BOOTX64}.old" && cp -f "$INITRAMFS" "${INITRAMFS}.old" \
        || fail "cannot back up current boot files (ESP full?)"
fi

# 3. Swap in the new pair
mv -f "${INITRAMFS}.new" "$INITRAMFS" && mv -f "${BOOTX64}.new" "$BOOTX64" \
    || fail "could not install new boot files, restore the .old pair"
sync
echo "USB fallback updated (${KVER})"
EOF
    chmod +x /etc/kernel/postinst.d/99-usb-fallback
    einfo "Postinst hook installed at /etc/kernel/postinst.d/99-usb-fallback"
}

function generate_initramfs() {
    echo "Compiling initramfs"
    try emerge --verbose sys-kernel/ugrd

    echo  "Generating initramfs"
    sleep 5

    local efi_uuid="${CHROOT_EFI_UUID:-}"
    local root_uuid="${CHROOT_ROOT_UNDERLYING_UUID:-}"
    local swap_uuid="${CHROOT_SWAP_UNDERLYING_UUID:-}"

    [[ -n "$efi_uuid" ]] || die "EFI UUID is empty"
    [[ -n "$root_uuid" ]] || die "Root UUID is empty"
    [[ -n "$swap_uuid" ]] || die "Swap UUID is empty"

    # Check for GPG keys in /efi (where fulldisk_encryption.sh actually puts them)
    [[ -f "/efi/cryptroot_key.luks.gpg" ]] || die "GPG root key not found at /efi/cryptroot_key.luks.gpg"

    # =============================================================================
    # CHANGE 5: the ugrd config needs the swap key too
    # =============================================================================
    [[ -f "/efi/cryptswap_key.luks.gpg" ]] || die "GPG swap key not found at /efi/cryptswap_key.luks.gpg"

    local config_file="/etc/ugrd/config.toml"
    mkdir -p "$(dirname "$config_file")"

    cat > "$config_file" << EOF
modules = [
    "ugrd.base.console",
    "ugrd.base.keymap",
    "ugrd.crypto.cryptsetup",
    "ugrd.crypto.gpg",
    "ugrd.fs.resume",
    "ugrd.kmod.usb"
]

auto_mounts = ['/efi']
late_resume = true
mount_timeout = 5
keymap_file = "/usr/share/keymaps/i386/qwerty/sv-latin1.map.gz"

[mounts.efi]
uuid = "$efi_uuid"
type = "vfat"

[cryptsetup."$LUKS_SWAP_NAME"]
uuid = "$swap_uuid"
key_type = "gpg"
key_file = "/efi/cryptswap_key.luks.gpg"

[cryptsetup."$LUKS_ROOT_NAME"]
uuid = "$root_uuid"
key_type = "gpg"
key_file = "/efi/cryptroot_key.luks.gpg"
EOF

    einfo "ugrd configuration deployed to $config_file"
}

function enable_service() {
    echo "Enable services"

    try rc-update add chronyd default || die "rc-update add chronyd default failed"
    try rc-update add cronie default || die "rc-update add cronie default failed"
    # =============================================================================
    # CHANGE 6: sysklogd was installed but never enabled
    # =============================================================================
    try rc-update add sysklogd default || die "rc-update add sysklogd default failed"
    try rc-update add seatd default || die "rc-update add seatd default failed"
    try rc-update add hostname boot || die "rc-update add hostname boot"
    try rc-update add dbus default || die "rc-update add dbus default failed"
    try rc-update add keymaps boot || die "rc-update add keymaps boot failed"
}
