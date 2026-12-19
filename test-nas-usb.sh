#!/bin/sh
# Unit tests, no privileged operations or real block devices.
set -u
cd "$(dirname "$0")" || exit 1
T=$(mktemp -d) || exit 1
trap 'rm -rf "$T"' 0
trap 'exit 1' 1 2 3 15
sed '$d' nas-usb > "$T/functions.sh"
. "$T/functions.sh"
SYS=$T/sys RUN=$T/run ROOT=$T/nas MI=$T/mountinfo SWAPS=$T/swaps
controller=0000:00:05.0 gid=123 standby_minutes=30
mkdir -p "$SYS/class/block" "$RUN/mounts" "$RUN/disabled" "$ROOT"
: > "$MI"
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
check 'exfat group RW' test "$(options exfat rw)" = rw,nosuid,nodev,noexec,noatime,uid=0,gid=123,fmask=0117,dmask=0007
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
verify() { return 0; }
record sda 41 sda1 > "$RUN/mounts/film"
printf '10 1 8:1 / %s/film ro - ext4 /dev/sda1 ro\n' "$ROOT" > "$MI"
check 'mount ownership' owned sda 41 sda1 "$ROOT/film"
wrong_generation() { ! owned sda 99 sda1 "$ROOT/film"; }
check 'mount ownership generation check' wrong_generation
foreign_mount() { ! owned sda 41 sda1 "$ROOT/foreign"; }
check 'foreign mount rejected' foreign_mount
check 'mount mode' test "$(mode "$ROOT/film")" = ro
busy_node() { ! unused_node sda1; }
check 'mounted volume not unused' busy_node
# Command mock logs any attempted mutation; umount can be made to fail.
run() {
    printf '%s\n' "$*" >> "$T/commands"
    case $1 in umount) [ "${FAIL_UNMOUNT:-no}" = no ] || return 1; : > "$MI";; esac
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
    mkdir -p "$SYS/class/block" "$SYS/bus/pci/devices" "$RUN/mounts" "$RUN/disabled" "$RUN/hard" "$ROOT" "$p2" "$p3"
    chmod 755 "$ROOT"
    ln -s "$pci" "$SYS/bus/pci/devices/$controller"
    printf '0x0c0330\n' > "$pci/class"
    printf '09\n' > "$h2/bDeviceClass"; printf '09\n' > "$h3/bDeviceClass"
    printf '480\n' > "$h2/speed"; printf '5000\n' > "$h3/speed"
    printf '0\n' > "$p2/disable"; printf '0\n' > "$p3/disable"
    ln -s "$p3" "$p2/peer"; ln -s "$p2" "$p3/peer"
    : > "$MI"; printf 'Filename Type Size Used Priority\n' > "$SWAPS"
    : > "$T/hcase/commands"
    attach_disk sda 41 "$h2" 1-1.2 "$p2" serial-1
    old_record=$RUN/hard/1-1.2
    record sda 41 sda1 > "$RUN/mounts/film"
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
        umount) [ "${FAIL_UNMOUNT:-no}" = no ] || return 1; : > "$MI";;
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
hard_busy() { hard_fixture; FAIL_UNMOUNT=yes; ! hard_disable sda 41 && ! grep -q '^hdparm\|^sh ' "$T/hcase/commands" && [ ! -e "$old_record" ]; }
check 'hard sleep refused after unmount failure' hard_busy
enter_hard() {
    hard_fixture
    hard_disable sda 41 && [ "$(hard_state "$old_record")" = hard-sleep ] && [ ! -e "$SYS/class/block/sda" ] &&
    [ "$(sed -n '1p' "$T/hcase/commands")" = "umount -- $ROOT/film" ] &&
    [ "$(sed -n '2p' "$T/hcase/commands")" = 'hdparm -y /dev/sda' ] &&
    [ "$(cat "$p2/disable")$(cat "$p3/disable")" = 11 ] &&
    [ "$(hard_lookup usb:1-1.2)" = "$old_record" ]
}
check 'hard sleep unmount then standby then disable both ports' enter_hard
recover_changed_name() {
    enter_hard || return 1
    RECONNECT=yes
    [ "$(hard_reconnect "$old_record")" = 'sdz 42 sdz' ] && [ -f "$RUN/disabled/sdz.42" ] && [ ! -d "$old_record" ] && [ ! -s "$MI" ]
}
check 'reconnect polls and verifies changed name and diskseq' recover_changed_name
recover_peer() { enter_hard || return 1; RECONNECT=superspeed; [ "$(hard_reconnect "$old_record")" = 'sdz 42 sdz' ] && [ -f "$RUN/disabled/sdz.42" ]; }
check 'reconnect on companion port' recover_peer
recover_timeout() { enter_hard || return 1; ! hard_reconnect "$old_record" && [ -d "$old_record" ] && [ "$(hard_state "$old_record")" = recovery-required ]; }
check 'timeout retains reservation and does not mount' recover_timeout
recover_mismatch() {
    enter_hard || return 1; RECONNECT=mismatch
    ! hard_reconnect "$old_record" && [ -d "$old_record" ] && [ "$(hard_record_for_disk sdz)" = "$old_record" ] && [ ! -s "$MI" ]
}
check 'identity mismatch retains reservation' recover_mismatch
partial_disable() {
    hard_fixture; FAIL_PORT=$p2:1
    ! hard_disable sda 41 && [ -d "$old_record" ] && [ "$(hard_state "$old_record")" = recovery-required ] && [ "$(hard_record_for_disk sda)" = "$old_record" ]
}
check 'partial disable retains recovery record' partial_disable
recover_partial() { partial_disable || return 1; FAIL_PORT=; [ "$(hard_reconnect "$old_record")" = 'sda 41 sda' ] && [ ! -e "$old_record" ]; }
check 'partial disable recoverable by explicit enable or wake' recover_partial
scan_reservation() {
    recover_mismatch || return 1
    activate_disk() { echo "activated $1" >> "$T/hcase/commands"; }
    scan && ! grep -q '^activated' "$T/hcase/commands"
}
check 'rescan never mounts a disk on reserved port' scan_reservation
stop_hard() {
    enter_hard || return 1
    : > "$T/hcase/commands"
    stop_all && [ ! -s "$T/hcase/commands" ] && [ -d "$old_record" ]
}
check 'shutdown leaves disconnected disk alone' stop_hard
stop_reserved() {
    recover_mismatch || return 1
    : > "$T/hcase/commands"
    ! stop_all && [ ! -s "$T/hcase/commands" ]
}
check 'shutdown does not touch unverified replacement' stop_reserved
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
    : > "$MI"; rm -f "$RUN/mounts/film"
    hard_disable sda 41 && [ "$(hard_state "$RUN/hard/2-1.2")" = hard-sleep ] && [ ! -e "$SYS/class/block/sda" ]
}
check 'USB3 hard sleep disables USB2 companion first' usb3_sleep
nested_port() {
    hard_fixture
    nh=$h2/1-1.4; np=$nh/1-1.4:1.0/1-1.4-port3
    mkdir -p "$np"; echo 09 > "$nh/bDeviceClass"; echo 0 > "$np/disable"
    attach_disk sdc 51 "$nh" 1-1.4.3 "$np" serial-2
    [ "$(port_for_disk sdc)" = "$np" ] && [ "$(scope sdc)" = "$controller" ]
}
check 'discover disks behind cascaded hub' nested_port
multi_disk_isolation() {
    nested_port || return 1
    hard_disable sda 41 && [ -e "$SYS/class/block/sdc" ] && [ "$(cat "$np/disable")" = 0 ] && [ "$(hard_state "$old_record")" = hard-sleep ] && ! hard_record_for_disk sdc >/dev/null
}
check 'hard sleep affects only selected disk on multi-disk hub' multi_disk_isolation
single_port() {
    hard_fixture; rm -f "$p2/peer" "$p3/peer"
    hard_disable sda 41 && [ "$(hard_state "$old_record")" = hard-sleep ] && [ "$(cat "$p3/disable")" = 0 ]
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
    enter_hard || return 1; RECONNECT=yes
    id() { echo 0; }; config() { :; }; stat() { echo 0:755; }; systemctl() { return 0; }
    main wake usb:1-1.2 && grep -q '^hdparm --read-sector 0 /dev/sdz$' "$T/hcase/commands" && [ -f "$RUN/disabled/sdz.42" ] && [ ! -s "$MI" ]
}
check 'wake reconnects without mounting and keeps soft disable' wake_cli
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
    main wake usb:1-1.2 && [ -f "$RUN/disabled/sdz.42" ] && [ ! -s "$MI" ] &&
    main enable usb:1-1.2 && [ "$(cat "$T/hcase/activated")" = 'sdz 42' ] && [ ! -f "$RUN/disabled/sdz.42" ]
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
    [ "$(hard_lookup usb:2-1.2)" = "$old_record" ] && main wake usb:2-1.2 && [ -f "$RUN/disabled/sdz.42" ]
}
check 'hard-sleep target accepts peer alias' hard_peer_target
wake_error() {
    enter_hard || return 1; cli_fixture; RECONNECT=yes; FAIL_WAKE=yes
    ! main wake usb:1-1.2 && [ -f "$RUN/disabled/sdz.42" ] && [ ! -s "$MI" ] &&
    [ ! -e "$T/hcase/activated" ] && main enable usb:1-1.2 && [ "$(cat "$T/hcase/activated")" = 'sdz 42' ]
}
check 'failed read returns error and leaves connected disk disabled' wake_error
unknown_usb() {
    hard_fixture; cli_fixture
    ! main wake usb:1-1.99 && ! main mount usb:1-1.2 && [ ! -s "$T/hcase/commands" ]
}
check 'unknown USB target and USB partition operations refused' unknown_usb
ambiguous_usb() {
    hard_fixture; cli_fixture
    attach_disk sdc 51 "$h3" 2-1.2 "$p3" serial-2
    ! main wake usb:1-1.2 && [ ! -s "$T/hcase/commands" ]
}
check 'ambiguous physical port target rejected without I/O' ambiguous_usb
reserved_usb() {
    recover_mismatch || return 1; cli_fixture
    ! main enable /dev/sdz && ! main enable usb:2-1.2 && [ ! -e "$T/hcase/activated" ]
}
check 'peer alias does not bypass hard-sleep identity check' reserved_usb
# 0.3.2: explicit recovery, not an alternative to identity-checked wake.
release_empty() {
    enter_hard || return 1; cli_fixture; : > "$T/hcase/commands"
    main release usb:1-1.2 && [ ! -e "$old_record" ] &&
    [ "$(cat "$p2/disable")$(cat "$p3/disable")" = 00 ] &&
    [ "$(wc -l < "$T/hcase/commands")" -eq 2 ] && ! grep -Eq '^hdparm|^mount|^umount' "$T/hcase/commands" && [ ! -e "$T/hcase/activated" ]
}
check 'release empty reserved port enables both sides without mounting or ATA I/O' release_empty
release_replacement() {
    recover_mismatch || return 1; cli_fixture; : > "$T/hcase/commands"
    main release usb:2-1.2 && [ ! -e "$old_record" ] && [ ! -s "$T/hcase/commands" ] && [ ! -e "$T/hcase/activated" ] &&
    [ "$(resolve_usb usb:1-1.2)" = 'sdz 42 sdz' ] && main rescan && [ "$(cat "$T/hcase/activated")" = 'sdz 42' ]
}
check 'release mismatch via peer allows subsequent explicit rescan' release_replacement
release_failed_port() {
    enter_hard || return 1; cli_fixture; FAIL_PORT=$p2:0
    ! main release usb:1-1.2 && [ -d "$old_record" ] && [ "$(cat "$p3/disable")" = 0 ] && [ "$(cat "$p2/disable")" = 1 ] &&
    FAIL_PORT= && main release usb:1-1.2 && [ ! -e "$old_record" ]
}
check 'partial release failure retains reservation for retry' release_failed_port
release_bad_topology() {
    enter_hard || return 1; cli_fixture; rm -f "$p3/peer"; : > "$T/hcase/commands"
    ! main release usb:1-1.2 && [ -d "$old_record" ] && [ ! -s "$T/hcase/commands" ]
}
check 'release refuses changed peer topology before writes' release_bad_topology
release_unknown() {
    hard_fixture; cli_fixture
    ! main release usb:1-1.2 && ! main release /dev/sda && ! main release && [ ! -s "$T/hcase/commands" ]
}
check 'release rejects unreserved or invalid targets' release_unknown
release_inactive() {
    enter_hard || return 1; cli_fixture; systemctl() { return 1; }
    main release usb:1-1.2 && [ ! -e "$old_record" ]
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
    : > "$RUN/mounts/old"; : > "$RUN/mounts/nested"; : > "$RUN/disabled/sda.41"; : > "$RUN/disabled/sda.40"; : > "$RUN/disabled/sdz.9"
    mkdir -p "$old_record"
    printf '11 1 8:2 / %s/nested/sub ro - ext4 /dev/other ro\n' "$ROOT" >> "$MI"
    main release --stale && [ -f "$RUN/mounts/film" ] && [ -f "$RUN/mounts/nested" ] && [ ! -e "$RUN/mounts/old" ] &&
    [ -d "$ROOT/old" ] && [ -f "$RUN/disabled/sda.41" ] && [ ! -e "$RUN/disabled/sda.40" ] && [ ! -e "$RUN/disabled/sdz.9" ] && [ -d "$old_record" ] && [ ! -s "$T/hcase/commands" ]
}
check 'stale cleanup preserves mounts, nested mounts, live flags, directories and reservations' stale_cleanup
stale_missing_mountinfo() {
    hard_fixture; cli_fixture; rm -f "$MI"
    ! main release --stale && [ -f "$RUN/mounts/film" ]
}
check 'stale cleanup fails closed with missing mountinfo' stale_missing_mountinfo
stale_reused_name() {
    hard_fixture; cli_fixture; printf '1 0 0:1 / / rw - rootfs rootfs rw\n' > "$MI"
    record sda 40 sda1 > "$RUN/mounts/film"; probe() { case $2 in LABEL) echo film;; UUID) echo uuid-1;; esac; }
    [ "$(choose_path sda 41 sda1)" = "$ROOT/film--uuid-1" ] && main release --stale && [ "$(choose_path sda 41 sda1)" = "$ROOT/film" ]
}
check 'stale mount ownership cleanup restores original label path' stale_reused_name
printf '%s passed, %s failed\n' "$pass" "$fail_count"
[ "$fail_count" = 0 ]
