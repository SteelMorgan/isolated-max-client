#cloud-config
users:
  - default
  - name: ${AdminUser}
    gecos: MAX VM Admin
    groups: sudo
    shell: /bin/bash
    sudo: ALL=(ALL) NOPASSWD:ALL
    ssh_authorized_keys:
      - ${SshPublicKey}

package_update: true
packages:
  - hyperv-daemons
  - openssh-server
  - curl
  - ca-certificates

write_files:
  - path: /etc/hostname
    content: |
      max-box
  - path: /etc/ssh/sshd_config.d/10-max-box.conf
    permissions: "0644"
    content: |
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
  - path: /etc/sysctl.d/60-max-box.conf
    permissions: "0644"
    content: |
      net.ipv6.conf.all.disable_ipv6 = 1
      net.ipv6.conf.default.disable_ipv6 = 1
      net.ipv6.conf.lo.disable_ipv6 = 1

runcmd:
  - hostnamectl set-hostname max-box
  - timedatectl set-timezone UTC
  - localectl set-locale LANG=C.UTF-8
  - sysctl --system
  - systemctl enable ssh
  - systemctl restart ssh
