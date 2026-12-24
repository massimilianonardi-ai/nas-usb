#!/bin/sh
# Unit tests, no privileged operations or real block devices.
set -u
cd "$(dirname "$0")" || exit 1
T=$(mktemp -d) || exit 1
trap 'rm -rf "$T"' 0
trap 'exit 1' 1 2 3 15
sed '$d' nas-usb > "$T/functions.sh"
. "$T/functions.sh"
# Existing storage tests mock device I/O; no real host process scan.
# Dedicated isbusy tests supply the native scan boundary explicitly.
busy_scan() { return 127; }
SYS=$T/sys RUN=$T/run ROOT=$T/nas MI=$T/mountinfo SWAPS=$T/swaps
controller=0000:00:05.0 gid=123 standby_minutes=30
mkdir -p "$SYS/class/block" "$RUN/disabled" "$ROOT"
# A real Linux mountinfo always has at least its root mount.
clear_mounts() { printf '1 0 0:1 / / rw - rootfs rootfs rw\n' > "$MI"; }
clear_mounts
printf 'Filename Type Size Used Priority\n' > "$SWAPS"
pass=0 fail_count=0
check() {
    title=$1; shift
    if ( "$@" ); then printf 'PASS %s\n' "$title"; pass=$((pass+1)); else printf 'FAIL %s\n' "$title"; fail_count=$((fail_count+1)); fi
}
fixture() {
    base=$SYS/devices/pci0000:00/$controller/usb1
    p=$base/1-1/1-1.2/1-1.2:1.0/host0/target0:0:0/0:0:0:0/block/sda
    mkdir -p "$p/device" "$p/holders" "$p/sda1/holders" "$base/1-3/block/sdb/device" "$SYS/devices/virtual/block/sdc/device"
    printf '09\n' > "$base/1-1/bDeviceClass"
    printf '00\n' > "$base/1-1/1-1.2/bDeviceClass"
    printf '0\n' > "$p/device/type"
    printf '0\n' > "$base/1-3/block/sdb/device/type"
    printf '0\n' > "$SYS/devices/virtual/block/sdc/device/type"
    printf '41\n' > "$p/diskseq"
    printf '42\n' > "$base/1-3/block/sdb/diskseq"
    printf '43\n' > "$SYS/devices/virtual/block/sdc/diskseq"
    printf '8:0\n' > "$p/dev"
    printf '8:1\n' > "$p/sda1/dev"
    printf '1\n' > "$p/sda1/partition"
    ln -s "$p" "$SYS/class/block/sda"
    ln -s "$p/sda1" "$SYS/class/block/sda1"
    ln -s "$base/1-3/block/sdb" "$SYS/class/block/sdb"
    ln -s "$SYS/devices/virtual/block/sdc" "$SYS/class/block/sdc"
}
fixture
check 'external hub scope' test "$(scope sda)" = "$controller"
check 'direct USB and virtual disk excluded' test "$(disks "$controller")" = "sda 41 $controller"
check 'wrong PCI controller excluded' test -z "$(disks 0000:00:06.0)"
check 'partition enumeration' test "$(nodes sda | tr '\n' ' ')" = 'sda sda1 '
check 'timer 30 minutes' test "$(timer 30)" = 241
check 'timer 10 minutes' test "$(timer 10)" = 120
check 'timer 0' test "$(timer 0)" = 0
bad_timer() { ! timer 25; }
check 'invalid timer rejected' bad_timer
check 'safe directory label' test "$(safe_name '../a b;test')" = a_b_test
check 'ext4 no journal replay RO' test "$(options ext4 ro)" = ro,nosuid,nodev,noexec,noatime,noload
check 'exfat RW fixed root ownership, legacy gid ignored' test "$(options exfat rw)" = rw,nosuid,nodev,noexec,noatime,uid=0,gid=0,fmask=0111,dmask=0000
config_test() {
    CONF=$T/config
    mkdir -p "$SYS/bus/pci/devices/$controller"
    echo 0x0c0330 > "$SYS/bus/pci/devices/$controller/class"
    printf 'controller=%s\nstartup_wait=0\nstandby_minutes=60\ngid=123\n' "$controller" > "$CONF"
    config && [ "$startup_wait" = 0 ] && [ "$standby_minutes" = 60 ]
}
check 'configuration' config_test
config_bad() {
    CONF=$T/config.bad
    printf 'controller=%s\nunknown=$(touch %s)\n' "$controller" "$T/executed" > "$CONF"
    ! config && [ ! -f "$T/executed" ]
}
check 'configuration never executes expressions' config_bad
# Regression: volumes must preserve the parent disk and diskseq while
# iterating over partition names, including the whole-disk filesystem case.
volume_fixture() (
    case $1 in
        partitions)
            p=$(readlink -e "$SYS/class/block/sda") || exit 1
            mkdir -p "$p/sda2"
            printf '2\n' > "$p/sda2/partition"
            ln -s "$p/sda2" "$SYS/class/block/sda2"
            ;;
        whole) rm -f "$SYS/class/block/sda1/partition";;
        single) :;;
    esac
    verify() {
        [ "$1" = sda ] && [ "$2" = 41 ] || return 1
        case $3 in sda|sda1|sda2) return 0;; *) return 1;; esac
    }
    probe() {
        case $2 in TYPE) printf 'ext4\n';; *) return 1;; esac
    }
    case $1 in
        partitions) [ "$(volumes sda 41)" = "$(printf 'sda1\nsda2')" ];;
        single) [ "$(volumes sda 41)" = sda1 ];;
        whole) [ "$(volumes sda 41)" = sda ];;
    esac
)
# Run the two-partition and whole-disk cases in separate fixture trees
# or after the single-partition case; changes to files survive subshells.
check 'volumes retains identity with one partition' volume_fixture single
check 'volumes retains identity with two partitions' volume_fixture partitions
rm -f "$SYS/class/block/sda2"
rm -rf "$(readlink -e "$SYS/class/block/sda")/sda2"
check 'volumes retains identity for whole-disk filesystem' volume_fixture whole
printf '1\n' > "$SYS/class/block/sda1/partition"
# Device identity mocked from this point (real /dev is never accessed).
identity() { printf '%s %s\n' "$SYS/class/block/$3" "$(cat "$SYS/class/block/$3/dev")"; }
verify() { [ "$(cat "$SYS/class/block/$1/diskseq")" = "$2" ] && [ -e "$SYS/class/block/$3" ]; }
printf '10 1 8:1 / %s/film ro - ext4 /dev/sda1 ro\n' "$ROOT" > "$MI"
check 'managed mount derived from live mountinfo' managed_mount sda 41 sda1 "$ROOT/film"
wrong_generation() { ! managed_mount sda 99 sda1 "$ROOT/film"; }
check 'managed mount generation check' wrong_generation
foreign_mount() { ! managed_mount sda 41 sda1 "$ROOT/foreign"; }
check 'foreign mount rejected' foreign_mount
check 'mount mode' test "$(mode "$ROOT/film")" = ro
busy_node() { ! unused_node sda1; }
check 'mounted volume not unused' busy_node
# Command mock logs any attempted mutation; umount can be made to fail.
run() {
    printf '%s\n' "$*" >> "$T/commands"
    case $1 in umount) [ "${FAIL_UNMOUNT:-no}" = no ] || return 1; clear_mounts;; esac
    return 0
}
failed_unmount() {
    : > "$T/commands"; FAIL_UNMOUNT=yes
    ! deactivate_disk sda 41 && ! grep -q '^hdparm -y' "$T/commands"
}
check 'failed unmount prevents standby' failed_unmount
successful_unmount() {
    : > "$T/commands"; FAIL_UNMOUNT=no
    deactivate_disk sda 41 && [ "$(sed -n '1p' "$T/commands")" = "umount -- $ROOT/film" ] && [ "$(sed -n '2p' "$T/commands")" = 'hdparm -y /dev/sda' ]
}
check 'unmount before standby' successful_unmount
holder_blocks() {
    : > "$T/commands"; touch "$SYS/class/block/sda1/holders/dm-0"
    ! standby_disk sda 41 && [ ! -s "$T/commands" ]
}
check 'block holder prevents standby' holder_blocks
best_effort() {
    disks() { printf 'sda 41 %s\nsdb 42 %s\n' "$controller" "$controller"; }
    deactivate_disk() { echo "$1" >> "$T/attempts"; [ "$1" = sdb ]; }
    : > "$T/attempts"
    ! stop_all && [ "$(tr '\n' ' ' < "$T/attempts")" = 'sda sdb ' ]
}
check 'shutdown continues after disk error' best_effort
# End-to-end lifecycle simulation: real topology discovery and state files;
# only kernel side effects, actual device identity and I/O are mocked.
hard_fixture() {
    SYS=$T/hcase/sys RUN=$T/hcase/run ROOT=$T/hcase/nas MI=$T/hcase/mi SWAPS=$T/hcase/swaps
    wake_timeout=3
    rm -rf "$T/hcase"
    pci=$SYS/devices/pci0000:00/$controller
    h2=$pci/usb1/1-1; h3=$pci/usb2/2-1
    p2=$h2/1-1:1.0/1-1-port2; p3=$h3/2-1:1.0/2-1-port2
    mkdir -p "$SYS/class/block" "$SYS/bus/pci/devices" "$RUN/disabled" "$ROOT" "$p2" "$p3"
    chmod 755 "$ROOT"
    ln -s "$pci" "$SYS/bus/pci/devices/$controller"
    mkdir -p "$SYS/bus/usb/devices"
    ln -s "$h2" "$SYS/bus/usb/devices/1-1"
    ln -s "$h3" "$SYS/bus/usb/devices/2-1"
    printf '0x0c0330\n' > "$pci/class"
    printf '09\n' > "$h2/bDeviceClass"; printf '09\n' > "$h3/bDeviceClass"
    printf '480\n' > "$h2/speed"; printf '5000\n' > "$h3/speed"
    printf '0\n' > "$p2/disable"; printf '0\n' > "$p3/disable"
    ln -s "$p3" "$p2/peer"; ln -s "$p2" "$p3/peer"
    clear_mounts; printf 'Filename Type Size Used Priority\n' > "$SWAPS"
    : > "$T/hcase/commands"
    attach_disk sda 41 "$h2" 1-1.2 "$p2" serial-1
    printf '10 1 8:1 / %s/film ro - ext4 /dev/sda1 ro\n' "$ROOT" > "$MI"
}
attach_disk() (
    name=$1; seq=$2; hub=$3; usbname=$4; port=$5; serial=$6
    u=$hub/$usbname
    b=$u/$usbname:1.0/host0/target0:0:0/0:0:0:0/block/$name
    mkdir -p "$b/device" "$b/holders" "$b/${name}1/holders"
    printf '00\n' > "$u/bDeviceClass"; printf '08\n' > "$u/$usbname:1.0/bInterfaceClass"
    printf '1058\n' > "$u/idVendor"; printf '0704\n' > "$u/idProduct"; printf '%s\n' "$serial" > "$u/serial"
    printf '0\n' > "$b/device/type"; printf 'WD\n' > "$b/device/vendor"; printf 'HDD\n' > "$b/device/model"
    printf '%s\n' "$seq" > "$b/diskseq"; printf '100000\n' > "$b/size"; printf '99999\n' > "$b/${name}1/size"
    printf '8:0\n' > "$b/dev"; printf '8:1\n' > "$b/${name}1/dev"; printf '1\n' > "$b/${name}1/partition"
    ln -s "$u" "$port/device"; ln -s "$b" "$SYS/class/block/$name"; ln -s "$b/${name}1" "$SYS/class/block/${name}1"
)
# Use fake identity but still enforce scope, generation and ancestry.
verify() (
    [ "$(scope "$1")" = "$controller" ] && [ "$(cat "$SYS/class/block/$1/diskseq" 2>/dev/null)" = "$2" ] || exit 1
    dp=$(readlink -e "$SYS/class/block/$1") || exit 1
    np=$(readlink -e "$SYS/class/block/$3") || exit 1
    case $np in "$dp"|"$dp"/*) :;; *) exit 1;; esac
)
udevadm() {
    case $* in *sda1|*sdz1) printf 'ID_FS_UUID=uuid-1\nID_PART_ENTRY_UUID=part-1\nID_FS_LABEL=FILM\n';; esac
    return 0
}
run() {
    printf '%s\n' "$*" >> "$T/hcase/commands"
    case $1 in
        umount) [ "${FAIL_UNMOUNT:-no}" = no ] || return 1; clear_mounts;;
        hdparm) if [ "$2" = --read-sector ]; then [ "${FAIL_WAKE:-no}" = no ] || return 1; fi;;
        sh)
            # port_set invokes sh -c script sh port value. Never access a real port.
            [ "$#" = 6 ] || return 1
            case $5 in "$p2"|"$p3") :;; *) return 1;; esac
            [ "${FAIL_PORT:-}" != "$5:$6" ] || return 1
            printf '%s\n' "$6" > "$5/disable" || return 1
            if [ "$6" = 1 ] && [ -e "$5/device" ]; then
                rm -f "$5/device" "$SYS/class/block/sda" "$SYS/class/block/sda1"
            fi;;
    esac
    return 0
}
sleep() {
    # Simulate asynchronous enumeration on the first poll following port-on.
    if [ "${RECONNECT:-no}" != no ] && [ "$(cat "$p2/disable")" = 0 ] && [ "$(cat "$p3/disable")" = 0 ] && [ ! -e "$p2/device" ] && [ ! -e "$p3/device" ]; then
        serial=serial-1; [ "$RECONNECT" != mismatch ] || serial=serial-other
        if [ "$RECONNECT" = superspeed ]; then attach_disk sdz 42 "$h3" 2-1.2 "$p3" "$serial"; else attach_disk sdz 42 "$h2" 1-1.2 "$p2" "$serial"; fi
    fi
}
port_discovery() { hard_fixture; [ "$(port_for_disk sda)" = "$p2" ] && [ "$(peer_port "$p2")" = "$p3" ]; }
check 'discover actual USB port and reciprocal peer' port_discovery
bad_peer() { hard_fixture; rm -f "$p3/peer"; ! hard_disable sda 41 && [ ! -s "$T/hcase/commands" ]; }
check 'invalid peer rejected before I/O' bad_peer
occupied_peer() { hard_fixture; mkdir -p "$h3/2-1.2"; ln -s "$h3/2-1.2" "$p3/device"; ! hard_disable sda 41 && [ ! -s "$T/hcase/commands" ]; }
check 'occupied peer rejected before I/O' occupied_peer
composite() { hard_fixture; mkdir -p "$h2/1-1.2/1-1.2:1.1"; echo 03 > "$h2/1-1.2/1-1.2:1.1/bInterfaceClass"; ! hard_disable sda 41 && [ ! -s "$T/hcase/commands" ]; }
check 'composite device rejected' composite
multi_lun() { hard_fixture; b=$(readlink -e "$SYS/class/block/sda"); mkdir -p "${b%/*}/sdc"; ln -s "${b%/*}/sdc" "$SYS/class/block/sdc"; ! hard_disable sda 41 && [ ! -s "$T/hcase/commands" ]; }
check 'shared USB bridge rejected' multi_lun
hard_busy() {
    hard_fixture; FAIL_UNMOUNT=yes
    ! hard_disable sda 41 && ! grep -q '^hdparm\|^sh ' "$T/hcase/commands" && [ "$(hard_state "$p2")" = enabled ]
}
check 'hard sleep refused after unmount failure' hard_busy
enter_hard() {
    hard_fixture
    hard_disable sda 41 && [ "$(hard_state "$p2")" = hard-sleep ] && [ ! -e "$SYS/class/block/sda" ] &&
    [ "$(sed -n '1p' "$T/hcase/commands")" = "umount -- $ROOT/film" ] &&
    [ "$(sed -n '2p' "$T/hcase/commands")" = 'hdparm -y /dev/sda' ] &&
    [ "$(cat "$p2/disable")$(cat "$p3/disable")" = 11 ] &&
    [ "$(resolve_port usb:1-1.2)" = "$p2" ] &&
    [ ! -e "$RUN/hard" ] && [ ! -e "$RUN/disabled/sda.41" ]
}
check 'hard sleep unmount then standby then disable both ports without registry' enter_hard
recover_changed_name() {
    enter_hard || return 1
    RECONNECT=yes
    [ "$(hard_reconnect "$p2")" = 'sdz 42 sdz' ] && [ ! -f "$RUN/disabled/sdz.42" ] &&
    [ "$(hard_state "$p2")" = enabled ] && nas_mounts_clear
}
check 'reconnect polls and verifies changed name and diskseq' recover_changed_name
recover_peer() { enter_hard || return 1; RECONNECT=superspeed; [ "$(hard_reconnect "$p2")" = 'sdz 42 sdz' ] && [ ! -f "$RUN/disabled/sdz.42" ]; }
check 'reconnect on companion port' recover_peer
recover_timeout() { enter_hard || return 1; [ -z "$(hard_reconnect "$p2")" ] && [ "$(hard_state "$p2")" = enabled ] && [ "$(cat "$p2/disable")$(cat "$p3/disable")" = 00 ]; }
check 'empty port becomes available for later insertion' recover_timeout
recover_mismatch() {
    enter_hard || return 1; RECONNECT=mismatch
    [ "$(hard_reconnect "$p2")" = 'sdz 42 sdz' ] && [ "$(hard_state "$p2")" = enabled ] && nas_mounts_clear
}
check 'replacement disk accepted as new enumeration' recover_mismatch
partial_disable() {
    hard_fixture; FAIL_PORT=$p2:1
    ! hard_disable sda 41 && [ "$(hard_state "$p2")" = recovery-required ] &&
    [ -f "$RUN/disabled/sda.41" ] && disk_port_blocked sda
}
check 'partial disable remains visible in sysfs and preserves soft-disable' partial_disable
recover_partial() { partial_disable || return 1; FAIL_PORT=; [ "$(hard_reconnect "$p2")" = 'sda 41 sda' ] && [ "$(hard_state "$p2")" = enabled ]; }
check 'partial disable recoverable by explicit enable or wake' recover_partial
scan_reservation() {
    partial_disable || return 1
    activate_disk() { echo "activated $1" >> "$T/hcase/commands"; }
    scan && ! grep -q '^activated' "$T/hcase/commands"
}
check 'rescan never mounts a disk on a partially disabled port' scan_reservation
stop_hard() {
    enter_hard || return 1
    : > "$T/hcase/commands"
    stop_all && [ ! -s "$T/hcase/commands" ] && [ "$(hard_state "$p2")" = hard-sleep ]
}
check 'shutdown leaves disconnected disk alone' stop_hard
stop_reserved() {
    partial_disable || return 1
    : > "$T/hcase/commands"
    ! stop_all && [ ! -s "$T/hcase/commands" ]
}
check 'shutdown refuses incomplete hard sleep with connected disk' stop_reserved
power_stopped() {
    hard_fixture
    # main() uses fixture paths and mocks; no root or running systemd needed.
    id() { echo 0; }
    stat() { echo 0:755; }
    config() { :; }
    systemctl() { return 1; }
    main power /dev/sda && grep -q '^hdparm -C /dev/sda$' "$T/hcase/commands"
}
check 'power query works with service stopped' power_stopped
hard_power() {
    enter_hard || return 1; : > "$T/hcase/commands"
    id() { echo 0; }; stat() { echo 0:755; }; config() { :; }; systemctl() { return 1; }
    out=$(main power usb:1-1.2) && [ "$out" = 'usb:1-1.2: hard-sleep; ATA state unknown' ] && [ ! -s "$T/hcase/commands" ]
}
check 'hard sleep power report does not wake device' hard_power

usb3_sleep() {
    hard_fixture
    rm -f "$p2/device" "$SYS/class/block/sda" "$SYS/class/block/sda1"
    attach_disk sda 41 "$h3" 2-1.2 "$p3" serial-1
    clear_mounts
    hard_disable sda 41 && [ "$(hard_state "$p3")" = hard-sleep ] && [ ! -e "$SYS/class/block/sda" ]
}
check 'USB3 hard sleep disables USB2 companion first' usb3_sleep
nested_port() {
    hard_fixture
    nh=$h2/1-1.4; np=$nh/1-1.4:1.0/1-1.4-port3
    mkdir -p "$np"; echo 09 > "$nh/bDeviceClass"; echo 0 > "$np/disable"
    ln -s "$nh" "$SYS/bus/usb/devices/1-1.4"
    attach_disk sdc 51 "$nh" 1-1.4.3 "$np" serial-2
    [ "$(port_for_disk sdc)" = "$np" ] && [ "$(scope sdc)" = "$controller" ]
}
check 'discover disks behind cascaded hub' nested_port
multi_disk_isolation() {
    nested_port || return 1
    hard_disable sda 41 && [ -e "$SYS/class/block/sdc" ] && [ "$(cat "$np/disable")" = 0 ] && [ "$(hard_state "$p2")" = hard-sleep ] && ! disk_port_blocked sdc
}
check 'hard sleep affects only selected disk on multi-disk hub' multi_disk_isolation
single_port() {
    hard_fixture; rm -f "$p2/peer" "$p3/peer"
    hard_disable sda 41 && [ "$(hard_state "$p2")" = hard-sleep ] && [ "$(cat "$p3/disable")" = 0 ]
}
check 'USB2-only hub without companion' single_port
status_stopped() {
    hard_fixture
    id() { echo 0; }; stat() { echo 0:755; }; config() { :; }
    systemctl() { case $1 in show) echo inactive;; *) return 1;; esac; }
    out=$(main status) && printf '%s\n' "$out" | grep -q '^Service: inactive$' && printf '%s\n' "$out" | grep -q 'service-inactive'
}
check 'status displays inactive service' status_stopped
wake_cli() {
    enter_hard || return 1; RECONNECT=mismatch
    id() { echo 0; }; config() { :; }; stat() { echo 0:755; }; systemctl() { return 0; }
    activate_disk() { printf '%s %s\n' "$1" "$2" > "$T/hcase/activated"; }
    main wake usb:1-1.2 && [ "$(cat "$T/hcase/activated")" = 'sdz 42' ] &&
    [ ! -f "$RUN/disabled/sdz.42" ] && [ "$(hard_state "$p2")" = enabled ]
}
check 'hard wake activates replacement disk without separate enable' wake_cli
enable_cli() {
    enter_hard || return 1; RECONNECT=yes
    id() { echo 0; }; config() { :; }; stat() { echo 0:755; }; systemctl() { return 0; }
    activate_disk() { printf '%s %s\n' "$1" "$2" > "$T/hcase/activated"; }
    main enable usb:1-1.2 && [ "$(cat "$T/hcase/activated")" = 'sdz 42' ] && [ ! -f "$RUN/disabled/sdz.42" ]
}
check 'enable reconnects and activates the verified generation' enable_cli
cli_fixture() {
    id() { echo 0; }; config() { :; }; stat() { echo 0:755; }; systemctl() { return 0; }
    activate_disk() { printf '%s %s\n' "$1" "$2" > "$T/hcase/activated"; }
}
connected_usb() {
    hard_fixture; cli_fixture
    [ "$(resolve_usb usb:1-1.2)" = 'sda 41 sda' ] && [ "$(resolve_usb usb:2-1.2)" = 'sda 41 sda' ] &&
    main power usb:1-1.2 && grep -q '^hdparm -C /dev/sda$' "$T/hcase/commands" &&
    main wake usb:1-1.2 && grep -q '^hdparm --read-sector 0 /dev/sda$' "$T/hcase/commands"
}
check 'connected USB target and reciprocal peer resolve to same disk' connected_usb
usb_after_wake() {
    enter_hard || return 1; cli_fixture; RECONNECT=yes
    main wake usb:1-1.2 && [ ! -f "$RUN/disabled/sdz.42" ] &&
    [ "$(cat "$T/hcase/activated")" = 'sdz 42' ] && main enable usb:1-1.2 && [ "$(cat "$T/hcase/activated")" = 'sdz 42' ] && [ ! -f "$RUN/disabled/sdz.42" ]
}
check 'same USB target works for wake then enable' usb_after_wake
usb_peer_after_wake() {
    enter_hard || return 1; cli_fixture; RECONNECT=superspeed
    main wake usb:1-1.2 && [ "$(resolve_usb usb:1-1.2)" = 'sdz 42 sdz' ] &&
    main enable usb:1-1.2 && [ "$(cat "$T/hcase/activated")" = 'sdz 42' ]
}
check 'original USB target still works after peer reconnection' usb_peer_after_wake
hard_peer_target() {
    enter_hard || return 1; cli_fixture; RECONNECT=yes
    [ "$(resolve_port usb:2-1.2)" = "$p3" ] && main wake usb:2-1.2 && [ "$(cat "$T/hcase/activated")" = 'sdz 42' ]
}
check 'hard-sleep target accepts peer alias' hard_peer_target
wake_error() {
    hard_fixture; cli_fixture; FAIL_WAKE=yes
    ! main wake /dev/sda && [ ! -e "$T/hcase/activated" ]
}
check 'ordinary ATA wake failure remains an error' wake_error
unknown_usb() {
    hard_fixture; cli_fixture
    ! main wake usb:1-1.99 && ! main mount usb:1-1.99 && ! main unmount usb:1-1.99 && [ ! -s "$T/hcase/commands" ]
}
check 'unknown USB targets refused without device I/O' unknown_usb
ambiguous_usb() {
    hard_fixture; cli_fixture
    attach_disk sdc 51 "$h3" 2-1.2 "$p3" serial-2
    ! main wake usb:1-1.2 && [ ! -s "$T/hcase/commands" ]
}
check 'ambiguous physical port target rejected without I/O' ambiguous_usb
reserved_usb() {
    partial_disable || return 1; cli_fixture; FAIL_PORT=
    ! main enable /dev/sda && [ ! -e "$T/hcase/activated" ] &&
    main enable usb:2-1.2 && [ "$(cat "$T/hcase/activated")" = 'sda 41' ]
}
check 'connected partial port requires explicit USB recovery' reserved_usb
# Explicit port release, without direct disk activation.
release_empty() {
    enter_hard || return 1; cli_fixture; : > "$T/hcase/commands"
    main release usb:1-1.2 && [ "$(hard_state "$p2")" = enabled ] &&
    [ "$(cat "$p2/disable")$(cat "$p3/disable")" = 00 ] &&
    [ "$(wc -l < "$T/hcase/commands")" -eq 2 ] && ! grep -Eq '^hdparm|^mount|^umount' "$T/hcase/commands" && [ ! -e "$T/hcase/activated" ]
}
check 'release empty disabled port enables both sides without mounting or ATA I/O' release_empty
release_replacement() {
    enter_hard || return 1; cli_fixture; RECONNECT=mismatch
    open_ports "$p2" "$p3" && sleep 1 || return 1
    : > "$T/hcase/commands"
    main release usb:2-1.2 && [ ! -s "$T/hcase/commands" ] && [ ! -e "$T/hcase/activated" ] &&
    [ "$(resolve_usb usb:1-1.2)" = 'sdz 42 sdz' ] && main rescan && [ "$(cat "$T/hcase/activated")" = 'sdz 42' ]
}
check 'release replacement via peer allows subsequent explicit rescan' release_replacement
release_failed_port() {
    enter_hard || return 1; cli_fixture; FAIL_PORT=$p2:0
    ! main release usb:1-1.2 && [ "$(hard_state "$p2")" = recovery-required ] &&
    [ "$(cat "$p3/disable")" = 0 ] && [ "$(cat "$p2/disable")" = 1 ] &&
    FAIL_PORT= && main release usb:1-1.2 && [ "$(hard_state "$p2")" = enabled ]
}
check 'partial release failure observable and retryable' release_failed_port
release_bad_topology() {
    enter_hard || return 1; cli_fixture; rm -f "$p3/peer"; : > "$T/hcase/commands"
    ! main release usb:1-1.2 && [ "$(hard_state "$p2")" = unavailable ] && [ ! -s "$T/hcase/commands" ]
}
check 'release refuses broken peer before writes' release_bad_topology
release_unknown() {
    hard_fixture; cli_fixture
    main release usb:1-1.2 && ! main release usb:1-1.99 &&
    ! main release /dev/sda && ! main release && [ ! -s "$T/hcase/commands" ]
}
check 'release on enabled port is idempotent; invalid targets rejected' release_unknown
release_inactive() {
    enter_hard || return 1; cli_fixture; systemctl() { return 1; }
    main release usb:1-1.2 && [ "$(hard_state "$p2")" = enabled ]
}
check 'release works while service is stopped' release_inactive
release_isolation() {
    nested_port || return 1; cli_fixture
    hard_disable sda 41 && main release usb:1-1.2 && [ -e "$SYS/class/block/sdc" ] && [ "$(cat "$np/disable")" = 0 ]
}
check 'release leaves other disks and ports untouched' release_isolation
stale_cleanup() {
    hard_fixture; cli_fixture
    mkdir -p "$ROOT/old" "$ROOT/nested"; chmod 000 "$ROOT/old"
    : > "$RUN/disabled/sda.41"; : > "$RUN/disabled/sda.40"; : > "$RUN/disabled/sdz.9"
    printf '11 1 8:2 / %s/nested/sub ro - ext4 /dev/other ro\n' "$ROOT" >> "$MI"
    cp "$MI" "$T/hcase/mi.before"
    main release --stale && cmp -s "$MI" "$T/hcase/mi.before" &&
    [ -d "$ROOT/old" ] && [ -f "$RUN/disabled/sda.41" ] &&
    [ ! -e "$RUN/disabled/sda.40" ] && [ ! -e "$RUN/disabled/sdz.9" ] && [ ! -s "$T/hcase/commands" ]
}
check 'stale cleanup removes only obsolete soft-disable markers' stale_cleanup
stale_missing_mountinfo() {
    hard_fixture; cli_fixture; rm -f "$MI"
    : > "$RUN/disabled/sda.41"; : > "$RUN/disabled/sda.40"
    main release --stale && [ -f "$RUN/disabled/sda.41" ] && [ ! -e "$RUN/disabled/sda.40" ]
}
check 'stale soft-disable cleanup does not require mountinfo' stale_missing_mountinfo
live_label_collision() {
    hard_fixture; cli_fixture
    probe() { case $2 in LABEL) echo film;; UUID) echo uuid-1;; esac; }
    [ "$(choose_path sda 41 sda1)" = "$ROOT/film--uuid-1" ] && clear_mounts &&
    [ "$(choose_path sda 41 sda1)" = "$ROOT/film" ]
}
check 'label collision resolved solely from live mount state' live_label_collision
# 0.4.0: lifecycle policy is opt-in. The original cases above are unchanged.
policy_config() {
    hard_fixture
    CONF=$T/hcase/config
    printf 'controller=%s\n' "$controller" > "$CONF"
    config && [ "$on_start" = none ] && [ "$on_stop" = standby-all ] || return 1
    printf 'on_start= pci-bind   wake-all\non_stop=standby-all usb-root-disable\n' >> "$CONF"
    config && [ "$on_start" = 'pci-bind wake-all' ] && [ "$on_stop" = 'standby-all usb-root-disable' ]
}
check 'policy defaults and ordered sequence configuration' policy_config
policy_bad() {
    hard_fixture; CONF=$T/hcase/config
    printf 'controller=%s\non_start=none\non_stop=standby-all $(touch %s)\n' "$controller" "$T/executed-policy" > "$CONF"
    ! config && [ ! -e "$T/executed-policy" ] &&
    ! procedure_sequence '*' && ! procedure_sequence '' && ! procedure_sequence 'none invalid'
}
check 'invalid procedure tokens and shell expressions rejected' policy_bad
policy_fixture() {
    hard_fixture; cli_fixture
    on_start=none on_stop=standby-all startup_wait=0
}
policy_start_order() {
    policy_fixture
    on_start='pci-bind wake-all'
    pci_transition() { printf 'pci-%s\n' "$1" >> "$T/hcase/commands"; }
    procedure_wake_all() { echo wake-all >> "$T/hcase/commands"; }
    sleep() { echo startup-wait >> "$T/hcase/commands"; }
    restore_ports() { echo restore-ports >> "$T/hcase/commands"; }
    scan() { echo scan >> "$T/hcase/commands"; }
    main _start && [ "$(cat "$T/hcase/commands")" = "$(printf 'pci-bind\nwake-all\nstartup-wait\nrestore-ports\nscan')" ]
}
check 'start procedures precede existing discovery and startup wait' policy_start_order
policy_start_fail() {
    policy_fixture; on_start='pci-bind wake-all'
    pci_transition() { return 1; }
    procedure_wake_all() { echo wake >> "$T/hcase/commands"; }
    scan() { echo scan >> "$T/hcase/commands"; }
    ! main _start && [ ! -s "$T/hcase/commands" ]
}
check 'failed start procedure prevents later procedures and mounts' policy_start_fail
policy_default_stop() {
    policy_fixture
    main _stop &&
    [ "$(cat "$T/hcase/commands")" = "$(printf 'umount -- %s/film\nhdparm -y /dev/sda' "$ROOT")" ]
}
check 'default stop retains original unmount and standby' policy_default_stop
policy_none_stop() {
    policy_fixture; on_stop=none
    main _stop && [ "$(cat "$T/hcase/commands")" = "umount -- $ROOT/film" ]
}
check 'none stop unmounts without ATA or controller operations' policy_none_stop
policy_stop_order() {
    policy_fixture; on_stop='standby-all usb-root-disable'
    root_transition() { printf 'root-%s\n' "$1" >> "$T/hcase/commands"; }
    main _stop &&
    [ "$(cat "$T/hcase/commands")" = "$(printf 'umount -- %s/film\nhdparm -y /dev/sda\nroot-1' "$ROOT")" ]
}
check 'custom stop cleanup precedes standby and root isolation' policy_stop_order
policy_stop_busy() {
    policy_fixture; on_stop='standby-all pci-unbind'; FAIL_UNMOUNT=yes
    pci_transition() { echo pci >> "$T/hcase/commands"; }
    ! main _stop && ! grep -Eq '^hdparm|^pci' "$T/hcase/commands"
}
check 'failed cleanup prevents configured stop procedures' policy_stop_busy
policy_standby_failure() {
    policy_fixture; on_stop='standby-all pci-unbind'
    standby_disk() { return 1; }
    pci_transition() { echo pci >> "$T/hcase/commands"; }
    ! main _stop && ! grep -q '^pci' "$T/hcase/commands"
}
check 'sequence stops after a failed procedure' policy_standby_failure
policy_disk_cycle() {
    policy_fixture
    main procedure hard-sleep-all && [ "$(hard_state "$p2")" = hard-sleep ] || return 1
    RECONNECT=yes
    main procedure wake-all && [ "$(hard_state "$p2")" = enabled ] && [ ! -f "$RUN/disabled/sdz.42" ] &&
    grep -q '^hdparm --read-sector 0 /dev/sdz$' "$T/hcase/commands" && [ ! -e "$T/hcase/activated" ]
}
check 'bulk wake restores ports and wakes newly enumerated disks' policy_disk_cycle
policy_direct_standby_busy() {
    policy_fixture
    ! main procedure standby-all && [ ! -s "$T/hcase/commands" ]
}
check 'direct standby-all refuses mounted disk' policy_direct_standby_busy
policy_root_fixture() {
    policy_fixture
    printf '1 0 0:1 / / rw - rootfs rootfs rw\n' > "$MI"
    r2=$pci/usb1/1-0:1.0/usb1-port1; r3=$pci/usb2/2-0:1.0/usb2-port1
    drv=$SYS/bus/pci/drivers/xhci_hcd
    mkdir -p "$r2" "$r3" "$drv" "$SYS/bus/usb/devices"
    ln -s "$r3" "$r2/peer"; ln -s "$r2" "$r3/peer"
    printf '480\n' > "$pci/usb1/speed"; printf '10000\n' > "$pci/usb2/speed"
    printf '0\n' > "$r2/disable"; printf '0\n' > "$r3/disable"
    ln -s "$drv" "$pci/driver"
    # Simulate sysfs write effects only; do not mock root discovery or guards.
    run() {
        [ "$1" = sh ] && [ "$#" = 6 ] || return 1
        case $5 in
            "$r2"|"$r3")
                printf 'root %s %s\n' "$5" "$6" >> "$T/hcase/commands"
                [ "${FAIL_ROOT:-}" != "$5:$6" ] || return 1
                printf '%s\n' "$6" > "$5/disable";;
            "$drv/unbind")
                [ "$6" = "$controller" ] || return 1
                echo unbind >> "$T/hcase/commands"; rm "$pci/driver";;
            "$drv/bind")
                [ "$6" = "$controller" ] || return 1
                echo bind >> "$T/hcase/commands"; ln -s "$drv" "$pci/driver";;
            *) return 1;;
        esac
    }
}
policy_root_cycle() {
    policy_root_fixture
    other=$SYS/devices/pci0000:00/0000:00:06.0/usb8/8-0:1.0/usb8-port1
    mkdir -p "$other"; printf '0\n' > "$other/disable"
    main procedure usb-root-disable && [ "$(cat "$r2/disable" "$r3/disable" | tr -d '\n')" = 11 ] &&
    main procedure usb-root-disable && main procedure usb-root-enable &&
    [ "$(cat "$r2/disable" "$r3/disable" | tr -d '\n')" = 00 ] && [ "$(cat "$other/disable")" = 0 ] &&
    [ "$(cat "$T/hcase/commands")" = "$(printf 'root %s 1\nroot %s 1\nroot %s 0\nroot %s 0' "$r3" "$r2" "$r3" "$r2")" ]
}
check 'root pair isolated and restored SuperSpeed first, other PCI untouched, no-op repeat' policy_root_cycle
policy_root_busy() {
    policy_root_fixture
    printf '10 1 8:1 / %s/film ro - ext4 /dev/sda1 ro\n' "$ROOT" >> "$MI"
    ! main procedure usb-root-disable && ! main procedure pci-unbind && [ ! -s "$T/hcase/commands" ]
}
check 'mounted volume prevents both root and PCI disconnect' policy_root_busy
policy_root_bad_peer() {
    policy_root_fixture; rm "$r2/peer"
    ! main procedure usb-root-disable && [ ! -s "$T/hcase/commands" ]
}
check 'root peer mismatch refused before any write' policy_root_bad_peer
policy_root_partial() {
    policy_root_fixture; FAIL_ROOT=$r2:1
    ! main procedure usb-root-disable && [ "$(cat "$r3/disable")" = 1 ] && [ "$(cat "$r2/disable")" = 0 ] &&
    FAIL_ROOT= && main procedure usb-root-disable && [ "$(cat "$r2/disable")" = 1 ]
}
check 'partial root transition remains visible and can be retried' policy_root_partial
policy_foreign_storage() {
    policy_root_fixture
    direct=$pci/usb1/1-3/block/sdc; mkdir -p "$direct"
    ln -s "$direct" "$SYS/class/block/sdc"
    ! main procedure usb-root-disable && ! main procedure pci-unbind && [ ! -s "$T/hcase/commands" ]
}
check 'controller-wide operation refuses directly attached unmanaged storage' policy_foreign_storage
policy_foreign_interface() {
    policy_root_fixture
    foreign=$pci/usb1/1-3/1-3:1.0; mkdir -p "$foreign"
    echo 03 > "$foreign/bInterfaceClass"
    ln -s "$foreign" "$SYS/bus/usb/devices/1-3:1.0"
    ! main procedure pci-unbind && [ ! -s "$T/hcase/commands" ]
}
check 'controller-wide disconnect refuses non-storage USB interface' policy_foreign_interface
policy_reserved_controller() {
    policy_root_fixture; echo 1 > "$p3/disable"
    ! main procedure usb-root-disable && ! main procedure pci-unbind && [ ! -s "$T/hcase/commands" ]
}
check 'controller-wide transition refuses partial port state' policy_reserved_controller
policy_pci_cycle() {
    policy_root_fixture
    main procedure pci-bind && [ ! -s "$T/hcase/commands" ] &&
    main procedure pci-unbind && [ ! -L "$pci/driver" ] &&
    main procedure pci-unbind && main procedure pci-bind && [ -L "$pci/driver" ] &&
    [ "$(cat "$T/hcase/commands")" = "$(printf 'unbind\nbind')" ]
}
check 'PCI bind/unbind uses configured xHCI and is idempotent' policy_pci_cycle
policy_foreign_driver() {
    policy_root_fixture; rm "$pci/driver"
    mkdir "$SYS/bus/pci/drivers/other"; ln -s "$SYS/bus/pci/drivers/other" "$pci/driver"
    ! main procedure pci-unbind && [ ! -s "$T/hcase/commands" ]
}
check 'unexpected PCI driver rejected' policy_foreign_driver
policy_cli_invalid() {
    policy_fixture
    ! main procedure 'none pci-unbind' && ! main procedure unknown && ! main procedure none extra && [ ! -s "$T/hcase/commands" ]
}
check 'manual procedure takes exactly one known parameter-free name' policy_cli_invalid
# Hotplug: real entrypoint, simulated device and mount I/O.
hotplug_fixture() {
    hard_fixture; cli_fixture
    systemctl() {
        case $* in
            'show -p ActiveState --value nas-usb.service') printf '%s\n' "${HOTPLUG_STATE:-active}";;
            *) return 1;;
        esac
    }
    probe() {
        printf 'probe %s %s\n' "$1" "$2" >> "$T/hcase/commands"
        [ "$2" = TYPE ] && printf '%s\n' "${HOTPLUG_FS:-ext4}"
    }
    mount_volume() {
        printf 'mount-volume %s %s %s %s\n' "$@" >> "$T/hcase/commands"
        [ "${FAIL_HOTPLUG_MOUNT:-no}" = no ]
    }
}
hotplug_new() {
    hotplug_fixture
    clear_mounts
    main _hotplug sda1-41 &&
        [ "$(cat "$T/hcase/commands")" = "$(printf 'probe sda1 TYPE\nmount-volume sda 41 sda1 ro\nhdparm -S 241 /dev/sda')" ] &&
        [ ! -e "$T/hcase/activated" ]
}
check 'hotplug mounts only event volume RO and sets its disk timer' hotplug_new
hotplug_existing() {
    hotplug_fixture
    main _hotplug sda1-41 && [ ! -s "$T/hcase/commands" ]
}
check 'existing mount is no-op without probe or timer' hotplug_existing
hotplug_stale() {
    hotplug_fixture
    main _hotplug sda1-40 && main _hotplug sdz1-42 && [ ! -s "$T/hcase/commands" ]
}
check 'hotplug ignores stale generation and absent device' hotplug_stale
hotplug_disabled() {
    hotplug_fixture
    clear_mounts; : > "$RUN/disabled/sda.41"
    main _hotplug sda1-41 && [ ! -s "$T/hcase/commands" ]
}
check 'hotplug respects manual soft disable' hotplug_disabled
hotplug_reserved() {
    hotplug_fixture
    clear_mounts; echo 1 > "$p3/disable"
    main _hotplug sda1-41 && [ ! -s "$T/hcase/commands" ]
}
check 'hotplug respects partial USB port state' hotplug_reserved
hotplug_inactive() {
    hotplug_fixture
    clear_mounts; HOTPLUG_STATE=inactive
    main _hotplug sda1-41 && [ ! -s "$T/hcase/commands" ] &&
    HOTPLUG_STATE=deactivating main _hotplug sda1-41 && [ ! -s "$T/hcase/commands" ]
}
check 'hotplug skips stopped or stopping NAS-USB' hotplug_inactive
hotplug_foreign() {
    hotplug_fixture
    other=$SYS/devices/pci0000:00/0000:00:06.0/usb8/8-1/8-1.2/block/sdb
    mkdir -p "$other/device"
    printf '09\n' > "$SYS/devices/pci0000:00/0000:00:06.0/usb8/8-1/bDeviceClass"
    printf '0\n' > "$other/device/type"
    printf '51\n' > "$other/diskseq"
    ln -s "$other" "$SYS/class/block/sdb"
    main _hotplug sdb-51 && [ ! -s "$T/hcase/commands" ]
}
check 'hotplug ignores another controller' hotplug_foreign
hotplug_unsupported() {
    hotplug_fixture
    clear_mounts; HOTPLUG_FS=btrfs
    main _hotplug sda1-41 && [ "$(cat "$T/hcase/commands")" = 'probe sda1 TYPE' ]
}
check 'unsupported filesystem is skipped' hotplug_unsupported
hotplug_mount_failure() {
    hotplug_fixture
    clear_mounts; FAIL_HOTPLUG_MOUNT=yes
    ! main _hotplug sda1-41 && ! grep -q '^hdparm' "$T/hcase/commands"
}
check 'failed mount does not set timer' hotplug_mount_failure
hotplug_whole_disk() {
    hotplug_fixture
    clear_mounts; rm -f "$SYS/class/block/sda1"
    main _hotplug sda-41 &&
        [ "$(cat "$T/hcase/commands")" = "$(printf 'probe sda TYPE\nmount-volume sda 41 sda ro\nhdparm -S 241 /dev/sda')" ]
}
check 'whole disk filesystem event' hotplug_whole_disk
hotplug_bad_instance() {
    hotplug_fixture
    ! main _hotplug sda1 && ! main _hotplug 'sda1-41;bad' && [ ! -s "$T/hcase/commands" ]
}
check 'malformed hotplug instance rejected' hotplug_bad_instance
# Startup uses live topology, without any remembered reservation.
startup_restore()
{
    enter_hard || return 1
    cli_fixture; on_start=none startup_wait=0 RECONNECT=mismatch
    main _start && [ "$(cat "$T/hcase/activated")" = 'sdz 42' ] &&
    [ "$(cat "$p2/disable")$(cat "$p3/disable")" = 00 ]
}
check 'startup restores hard-sleep port and activates replacement' startup_restore
startup_orphan()
{
    hard_fixture
    clear_mounts
    rm -f "$p2/device" "$SYS/class/block/sda" "$SYS/class/block/sda1"
    echo 1 > "$p2/disable"; echo 1 > "$p3/disable"
    cli_fixture; on_start=none startup_wait=0 RECONNECT=yes
    main _start && [ "$(cat "$T/hcase/activated")" = 'sdz 42' ] &&
    [ "$(cat "$p2/disable")$(cat "$p3/disable")" = 00 ]
}
check 'startup recovers ports disabled outside NAS-USB' startup_orphan
startup_stale()
{
    hard_fixture; cli_fixture; on_start=none startup_wait=0
    mkdir -p "$RUN/hard/stale" "$RUN/mounts"
    printf '%s\n' "$SYS/old-port" > "$RUN/hard/stale/port"
    : > "$RUN/mounts/film"
    main _start && [ "$(cat "$T/hcase/activated")" = 'sda 41' ]
}
check 'obsolete registry does not influence live startup' startup_stale
startup_other_controller()
{
    enter_hard || return 1
    other=$SYS/devices/pci0000:00/0000:00:06.0/usb8/8-1
    op=$other/8-1:1.0/8-1-port2
    mkdir -p "$op"; echo 09 > "$other/bDeviceClass"; echo 1 > "$op/disable"
    ln -s "$other" "$SYS/bus/usb/devices/8-1"
    restore_ports && [ "$(cat "$op/disable")" = 1 ] &&
    [ "$(cat "$p2/disable")$(cat "$p3/disable")" = 00 ]
}
check 'startup port recovery leaves other PCI controller untouched' startup_other_controller
startup_failed_port()
{
    enter_hard || return 1
    cli_fixture; on_start=none startup_wait=0 FAIL_PORT=$p2:0
    ! main _start && [ "$(hard_state "$p2")" = recovery-required ] && [ ! -e "$T/hcase/activated" ]
}
check 'failed port restoration prevents startup scan' startup_failed_port
sleeping_controller()
{
    enter_hard || return 1
    controller_quiescent disable && [ "$(hard_state "$p2")" = hard-sleep ]
}
check 'already sleeping disk does not prevent controller isolation' sleeping_controller
hard_no_fingerprint()
{
    hard_fixture
    u=$(usb_device sda)
    rm -f "$u/serial"
    udevadm() { return 0; }
    hard_disable sda 41 && [ "$(hard_state "$p2")" = hard-sleep ] && [ ! -e "$RUN/hard" ]
}
check 'hard sleep needs no cached fingerprint or registry' hard_no_fingerprint
reconnect_bad_new_peer()
{
    hard_fixture
    rm -f "$p2/peer" "$p3/peer"
    hard_disable sda 41 || return 1
    ln -s "$T/missing-peer" "$p2/peer"
    : > "$T/hcase/commands"
    ! hard_reconnect "$p2" && [ "$(cat "$p2/disable")" = 1 ] && [ ! -s "$T/hcase/commands" ]
}
check 'broken peer cannot be treated as an absent peer' reconnect_bad_new_peer
reconnect_disappeared_hub()
{
    enter_hard || return 1
    sleep() { rm -rf -- "$h2" "$h3"; }
    ! hard_reconnect "$p2"
}
check 'disappeared hub is not reported as empty enabled port' reconnect_disappeared_hub
startup_no_root()
{
    enter_hard || return 1
    rm -rf -- "$pci/usb1" "$pci/usb2"
    ! restore_ports
}
check 'startup without root hub fails' startup_no_root
# Real directory operations; simulated mount I/O and disk identity.
cleanup_fixture()
{
    hard_fixture
    mkdir -m 000 "$ROOT/film"
    run()
    {
        printf '%s\n' "$*" >> "$T/hcase/commands"
        case $1 in
            umount)
                [ "${FAIL_UNMOUNT:-no}" = no ] || return 1
                case ${AFTER_UNMOUNT:-clear} in
                    empty) : > "$MI";;
                    missing) rm -f "$MI";;
                    clear) printf '1 0 0:1 / / rw - rootfs rootfs rw\n' > "$MI";;
                esac
                ;;
            hdparm) :;;
            *) return 1;;
        esac
    }
}
cleanup_target()
{
    cleanup_fixture
    mkdir "$ROOT/unrelated"
    unmount_volume sda 41 sda1 &&
    [ ! -e "$ROOT/film" ] && [ -d "$ROOT/unrelated" ] &&
    nas_mounts_clear
}
check 'unmount removes used directory regardless of creator; preserves unrelated directory' cleanup_target
cleanup_foreign()
{
    cleanup_fixture
    printf '10 1 8:1 / /elsewhere ro - ext4 /dev/sda1 ro\n' > "$MI"
    ! unmount_volume sda 41 sda1 && [ -d "$ROOT/film" ] &&
    [ ! -s "$T/hcase/commands" ]
}
check 'foreign mount is not unmounted or removed' cleanup_foreign
cleanup_busy()
{
    cleanup_fixture
    FAIL_UNMOUNT=yes
    ! deactivate_disk sda 41 && [ -d "$ROOT/film" ] &&
    [ "$(mounts sda1)" = "$ROOT/film" ] &&
    ! grep -q '^hdparm' "$T/hcase/commands"
}
check 'busy unmount preserves directory and actual mount; no standby' cleanup_busy
cleanup_nonempty()
{
    cleanup_fixture
    chmod 700 "$ROOT/film"
    touch "$ROOT/film/local-file"
    deactivate_disk sda 41 && [ -f "$ROOT/film/local-file" ] &&
    nas_mounts_clear && grep -q '^hdparm -y' "$T/hcase/commands"
}
check 'nonempty directory preserved, safe standby still performed' cleanup_nonempty
cleanup_link()
{
    cleanup_fixture
    mv "$ROOT/film" "$ROOT/original"
    ln -s "$ROOT/original" "$ROOT/film"
    unmount_volume sda 41 sda1 && [ -L "$ROOT/film" ] && [ -d "$ROOT/original" ]
}
check 'symlink never followed or removed by rmdir' cleanup_link
cleanup_nested()
{
    cleanup_fixture
    printf '11 10 8:2 / %s/film/child ro - ext4 /dev/other ro\n' "$ROOT" >> "$MI"
    ! unmount_volume sda 41 sda1 && [ -d "$ROOT/film" ] && [ ! -s "$T/hcase/commands" ]
}
check 'nested mount prevents unmount and cleanup' cleanup_nested
cleanup_mountinfo()
{
    cleanup_fixture
    AFTER_UNMOUNT=empty
    ! deactivate_disk sda 41 && [ -d "$ROOT/film" ] &&
    ! grep -q '^hdparm' "$T/hcase/commands" || return 1
    cleanup_fixture
    AFTER_UNMOUNT=missing
    ! deactivate_disk sda 41 && [ -d "$ROOT/film" ] &&
    ! grep -q '^hdparm' "$T/hcase/commands"
}
check 'missing or empty mountinfo prevents directory deletion and standby' cleanup_mountinfo
cleanup_mode()
{
    cleanup_fixture
    mount_volume()
    {
        [ "$5" = "$ROOT/film" ] && [ -d "$5" ] || return 1
        [ "${FAIL_RW:-no}:$4" != yes:rw ] || return 1
        printf '10 1 8:1 / %s %s - ext4 /dev/sda1 %s\n' "$5" "$4" "$4" >> "$MI"
    }
}
cleanup_remount()
{
    cleanup_mode || return 1
    change_volume sda 41 sda1 rw &&
    [ "$(mode "$ROOT/film")" = rw ] && [ -d "$ROOT/film" ] &&
    unmount_volume sda 41 sda1 && [ ! -e "$ROOT/film" ]
}
check 'RO/RW transition preserves directory until final unmount' cleanup_remount
cleanup_restore()
{
    cleanup_mode || return 1
    FAIL_RW=yes
    ! change_volume sda 41 sda1 rw &&
    [ "$(mode "$ROOT/film")" = ro ] && [ -d "$ROOT/film" ] &&
    unmount_volume sda 41 sda1 && [ ! -e "$ROOT/film" ]
}
check 'failed mode change restores original path' cleanup_restore
cleanup_disable()
{
    cleanup_fixture
    deactivate_disk sda 41 && [ ! -e "$ROOT/film" ] &&
    grep -q '^hdparm -y' "$T/hcase/commands"
}
check 'disk deactivation removes mountpoint before standby' cleanup_disable

# Test actual mount_volume control flow with simulated kernel I/O.
mount_without_registry()
{
    hard_fixture
    clear_mounts
    probe() { case $2 in TYPE) echo ext4;; LABEL) echo film;; UUID) echo uuid-1;; *) return 1;; esac; }
    stat() { echo 0; }
    run() {
        printf '%s\n' "$*" >> "$T/hcase/commands"
        [ "$1" = mount ] || return 1
        printf '10 1 8:1 / %s ro - ext4 /dev/sda1 ro\n' "$8" >> "$MI"
    }
    mount_volume sda 41 sda1 ro &&
    managed_mount sda 41 sda1 "$ROOT/film" &&
    [ -d "$ROOT/film" ] && [ ! -e "$RUN/mounts" ] &&
    [ "$(wc -l < "$T/hcase/commands")" = 1 ] &&
    grep -q '^mount ' "$T/hcase/commands"
}
check 'actual mount path needs no ownership registry or daemon reload' mount_without_registry
managed_multiple()
{
    cleanup_fixture
    printf '11 1 8:1 / /elsewhere ro - ext4 /dev/sda1 ro\n' >> "$MI"
    ! unmount_volume sda 41 sda1 && [ -d "$ROOT/film" ] && [ ! -s "$T/hcase/commands" ]
}
check 'multiple mounts of same device refused without registry' managed_multiple
managed_subtree()
{
    cleanup_fixture
    printf '10 1 8:1 /subtree %s/film ro - ext4 /dev/sda1 ro\n' "$ROOT" > "$MI"
    ! unmount_volume sda 41 sda1 && [ -d "$ROOT/film" ] && [ ! -s "$T/hcase/commands" ]
}
check 'bind of a filesystem subtree not adopted as managed mount' managed_subtree
managed_stacked()
{
    cleanup_fixture
    printf '11 10 8:2 / %s/film ro - ext4 /dev/other ro\n' "$ROOT" >> "$MI"
    ! unmount_volume sda 41 sda1 && [ -d "$ROOT/film" ] && [ ! -s "$T/hcase/commands" ]
}
check 'stacked mount rejected' managed_stacked
residual_disconnected()
{
    hard_fixture
    rm -f "$SYS/class/block/sda" "$SYS/class/block/sda1" "$p2/device"
    ! stop_all && ! controller_quiescent disable && [ ! -s "$T/hcase/commands" ]
}
check 'residual NAS mount with no live device blocks isolation' residual_disconnected
live_port_report()
{
    enter_hard || return 1
    cli_fixture
    out=$(main status) || return 1
    printf '%s\n' "$out" | grep -q '^usb:1-1.2 peer=usb:2-1.2 .* hard-sleep$' &&
    [ ! -e "$RUN/hard" ] && [ ! -e "$RUN/mounts" ]
}
check 'hard-sleep report comes from live port topology only' live_port_report

# General housekeeping uses real rmdir, with a controlled mountinfo fixture.
sweep_fixture()
{
    hard_fixture
    cli_fixture
    mkdir -p "$ROOT/film" "$ROOT/old" "$ROOT/.hidden" "$ROOT/..hidden" \
        "$ROOT/with space" "$ROOT/nonempty/sub" "$ROOT/nested/child" \
        "$ROOT/active space" "$ROOT/back\\slash"
    chmod 000 "$ROOT/old"
    touch "$ROOT/nonempty/.keep" "$ROOT/plain-file"
    ln -s "$ROOT/nonempty" "$ROOT/link"
    printf '11 1 8:2 / %s/nested/child ro - ext4 /dev/other ro\n' "$ROOT" >> "$MI"
    printf '12 1 8:3 / %s/active\\040space ro - ext4 /dev/other2 ro\n' "$ROOT" >> "$MI"
    printf '13 1 8:4 / %s/back\\134slash ro - ext4 /dev/other3 ro\n' "$ROOT" >> "$MI"
}
sweep_manual()
{
    sweep_fixture
    main procedure cleanup-empty &&
    [ ! -e "$ROOT/old" ] && [ ! -e "$ROOT/.hidden" ] &&
    [ ! -e "$ROOT/..hidden" ] && [ ! -e "$ROOT/with space" ] &&
    [ -d "$ROOT/film" ] && [ -d "$ROOT/active space" ] &&
    [ -d "$ROOT/back\\slash" ] && [ -d "$ROOT/nested/child" ] &&
    [ -f "$ROOT/nonempty/.keep" ] && [ -d "$ROOT/nonempty/sub" ] &&
    [ -f "$ROOT/plain-file" ] && [ -L "$ROOT/link" ] &&
    [ ! -s "$T/hcase/commands" ] &&
    main procedure cleanup-empty
}
check 'manual cleanup removes only unmounted empty direct directories and is idempotent' sweep_manual
sweep_unknown_mounts()
{
    sweep_fixture
    : > "$MI"
    main procedure cleanup-empty && [ -d "$ROOT/old" ] || return 1
    rm -f "$MI"
    main procedure cleanup-empty && [ -d "$ROOT/old" ]
}
check 'cleanup with missing or empty mountinfo leaves directories alone' sweep_unknown_mounts
sweep_root_mount()
{
    sweep_fixture
    printf '20 1 8:5 / %s ro - ext4 /dev/other4 ro\n' "$ROOT" >> "$MI"
    main procedure cleanup-empty && [ -d "$ROOT/old" ]
}
check 'cleanup does not traverse a mounted NAS root' sweep_root_mount
sweep_start()
{
    policy_fixture
    clear_mounts
    mkdir "$ROOT/old"
    on_start='cleanup-empty pci-bind'
    pci_transition() { [ ! -e "$ROOT/old" ]; }
    sleep() { :; }
    restore_ports() { :; }
    scan() { [ ! -e "$ROOT/old" ]; }
    main _start && [ ! -e "$ROOT/old" ]
}
check 'configured startup sweep runs before PCI bind and scan' sweep_start
sweep_stop()
{
    cleanup_fixture
    cli_fixture
    mkdir "$ROOT/old"
    on_stop='cleanup-empty standby-all pci-unbind'
    pci_transition() {
        [ "$1" = unbind ] && [ ! -e "$ROOT/film" ] &&
        [ ! -e "$ROOT/old" ] && grep -q '^hdparm -y' "$T/hcase/commands"
    }
    main _stop && [ ! -e "$ROOT/old" ] && [ ! -e "$ROOT/film" ]
}
check 'configured stop sweep runs after unmount and before PCI isolation' sweep_stop
sweep_stop_busy()
{
    cleanup_fixture
    cli_fixture
    mkdir "$ROOT/old"
    FAIL_UNMOUNT=yes
    on_stop='cleanup-empty standby-all pci-unbind'
    ! main _stop && [ -d "$ROOT/old" ] && [ -d "$ROOT/film" ] &&
    ! grep -q '^hdparm' "$T/hcase/commands"
}
check 'failed shutdown unmount skips sweep and energy procedures' sweep_stop_busy

# Resolver scenarios use live-shaped sysfs/mountinfo and cached udev data.
selector_fixture()
{
    nested_port || return 1
    cli_fixture
    printf '8:32\n' > "$SYS/class/block/sdc/dev"
    printf '8:33\n' > "$SYS/class/block/sdc1/dev"
    clear_mounts
    udevadm() {
        case $* in
            *sda1) printf 'ID_FS_UUID=uuid-1\nID_FS_LABEL=Movie\n';;
            *sdc1) printf 'ID_FS_UUID=uuid-2\nID_FS_LABEL=Movie\n';;
            *sda2) printf 'ID_FS_UUID=uuid-3\nID_FS_LABEL=Movie\n';;
        esac
    }
}
selector_partition()
{
    hard_fixture; cli_fixture
    [ "$(resolve FILM disk)" = 'sda 41 sda' ] &&
    [ "$(resolve uuid-1 disk)" = 'sda 41 sda' ] &&
    [ "$(resolve FILM volume)" = 'sda 41 sda1' ] &&
    main power FILM && grep -q '^hdparm -C /dev/sda$' "$T/hcase/commands"
}
check 'partition label and UUID resolve to parent for public disk command' selector_partition
selector_ambiguous()
{
    selector_fixture || return 1
    ! main power Movie && ! main unmount Movie &&
    [ ! -s "$T/hcase/commands" ]
}
check 'duplicate label without matching mount refused before I/O' selector_ambiguous
selector_mountnames()
{
    selector_fixture || return 1
    printf '10 1 8:1 / %s/Movie ro - ext4 /dev/sda1 ro\n' "$ROOT" >> "$MI"
    printf '11 1 8:33 / %s/Movie--uuid-2 ro - ext4 /dev/sdc1 ro\n' "$ROOT" >> "$MI"
    [ "$(resolve Movie disk)" = 'sda 41 sda' ] &&
    [ "$(resolve Movie volume)" = 'sda 41 sda1' ] &&
    [ "$(resolve "$ROOT/Movie" volume)" = 'sda 41 sda1' ] &&
    [ "$(resolve Movie--uuid-2 disk)" = 'sdc 51 sdc' ] &&
    [ "$(resolve uuid-2 disk)" = 'sdc 51 sdc' ] &&
    main power Movie--uuid-2 && grep -q '^hdparm -C /dev/sdc$' "$T/hcase/commands"
}
check 'live basename wins over duplicate label; suffix and exact path select actual mount' selector_mountnames
selector_changed_mount()
{
    selector_fixture || return 1
    printf '10 1 8:33 / %s/Movie ro - ext4 /dev/sdc1 ro\n' "$ROOT" >> "$MI"
    [ "$(resolve Movie disk)" = 'sdc 51 sdc' ] &&
    clear_mounts && ! resolve "$ROOT/Movie" disk && ! resolve Movie disk
}
check 'short name follows current mount, full path never falls back to label' selector_changed_mount
selector_foreign()
{
    selector_fixture || return 1
    printf '10 1 8:99 / %s/Movie ro - ext4 /dev/other ro\n' "$ROOT" >> "$MI"
    ! main power Movie && [ ! -s "$T/hcase/commands" ]
}
check 'foreign mountpoint refuses fallback to metadata' selector_foreign
selector_stacked()
{
    selector_fixture || return 1
    printf '10 1 8:1 / %s/Movie ro - ext4 /dev/sda1 ro\n11 10 8:33 / %s/Movie ro - ext4 /dev/sdc1 ro\n' "$ROOT" "$ROOT" >> "$MI"
    ! main power Movie && [ ! -s "$T/hcase/commands" ]
}
check 'stacked mountpoint refuses selection' selector_stacked
selector_no_mountinfo()
{
    selector_fixture || return 1
    : > "$MI"
    ! main power Movie && ! main power uuid-2 && [ ! -s "$T/hcase/commands" ]
}
check 'unknown mount state fails closed for short mount or metadata names' selector_no_mountinfo
add_partition()
{
    bp=$(readlink -e "$SYS/class/block/sda") || return 1
    mkdir -p "$bp/sda2/holders"
    printf '2\n' > "$bp/sda2/partition"
    printf '8:2\n' > "$bp/sda2/dev"
    ln -s "$bp/sda2" "$SYS/class/block/sda2"
}
selector_same_disk()
{
    hard_fixture; cli_fixture
    clear_mounts
    add_partition || return 1
    udevadm() { case $* in *sda1|*sda2) printf 'ID_FS_LABEL=Movie\n';; esac; }
    [ "$(resolve Movie disk)" = 'sda 41 sda' ] && ! resolve Movie volume &&
    ! resolve sda1 disk && [ "$(resolve sda1 volume)" = 'sda 41 sda1' ]
}
check 'duplicate metadata on one disk deduplicated only for disk-wide commands' selector_same_disk
bulk_fixture()
{
    hard_fixture
    cli_fixture
    clear_mounts
    add_partition || return 1
    stat() { case $* in *%u:%a*) echo 0:755;; *%u*) echo 0;; *) return 1;; esac; }
    probe() {
        case $2 in TYPE) echo ext4;; LABEL|UUID) echo "$1";; *) return 1;; esac
    }
    run() {
        printf '%s\n' "$*" >> "$T/hcase/commands"
        case $1 in
            mount)
                node=${7##*/}
                mm=$(cat "$SYS/class/block/$node/dev") || return 1
                printf '10 1 %s / %s ro - ext4 /dev/%s ro\n' "$mm" "$8" "$node" >> "$MI";;
            umount)
                [ "${BUSY_PATH:-}" != "$3" ] || return 1
                awk -v p="$3" '$5!=p' "$MI" > "$MI.new" && mv "$MI.new" "$MI";;
            *) return 1;;
        esac
    }
}
bulk_usb()
{
    bulk_fixture || return 1
    main mount usb:1-1.2 &&
    managed_mount sda 41 sda1 "$ROOT/sda1" &&
    managed_mount sda 41 sda2 "$ROOT/sda2" &&
    main unmount usb:2-1.2 &&
    nas_mounts_clear && [ ! -e "$ROOT/sda1" ] && [ ! -e "$ROOT/sda2" ] &&
    [ ! -e "$RUN/disabled/sda.41" ] &&
    [ "$(grep -c '^mount ' "$T/hcase/commands")" = 2 ] &&
    [ "$(grep -c '^umount ' "$T/hcase/commands")" = 2 ] &&
    ! grep -q '^hdparm' "$T/hcase/commands"
}
check 'public USB mount and peer unmount operate on both filesystems without energy changes' bulk_usb
bulk_busy()
{
    bulk_fixture || return 1
    main mount usb:1-1.2 || return 1
    BUSY_PATH=$ROOT/sda1
    ! main unmount usb:1-1.2 &&
    managed_mount sda 41 sda1 "$ROOT/sda1" &&
    [ ! -e "$ROOT/sda2" ] && [ ! -e "$RUN/disabled/sda.41" ] &&
    ! grep -q '^hdparm' "$T/hcase/commands"
}
check 'bulk unmount reports partial busy failure, still unmounts other volume, no standby' bulk_busy
bulk_disabled()
{
    bulk_fixture || return 1
    : > "$RUN/disabled/sda.41"
    ! main mount usb:1-1.2 && [ ! -s "$T/hcase/commands" ]
}
check 'bulk mount never implicitly enables soft-disabled disk' bulk_disabled
bulk_already_mounted()
{
    bulk_fixture || return 1
    main mount usb:1-1.2 || return 1
    # Simulate one existing RW mount. Bulk RO mount must not convert it.
    sed -i '/\/sda1 /s/ ro / rw /g' "$MI"
    [ "$(mode "$ROOT/sda1")" = rw ] &&
    main mount usb:1-1.2 &&
    [ "$(mode "$ROOT/sda1")" = rw ] && [ "$(mode "$ROOT/sda2")" = ro ] &&
    [ "$(grep -c '^mount ' "$T/hcase/commands")" = 2 ] &&
    ! grep -q '^hdparm' "$T/hcase/commands"
}
check 'bulk mount is idempotent and does not change existing modes' bulk_already_mounted
lock_wait()
{
    hard_fixture; cli_fixture
    # The independent holder uses a real flock, not a mocked lock.
    (
        exec 8>"$RUN/lock"
        flock -x 8 || exit 1
        : > "$T/hcase/locked"
        command sleep 1
    ) &
    holder=$!
    i=0
    while [ ! -e "$T/hcase/locked" ] && [ "$i" -lt 100 ]; do command sleep 0.02; i=$((i+1)); done
    if [ ! -e "$T/hcase/locked" ]; then wait "$holder"; return 1; fi
    main power sda
    rc=$?
    wait "$holder" || return 1
    [ "$rc" = 0 ] && grep -q '^hdparm -C /dev/sda$' "$T/hcase/commands"
}
check 'ordinary command waits for a real transient flock holder' lock_wait

