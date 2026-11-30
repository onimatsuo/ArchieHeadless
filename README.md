# ArchieHeadless

Automated headless Arch Linux installer with SSH, Docker and Docker Compose.

## Quick start

Intended for **Proxmox VMs** (not bare metal). Create a VM, attach the official Arch ISO, boot it (OVMF/UEFI or SeaBIOS both work), make sure it has internet, then:

```bash
curl -fsSL https://raw.githubusercontent.com/onimatsuo/ArchieHeadless/main/install.sh | bash
```

You are prompted for target disk, hostname, username, user and root
passwords, root SSH on/off, network interface, static IP/CIDR, gateway and DNS.
A summary and `yes` confirmation come before anything is wiped.

To pre-seed answers, download `config.env.example` as `config.env`, edit it,
and run `bash install.sh config.env`.

## Proxmox notes

- Disk is usually `/dev/sda` (SCSI) or `/dev/vda` (VirtIO); NIC is usually `ens18`.
- Use a VirtIO NIC bridged to your LAN so the static IP is reachable.
- After install, detach the ISO before rebooting.

## What you get

- ESP + systemd-boot (UEFI) or BIOS boot + GRUB, optional swap, ext4 root
- Static IP via systemd-networkd + systemd-resolved
- `openssh` enabled; password auth on; root SSH off unless you opt in
- `fail2ban` bans an IP after 5 failed SSH logins (default 10 min ban)
- User in `wheel` (sudo) and `docker` groups
- `qemu-guest-agent` enabled (turn on **Options > QEMU Guest Agent** in Proxmox)
- `docker`, `docker-compose`, `docker-buildx` enabled at boot, with log rotation

After reboot: `ssh user@ip`, then `docker compose version`.

**Warning:** the target disk is wiped. Docker group membership is root-equivalent.
Read the script before piping it to bash.
