d-i debian-installer/locale string en_US.UTF-8
d-i keyboard-configuration/xkb-keymap select us

d-i netcfg/enable boolean false
d-i netcfg/choose_interface select auto
d-i netcfg/get_hostname string __HOSTNAME__
d-i netcfg/get_domain string local

d-i apt-setup/use_mirror boolean false

d-i passwd/root-login boolean false
d-i passwd/make-user boolean true
d-i passwd/user-fullname string MAX Build User
d-i passwd/username string max
d-i passwd/user-password password max-build-temp
d-i passwd/user-password-again password max-build-temp
d-i user-setup/allow-password-weak boolean true

d-i clock-setup/utc boolean true
d-i time/zone string UTC
d-i clock-setup/ntp boolean false

d-i partman-auto/method string regular
d-i partman-lvm/device_remove_lvm boolean true
d-i partman-md/device_remove_md boolean true
d-i partman-auto/choose_recipe select atomic
d-i partman/confirm_write_new_label boolean true
d-i partman/choose_partition select finish
d-i partman/confirm boolean true
d-i partman/confirm_nooverwrite boolean true

tasksel tasksel/first multiselect
d-i pkgsel/run_tasksel boolean false
d-i pkgsel/include string
d-i pkgsel/upgrade select none
popularity-contest popularity-contest/participate boolean false

d-i grub-installer/only_debian boolean true
d-i grub-installer/with_other_os boolean true
d-i grub-installer/bootdev string default

d-i preseed/late_command string apt-install openssh-server sudo hyperv-daemons; mkdir -p /target/root/max-installer; cp -a /cdrom/max-installer/. /target/root/max-installer/; in-target chmod +x /root/max-installer/postinstall.sh /root/max-installer/max-firstboot.sh; in-target /bin/bash /root/max-installer/postinstall.sh

d-i finish-install/reboot_in_progress note
d-i debian-installer/exit/poweroff boolean true
