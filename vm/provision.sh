#!/usr/bin/env bash
set -euo pipefail

if [[ "${EUID}" -ne 0 ]]; then
    echo "Run as root." >&2
    exit 1
fi

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"

export DEBIAN_FRONTEND=noninteractive

hostnamectl set-hostname max-box

# Add MAX repo (idempotent)
mkdir -p /etc/apt/keyrings
if [[ ! -f /etc/apt/keyrings/max.gpg ]]; then
    curl -fsSL https://download.max.ru/linux/deb/public.asc \
        | gpg --dearmor -o /etc/apt/keyrings/max.gpg
fi

MAX_REPO='deb [signed-by=/etc/apt/keyrings/max.gpg] https://download.max.ru/linux/deb stable main'
MAX_LIST='/etc/apt/sources.list.d/max.list'
if [[ ! -f "$MAX_LIST" ]] || ! grep -qF "$MAX_REPO" "$MAX_LIST"; then
    printf '%s\n' "$MAX_REPO" > "$MAX_LIST"
fi

# Add xpra.org repo (Ubuntu ships v3.x which is incompatible with Windows client v6.x)
if [[ ! -f /usr/share/keyrings/xpra.asc ]]; then
    curl -fsSL https://xpra.org/xpra.asc -o /usr/share/keyrings/xpra.asc
fi
XPRA_REPO='deb [signed-by=/usr/share/keyrings/xpra.asc] https://xpra.org/ noble main'
XPRA_LIST='/etc/apt/sources.list.d/xpra.list'
if [[ ! -f "$XPRA_LIST" ]] || ! grep -qF "$XPRA_REPO" "$XPRA_LIST"; then
    printf '%s\n' "$XPRA_REPO" > "$XPRA_LIST"
fi

apt-get update
apt-get install -y --no-install-recommends \
    ca-certificates \
    curl \
    dbus-x11 \
    fonts-dejavu-core \
    gnome-keyring \
    gnupg \
    libasound2t64 \
    libopengl0 \
    libpulse0 \
    libsecret-1-0 \
    libxcb-cursor0 \
    libxcb-icccm4 \
    libxcb-image0 \
    libxcb-keysyms1 \
    libxcb-render-util0 \
    libxcb-shape0 \
    libxcb-xkb1 \
    libxkbcommon-x11-0 \
    linux-tools-virtual \
    linux-cloud-tools-virtual \
    locales \
    nftables \
    openbox \
    openssh-server \
    python3-lz4 \
    tzdata \
    xauth \
    xpra \
    max

# MAX bundles its own libsecret which can't talk to gnome-keyring via D-Bus.
# Remove it so the system libsecret-1-0 is used instead.
rm -f /usr/share/max/lib64/libsecret-1.so.0 /usr/share/max/lib64/libsecret-1.so.0.0.0 2>/dev/null || true

locale-gen C.UTF-8
update-locale LANG=C.UTF-8 LC_ALL=C.UTF-8
ln -sf /usr/share/zoneinfo/UTC /etc/localtime
dpkg-reconfigure -f noninteractive tzdata

if ! id -u max >/dev/null 2>&1; then
    useradd --create-home --shell /bin/bash max
fi

install -d -m 0755 /etc/max-box
install -d -m 0755 /usr/local/lib/max-box
install -d -m 0750 /var/log/max-box

install -m 0755 "${SCRIPT_DIR}/start-max-box.sh" /usr/local/lib/max-box/start-max-box.sh
install -m 0644 "${SCRIPT_DIR}/max-box.service" /etc/systemd/system/max-box.service

# Openbox config: maximize all windows without decorations so MAX fills the xpra desktop
install -d -m 0755 -o max -g max /home/max/.config/openbox
cat > /home/max/.config/openbox/rc.xml <<'OBEOF'
<?xml version="1.0" encoding="UTF-8"?>
<openbox_config xmlns="http://openbox.org/3.4/rc">
  <applications>
    <application class="*" type="normal">
      <maximized>yes</maximized>
      <decor>no</decor>
    </application>
  </applications>
</openbox_config>
OBEOF
chown max:max /home/max/.config/openbox/rc.xml

if [[ ! -f /etc/max-box/max-box.env ]]; then
    install -m 0600 "${SCRIPT_DIR}/max-box.env.example" /etc/max-box/max-box.env
fi

SYSCTL_CONF='/etc/sysctl.d/60-max-box.conf'
if [[ ! -f "$SYSCTL_CONF" ]]; then
    cat >"$SYSCTL_CONF" <<'EOF'
net.ipv6.conf.all.disable_ipv6 = 1
net.ipv6.conf.default.disable_ipv6 = 1
net.ipv6.conf.lo.disable_ipv6 = 1
EOF
fi
sysctl --system >/dev/null

SSH_CONF='/etc/ssh/sshd_config.d/10-max-box.conf'
install -d -m 0755 /etc/ssh/sshd_config.d
if [[ ! -f "$SSH_CONF" ]]; then
    cat >"$SSH_CONF" <<'EOF'
PermitRootLogin no
PasswordAuthentication no
KbdInteractiveAuthentication no
ChallengeResponseAuthentication no
PubkeyAuthentication yes
AllowAgentForwarding no
X11Forwarding no
PermitTunnel no
GatewayPorts no
AllowTcpForwarding no
AllowStreamLocalForwarding no
AddressFamily inet
EOF
fi
systemctl enable ssh
systemctl restart ssh

systemctl daemon-reload
systemctl enable max-box.service

echo "Provisioning complete."
echo "Next:"
echo "  1. Edit /etc/max-box/max-box.env"
echo "  2. Start: systemctl enable --now max-box.service"
