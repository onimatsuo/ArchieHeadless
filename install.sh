#!/usr/bin/env bash
# ArchieHeadless - automated headless Arch Linux install with SSH, Docker and Docker Compose.
# Designed for Proxmox (KVM/QEMU) virtual machines, not bare metal.
# Run as root from the Arch ISO live environment. WIPES the target disk.
#
#   curl -fsSL https://raw.githubusercontent.com/<user>/ArchieHeadless/main/install.sh | bash
#
# Everything lives inside main() so the whole script is parsed before it runs;
# that lets us safely re-point stdin at the terminal when piped from curl.

main() {
  set -euo pipefail

  # Prompts must come from the terminal, not the piped script
  if [[ ! -t 0 ]]; then
    [[ -r /dev/tty ]] || { echo "ERROR: no terminal available for prompts." >&2; exit 1; }
    exec < /dev/tty
  fi

  # Optional config file (path as $1, or ./config.env) to pre-seed answers
  local TARGET_DISK="" HOSTNAME="" USERNAME="" USER_PASSWORD="" ROOT_PASSWORD=""
  local ALLOW_ROOT_SSH="no" LAN_INTERFACE="" STATIC_IP_CIDR="" GATEWAY=""
  local DNS_SERVERS="1.1.1.1 9.9.9.9" TIMEZONE="America/Halifax" LOCALE="en_CA.UTF-8"
  local KEYMAP="us" SWAP_SIZE_GIB="4" EXTRA_PACKAGES="" ASSUME_YES="no"
  local cfg="${1:-./config.env}"
  # shellcheck disable=SC1090
  [[ -f "${cfg}" ]] && source "${cfg}"

  die() { echo "ERROR: $*" >&2; exit 1; }

  [[ ${EUID} -eq 0 ]] || die "Run as root."
  local c
  for c in sgdisk mkfs.fat mkfs.ext4 pacstrap genfstab arch-chroot lsblk ip; do
    command -v "$c" >/dev/null || die "Missing command: $c (run from the Arch ISO)"
  done
  local UEFI=0
  [[ -d /sys/firmware/efi/efivars ]] && UEFI=1

  ask() { # var prompt [default]
    local var="$1" prompt="$2" def="${3:-${!1:-}}" ans=""
    if [[ -n "$def" ]]; then
      read -r -p "${prompt} [${def}]: " ans; ans="${ans:-$def}"
    else
      while [[ -z "$ans" ]]; do read -r -p "${prompt}: " ans; done
    fi
    printf -v "$var" '%s' "$ans"
  }

  ask_password() { # var prompt
    local var="$1" a b
    [[ -n "${!var}" ]] && return 0
    while true; do
      read -r -s -p "$2: " a; echo
      read -r -s -p "Confirm: " b; echo
      [[ -n "$a" && "$a" == "$b" ]] || { echo "Empty or mismatched, try again."; continue; }
      [[ "$a" != *:* ]] || { echo "Password cannot contain ':'."; continue; }
      printf -v "$var" '%s' "$a"; return 0
    done
  }

  echo "=== ArchieHeadless installer ($([[ $UEFI == 1 ]] && echo UEFI || echo BIOS)) ==="

  # Network is needed for pacstrap
  ping -c1 -W3 archlinux.org >/dev/null 2>&1 || die "No internet connectivity from the live ISO."

  # Disk
  if [[ -z "${TARGET_DISK}" ]]; then
    lsblk -dpno NAME,SIZE,MODEL,TRAN -e 7,11
    ask TARGET_DISK "Target disk (WILL BE WIPED), e.g. /dev/sda"
  fi
  [[ -b "${TARGET_DISK}" ]] || die "${TARGET_DISK} is not a block device."

  # Identity
  ask HOSTNAME "Hostname"
  [[ "${HOSTNAME}" =~ ^[a-zA-Z0-9]([a-zA-Z0-9-]{0,61}[a-zA-Z0-9])?$ ]] || die "Invalid hostname."
  ask USERNAME "Username"
  [[ "${USERNAME}" =~ ^[a-z_][a-z0-9_-]{0,31}$ ]] || die "Invalid username."
  [[ "${USERNAME}" != "root" ]] || die "Choose a non-root username."
  ask_password USER_PASSWORD "Password for ${USERNAME}"
  ask_password ROOT_PASSWORD "Password for root"
  ask ALLOW_ROOT_SSH "Allow root SSH login with password? (yes/no)" "${ALLOW_ROOT_SSH}"

  # Network
  if [[ -z "${LAN_INTERFACE}" ]]; then
    ip -brief link | grep -v '^lo' || true
    local first_if
    first_if="$(ip -brief link | awk '$1!="lo"{print $1; exit}')"
    ask LAN_INTERFACE "Network interface" "${first_if}"
  fi
  ip link show "${LAN_INTERFACE}" >/dev/null 2>&1 || die "No such interface: ${LAN_INTERFACE}"
  ask STATIC_IP_CIDR "Static IP with prefix (e.g. 192.168.1.50/24)"
  [[ "${STATIC_IP_CIDR}" =~ ^([0-9]{1,3}\.){3}[0-9]{1,3}/[0-9]{1,2}$ ]] || die "Invalid IP/CIDR."
  ask GATEWAY "Gateway (e.g. 192.168.1.1)"
  ask DNS_SERVERS "DNS servers (space separated)"

  echo
  echo "Disk:      ${TARGET_DISK} (ALL DATA WILL BE DESTROYED)"
  echo "Hostname:  ${HOSTNAME}"
  echo "User:      ${USERNAME} (sudo, docker); root SSH: ${ALLOW_ROOT_SSH}"
  echo "Network:   ${LAN_INTERFACE} ${STATIC_IP_CIDR} gw ${GATEWAY} dns ${DNS_SERVERS}"
  if [[ "${ASSUME_YES}" != "yes" ]]; then
    local go
    read -r -p "Type 'yes' to proceed: " go
    [[ "${go}" == "yes" ]] || die "Aborted."
  fi

  # Partition
  part() { [[ "${TARGET_DISK}" =~ [0-9]$ ]] && echo "${TARGET_DISK}p$1" || echo "${TARGET_DISK}$1"; }
  umount -R /mnt 2>/dev/null || true
  swapoff -a 2>/dev/null || true
  sgdisk --zap-all "${TARGET_DISK}"
  if [[ $UEFI == 1 ]]; then
    sgdisk -n1:0:+1G -t1:ef00 -c1:ESP "${TARGET_DISK}"
  else
    sgdisk -n1:0:+1M -t1:ef02 -c1:biosboot "${TARGET_DISK}"
  fi
  local n=2 SWAP_PART=""
  if [[ "${SWAP_SIZE_GIB}" != "0" ]]; then
    sgdisk -n${n}:0:+${SWAP_SIZE_GIB}G -t${n}:8200 -c${n}:swap "${TARGET_DISK}"
    SWAP_PART="$(part $n)"; n=$((n+1))
  fi
  sgdisk -n${n}:0:0 -t${n}:8300 -c${n}:root "${TARGET_DISK}"
  local ROOT_PART ESP_PART
  ROOT_PART="$(part $n)"; ESP_PART="$(part 1)"
  partprobe "${TARGET_DISK}" 2>/dev/null || true
  udevadm settle 2>/dev/null || sleep 2

  mkfs.ext4 -F -L root "${ROOT_PART}"
  if [[ -n "${SWAP_PART}" ]]; then mkswap "${SWAP_PART}"; swapon "${SWAP_PART}"; fi
  mount "${ROOT_PART}" /mnt
  if [[ $UEFI == 1 ]]; then
    mkfs.fat -F32 "${ESP_PART}"
    mount --mkdir "${ESP_PART}" /mnt/boot
  fi

  # Base system
  timedatectl set-ntp true || true
  # VM guest: no microcode or hardware firmware needed
  local BOOT_PKGS=""
  [[ $UEFI == 1 ]] || BOOT_PKGS="grub"
  # shellcheck disable=SC2086
  pacstrap -K /mnt base linux ${BOOT_PKGS} \
    qemu-guest-agent fail2ban sudo openssh nano vim git curl wget htop man-db \
    docker docker-compose docker-buildx \
    ${EXTRA_PACKAGES}
  genfstab -U /mnt >> /mnt/etc/fstab

  # Static network via systemd-networkd
  {
    printf '[Match]\nName=%s\n\n[Network]\nAddress=%s\nGateway=%s\n' \
      "${LAN_INTERFACE}" "${STATIC_IP_CIDR}" "${GATEWAY}"
    local d
    for d in ${DNS_SERVERS}; do echo "DNS=${d}"; done
  } > /mnt/etc/systemd/network/10-static.network

  echo "${HOSTNAME}" > /mnt/etc/hostname
  printf '127.0.0.1 localhost\n::1 localhost\n127.0.1.1 %s\n' "${HOSTNAME}" > /mnt/etc/hosts
  echo "KEYMAP=${KEYMAP}" > /mnt/etc/vconsole.conf
  echo "LANG=${LOCALE}" > /mnt/etc/locale.conf
  sed -i "s/^#\(${LOCALE//./\\.} \)/\1/" /mnt/etc/locale.gen

  # Docker: log rotation so containers can't fill the disk
  mkdir -p /mnt/etc/docker
  cat > /mnt/etc/docker/daemon.json <<'EOF'
{
  "log-driver": "json-file",
  "log-opts": { "max-size": "10m", "max-file": "3" }
}
EOF

  # SSH
  mkdir -p /mnt/etc/ssh/sshd_config.d
  local PRL="no"
  case "${ALLOW_ROOT_SSH}" in yes|y|Y) PRL="yes" ;; esac
  printf 'PermitRootLogin %s\nPasswordAuthentication yes\n' "${PRL}" \
    > /mnt/etc/ssh/sshd_config.d/10-archieheadless.conf

  # fail2ban: ban an IP after 5 failed SSH logins (Arch logs to the journal)
  mkdir -p /mnt/etc/fail2ban/jail.d
  printf '[sshd]\nenabled  = true\nbackend  = systemd\nmaxretry = 5\n' \
    > /mnt/etc/fail2ban/jail.d/sshd.local

  # Passwords go through a root-only file, never argv
  (umask 077; printf 'root:%s\n%s:%s\n' "${ROOT_PASSWORD}" "${USERNAME}" "${USER_PASSWORD}" \
    > /mnt/root/.archie-secrets)

  arch-chroot /mnt /usr/bin/env \
    TZ_NAME="${TIMEZONE}" USERNAME="${USERNAME}" UEFI="${UEFI}" \
    TARGET_DISK="${TARGET_DISK}" ROOT_PART="${ROOT_PART}"\
    bash -euo pipefail <<'CHROOT'
