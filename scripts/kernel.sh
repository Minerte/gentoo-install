# shellcheck shell=bash
# =============================================================================
# kernel-new.sh - non-interactive kernel config for gentoo-sources 6.18.*
#
# Drop-in replacement for kernel.sh: source it, then call kernel_script from
# /usr/src/linux inside the chroot. Needs einfo, die and try from the installer.
#
#   ASUS ROG Crosshair X670E Gene, Ryzen 9 9950X, 96GB, RTX 3090 (nouveau/nvk)
#   LUKS + Btrfs, unlocked by ugrd with a GPG keyfile
#   OpenRC, SELinux, dwl + XWayland, Steam, KVM + iGPU passthrough,
#   STM32/Arduino, containers, netifrc + wpa_supplicant
#
# Environment:
#   CHROOT_ROOT_UUID, CHROOT_SWAP_UUID   required
#   IGPU_PASSTHROUGH=yes|no              default yes
#   VFIO_IDS=vendor:dev,vendor:dev       default 9950X iGPU + its HDMI audio
#
# IGPU_PASSTHROUGH=yes: monitors MUST be on the RTX 3090's own outputs. The
# board's USB4 ports are driven by the iGPU and go dark once vfio-pci owns it.
# =============================================================================


declare -F ewarn >/dev/null || ewarn() { printf ' * WARNING: %s\n' "$*" >&2; }

# scripts/config exits 0 even for symbols that do not exist, so "|| die" never
# fires. Record what we want, run olddefconfig, then check what survived.
declare -gA KWANT=() KCRIT=() KMOD=()
_boot() { local s; for s; do KWANT[$s]=y; KCRIT[$s]=1; done; } # =y or abort
_mod()  { local s; for s; do KWANT[$s]=m; KMOD[$s]=1; done; }  # =m or abort
_y()    { local s; for s; do KWANT[$s]=y; done; }
_m()    { local s; for s; do KWANT[$s]=m; done; }
_n()    { local s; for s; do KWANT[$s]=n; done; }

