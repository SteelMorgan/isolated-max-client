#!/usr/bin/env bash
set -euo pipefail

WORK_DIR="${WORK_DIR:-/work}"
SOURCE_IMAGE="${SOURCE_IMAGE:-}"
OUTPUT_NAME="${OUTPUT_NAME:-max-debian-base.vhdx}"
OUTPUT_DIR="${OUTPUT_DIR:-${WORK_DIR}/out}"
STAGING_DIR="${WORK_DIR}/staging"
PATCHED_QCOW="${STAGING_DIR}/max-debian-base.qcow2"
OUTPUT_VHDX="${OUTPUT_DIR}/${OUTPUT_NAME}"

if [[ -z "${SOURCE_IMAGE}" ]]; then
  echo "[ERROR] SOURCE_IMAGE is required."
  exit 1
fi

if [[ ! -f "${SOURCE_IMAGE}" ]]; then
  echo "[ERROR] SOURCE_IMAGE does not exist: ${SOURCE_IMAGE}"
  exit 1
fi

mkdir -p "${OUTPUT_DIR}" "${STAGING_DIR}"
rm -f "${PATCHED_QCOW}" "${OUTPUT_VHDX}"
cp -f "${SOURCE_IMAGE}" "${PATCHED_QCOW}"

export LIBGUESTFS_BACKEND=direct

echo "[INFO] Installing first-boot and base services into ${PATCHED_QCOW}"
virt-customize \
  -a "${PATCHED_QCOW}" \
  --install openssh-server,sudo,hyperv-daemons,ca-certificates,curl,nftables,locales,tzdata \
  --copy-in /opt/max-image-builder/files:/opt/max-image-builder-files \
  --run-command 'bash /opt/max-image-builder-files/configure-base.sh'

echo "[INFO] Converting patched QCOW2 to VHDX"
qemu-img convert -p -f qcow2 -O vhdx -o subformat=dynamic "${PATCHED_QCOW}" "${OUTPUT_VHDX}"

echo "[INFO] Build completed: ${OUTPUT_VHDX}"