ln -sf "/usr/share/zoneinfo/${TZ_NAME}" /etc/localtime
hwclock --systohc || true
locale-gen
useradd -m -G wheel,docker -s /bin/bash "${USERNAME}"
chpasswd < /root/.archie-secrets
shred -u /root/.archie-secrets
echo '%wheel ALL=(ALL:ALL) ALL' > /etc/sudoers.d/10-wheel
chmod 440 /etc/sudoers.d/10-wheel

ln -sf /run/systemd/resolve/stub-resolv.conf /etc/resolv.conf
systemctl enable systemd-networkd systemd-resolved systemd-timesyncd sshd docker qemu-guest-agent fail2ban

if [[ "${UEFI}" == 1 ]]; then
  bootctl install
  PARTUUID="$(blkid -s PARTUUID -o value "${ROOT_PART}")"
  printf 'default arch.conf\ntimeout 3\neditor no\n' > /boot/loader/loader.conf
  {
    echo "title   Arch Linux"
    echo "linux   /vmlinuz-linux"
    echo "initrd  /initramfs-linux.img"
    echo "options root=PARTUUID=${PARTUUID} rw"
  } > /boot/loader/entries/arch.conf
else
  grub-install --target=i386-pc "${TARGET_DISK}"
  grub-mkconfig -o /boot/grub/grub.cfg
fi
CHROOT

  sync
  umount -R /mnt
  echo
  echo "Done. Remove the install media and reboot."
  echo "Then: ssh ${USERNAME}@${STATIC_IP_CIDR%/*}"
}

main "$@"
