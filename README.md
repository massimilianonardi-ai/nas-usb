# NAS-USB 0.2.1 — implementazione POSIX shell

Sostituisce integralmente la versione Python 0.1.0. Il programma, l'installer e i test sono script `#!/bin/sh` con sintassi POSIX; nessuna dipendenza da Python, Bash, jq, librerie aggiuntive o interpreti applicativi. Gli strumenti Linux usati (systemd, udev, sysfs, util-linux, GNU coreutils, hdparm) sono volutamente specifici della piattaforma. Non è un software portabile su altri kernel.

## Architettura e responsabilità

Ubuntu gestisce i dischi di tutti gli hub esterni del controller PCI USB dedicato, nella VM. Dischi direttamente collegati a quel controller, dischi virtuali, altri controller e dispositivi non SCSI di tipo disco sono esclusi. Non occorre mappare i singoli dischi. La selezione è verificata nuovamente prima delle operazioni che modificano lo stato; diskseq, sysfs e major/minor riducono le race di hotplug, ma non le eliminano. Non scollegare o sostituire i dischi mentre un comando è in corso. Non usare altri automounter o processi che accedano direttamente ai block device. I controlli delle mount namespace e dei mount estranei sono limitati alla namespace del servizio; nessun altro servizio deve montare questi dispositivi in namespace separate.

Home Assistant può accendere l'hub e avviare la VM; al termine dello shutdown ordinato della VM può spegnere l'hub. Non è necessario che HA interagisca con nas-usb. Questo pacchetto non implementa le automazioni HA, Samba, Cockpit o Jellyfin.

## Installazione e aggiornamento

```sh
sudo apt install util-linux coreutils grep sed systemd udev hdparm
sudo ./install.sh
sudo nas-usb controllers
sudoedit /etc/nas-usb/nas-usb.conf
```

L'installer non abilita né avvia il servizio. Se è presente 0.1.0, arrestarlo e verificare che nessun filesystem NAS sia ancora montato. Il vecchio JSON non è utilizzato; rimane sul disco e i valori vanno riportati nel nuovo file. Non disinstalla Python da Ubuntu. Se la versione precedente era già abilitata, l'abilitazione systemd preesistente non viene rimossa: disabilitarla prima di aggiornare e riabilitarla solo dopo il collaudo.

```ini
controller=0000:00:05.0
startup_wait=15
standby_minutes=30
gid=0
```

Indirizzo PCI esemplificativo: usare quello visto **nel guest**. `controllers` mostra nome kernel, diskseq e controller dei dischi dietro hub; collegare un disco di prova prima di eseguirlo. `startup_wait` è una grazia iniziale 0–60 secondi, seguita da udev settle; in assenza di inventario atteso non si può garantire che tutti i dischi siano già stati rilevati. `standby_minutes`: 0, 1–20, 30, 60, 90, 120. `gid`: gruppo numerico per NTFS, FAT ed exFAT, inizialmente root; ext e XFS mantengono i permessi nativi. La configurazione è letta come dati, mai eseguita.

## CLI

| Comando | Comportamento |
|---|---|
| `controllers` | Scoperta dei controller con dischi dietro hub |
| `list` | Dischi, partizioni, mount, proprietà filesystem in cache udev |
| `status` | Stato dei mount e disattivazione logica |
| `start`, `stop` | Wrapper systemctl |
| `rescan` | Rilevamento e mount RO dei nuovi filesystem, esclusi i dischi disabilitati |
| `enable DISK` | Montaggio dei filesystem supportati e timer |
| `disable DISK` | Unmount e standby, esclusione dal rescan fino a enable o riavvio del servizio |
| `mount PARTITION`, `unmount PARTITION` | Mount RO o unmount di un singolo filesystem |
| `remount TARGET ro`, `remount TARGET rw` | Unmount e nuovo mount con tentativo di ripristino in caso di errore |
| `standby DISK` | hdparm -y solo dopo verifica che nessun filesystem del disco sia montato o in uso come swap/holder |
| `wake DISK` | Lettura diretta di un blocco, senza mount |
| `power DISK` | hdparm -C |

Target: nome kernel, `/dev/sdX`, `/dev/sdX1` oppure UUID/label univoca (nomi che sembrano nomi kernel sono riservati a questi ultimi). Per UUID/label vengono interrogati i filesystem, il che può risvegliare dischi. Le modalità RW e lo stato disabled non persistono oltre il riavvio del servizio. Rescan può rimontare una partizione smontata manualmente. Remount di un disco opera su tutte le partizioni supportate già montate, non è atomico. Non è previsto hotplug automatico; `rescan` è esplicito.

## Mount e arresto

