#!/usr/bin/env bash
set -euo pipefail

# Install firstboot service
install -d -m 0755 /usr/local/lib/max-firstboot
install -m 0755 /root/max-installer/max-firstboot.sh /usr/local/lib/max-firstboot/max-firstboot.sh
install -m 0644 /root/max-installer/max-firstboot.service /etc/systemd/system/max-firstboot.service

# SSH hardening
install -d -m 0755 /etc/ssh/sshd_config.d
cat >/etc/ssh/sshd_config.d/10-max-base.conf <<'EOF'
PermitRootLogin no
PasswordAuthentication no
KbdInteractiveAuthentication no
ChallengeResponseAuthentication no
PubkeyAuthentication yes
AddressFamily inet
EOF

# Fallback network config for systemd-networkd (DHCP on all wired NICs).
# Firstboot will replace this with more specific configs.
install -d -m 0755 /etc/systemd/network
cat >/etc/systemd/network/20-wired.network <<'EOF'
[Match]
Name=en* eth* enx*

[Network]
DHCP=yes
IPv6AcceptRA=no
LinkLocalAddressing=ipv4
EOF

# Remove netplan configs — they contain build-VM MACs that won't match
# the production VM. We use systemd-networkd configs directly instead.
rm -f /etc/netplan/*.yaml /etc/netplan/*.yml 2>/dev/null || true

# Disable cloud-init — not needed after install, can interfere with
# systemd-networkd network configs on subsequent boots.
touch /etc/cloud/cloud-init.disabled

# Locale and timezone
if command -v locale-gen >/dev/null 2>&1; then
  locale-gen C.UTF-8 || true
fi
ln -sf /usr/share/zoneinfo/UTC /etc/localtime || true
echo 'UTC' >/etc/timezone || true

# Ensure console login works (autoinstall may lock the password).
# SSH password auth is disabled by sshd_config above.
# chpasswd and usermod may fail in curtin chroot — fall back to sed on shadow.
echo 'max:max' | chpasswd 2>/dev/null \
  || usermod -p '$6$maxbox$Nk8E4VVS.zaBManzGgmIXP7RkVLrJEmHjiwyNXTLIUTcXm44rflzfUC.HTx9OuG0S.svOLHFEbYN7FUjjGIB060' max 2>/dev/null \
  || sed -i 's|^max:[^:]*:|max:$6$maxbox$Nk8E4VVS.zaBManzGgmIXP7RkVLrJEmHjiwyNXTLIUTcXm44rflzfUC.HTx9OuG0S.svOLHFEbYN7FUjjGIB060:|' /etc/shadow \
  || true

# Enable services — systemctl enable may fail in curtin chroot,
# so create symlinks manually as fallback.
systemctl enable max-firstboot.service 2>/dev/null || true
systemctl enable systemd-networkd 2>/dev/null || true
systemctl enable systemd-resolved 2>/dev/null || true
systemctl enable ssh 2>/dev/null || true

# Manual symlinks in case systemctl enable failed in chroot
mkdir -p /etc/systemd/system/multi-user.target.wants
for svc in max-firstboot.service systemd-networkd.service systemd-resolved.service ssh.service; do
  src="/lib/systemd/system/$svc"
  dst="/etc/systemd/system/multi-user.target.wants/$svc"
  [ -f "$src" ] && [ ! -e "$dst" ] && ln -sf "$src" "$dst"
done

for unit in hv-kvp-daemon.service hv-fcopy-daemon.service hv-vss-daemon.service; do
  systemctl enable "$unit" || true
done

# Prepare image for cloning: remove host-specific state
rm -f /etc/ssh/ssh_host_* || true
truncate -s 0 /etc/machine-id || true
rm -f /var/lib/dbus/machine-id || true

echo 'max-box' >/etc/hostname || true