function kernel_script() {
	local root_uuid=${CHROOT_ROOT_UUID:-} swap_uuid=${CHROOT_SWAP_UUID:-}
	local passthrough=${IGPU_PASSTHROUGH:-yes}
	local vfio_ids=${VFIO_IDS:-1002:13c0,1002:1640}

	local uuid_re='^[0-9a-fA-F]{8}-([0-9a-fA-F]{4}-){3}[0-9a-fA-F]{12}$'
	[[ $root_uuid =~ $uuid_re ]] || die "CHROOT_ROOT_UUID is empty or not a UUID: '${root_uuid}'"
	[[ $swap_uuid =~ $uuid_re ]] || die "CHROOT_SWAP_UUID is empty or not a UUID: '${swap_uuid}'"
	[[ $passthrough == yes || $passthrough == no ]] || die "IGPU_PASSTHROUGH must be yes or no"
	[[ $vfio_ids =~ ^[0-9a-fA-F]{4}:[0-9a-fA-F]{4}(,[0-9a-fA-F]{4}:[0-9a-fA-F]{4})*$ ]] \
		|| die "VFIO_IDS must be vendor:dev[,vendor:dev...]: '${vfio_ids}'"
	[[ -x scripts/config ]] || die "Run this from the kernel source directory"

	KWANT=() KCRIT=() KMOD=()
	[[ -f .config ]] || try make defconfig

	# ---- Initramfs (ugrd) and modules ---------------------------------------
	# ugrd compresses with xz by default; keep gzip/zstd so a manual
	# "ugrd --compress ..." rebuild never produces an unreadable image.
	_boot BLK_DEV_INITRD RD_XZ RD_ZSTD DEVTMPFS
	_y RD_GZIP
	_y DEVTMPFS_MOUNT TMPFS TMPFS_XATTR TMPFS_POSIX_ACL
	_y MODULES MODULE_UNLOAD MODVERSIONS KALLSYMS KALLSYMS_ALL IKCONFIG IKCONFIG_PROC
	_y FW_LOADER FW_LOADER_COMPRESS FW_LOADER_COMPRESS_XZ FW_LOADER_COMPRESS_ZSTD

	# ---- EFI ----------------------------------------------------------------
	_boot EFI EFI_STUB EFI_PARTITION CMDLINE_BOOL CMDLINE_OVERRIDE
	_y EFIVAR_FS

	# ---- Storage, USB keyfile stick, keyboard -------------------------------
	# ESP lives on a SATA SSD (/dev/sde), root on NVMe: both paths built in.
	_boot NVME_CORE BLK_DEV_NVME ATA SATA_AHCI SCSI BLK_DEV_SD
	_boot USB_SUPPORT USB USB_XHCI_HCD USB_STORAGE
	_boot INPUT HID HID_GENERIC USB_HID
	_y USB_EHCI_HCD USB_UAS INPUT_EVDEV INPUT_KEYBOARD KEYBOARD_ATKBD INPUT_MOUSE HIDRAW
	_y BLK_DEV_LOOP

	# ---- Filesystems --------------------------------------------------------
	_boot BTRFS_FS VFAT_FS NLS_CODEPAGE_437 NLS_ISO8859_1
	_y BTRFS_FS_POSIX_ACL FAT_FS NLS_UTF8 FUSE_FS OVERLAY_FS

	# ---- dm-crypt -----------------------------------------------------------
	# LUKS2 argon2id and the GPG keyfile decryption both run in userspace
	# (cryptsetup/gnupg); the kernel only needs aes-xts-plain64 and hashes.
	_boot MD BLK_DEV_DM DM_CRYPT CRYPTO_AES CRYPTO_AES_NI_INTEL CRYPTO_XTS
	_boot CRYPTO_SHA256 CRYPTO_SHA512 CRYPTO_USER_API_HASH CRYPTO_USER_API_SKCIPHER
	_y DM_INTEGRITY CRYPTO_CBC CRYPTO_ECB CRYPTO_HMAC CRYPTO_CRC32C CRYPTO_XXHASH
	_y CRYPTO_CRC32C_INTEL

	# ---- Console and graphics -----------------------------------------------
	# The GPG passphrase prompt uses the EFI framebuffer. GPU drivers MUST be
	# modules: built in, they probe before the encrypted root (and its
	# /lib/firmware) is available, and nouveau cannot load GSP firmware.
	# _mod aborts if olddefconfig silently promotes them to built in.
	_boot VT TTY UNIX98_PTYS FB_EFI FRAMEBUFFER_CONSOLE
	_y VT_HW_CONSOLE_BINDING FB DRM DRM_FBDEV_EMULATION DRM_SIMPLEDRM
	_y FRAMEBUFFER_CONSOLE_DETECT_PRIMARY
	_mod DRM_NOUVEAU DRM_AMDGPU
	_m DRM_VIRTIO_GPU

	# ---- CPU and board ------------------------------------------------------
	# amd_pstate=active on the cmdline selects EPP mode for the 9950X.
	_y X86_AMD_PLATFORM_DEVICE X86_AMD_PSTATE SENSORS_K10TEMP HWMON ACPI
	_m SENSORS_NCT6775 SENSORS_ASUS_EC
	_y PCI PCI_MSI PCIEPORTBUS PCIEAER PCIEASPM HOTPLUG_PCI HOTPLUG_PCI_PCIE
	_m USB4 TCG_TPM TCG_CRB

	# ---- Scheduler and power ------------------------------------------------
	_y PREEMPT_DYNAMIC PREEMPT
	_y SWAP HIBERNATION SUSPEND

	# ---- KVM and VFIO -------------------------------------------------------
	# vfio-pci is built in so vfio-pci.ids= claims the iGPU before amdgpu can
	# load. 1002:13c0 = Granite Ridge iGPU, 1002:1640 = its HDMI audio.
	_y VIRTUALIZATION IOMMU_SUPPORT AMD_IOMMU IRQ_REMAP IOMMUFD
	_y VFIO VFIO_PCI VFIO_PCI_VGA VFIO_IOMMU_TYPE1 VHOST_MENU
	_m KVM KVM_AMD VHOST_NET VSOCKETS VHOST_VSOCK
	_y TRANSPARENT_HUGEPAGE TRANSPARENT_HUGEPAGE_MADVISE HUGETLBFS KSM

	# ---- VirtIO guest drivers (so this kernel also boots in your test VMs) --
	_y VIRTIO_MENU VIRTIO_PCI VIRTIO_BLK SCSI_VIRTIO VIRTIO_NET VIRTIO_CONSOLE
	_y VIRTIO_BALLOON VIRTIO_INPUT
	_m VIRTIO_FS VIRTIO_VSOCKETS HW_RANDOM_VIRTIO NET_9P NET_9P_VIRTIO 9P_FS

	# ---- Network hardware ---------------------------------------------------
	# Gene: Intel I226-V 2.5GbE (igc) + Intel AX210 Wi-Fi/BT (iwlwifi, btusb).
	# Wireless is modular so regulatory.db and firmware load after root is
	# mounted. MT7921E is kept only as a spare; drop it once lspci confirms
	# the AX210.
	_y NET INET IPV6 PACKET UNIX NETDEVICES ETHERNET NET_VENDOR_INTEL
	_y WIRELESS WLAN WLAN_VENDOR_INTEL WLAN_VENDOR_MEDIATEK
	_m IGC CFG80211 MAC80211 IWLWIFI IWLMVM MT7921E RFKILL BT BT_HCIBTUSB

	# ---- VM and container networking (nftables) -----------------------------
	# Legacy iptables is left out: build net-firewall/iptables with nftables.
	_y NETFILTER NETFILTER_ADVANCED NF_TABLES_INET NF_TABLES_IPV4 NF_TABLES_IPV6
	_m NF_CONNTRACK NF_NAT NF_TABLES NFT_CT NFT_NAT NFT_MASQ NFT_REJECT NFT_COMPAT
	_m NFT_FIB_IPV4 NFT_FIB_IPV6
	_m NETFILTER_XTABLES NETFILTER_XT_TARGET_MASQUERADE NETFILTER_XT_MATCH_CONNTRACK
	_m NETFILTER_XT_MATCH_ADDRTYPE NETFILTER_XT_MATCH_COMMENT NETFILTER_XT_MATCH_CGROUP
	_m NETFILTER_XT_MARK BRIDGE BRIDGE_NETFILTER VETH MACVLAN MACVTAP
	_y TUN NET_SCHED NET_CLS_ACT
	_m NET_SCH_HTB NET_SCH_INGRESS NET_CLS_FW NET_CLS_U32 NET_ACT_CSUM NET_ACT_POLICE

	# ---- Containers ---------------------------------------------------------
	_y CGROUPS MEMCG BLK_CGROUP CGROUP_PIDS CGROUP_DEVICE CGROUP_FREEZER
	_y CGROUP_CPUACCT CGROUP_SCHED FAIR_GROUP_SCHED CFS_BANDWIDTH CPUSETS
	_y BPF_SYSCALL CGROUP_BPF KEYS POSIX_MQUEUE SECCOMP SECCOMP_FILTER
	_y NAMESPACES UTS_NS IPC_NS PID_NS NET_NS USER_NS CGROUP_NS
	# RT group scheduling stops PipeWire getting realtime priority in cgroups.
	_n RT_GROUP_SCHED

	# ---- Steam / Proton -----------------------------------------------------
	# ntsync (6.14+) gives Proton native Windows sync primitives.
	_y IA32_EMULATION BINFMT_MISC INPUT_MISC INPUT_JOYSTICK
	_y NEW_LEDS LEDS_CLASS
	_m NTSYNC INPUT_UINPUT INPUT_JOYDEV JOYSTICK_XPAD JOYSTICK_XPAD_FF

	# ---- Audio --------------------------------------------------------------
	# Onboard ALC4080 is a USB audio device; HDA here is for GPU HDMI/DP audio.
	_y SOUND SND SND_USB
	_m SND_USB_AUDIO SND_HDA_INTEL SND_HDA_CODEC_HDMI SND_HDA_CODEC_HDMI_NVIDIA
	_m SND_HDA_CODEC_HDMI_ATI

	# ---- STM32 / Arduino ----------------------------------------------------
	_m USB_ACM USB_SERIAL USB_SERIAL_FTDI_SIO USB_SERIAL_CP210X USB_SERIAL_CH341
	_m USB_SERIAL_PL2303

	# ---- I/O schedulers -----------------------------------------------------
	_m MQ_IOSCHED_KYBER IOSCHED_BFQ

	# ---- SELinux and hardening ----------------------------------------------
	# DEVELOP keeps "permissive" available: main.sh installs with
	# SELINUX=permissive, switch to enforcing only after relabeling works.
	# INIT_ON_FREE and PAGE_POISONING cost performance; drop them if it matters.
	_y AUDIT AUDITSYSCALL SECURITY SECURITY_NETWORK SECURITYFS SECURITY_SELINUX
	_y SECURITY_SELINUX_BOOTPARAM SECURITY_SELINUX_DEVELOP SECURITY_SELINUX_AVC_STATS
	_y DEFAULT_SECURITY_SELINUX
	_y SECURITY_YAMA SECURITY_LANDLOCK SECURITY_LOCKDOWN_LSM
	_y MITIGATION_PAGE_TABLE_ISOLATION MITIGATION_RETPOLINE MITIGATION_SSB
	# USE=cet in make.conf needs kernel support for userspace shadow stacks.
	_y X86_USER_SHADOW_STACK
	_y HARDENED_USERCOPY STACKPROTECTOR STACKPROTECTOR_STRONG RANDOMIZE_BASE
	_y PAGE_POISONING INIT_ON_ALLOC_DEFAULT_ON INIT_ON_FREE_DEFAULT_ON

	# ---- Embedded command line ----------------------------------------------
	# CMDLINE_OVERRIDE ignores the bootloader's parameters. The EFI stub reads
	# initrd= from this built-in string, so the fallback path BOOTX64.EFI works
	# with the pair written by /etc/kernel/postinst.d/99-usb-fallback.
	# Use forward slashes (the stub converts them). scripts/config strips
	# backslashes on a second run, which leaves the kernel without its initramfs.
	# resume= uses the swap UUID INSIDE cryptswap; ugrd's late_resume triggers
	# it after the GPG key unlocks the swap mapper.
	local initrd=/EFI/BOOT/ugrd.cpio
	local cmdline="root=UUID=${root_uuid} rootfstype=btrfs rootflags=subvol=activeroot"
	cmdline+=" rootdelay=5 rw loglevel=3 initrd=${initrd} iommu=pt"
	cmdline+=" resume=UUID=${swap_uuid} amd_pstate=active usbcore.autosuspend=-1"
	[[ $passthrough == yes ]] && cmdline+=" vfio-pci.ids=${vfio_ids}"

	# ---- Apply and verify ---------------------------------------------------
	einfo "Applying ${#KWANT[@]} kernel options"
	local s args=()
	for s in "${!KWANT[@]}"; do
		case ${KWANT[$s]} in
			y) args+=(--enable "$s") ;;
			m) args+=(--module "$s") ;;
			n) args+=(--disable "$s") ;;
		esac
	done
	args+=(--set-str CMDLINE "$cmdline")
	args+=(--set-str LSM "landlock,lockdown,yama,integrity,selinux,bpf")

	try ./scripts/config "${args[@]}"
	try make olddefconfig

	local got failed=0 missed=0
	for s in "${!KWANT[@]}"; do
		got=$(./scripts/config --state "$s")
		case ${KWANT[$s]}:$got in
			y:y | m:m | n:n | n:undef) continue ;;
			# Promotion to built in is fine, except where _mod forbids it.
			m:y) [[ -n ${KMOD[$s]:-} ]] || continue ;;
		esac
		if [[ -n ${KCRIT[$s]:-} || -n ${KMOD[$s]:-} ]]; then
			ewarn "BOOT CRITICAL: CONFIG_$s wanted ${KWANT[$s]}, got $got"
			failed=$((failed + 1))
		else
			ewarn "CONFIG_$s wanted ${KWANT[$s]}, got $got"
			missed=$((missed + 1))
		fi
	done

	((failed == 0)) || die "$failed boot-critical kernel options are missing"

	local state_cmdline
	state_cmdline=$(./scripts/config --state CMDLINE)
	[[ $state_cmdline == *"root=UUID=${root_uuid}"* ]] ||
		die "Embedded command line was not set"
	[[ $state_cmdline == *"initrd=${initrd}"* ]] ||
		die "Embedded initrd path missing from command line"
	[[ $state_cmdline == *"resume=UUID=${swap_uuid}"* ]] ||
		die "Embedded resume UUID missing from command line"
	if [[ $passthrough == yes ]]; then
		[[ $state_cmdline == *"vfio-pci.ids=${vfio_ids}"* ]] ||
			die "vfio-pci.ids missing from command line"
	fi

	einfo "Kernel config done ($missed non-critical options not applied)"
	einfo "Command line: $cmdline"
}

# =============================================================================
# After installing
#   - No /etc/modprobe.d/vfio.conf is needed. Delete an old one, especially if
#     it lists 1002:1681 (not the 9950X iGPU).
#   - main.sh's install_kernel defaults IGPU_PASSTHROUGH=no: the host keeps
#     the iGPU until you move the monitors to the RTX 3090's own outputs,
#     then set IGPU_PASSTHROUGH=yes (gentoo.conf or environment) and rebuild.
#   - kvm_amd nesting is on by default.
#   - Verify the iGPU IDs:  lspci -nn | grep -iE 'vga|display|audio'
#   - Verify nouveau:       dmesg | grep -iE 'nouveau|gsp'
#   - Verify pstate:        cat /sys/devices/system/cpu/amd_pstate/status
#   - Mesa: USE=vulkan, VIDEO_CARDS="nouveau nvk zink"
#     (OpenGL on the 3090 runs through Zink on NVK).
#   - Windows 11 TPM comes from app-crypt/swtpm, not a kernel option.
#   - Re-running kernel_script on an existing .config is safe: wanted options
#     are re-applied and re-verified; nothing else is reset.
# =============================================================================