Mount root `/srv/nas`, root:root, 0755. Nome sanificato da label, altrimenti UUID o nome kernel; collisioni risolte con suffisso UUID/nome kernel, nell'ordine di rilevamento. Non rinomina mount esistenti: se due label sono uguali il nome assegnato può dipendere dall'ordine di scoperta. Directory non montate mode 000. Non usare file manager o client Samba con privilegi root. Supporto iniziale ext2/3/4, XFS, NTFS (ntfs3), exFAT, FAT. Nessuna formattazione, riparazione automatica, LVM, RAID, LUKS, Btrfs, APFS o HFS+. Anche eventuali partizioni tecniche FAT sono candidate: controllare l'inventario. RO predefinito; ext3/4 noload e XFS norecovery. RO non equivale a protezione hardware dalle scritture; un filesystem non pulito potrebbe non montarsi o risultare incoerente. Driver e bridge da verificare. Non forzare mount di volumi non puliti.

Lo stato sotto `/run/nas-usb/` registra proprietà dei mount (sysfs, major/minor, diskseq) e disattivazioni, non un inventario persistente. `flock` serializza i comandi. Per ogni mount viene installato un drop-in temporaneo systemd `Before=nas-usb.service`, affinché il servizio possa eseguire unmount e standby prima dell'arresto della relativa unità mount. **La correttezza dell'ordinamento effettivo va verificata in Ubuntu**, prima di abilitare l'avvio automatico. `ExecStopPost` esegue il cleanup anche dopo un avvio fallito. Samba è ordinato prima del cleanup nello shutdown normale, quando partecipa alla stessa transazione; l'arresto manuale e le dipendenze di Samba dovranno essere integrati separatamente. Il servizio non esegue umount lazy o forzati, né sync globale; umount effettua il flush del filesystem. Gli errori di un disco non impediscono di tentare gli altri, ma impediscono lo standby del disco con unmount fallito. Systemd continua lo shutdown anche quando ExecStopPost fallisce. Timeout per singolo comando 45s (+3s per terminazione), timeout unità 900s. I timeout non risolvono necessariamente I/O bloccato nel kernel. Lo stato stopped della VM non certifica l'integrità dei dischi.

## Primo collaudo (un disco con dati salvati altrove)

```sh
sudo nas-usb list
sudo systemctl start nas-usb
sudo nas-usb status
findmnt -R /srv/nas
sudo journalctl -u nas-usb -b --no-pager
```

Verificare per ogni mount effettivo:

```sh
systemctl show -p Before -p After "$(systemd-escape --path --suffix=mount /srv/nas/NOME_REALE)"
```

`Before` deve comprendere `nas-usb.service`. Se non compare o si rilevano cicli, fermare il collaudo e non abilitare il servizio. Poi, sostituendo i nomi dei dispositivi con quelli reali:

```sh
sudo nas-usb disable /dev/sdX
sudo nas-usb power /dev/sdX
sudo nas-usb enable /dev/sdX
sudo nas-usb remount /dev/sdX1 rw
sudo nas-usb remount /dev/sdX1 ro
sudo systemctl stop nas-usb
sudo journalctl -u nas-usb -b --no-pager
```

Provare `disable` con una seconda shell che ha cwd nel filesystem: deve fallire e non chiamare hdparm -y; uscire e riprovare. Provare RW soltanto con dati di test. Non spegnere la presa con la VM accesa. Solo dopo esito positivo:

```sh
sudo systemctl enable --now nas-usb
```

Eseguire uno shutdown ordinato da Proxmox, verificare VM stopped e poi spegnere l'hub. Riaccendere, consultare il journal del boot precedente (richiede log persistenti) e ripetere progressivamente con più dischi. Verificare che i timeout dell'orchestratore siano adeguati. Non usare forceStop.

## Verifiche di sviluppo

`sh -n` sugli script, test con dash e BusyBox ash (25 casi ciascuno) con sysfs simulato e mock delle operazioni di I/O; `systemd-analyze verify` con percorso eseguibile locale. Non sono stati eseguiti mount o hdparm reali, avvio/arresto della VM, né test di integrazione hardware. Questa è una versione di collaudo, non una release stabile. I test possono essere ripetuti senza root con `sh test-nas-usb.sh`.

## Correzione 0.2.1

`volumes()` conserva il nome del disco padre e il suo `diskseq` prima di sostituire i parametri posizionali con l'elenco delle partizioni. La versione 0.2.0 passava invece i nomi delle partizioni al controllo di identità, impedendo il mount. Aggiunti tre test di regressione: una partizione, due partizioni, filesystem direttamente sul disco. Nessun cambiamento alle politiche di mount, ai flag delle partizioni o alla configurazione.
