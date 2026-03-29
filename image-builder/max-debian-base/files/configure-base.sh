#!/usr/bin/env bash
set -euo pipefail

install -d -m 0755 /usr/local/lib/max-firstboot
install -m 0755 /opt/max-image-builder-files/max-firstboot.sh /usr/local/lib/max-firstboot/max-firstboot.sh
install -m 0644 /opt/max-image-builder-files/max-firstboot.service /etc/systemd/system/max-firstboot.service

install -d -m 0755 /etc/systemd/network
cat >/etc/systemd/network/20-wired.network <<'EOF'
[Match]
Name=en* eth*

[Network]
DHCP=yes
EOF

install -d -m 0755 /etc/ssh/sshd_config.d
cat >/etc/ssh/sshd_config.d/10-max-base.conf <<'EOF'
PermitRootLogin no
PasswordAuthentication no
KbdInteractiveAuthentication no
ChallengeResponseAuthentication no
PubkeyAuthentication yes
AddressFamily inet
EOF

if command -v locale-gen >/dev/null 2>&1; then
  locale-gen C.UTF-8 || true
fi

ln -sf /usr/share/zoneinfo/UTC /etc/localtime || true
echo 'UTC' >/etc/timezone || true

touch /etc/cloud/cloud-init.disabled || true
systemctl disable cloud-init cloud-config cloud-final cloud-init-local 2>/dev/null || true
systemctl enable systemd-networkd ssh max-firstboot.service || true

rm -f /etc/ssh/ssh_host_* || true
truncate -s 0 /etc/machine-id || true
rm -f /var/lib/dbus/machine-id || true

echo 'max-box' >/etc/hostname || true
