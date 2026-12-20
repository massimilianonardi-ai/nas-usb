# NAS-USB — hardware investigation and shutdown evidence

Updated: 2026-12-20. Reference implementation: v0.3.2, commit 13aa53ca3fb058cc4871329eee7332f6911a33e7.

## Test environment

Proxmox on GMKtec; Ubuntu Server guest with dedicated AMD USB controller (1022:151e), guest BDF 0000:01:00.0, xhci_hcd. Powered Amazon Basics 10-port USB hub. The two test disks are Seagate ST9500325AS, NTFS label Movie, UUID 84682FAB682F9B46 and F60CA5DF0CA59ADF. Kernel disk names and USB bus numbers are session-specific. Do not copy the addresses into the implementation. Keep the hub powered during shutdown tests, and observe LEDs and spindle rotation separately.

The PCI controller exposes a USB2 root hub (bus 9, 480 Mb/s) and USB3 root hub (bus 10, 10 Gb/s). Each external hub chain has three VIA hubs (USB2 2109:2817; USB3 2109:0817, 5 Gb/s). First and second internal hubs use port 4 for the next hub. USB2/USB3 companion ports refer to the same physical connector.

| Physical port | USB2 location | USB3 companion topology | Charging | Observed after ordinary shutdown |
|---|---|---|---|---|
| 1 | 9-1.3 | 10-1.3 | yes | stopped |
| 2 | 9-1.2 | 10-1.2 | yes | stopped |
| 3 | 9-1.1 | 10-1.1 | yes | stopped |
| 4 | 9-1.4.3 | 10-1.4.3 | no | rotating |
| 5 | 9-1.4.2 | 10-1.4.2 | no | rotating |
| 6 | 9-1.4.1 | 10-1.4.1 | no | rotating |
| 7 | 9-1.4.4.3 | 10-1.4.4.3 | no | rotating |
| 8 | 9-1.4.4.2 | 10-1.4.4.2 | no | rotating |
| 9 | 9-1.4.4.1 | 10-1.4.4.1 | no | rotating |
| 10 | 9-1.4.4.4 | 10-1.4.4.4 | no | rotating |

The map is recovered from the operator's earlier test discussion; ordering of ports 7–8 was initially inferred, while the actual sysfs addresses .2 and .3 and their reciprocal peers are present in the recovered terminal log. USB3 locations describe companion topology, not a claim that every disk was tested at SuperSpeed on every physical port.

## Findings

- v0.3.1 journal: both NTFS filesystems unmounted, ATA standby commands succeeded, systemd stopped service, VM restarted and mounted RO. Both disks reported standby after manual service stop, hub LEDs stayed on. During full VM shutdown both hub LEDs went out, but one disk remained rotating. Swapping the two disks with their own cables swapped the outcome: port 1 stopped, port 10 rotated.
- Operator's subsequent campaign: ports 1–3 regular, 4–10 anomalous. Linux-only shutdown (service inactive) also exhibited the anomaly; ATA standby alone insufficient. Per-disk hard sleep, direct USB port disable, hub cascade/root port disable, and PCI driver unbind were reported effective. This isolates the observed behavior to the hub/USB path rather than the NAS-USB mount lifecycle or one HDD.
- Exact electrical mechanism unknown: no VBUS measurement. A temporary power loss/reapplication or USB/bridge reset could explain spin-up. A dark hub LED is not evidence of electrical disconnection; ATA reported standby is not evidence that the disk stays stopped.
- The system design can select a strategy for different hardware; do not encode this particular hub topology in product code.

## Recovered commands and test conditions

All destructive-to-connectivity experiments were on unmounted test disks without holders or swap, with NAS-USB stopped/disabled when isolating Linux. Check current inventory first; do not use these literal addresses on another machine. The following are historical commands, not an instruction to run them blindly.

### ATA and individual ports

Recovered terminal log (two ST9500325AS on 9-1.4.4.2 and .3):
```sh
lsblk -o NAME,MODEL,TRAN,UUID,MOUNTPOINTS
sudo sync
sudo hdparm -y /dev/sdb
sudo hdparm -y /dev/sdc
sudo hdparm -C /dev/sdb
sudo hdparm -C /dev/sdc
for n in 2 3; do
    p="/sys/bus/usb/devices/9-1.4.4:1.0/9-1.4.4-port$n"
    echo 1 | sudo tee "$p/peer/disable"
    echo 1 | sudo tee "$p/disable"
done
lsusb -t
lsblk
for n in 2 3; do
    p="/sys/bus/usb/devices/9-1.4.4:1.0/9-1.4.4-port$n"
    cat "$p/disable" "$p/peer/disable"
done
```
Both ATA states were standby before disconnection. Peer-first disables both USB speeds; reverse transition prefers SuperSpeed first. v0.3.2 already implements this with identity checks and recovery reservations. Hard sleep is not merely raw port disable, and wake is not merely raw port enable.

### Hub cascade and root hub

Recovered operator report: setting both root ports to disable=1 removed external hubs and disks, left root hubs visible; all disks stayed stopped after VM shutdown. Before: both attributes 0. Root path and peer:
```sh
p=/sys/bus/usb/devices/9-0:1.0/usb9-port1
cat "$p/disable" "$p/peer/disable"
echo 1 | sudo tee "$p/peer/disable"
echo 1 | sudo tee "$p/disable"
lsusb -t
lsblk
```
Companion: 10-0:1.0/usb10-port1. Cascade paths reconstructed from topology: 9-1:1.0/9-1-port4 and 9-1.4:1.0/9-1.4-port4, plus corresponding bus 10 paths. Cascade isolation was reported effective; complete raw logs for those tests were not recovered. Re-enabling via disable=0 is the reciprocal operation, not a claim of independent electrical power control.

