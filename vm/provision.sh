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
    libegl1 \
    gir1.2-gstreamer-1.0 \
    gstreamer1.0-pulseaudio \
    libpipewire-0.3-0t64 \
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
    pulseaudio \
    python3-lz4 \
    xclip \
    tzdata \
    xauth \
    xpra=6.3.2-r0-1 \
    xpra-audio=6.3.2-r0-1 \
    xpra-x11=6.3.2-r0-1 \
    max

# MAX bundles its own libsecret which can't talk to gnome-keyring via D-Bus.
# Remove it so the system libsecret-1-0 is used instead.
rm -f /usr/share/max/lib64/libsecret-1.so.0 /usr/share/max/lib64/libsecret-1.so.0.0.0 2>/dev/null || true

locale-gen C.UTF-8
update-locale LANG=C.UTF-8 LC_ALL=C.UTF-8
ln -sf /usr/share/zoneinfo/UTC /etc/localtime
dpkg-reconfigure -f noninteractive tzdata

# The seed image creates user 'seed' during autoinstall.
# Provisioning runs as seed via SSH, no extra user needed.

install -d -m 0755 /etc/max-box
install -d -m 0755 /usr/local/lib/max-box
install -d -m 0750 /var/log/max-box

install -m 0755 "${SCRIPT_DIR}/start-max-box.sh" /usr/local/lib/max-box/start-max-box.sh
install -m 0644 "${SCRIPT_DIR}/max-box.service" /etc/systemd/system/max-box.service

# Openbox config: maximize all windows without decorations so MAX fills the xpra desktop
install -d -m 0755 -o seed -g seed /home/seed/.config/openbox
cat > /home/seed/.config/openbox/rc.xml <<'OBEOF'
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
chown seed:seed /home/seed/.config/openbox/rc.xml

# Disable competing gnome-keyring instances and the GUI password prompter.
# Our start-max-box.sh manages keyring unlock explicitly; systemd user
# services and XDG autostart would start a second locked daemon.
rm -f /etc/xdg/autostart/gnome-keyring-secrets.desktop \
      /etc/xdg/autostart/gnome-keyring-ssh.desktop \
      /etc/xdg/autostart/gnome-keyring-pkcs11.desktop 2>/dev/null || true
for f in org.gnome.keyring.SystemPrompter.service org.gnome.keyring.PrivatePrompter.service; do
    [ -f "/usr/share/dbus-1/services/$f" ] && mv "/usr/share/dbus-1/services/$f" "/usr/share/dbus-1/services/${f}.disabled"
done
# Disable the prompter binary itself — D-Bus activation can bypass renamed service files
[ -f /usr/libexec/gcr-prompter ] && mv /usr/libexec/gcr-prompter /usr/libexec/gcr-prompter.disabled
# Mask systemd user services (they auto-activate on the user bus)
install -d -m 0755 /home/seed/.config/systemd/user
ln -sf /dev/null /home/seed/.config/systemd/user/gnome-keyring-daemon.service
ln -sf /dev/null /home/seed/.config/systemd/user/gnome-keyring-daemon.socket
chown -R seed:seed /home/seed/.config/systemd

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

# Enable linger for seed user — keeps /run/user/1000/ alive permanently.
# Without this, logind destroys the runtime dir when SSH sessions end,
# which kills xpra's PulseAudio socket and session directory.
loginctl enable-linger seed

# Disable xpra's built-in server/proxy — it grabs port 14500 before max-box.service
systemctl disable --now xpra-server.service xpra-server.socket 2>/dev/null || true
systemctl mask xpra-server.service xpra-server.socket

# Patch xpra keyboard helper: always include Latin (us) layout alongside the
# client's layout so that Ctrl+C / Ctrl+V shortcuts work regardless of the
# active input language on the Windows host.
# The client layout stays first (primary for typing), us is appended as
# secondary so Qt can resolve Latin keysyms for shortcuts.
# grp:alt_shift_toggle lets the user switch layouts inside the VM.
XKBHELPER='/usr/lib/python3/dist-packages/xpra/x11/xkbhelper.py'
if grep -q 'def safe_setxkbmap' "$XKBHELPER" && ! grep -q 'Ensure Latin layout' "$XKBHELPER"; then
    python3 -c "
p = '$XKBHELPER'
old = 'def safe_setxkbmap(rules: str, model: str, layout: str, variant: str, options: str):\n    # (we execute the options separately in case that fails..)'
new = '''def safe_setxkbmap(rules: str, model: str, layout: str, variant: str, options: str):
    # Ensure Latin layout is available for keyboard shortcuts (Ctrl+C etc)
    if layout and \"us\" not in layout.split(\",\"):
        layout = layout + \",us\"
        variant = (variant + \",\") if variant else \",\"
        if \"grp:\" not in (options or \"\"):
            options = (options + \",grp:alt_shift_toggle\") if options else \"grp:alt_shift_toggle\"
    # (we execute the options separately in case that fails..)'''
t = open(p).read()
assert old in t, 'xkbhelper patch target not found'
open(p,'w').write(t.replace(old, new))
"
    echo "Patched xpra xkbhelper for Latin shortcut support."
fi

# Mask systemd user PulseAudio — xpra manages its own PA instance for audio forwarding.
# The system PA conflicts (steals the socket) and breaks xpra's audio pipeline.
install -d -m 0755 /home/seed/.config/systemd/user
ln -sf /dev/null /home/seed/.config/systemd/user/pulseaudio.service
ln -sf /dev/null /home/seed/.config/systemd/user/pulseaudio.socket
chown -R seed:seed /home/seed/.config/systemd

systemctl daemon-reload
systemctl enable max-box.service

echo "Provisioning complete."
echo "Next:"
echo "  1. Edit /etc/max-box/max-box.env"
echo "  2. Start: systemctl enable --now max-box.service"
