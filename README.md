# NAS-USB 0.5.9 — implementazione POSIX shell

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
wake_timeout=30
on_start=none
on_stop=standby-all
```

Indirizzo PCI esemplificativo: usare quello visto **nel guest**. `controllers` mostra nome kernel, diskseq e controller dei dischi dietro hub; collegare un disco di prova prima di eseguirlo. `startup_wait` è una grazia iniziale 0–60 secondi, seguita da udev settle; in assenza di inventario atteso non si può garantire che tutti i dischi siano già stati rilevati. `standby_minutes`: 0, 1–20, 30, 60, 90, 120. La vecchia chiave `gid` è accettata per compatibilità (valore numerico 0–2147483647), ma non influenza più i mount; può essere rimossa dalla configurazione. `wake_timeout`: 1–300 secondi di polling per riconoscimento del disco o disconnessione (oltre al tempo delle operazioni di sistema). Default 30, anche con una configurazione precedente. La configurazione è letta come dati, mai eseguita.

## Hotplug automatico (0.5.0)

L'installer installa `90-nas-usb.rules` e `nas-usb-hotplug@.service` e ricarica udev e systemd, senza generare eventi sintetici. Il normale evento add USB con filesystem identificato avvia un oneshot con nome volume e diskseq. Sotto il lock esistente (attesa massima 600 secondi), NAS-USB verifica servizio attivo, controller/hub, identità, disabilitazioni logiche e stato delle porte. Monta solo il nuovo volume in RO con le funzioni esistenti e imposta il timer ATA del disco. Un volume già montato non viene sondato o rimontato. After e PartOf coordinano il servizio temporaneo con NAS-USB, senza avviarlo implicitamente.

Il riconoscimento del filesystem deve avvenire nell'evento add; per errori o eventi mancati resta disponibile rescan manuale. Un release della porta può generare un normale add e quindi automount. Disable resta il comando di espulsione sicura. L'hard sleep segue la semantica descritta sotto.

```sh
sudo journalctl -b -u 'nas-usb-hotplug@*.service' --no-pager
sudo nas-usb status
```

Collaudo con dischi di prova: collegamento a servizio attivo senza rescan, più partizioni e dischi, disable e reinserimento, servizio fermo, startup/shutdown e propagazione ai container. Le prove simulate non verificano il comportamento udev/systemd e l'hardware reale.

## Mountpoint temporanei (0.5.2)

Dopo uno smontaggio riuscito (unmount, disable, hard sleep o stop), NAS-USB rimuove con `rmdir` il mountpoint vuoto appena smontato, indipendentemente da chi abbia creato la directory. Il percorso deriva dal mount effettivo, verificato come gestito da NAS-USB. Se rimangono mount o non è possibile verificare il loro stato, non tenta la rimozione; se la directory non è vuota, è un symlink o non è rimovibile, la conserva. Un errore di sola rimozione viene segnalato ma non impedisce lo standby dopo unmount riuscito. Il cambio RO/RW mantiene il percorso anche durante il tentativo di ripristino. Nessun registro separato delle directory. La procedura opzionale `cleanup-empty` rimuove con `rmdir` anche le directory vuote non montate direttamente sotto `/srv/nas`, comprese quelle nascoste, senza ricorsione né distinzione per creatore. Conserva file, link simbolici, directory non vuote, mount e directory contenenti mount. Se il root è montato o lo stato dei mount è sconosciuto, salta la pulizia; le directory non rimovibili restano e vengono segnalate. La pulizia è best effort e non interrompe le procedure energetiche. Richiamabile anche a servizio fermo.

## CLI

Per il riferimento dettagliato consolidato di CLI, procedure, configurazione, identificatori e semantica degli eventi, vedere [docs/interface.md](docs/interface.md). Nomi dei comandi e chiavi di configurazione invariati; wake/enable in hard sleep accettano la nuova enumerazione.

| Comando | Comportamento |
|---|---|
| `controllers` | Scoperta dei controller con dischi dietro hub |
| `list` | Dischi, partizioni, mount, proprietà filesystem in cache udev e stato delle porte in hard sleep |
| `status` | Stato del servizio, mount, disattivazione logica e hard sleep |
| `start`, `stop` | Wrapper systemctl |
| `rescan` | Rilevamento e mount RO dei nuovi filesystem, esclusi i dischi disabilitati |
| `enable TARGET` | Eventuale riconnessione USB verificata, mount RO e timer |
| `disable DISK` | Unmount e standby, esclusione dal rescan fino a enable o riavvio del servizio |
| `disable DISK --hard` | Unmount, standby, disconnessione della porta e del peer tramite sysfs |
| `mount PARTITION`, `unmount PARTITION` | Mount RO o unmount di un singolo filesystem |
| `remount TARGET ro`, `remount TARGET rw` | Unmount e nuovo mount con tentativo di ripristino in caso di errore |
| `standby DISK` | hdparm -y solo dopo verifica che nessun filesystem del disco sia montato o in uso come swap/holder |
| `wake TARGET` | Se in hard sleep, riattiva e monta come enable; altrimenti lettura del settore 0, senza mount |
| `release usb:PORT` | Riabilita porta e peer senza mount diretto; idempotente se già abilitati |
| `release --stale` | Rimuove solo i flag disabled di vecchie istanze |
| `procedure NAME` | Esegue una procedura senza parametri, anche a servizio fermo |
| `power TARGET` | hdparm -C anche a servizio fermo; per hard sleep mostra lo stato USB e ATA sconosciuto |

Target: nome kernel o device path, posizione USB, nome breve del mount corrente oppure label/UUID. I nomi kernel (anche /dev/...) hanno precedenza; altrimenti un mount gestito attivo con nome esatto (es. Movie o Movie--UUID) precede la ricerca univoca di label/UUID nella cache udev. Il percorso completo /srv/nas/NAME seleziona esclusivamente il mount attuale. Se il mount breve non esiste si cerca la label/UUID; mount estranei, sovrapposti o stato non verificabile non consentono il fallback. Per i comandi su disco, la label/UUID di una partizione o il mountpoint identificano il disco padre; più partizioni dello stesso disco contano una volta. Ambiguità tra dischi (o tra volumi per operazioni su singolo filesystem) rifiutata. I nomi dei mount non sono identità persistenti: il disco associato a Movie può cambiare dopo lo startup. Per automazioni usare USB o UUID non in collisione con un nome di mount. USB identifica la posizione e il dispositivo attuale, non un disco storico; il peer reciproco è ammesso, e in hard sleep occorre usare la posizione USB. Con USB, mount/unmount/remount operano su tutti i filesystem del disco (mount dei supportati in RO senza alterare mount esistenti, unmount di tutti i nodi verificati, remount di tutti i supportati già montati). Nessuna atomicità tra filesystem, nessuno standby o enable implicito per mount/unmount. Mount/unmount con target non USB conservano l'ambito del volume. Rescan può rimontare volumi smontati manualmente. Le modalità RW e lo stato soft-disabled non persistono oltre il riavvio del servizio. Lo stato hard sleep deriva dalle porte correnti; allo start vengono recuperate le porte disabilitate degli hub esterni del controller dedicato. Il lock ordinario attende fino a 5 secondi, stop 60 e hotplug 600. Non utilizzare un vecchio nome kernel dopo la disconnessione.

## Mount e arresto

Dalla 0.5.9, NTFS (ntfs3), FAT ed exFAT ricevono `uid=0,gid=0,fmask=0111,dmask=0000`: proprietà root:root, permessi nominali 0666 sui file e 0777 sulle directory. Attributi e ACL del filesystem possono limitare ulteriormente l'accesso. Tutti i mount conservano `nosuid,nodev,noexec,noatime`; le directory necessitano del permesso di attraversamento. Ext2/3/4 e XFS conservano proprietari, gruppi, modalità e ACL nativi. Nessun chmod/chown dei dati. I mount restano RO per default; solo il remount RW esplicito abilita la scrittura secondo i permessi effettivi. Quando RW, tutti i processi con accesso e permessi sufficienti possono modificare o cancellare i dati, anche nei container. Non sono previste restrizioni AppArmor aggiuntive per NAS-USB.

Mount root `/srv/nas`, root:root, 0755. Nome sanificato da label, altrimenti UUID o nome kernel; collisioni risolte con suffisso UUID/nome kernel, nell'ordine di rilevamento. Non rinomina mount esistenti: se due label sono uguali il nome assegnato può dipendere dall'ordine di scoperta. Directory non montate mode 000. Non usare file manager o client Samba con privilegi root. Supporto iniziale ext2/3/4, XFS, NTFS (ntfs3), exFAT, FAT. Nessuna formattazione, riparazione automatica, LVM, RAID, LUKS, Btrfs, APFS o HFS+. Anche eventuali partizioni tecniche FAT sono candidate: controllare l'inventario. RO predefinito; ext3/4 noload e XFS norecovery. RO non equivale a protezione hardware dalle scritture; un filesystem non pulito potrebbe non montarsi o risultare incoerente. Driver e bridge da verificare. Non forzare mount di volumi non puliti.

Lo stato sotto `/run/nas-usb/` contiene solo `disabled/` (flag di disabilitazione per nome kernel e diskseq) e `lock` (flock globale). Non conserva registri dei mount o delle porte. Un mount gestito è un filesystem supportato, su dispositivo attualmente nel perimetro del controller, montato una sola volta dalla sua radice direttamente sotto /srv/nas, indipendentemente da chi l'ha montato. Sono rifiutati mount multipli, sovrapposti, percorsi estranei e, in fase di unmount, mount annidati. I mount residui sotto /srv/nas bloccano l'isolamento del controller anche se il dispositivo è scomparso. I controlli si riferiscono alla mount namespace di NAS-USB; nessun altro servizio deve gestire questi dispositivi autonomamente in namespace separate.

Nessun drop-in per i mount e nessun daemon-reload durante mount/unmount. L'ordinamento nativo systemd usa After=local-fs.target di nas-usb.service e Before=local-fs.target dei mount locali; durante lo shutdown le unità vengono arrestate nell'ordine inverso. L'installer, a servizio fermo e senza mount NAS, rimuove i vecchi registri runtime e i drop-in generati con contenuto originale, preserva i file modificati e ricarica systemd una volta. **Verificare il grafo di dipendenze effettivo e lo shutdown reale prima di considerare validata questa politica.** Un solo mount sulla VM è già stato verificato senza drop-in; non è una prova dello shutdown della 0.5.4. ExecStopPost esegue il cleanup anche dopo un avvio fallito. Samba e gli eventuali servizi container ordinati After=nas-usb.service si arrestano prima di NAS-USB durante lo shutdown comune; lo stop manuale di NAS-USB non arresta automaticamente i consumer.

Il servizio non esegue umount lazy o forzati, né sync globale; umount effettua il flush del filesystem. Gli errori di un disco non impediscono di tentare gli altri, ma impediscono lo standby del disco con unmount fallito e l'isolamento se restano mount residui. Systemd continua lo shutdown anche quando ExecStopPost fallisce. Timeout per singolo comando 45s (+3s per terminazione), timeout unità 900s. I timeout non risolvono necessariamente I/O bloccato nel kernel. Lo stato stopped della VM non certifica l'integrità dei dischi.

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

Il mount locale deve avere `Before=local-fs.target` e NAS-USB `After=local-fs.target`; verificare inoltre `local-fs.target` attivo e in conflitto con `shutdown.target`, e l'assenza di drop-in NAS-USB. Se l'ordinamento non è presente o si rilevano cicli, fermare il collaudo e non abilitare il servizio. Poi, sostituendo i nomi dei dispositivi con quelli reali:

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

`sh -n` sugli script, test con Dash (BusyBox non è un ambiente supportato) con sysfs simulato e mock delle operazioni di I/O. La unità systemd è invariata rispetto alla 0.2.1. I test automatici non eseguono mount o hdparm reali, né avvio/arresto della VM. La 0.4.0 ha superato il collaudo funzionale sulla VM di riferimento il 20 dicembre 2026, inclusi i cicli start/stop e lo shutdown/startup completo con politica PCI. Vedi [evidenze e limiti delle osservazioni hardware](docs/hardware-shutdown.md#v040--reference-vm-validation-2026-12-20). I test possono essere ripetuti senza root con `sh test-nas-usb.sh`.

## Hard sleep

Le modalità sono indipendenti dall'effettiva rotazione dei piatti:

| Modalità | Mount | Connessione USB | Risveglio ordinario |
|---|---|---|---|
| Enabled | RO/RW | Attiva | Sì, se in standby ATA |
| Disabled | No | Attiva | Possibile tramite block device |
| Hard sleep | No | Disattivata | Non tramite I/O ordinario |
| Recovery required | No (non rimontare automaticamente) | Parziale o dispositivo ancora presente con porta disabilitata | Stato incerto |

Il timer hdparm rimane invariato. Hard sleep usa gli attributi sysfs `disable` della porta foglia e dell'eventuale `peer` reciproco, senza uhubctl. Il programma valida il controller, l'hub padre e la porta, rifiuta bridge con più dischi, dispositivi compositi, peer occupati o non coerenti, e registra il soft-disable prima di disattivare la porta. Non opera sulle porte di cascata degli hub. Disabilita prima il peer vuoto, poi la porta del disco per ridurre il rischio di fallback USB. Per la riattivazione tenta prima il lato SuperSpeed. Se il kernel non espone un peer viene gestita soltanto la porta rilevata: su hardware con topologia incompleta non si garantisce l'isolamento dell'altra connessione. La disconnessione logica non garantisce il distacco VBUS né l'effettivo stato dei piatti; una volta disconnesso il disco lo stato ATA è sconosciuto. Il firmware del bridge può reagire diversamente da quello del disco WD provato.

NAS-USB interroga direttamente sysfs per conoscere porta, peer, attributo disable e presenza del dispositivo. Nessun record hard sleep. `status` mostra la posizione disabilitata ed eventualmente il peer; non mostra l'ultimo nome kernel. Wake ed enable su una porta disabilitata o parziale riabilitano la coppia e attendono un disco gestibile, senza richiedere quello precedente: il disco trovato viene attivato normalmente in RO e riceve il timer. Se la porta resta vuota dopo l'attesa, rimane abilitata per il prossimo hotplug. In caso di errore viene riportato lo stato effettivo delle porte: se entrambe risultano riabilitate ma l'enumerazione fallisce, non esiste una prenotazione che impedisca un successivo normale hotplug. Rescan non riabilita le porte disabilitate; rescan e hotplug non attivano un disco su una coppia parziale. Wake di un disco già connesso su porta abilitata resta una lettura ATA, senza mount implicito.

Allo startup, dopo le procedure configurate e startup_wait, NAS-USB riabilita le porte disabilitate degli hub esterni visibili sul controller dedicato secondo la topologia sysfs corrente. Non modifica altri controller né le porte root fuori dalla procedura configurata. Ripete la discovery per eventuali hub appena enumerati; dopo esito positivo avvia la scansione normale. Se il controller non presenta root hub o la riabilitazione fallisce, lo startup si interrompe prima dello scan. Questa politica presuppone che il controller sia dedicato. Gli HDD già disconnessi non vengono risvegliati durante lo shutdown; coppie completamente disabilitate e prive di dispositivo non impediscono la disconnessione controller-wide. Stati parziali o non verificabili impediscono l'isolamento. Nessuna garanzia elettrica VBUS o di enumerazione di hardware guasto.

### Collaudo incrementale

Usare lo stesso disco di prova (esempio `/dev/sdb`, verificare prima l'inventario), senza Samba o altri servizi concorrenti. Installare con servizio arrestato; l'installer preserva la configurazione precedente.

```sh
sudo systemctl start nas-usb
sudo nas-usb list
sudo nas-usb disable /dev/sdb --hard
sudo nas-usb status
sudo nas-usb list
lsusb -t
lsblk
```

Verificare fisicamente che i piatti restino fermi e che le altre porte siano funzionanti. Usare il target USB restituito dal comando, ad esempio:

```sh
sudo nas-usb power usb:9-1.3
sudo nas-usb rescan
sudo nas-usb wake usb:9-1.3
sudo nas-usb list
```

Dopo `wake` il disco presente deve risultare montato RO, anche se sostituito. Ripetere con la porta vuota, poi inserire un disco e verificare automount. Verificare anche la porta USB3, hub in cascata, altri dischi invariati e shutdown/startup con un disco in hard sleep. Usare dischi di prova e controllare il reale stato energetico.

## Recovery e manutenzione

`release usb:PORT` riabilita porta e peer, senza attendere l'enumerazione né montare o inviare comandi ATA direttamente. È idempotente se le porte sono già abilitate, anche a servizio fermo. A servizio attivo una nuova enumerazione può innescare automount. Un eventuale soft-disable ancora valido resta in vigore: usare enable per riattivare quell'istanza. In caso di errore, verificare lo stato corrente e riprovare con wake/enable/release sulla posizione USB.

`release --stale` elimina soltanto i flag soft-disable di istanze scomparse o con diskseq diverso. Non rimuove mount, directory, flag correnti o configurazione e non modifica lo stato delle porte. Nessun registro separato da ripulire. Per collaudare: disable --hard, release della porta effettiva, attendere l'enumerazione e verificare list/rescan. Usare dischi di prova.

## Procedure di lifecycle

Vedi anche [mappatura e prove hardware](docs/hardware-shutdown.md). La politica delle label, mount RO/RW, installer e unità systemd restano invariati; hard sleep e mount seguono la semantica descritta sopra. Non sono introdotti interpreti aggiuntivi. La diagnosi `isbusy` usa facoltativamente `lsfd` (pacchetto Ubuntu `util-linux-extra`); il normale lifecycle non ne dipende.

Le configurazioni di lifecycle sono `on_start` e `on_stop`: sequenze non vuote di nomi di procedure separate da spazi, eseguite nell'ordine indicato. Sono dati, mai codice shell; nomi sconosciuti o espressioni vengono rifiutati prima di eseguire qualsiasi procedura. Default (anche nei file di configurazione precedenti):

```ini
on_start=none
on_stop=standby-all
```

Start esegue la sequenza prima della normale attesa, discovery, mount RO e impostazione del timer. Se fallisce una procedura, lo startup non procede al mount. Stop esegue lo smontaggio sicuro e poi le procedure; se lo smontaggio non riesce, non esegue la sequenza opzionale. Il singolo default `standby-all` conserva esattamente il precedente cleanup per disco (unmount/standby con best effort sugli altri dischi); non è cambiato il suo comportamento in caso di errore. Con `on_stop=none` si esegue comunque il cleanup dei filesystem, senza standby aggiuntivo. Systemd continua lo shutdown anche quando il servizio segnala un errore, come prima. Una procedura fallita interrompe le successive della stessa sequenza, senza rollback automatico. I dischi già in hard sleep non sono riattivati durante lo stop.

| Procedura | Effetto |
|---|---|
| `none` | Nessuna operazione opzionale |
| `standby-all` | Standby ATA dei dischi gestiti, solo se non montati, senza holder/swap |
| `hard-sleep-all` | Hard sleep per ogni disco gestito con l'implementazione esistente (unmount, standby, porte/peer) |
| `wake-all` | Recupero porte degli hub esterni e wake ATA dei dischi gestiti; nessun mount diretto, automount possibile per nuovi eventi |
| `usb-root-disable` | Disabilita le porte dei root hub appartenenti al controller configurato, inclusi peer |
| `usb-root-enable` | Riabilita le stesse porte |
| `pci-unbind` | Scollega il driver xhci_hcd dal controller PCI configurato |
| `pci-bind` | Ricollega il driver xhci_hcd al controller PCI configurato |

Hard sleep/wake non sono sinonimi di scrittura raw su porte USB: includono i controlli di identità e recovery e, rispettivamente, standby e wake ATA. Per questo i nomi restano distinti. Non vengono aggiunte procedure raw sulle porte foglia già gestite da hard sleep/wake, né configurazioni statiche di porta o disco.

Le operazioni root hub/PCI sono deliberatamente controller-wide, per un controller dedicato. Ricavano le porte a runtime dal PCI configurato, non dagli indirizzi USB della macchina di prova. Disabilitazione/riabilitazione root hub eseguita SuperSpeed prima, poi USB2, verificando i peer esposti e il valore sysfs. PCI bind/unbind supporta il driver xHCI collaudato, senza reset PCI o scritture negli stati energetici. Se già nello stato richiesto, il comando non ripete la transizione. In caso di errore parziale il nuovo stato resta osservabile e la transizione può essere ritentata dopo la diagnosi.

Per una transizione controller-wide effettiva non devono essere presenti mount residui, mount/swap/holder sui dispositivi del controller, dispositivi a blocchi non gestiti o interfacce USB diverse da hub/storage. Le porte completamente disabilitate e prive di dispositivo non impediscono la disconnessione controller-wide; stati parziali o non verificabili sì. Il successivo startup recupera la topologia corrente senza riutilizzare i vecchi percorsi. Scegliere normalmente un livello di isolamento; lo shutdown controller-wide non deve risvegliare dischi già in hard sleep. In particolare non estendere il guard delle porte foglia alle porte di cascata. Non operare su un controller condiviso con periferiche essenziali. Il lock già esistente serializza le procedure, ma non elimina race con processi esterni o hotplug; verificare il controller dedicato e non eseguire operazioni esterne concorrenti.

Esempi di strategie alternative, non cumulative:

```ini
# Per-disk hard sleep (utile anche a stop/start nello stesso boot).
on_start=wake-all
on_stop=hard-sleep-all
# OPPURE: isolamento root hub.
on_start=usb-root-enable
on_stop=standby-all usb-root-disable
# OPPURE: isolamento xHCI.
on_start=cleanup-empty pci-bind
on_stop=cleanup-empty standby-all pci-unbind
```

È possibile eseguire una singola procedura senza parametri, anche a servizio fermo:

```sh
sudo nas-usb procedure cleanup-empty
sudo nas-usb procedure standby-all
sudo nas-usb procedure usb-root-disable
sudo nas-usb procedure usb-root-enable
sudo nas-usb procedure pci-unbind
sudo nas-usb procedure pci-bind
```

Questi comandi sono esempi delle singole operazioni, non una sequenza da eseguire alla cieca. Per le operazioni globali prima smontare i dischi in modo ordinato e verificare lo stato. Dopo riabilitazione/bind attendere l'enumerazione prima di rescan, oppure usare il normale start. La procedura non modifica lo stato systemd o monta dischi. La disconnessione logica non garantisce il distacco elettrico VBUS; il risultato sui piatti dipende dall'hardware.

### Collaudo delle procedure

Eseguire `sh -n nas-usb` e `dash test-nas-usb.sh` prima dell'installazione. Mantenere la versione precedente disponibile per rollback. Verificare default e `none`, poi la strategia hard sleep (stop/start stesso boot e VM shutdown), poi root e PCI separatamente: start/stop, dispositivi e mount, peer e driver, piatti dopo VM shutdown con hub alimentato; riconnessione allo startup e normale mount RO. Provare anche un filesystem occupato: nessuna disconnessione globale deve avvenire se il cleanup non è riuscito. Non forzare lo shutdown o il mount. I test simulati non dimostrano il comportamento elettrico né il risultato della nuova integrazione sulla VM.

## Diagnosi dei processi

`sudo nas-usb isbusy [TARGET]`: senza target esamina i dischi connessi gestiti; USB/disco include tutte le partizioni, un volume o nome di mount seleziona il singolo filesystem. Usa `lsfd` (se assente, installare facoltativamente `util-linux-extra`), con i numeri major:minor correnti e verifica della generazione. Mostra PID host, UID, processo, associazione, modo e file, contesto cgroup/namespace e holder sysfs, anche a servizio fermo. Nessun segnale, standby, wake, mount o smontaggio. È un'istantanea diagnostica incompleta per natura: namespace non accessibili, riferimenti kernel, filesystem con identificativi diversi e processi in evoluzione possono sfuggire. Un risultato vuoto non autorizza lo smontaggio; una scansione può causare accessi indiretti, quindi evitare durante le prove di standby. Nessuna integrazione specifica con i container.

La stessa diagnosi è richiamata automaticamente su stderr/journal quando fallisce un tentativo nativo di mount/unmount, quando un controllo dei mount impedisce lo smontaggio o quando un controllo di utilizzo del dispositivo (mount, holder, swap) blocca l'operazione. Non tutti i fallimenti nativi sono EBUSY: il report aiuta a individuarne la causa senza presumerla. Nessun nuovo lock, segnale, retry o cambio di stato; un errore della diagnosi non cambia il fallimento originale. Il codice di uscita di `isbusy` indica il completamento della diagnosi, non un predicato affidabile busy/free.
