#!/bin/sh
set -eu
[ "$(id -u)" = 0 ] || { echo 'Run with sudo' >&2; exit 1; }
cd "$(dirname "$0")"
state=$(systemctl show -p ActiveState --value nas-usb.service)
case $state in inactive|failed) :;; *) echo 'Stop existing nas-usb.service before upgrading' >&2; exit 1;; esac
# Refuse to overwrite the previous version while its mounts are still present.
mount_state=$(awk '$5=="/srv/nas" || index($5,"/srv/nas/")==1 {found=1} END{if(NR) print (found ? "occupied" : "clear")}' /proc/self/mountinfo)
[ "$mount_state" = clear ] || { echo 'Unmount NAS filesystems before installing; mount state must be known' >&2; exit 1; }
install -d -m 0755 /etc/nas-usb /srv/nas /etc/udev/rules.d
install -m 0755 nas-usb /usr/local/sbin/nas-usb
install -m 0644 nas-usb.service /etc/systemd/system/nas-usb.service
install -m 0644 nas-usb-hotplug@.service /etc/systemd/system/nas-usb-hotplug@.service
install -m 0644 90-nas-usb.rules /etc/udev/rules.d/90-nas-usb.rules
if ! ls -d -- /etc/nas-usb/nas-usb.conf >/dev/null 2>&1; then
    install -m 0600 nas-usb.conf /etc/nas-usb/nas-usb.conf
fi
# Remove only obsolete NAS-USB runtime inventories and generated ordering files.
# The service is stopped and there are no NAS mounts. Keep the lock and flags.
rm -rf -- /run/nas-usb/mounts /run/nas-usb/hard /run/nas-usb/dirs
for f in /run/systemd/system/srv-nas-*.mount.d/50-nas-usb.conf /run/systemd/system/srv-nas-*.mount.d/50-nas-usb.conf.disabled; do
    [ -f "$f" ] || continue
    if [ "$(cat "$f")" = "$(printf '[Unit]\nBefore=nas-usb.service\n')" ]; then
        rm -- "$f"
        rmdir -- "${f%/*}" 2>/dev/null || :
    else
        printf 'Preserving modified drop-in: %s\n' "$f" >&2
    fi
done
systemctl daemon-reload
udevadm control --reload-rules
printf '%s\n' 'Installed; not started or enabled. Set controller in /etc/nas-usb/nas-usb.conf first.'