isbusy_fixture()
{
    hard_fixture
    cli_fixture
    # Native lsfd is the only substituted diagnostic backend here.
    lsfd() { :; }
    busy_scan() { run lsfd "$@"; }
    run()
    {
        printf '%s\n' "$*" >> "$T/hcase/commands"
        [ "$1" = lsfd ] || return 1
        [ "${FAIL_LSFD:-no}" != yes ] || return 9
        if [ "${ISBUSY_EMPTY:-no}" != yes ]; then
            case $* in *'MAJ:MIN == "8:0"'*) printf '8:0 100 0 tool 7 r-- /dev/sda\n';; esac
            case $* in *'MAJ:MIN == "8:1"'*) printf '8:1 101 1000 reader cwd --- /srv/nas/film\n8:1 101 1000 reader 8 r-- /srv/nas/film/a file\n';; esac
        fi
        if [ "${ISBUSY_STALE:-no}" = yes ]; then
            printf '42\n' > "$SYS/class/block/sda/diskseq"
        fi
    }
}
isbusy_all()
{
    isbusy_fixture
    mkdir "$SYS/class/block/sda1/holders/dm-0"
    main isbusy > "$T/isbusy" &&
    grep -q '^/dev/sda ' "$T/isbusy" &&
    grep -q '^/dev/sda1 ' "$T/isbusy" &&
    grep -q '100 0 tool 7 r-- /dev/sda' "$T/isbusy" &&
    grep -q '101 1000 reader cwd --- /srv/nas/film' "$T/isbusy" &&
    grep -q 'a file' "$T/isbusy" &&
    grep -q 'kernel holder: dm-0' "$T/isbusy" &&
    [ "$(wc -l < "$T/hcase/commands")" = 1 ] &&
    grep -q '^lsfd ' "$T/hcase/commands"
}
check 'isbusy groups raw device and filesystem references and holders with one scan' isbusy_all
isbusy_select()
{
    isbusy_fixture
    main isbusy film > "$T/isbusy" &&
    grep -q '^/dev/sda1 ' "$T/isbusy" &&
    ! grep -q '^/dev/sda ' "$T/isbusy" &&
    main isbusy /dev/sda1 > "$T/isbusy" &&
    grep -q '^/dev/sda1 ' "$T/isbusy" &&
    main isbusy usb:2-1.2 > "$T/isbusy" &&
    grep -q '^/dev/sda ' "$T/isbusy" &&
    grep -q '^/dev/sda1 ' "$T/isbusy"
}
check 'isbusy reuses volume selector and reciprocal USB disk selector' isbusy_select
isbusy_empty()
{
    isbusy_fixture
    ISBUSY_EMPTY=yes
    systemctl() { return 1; }
    main isbusy /dev/sda > "$T/isbusy" &&
    grep -q 'no process references detected' "$T/isbusy" &&
    grep -q 'not an unmount safety guarantee' "$T/isbusy"
}
check 'isbusy works with inactive service and reports empty snapshot without claiming safety' isbusy_empty
isbusy_error()
{
    isbusy_fixture
    FAIL_LSFD=yes
    ! main isbusy > "$T/isbusy" &&
    ! grep -q 'no process references detected' "$T/isbusy"
}
check 'isbusy backend failure is not reported as absence of references' isbusy_error
isbusy_stale()
{
    isbusy_fixture
    ISBUSY_STALE=yes
    ! main isbusy > "$T/isbusy" &&
    ! grep -q '^/dev/sda ' "$T/isbusy"
}
check 'isbusy rejects a changed disk generation after scan' isbusy_stale
isbusy_unknown()
{
    isbusy_fixture
    ! main isbusy nonexistent && ! main isbusy usb:1-1.99 &&
    [ ! -s "$T/hcase/commands" ]
}
check 'isbusy rejects unknown targets before process scan' isbusy_unknown

