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
printf '%s passed, %s failed\n' "$pass" "$fail_count"
[ "$fail_count" = 0 ]
