#!/usr/bin/env bash
set -euo pipefail

install -d -m 0755 /usr/local/lib/max-firstboot
install -m 0755 /opt/max-image-builder/files/max-firstboot.sh /usr/local/lib/max-firstboot/max-firstboot.sh
install -m 0644 /opt/max-image-builder/files/max-firstboot.service /etc/systemd/system/max-firstboot.service
systemctl enable max-firstboot.service