### PCI controller

Recovered commands/diagnostics from the subsequent test discussion:
```sh
pci=/sys/bus/pci/devices/0000:01:00.0
lspci -nnk -s 01:00.0
readlink -f "$pci/driver"
cat "$pci/power_state" "$pci/power/control" "$pci/power/runtime_status"
ls -l "$pci/reset" "$pci/reset_method"
echo 0000:01:00.0 | sudo tee /sys/bus/pci/drivers/xhci_hcd/unbind
lsusb -t
lsblk
echo 0000:01:00.0 | sudo tee /sys/bus/pci/drivers/xhci_hcd/bind
lsusb -t
lsblk
```
Unbind removed the root hubs and downstream devices; controller reported D0, disks stopped, and remained stopped after shutdown. Bind restored both root hubs, external hub chain and disks. Subsequent VM boot independently restored the topology and active/idle disks. No PCI power-state write or reset is required by these findings; do not infer that PCI D3 or VBUS power-off was tested.

## Validation provenance

Original 19 December journal and 20 December individual-port terminal excerpts were available; subsequent root-port and PCI outcomes and full port mapping were recovered from prior conversation context/operator report, not a complete raw transcript. Do not represent reconstructed paths or observations as new physical tests. v0.3.2's 68 Dash simulated tests passed on Ubuntu; BusyBox is outside the product requirements. Subsequent hardware tests are evidence for the strategy, not proof of a later release's implementation.


## v0.4.0 — reference-VM validation, 2026-12-20

Exact tested revision: c0734202e3a150e557fac78877dc16a68d2465a7. Operator verified nas-usb blob fb3648e0c081d27637f7daf9f3465a27f0646b81 and test blob 17e289f6165a8cd2e3c27930194468cc5a9f1d5c. Ubuntu Server guest / Proxmox, dedicated xHCI BDF 0000:01:00.0, powered Amazon Basics hub and two ST9500325AS NTFS disks on physical ports 1 and 10. Tests executed by the operator; evidence from supplied terminal logs, not assistant-side hardware access.

| Test scope | Observed result |
|---|---|
| 01–04: syntax, Dash suite, installation, empty hub | 89/89 simulated cases passed on reference VM, matching source hashes; 26/26 port attributes enabled. |
| 05–08: manual root and PCI transitions, empty powered hub | All exit 0; root disable retained root hubs and driver, PCI unbind removed both root hubs and driver while BDF remained D0; both inverse operations restored topology. |
| 09–12: default start/stop | Both disks discovered and mounted RO, duplicate labels disambiguated, ATA timer 30 min, unmount before standby, restart restored both mounts. |
| 13–16: individual operations | Mount/unmount, RW/RO, soft disable/rescan/enable, hard disable/rescan/wake/enable succeeded; other disk unaffected; hdparm -C reported standby even after ordinary wake, so actual spindle wake not independently established. |
| 17–19: recovery | Release succeeded, immediate rescan could precede reenumeration, both peer attributes returned 0, later rescan restored disk; stale disabled records removed, live mount records preserved. Physical unplug during empty-port test not explicitly recorded; identity mismatch and stale mount-record deletion covered by automated suite. |
| 20–23: configured lifecycle | none, hard-sleep/wake, USB root isolation and PCI isolation all succeeded on same-boot stop/start with both disks; RO restored. Enumeration reversed after PCI bind, as expected under existing label-collision policy. |
| 24–25: safeguards | Direct standby-all/root-disable/pci-unbind rejected mounted filesystems. Busy unmount failed, other volume unmounted, no stop procedure ran, both devices remained connected, subsequent start restored mounts. systemctl stop exit 0 despite ExecStopPost exit 1 and failed unit; inspect unit state/journal. |
| 26–28: boot lifecycle with PCI policy | Service enabled; actual VM shutdown journal shows ordered cleanup, standby and unbind, successful unit stop. Next boot automatic service startup and both RO mounts succeeded. Operator explicitly confirmed that the hub remained connected to its power supply after VM shutdown, all hub-port LEDs and disk-enclosure LEDs were off, and all connected HDD platters were stationary. |

Installed configuration (deployment-specific, not product defaults):

```ini
controller=0000:01:00.0
startup_wait=15
standby_minutes=30
wake_timeout=30
gid=0
on_start=pci-bind
on_stop=standby-all pci-unbind
```

Final journal (guest UTC, 20 December):
- 16:38:14 — Stopping service; both mount paths unmounted; standby-all, standby commands for sdb and sdc, pci-unbind.
- 16:38:15 — Deactivated successfully; stopped service.
- 16:38:53 — next boot, starting service; pci-bind.
- 16:39:11–13 — sdb1 and sdc1 mounted RO; both standby timers set to 241 (30 minutes).
- 16:39:13 — Finished service. systemctl reports enabled and active; xHCI bound, USB2/USB3 topology restored.
- Final inventory: port 1, usb:9-1.3, sdb diskseq 11, UUID 84682FAB682F9B46, /srv/nas/Movie; port 10, usb:9-1.4.4.4, sdc diskseq 18, UUID F60CA5DF0CA59ADF, /srv/nas/Movie--F60CA5DF0CA59ADF.

Functional validation on this reference installation passed, including full VM shutdown/start. No implementation changes during validation. Final operator confirmation establishes the intended stopped-disk condition while the hub remains powered: all port and enclosure LEDs off, all HDD platters stationary. Observation duration was not quantified; no VBUS measurement or electrical cutoff claim. The original shutdown spin-up problem is resolved for the tested installation. PCI isolation is the selected deployment policy; product defaults remain unchanged. HA-controlled mains power remains a separate integration task.