# Exercise automatic diagnosis through the actual public operations.
auto_busy_fixture()
{
    cleanup_fixture
    cli_fixture
    lsfd() { :; }
    busy_scan()
    {
        printf 'lsfd %s\n' "$*" >> "$T/hcase/commands"
        [ "${FAIL_LSFD:-no}" != yes ] || return 9
        printf '8:1 101 1000 reader cwd --- /srv/nas/film\n'
    }
}
auto_busy_disable()
{
    auto_busy_fixture
    FAIL_UNMOUNT=yes
    ! main disable film --hard > "$T/auto-out" 2> "$T/auto-err" &&
    grep -q 'Usage diagnosis after failed unmount: /dev/sda1' "$T/auto-err" &&
    grep -q '101 1000 reader cwd' "$T/auto-err" &&
    [ ! -s "$T/auto-out" ] &&
    [ "$(grep -c '^lsfd ' "$T/hcase/commands")" = 1 ] &&
    [ "$(mounts sda1)" = "$ROOT/film" ] &&
    [ "$(cat "$p2/disable")" = 0 ] && [ "$(cat "$p3/disable")" = 0 ] &&
    [ ! -e "$RUN/disabled/sda.41" ] &&
    ! grep -q '^hdparm' "$T/hcase/commands"
}
check 'failed hard disable automatically diagnoses the actual volume and preserves safety guards' auto_busy_disable
auto_busy_stop()
{
    auto_busy_fixture
    FAIL_UNMOUNT=yes
    on_stop='cleanup-empty standby-all pci-unbind'
    ! main _stop 2> "$T/auto-err" &&
    grep -q '101 1000 reader cwd' "$T/auto-err" &&
    [ "$(mounts sda1)" = "$ROOT/film" ] &&
    ! grep -q '^hdparm' "$T/hcase/commands"
}
check 'failed stop reports usage without proceeding to energy procedures' auto_busy_stop
auto_busy_standby()
{
    auto_busy_fixture
    ! main standby /dev/sda 2> "$T/auto-err" &&
    grep -q 'sda1 still mounted' "$T/auto-err" &&
    grep -q '101 1000 reader cwd' "$T/auto-err" &&
    ! grep -q '^hdparm' "$T/hcase/commands"
}
check 'standby guard reports mounted volume references' auto_busy_standby
auto_busy_holder()
{
    auto_busy_fixture
    clear_mounts
    mkdir "$SYS/class/block/sda1/holders/dm-0"
    ! main standby /dev/sda 2> "$T/auto-err" &&
    grep -q 'kernel holder: dm-0' "$T/auto-err" &&
    ! grep -q '^hdparm' "$T/hcase/commands"
}
check 'standby holder guard reports direct holder' auto_busy_holder
auto_busy_failure()
{
    auto_busy_fixture
    FAIL_UNMOUNT=yes FAIL_LSFD=yes
    ! main unmount film 2> "$T/auto-err" &&
    grep -q 'Usage diagnosis incomplete' "$T/auto-err" &&
    [ "$(mounts sda1)" = "$ROOT/film" ] &&
    ! grep -q '^hdparm' "$T/hcase/commands"
}
check 'diagnostic failure never converts failed unmount into success' auto_busy_failure
auto_busy_success()
{
    auto_busy_fixture
    main unmount film &&
    nas_mounts_clear && ! grep -q '^lsfd ' "$T/hcase/commands"
}
check 'successful unmount does not invoke usage diagnosis' auto_busy_success
printf '%s passed, %s failed\n' "$pass" "$fail_count"
[ "$fail_count" = 0 ]
