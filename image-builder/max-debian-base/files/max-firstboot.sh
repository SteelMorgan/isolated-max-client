#!/usr/bin/env bash
set -euo pipefail

CONFIG_LABEL="${MAXCFG_LABEL:-MAXCFG}"
CONFIG_MOUNT="/run/max-firstboot-config"
STATE_FILE="/var/lib/max-firstboot.done"
ENV_FILE="${CONFIG_MOUNT}/firstboot.env"
KEY_FILE="${CONFIG_MOUNT}/authorized_keys"

LOG_TAG="[max-firstboot]"
log() { echo "${LOG_TAG} $*"; }

if [[ -f "${STATE_FILE}" ]]; then
  log "already completed, skipping"
  exit 0
fi

log "starting first-boot configuration"
mkdir -p "${CONFIG_MOUNT}" /etc/max-box /etc/systemd/network

log "looking for config disk with label ${CONFIG_LABEL}"
DEVICE="$(blkid -L "${CONFIG_LABEL}" || true)"
if [[ -z "${DEVICE}" ]]; then
  log "config disk ${CONFIG_LABEL} not found, listing available disks:"
  lsblk -o NAME,SIZE,TYPE,FSTYPE,LABEL 2>/dev/null || true
  blkid 2>/dev/null || true
  exit 0
fi
log "found config disk at ${DEVICE}"

log "mounting ${DEVICE} at ${CONFIG_MOUNT}"
mount -o ro "${DEVICE}" "${CONFIG_MOUNT}"
log "mount successful, contents:"
ls -la "${CONFIG_MOUNT}/" 2>/dev/null || true

cleanup_config_disk() {
  umount "${CONFIG_MOUNT}" >/dev/null 2>&1 || true
}
trap cleanup_config_disk EXIT

if [[ -f "${ENV_FILE}" ]]; then
  # shellcheck disable=SC1090
  source "${ENV_FILE}"
fi

TARGET_USER="${MAX_ADMIN_USER:-max}"
TARGET_HOSTNAME="${MAX_HOSTNAME:-max-box}"
TARGET_NETWORK_MODE="${MAX_NETWORK_MODE:-learn}"
MGMT_IP="${MAX_MGMT_IP:-192.168.251.2}"
MGMT_PREFIX="${MAX_MGMT_PREFIX:-24}"
MGMT_MAC="${MAX_MGMT_MAC:-}"

log "configuring hostname=${TARGET_HOSTNAME} user=${TARGET_USER} mode=${TARGET_NETWORK_MODE} mgmt=${MGMT_IP}/${MGMT_PREFIX} mac=${MGMT_MAC}"
hostnamectl set-hostname "${TARGET_HOSTNAME}" || true

if ! id -u "${TARGET_USER}" >/dev/null 2>&1; then
  useradd -m -s /bin/bash "${TARGET_USER}"
fi
if getent group sudo >/dev/null 2>&1; then
  usermod -aG sudo "${TARGET_USER}" || true
fi

mkdir -p "/home/${TARGET_USER}/.ssh"
chmod 700 "/home/${TARGET_USER}/.ssh"

if [[ -f "${KEY_FILE}" ]]; then
  install -m 0600 "${KEY_FILE}" "/home/${TARGET_USER}/.ssh/authorized_keys"
  chown -R "${TARGET_USER}:${TARGET_USER}" "/home/${TARGET_USER}/.ssh"
fi

if [[ -f "${CONFIG_MOUNT}/xpra-password.txt" ]]; then
  install -m 0600 "${CONFIG_MOUNT}/xpra-password.txt" /etc/max-box/xpra-password.txt
fi

rm -f /etc/systemd/network/20-wired.network /etc/systemd/network/10-max-mgmt.network /etc/systemd/network/30-max-lan.network /etc/systemd/network/30-max-mgmt.network || true

# Mgmt config at priority 10 — processed first, claims the mgmt NIC by MAC.
# Remaining NICs fall through to the LAN config at priority 30.
if [ -n "${MGMT_MAC}" ]; then
  cat >/etc/systemd/network/10-max-mgmt.network <<EOF
[Match]
MACAddress=${MGMT_MAC}

[Network]
Address=${MGMT_IP}/${MGMT_PREFIX}
LinkLocalAddressing=no
IPv6AcceptRA=no
EOF
fi

cat >/etc/systemd/network/30-max-lan.network <<'EOF'
[Match]
Name=en* eth* enx*

[Network]
DHCP=yes
IPv6AcceptRA=no
LinkLocalAddressing=ipv4
EOF

cat >/etc/max-box/firstboot.env <<EOF
MAX_ADMIN_USER=${TARGET_USER}
MAX_HOSTNAME=${TARGET_HOSTNAME}
MAX_NETWORK_MODE=${TARGET_NETWORK_MODE}
MAX_MGMT_IP=${MGMT_IP}
MAX_MGMT_PREFIX=${MGMT_PREFIX}
MAX_MGMT_MAC=${MGMT_MAC}
EOF
chmod 600 /etc/max-box/firstboot.env

log "generating SSH host keys"
ssh-keygen -A || true

log "restarting network services"
systemctl enable ssh || true
systemctl restart ssh || true
systemctl enable systemd-networkd || true
systemctl restart systemd-networkd || true
systemctl enable systemd-resolved || true
systemctl restart systemd-resolved || true

log "network interfaces after restart:"
ip addr show 2>/dev/null || true

install -d -m 0755 /var/lib
printf 'done\n' > "${STATE_FILE}"
log "first-boot configuration complete"
