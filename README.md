# NAS-USB 0.5.1 — implementazione POSIX shell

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
wake_timeout=30
on_start=none
on_stop=standby-all
```

Indirizzo PCI esemplificativo: usare quello visto **nel guest**. `controllers` mostra nome kernel, diskseq e controller dei dischi dietro hub; collegare un disco di prova prima di eseguirlo. `startup_wait` è una grazia iniziale 0–60 secondi, seguita da udev settle; in assenza di inventario atteso non si può garantire che tutti i dischi siano già stati rilevati. `standby_minutes`: 0, 1–20, 30, 60, 90, 120. `gid`: gruppo numerico per NTFS, FAT ed exFAT, inizialmente root; ext e XFS mantengono i permessi nativi. `wake_timeout`: 1–300 secondi di polling per riconoscimento del disco o disconnessione (oltre al tempo delle operazioni di sistema). Default 30, anche con una configurazione precedente. La configurazione è letta come dati, mai eseguita.

## Hotplug automatico (0.5.0)

L'installer installa `90-nas-usb.rules` e `nas-usb-hotplug@.service` e ricarica udev e systemd, senza generare eventi sintetici. Il normale evento add USB con filesystem identificato avvia un oneshot con nome volume e diskseq. Sotto il lock esistente (attesa massima 600 secondi), NAS-USB verifica servizio attivo, controller/hub, identità, disabilitazioni e prenotazioni. Monta solo il nuovo volume in RO con le funzioni esistenti e imposta il timer ATA del disco. Un volume già montato non viene sondato o rimontato. After e PartOf coordinano il servizio temporaneo con NAS-USB, senza avviarlo implicitamente.

Il riconoscimento del filesystem deve avvenire nell'evento add; per errori o eventi mancati resta disponibile rescan manuale. Un release della porta può generare un normale add e quindi automount. Disable resta il comando di espulsione sicura. Nessuna modifica ai permessi o alle verifiche hard sleep.

```sh
sudo journalctl -b -u 'nas-usb-hotplug@*.service' --no-pager
sudo nas-usb status
```

Collaudo con dischi di prova: collegamento a servizio attivo senza rescan, più partizioni e dischi, disable e reinserimento, servizio fermo, startup/shutdown e propagazione ai container. Le prove simulate non verificano il comportamento udev/systemd e l'hardware reale.

## Mountpoint temporanei (0.5.1)

Dopo uno smontaggio riuscito (unmount, disable, hard sleep o stop), NAS-USB rimuove con `rmdir` soltanto la directory vuota che ha creato e di cui conserva l'identità (device, inode e data di creazione) in `/run/nas-usb/dirs/`. Una directory preesistente non viene acquisita come proprietà NAS-USB solo perché utilizzata come mountpoint. Se l'identità non è disponibile o non corrisponde, il percorso è un symlink, contiene dati, mount o riferimenti che impediscono la rimozione, la directory resta. Un errore di sola rimozione viene segnalato ma non impedisce lo standby dopo unmount riuscito. Il cambio RO/RW mantiene directory e percorso anche durante il tentativo di ripristino. La conoscenza delle directory è limitata al boot corrente; dopo perdita del record non si cancella. Nessuna scansione o pulizia generale di /srv/nas, nessun cambiamento ai drop-in systemd. Le directory delle versioni precedenti restano fino a intervento esplicito dell'operatore.

## CLI

Per il riferimento dettagliato consolidato di CLI, procedure, configurazione, identificatori e semantica degli eventi, vedere [docs/interface.md](docs/interface.md). I comandi pubblici e la configurazione della 0.4.0 restano invariati.

| Comando | Comportamento |
|---|---|
| `controllers` | Scoperta dei controller con dischi dietro hub |
| `list` | Dischi, partizioni, mount, proprietà filesystem in cache udev e inventario hard sleep |
| `status` | Stato del servizio, mount, disattivazione logica e hard sleep |
| `start`, `stop` | Wrapper systemctl |
| `rescan` | Rilevamento e mount RO dei nuovi filesystem, esclusi i dischi disabilitati |
| `enable TARGET` | Eventuale riconnessione USB verificata, mount RO e timer |
| `disable DISK` | Unmount e standby, esclusione dal rescan fino a enable o riavvio del servizio |
| `disable DISK --hard` | Unmount, standby, disconnessione della porta e del peer tramite sysfs |
| `mount PARTITION`, `unmount PARTITION` | Mount RO o unmount di un singolo filesystem |
| `remount TARGET ro`, `remount TARGET rw` | Unmount e nuovo mount con tentativo di ripristino in caso di errore |
| `standby DISK` | hdparm -y solo dopo verifica che nessun filesystem del disco sia montato o in uso come swap/holder |
| `wake TARGET` | Eventuale riconnessione USB verificata, lettura diretta del settore 0 tramite hdparm, senza mount; conserva disabled |
| `release usb:PORT` | Rilascia una prenotazione hard sleep/recovery, riabilita le porte senza mount |
| `release --stale` | Rimuove registrazioni runtime di mount non più presenti e disabled di vecchie istanze |
| `procedure NAME` | Esegue una procedura senza parametri, anche a servizio fermo |
| `power TARGET` | hdparm -C anche a servizio fermo; per hard sleep mostra lo stato USB e ATA sconosciuto |

Target: nome kernel, `/dev/sdX`, `/dev/sdX1` oppure UUID/label univoca (nomi che sembrano nomi kernel sono riservati a questi ultimi). Per UUID/label si leggono le proprietà in cache udev; se non disponibili usare il nome kernel. Per i comandi su disco (anche `remount` del disco intero) usare anche `usb:9-1.3` (esempio), stampato da `disable --hard` e `list`, sia a disco connesso sia in hard sleep. Il peer reciproco è accettato quando identificabile senza ambiguità. Un target USB indica una posizione, non l’identità permanente del disco: la verifica dell’identità in hard sleep resta obbligatoria. Per `mount`/`unmount` usare invece un target di volume. Non utilizzare un vecchio nome `/dev/sdX` dopo la disconnessione. Le modalità RW e lo stato soft-disabled non persistono oltre il riavvio del servizio. Le prenotazioni delle porte hard sleep persistono nello stesso boot anche dopo stop/start del servizio; non sono persistenti tra riavvii di Ubuntu. Rescan può rimontare una partizione smontata manualmente. Remount di un disco opera su tutte le partizioni supportate già montate, non è atomico. Dalla 0.5.0 il mount automatico su evento add è attivo; rescan resta disponibile.

## Mount e arresto

Mount root `/srv/nas`, root:root, 0755. Nome sanificato da label, altrimenti UUID o nome kernel; collisioni risolte con suffisso UUID/nome kernel, nell'ordine di rilevamento. Non rinomina mount esistenti: se due label sono uguali il nome assegnato può dipendere dall'ordine di scoperta. Directory non montate mode 000. Non usare file manager o client Samba con privilegi root. Supporto iniziale ext2/3/4, XFS, NTFS (ntfs3), exFAT, FAT. Nessuna formattazione, riparazione automatica, LVM, RAID, LUKS, Btrfs, APFS o HFS+. Anche eventuali partizioni tecniche FAT sono candidate: controllare l'inventario. RO predefinito; ext3/4 noload e XFS norecovery. RO non equivale a protezione hardware dalle scritture; un filesystem non pulito potrebbe non montarsi o risultare incoerente. Driver e bridge da verificare. Non forzare mount di volumi non puliti.

Lo stato sotto `/run/nas-usb/` registra proprietà dei mount (sysfs, major/minor, diskseq) e disattivazioni, oltre a un inventario temporaneo dei dischi in hard sleep, non un inventario persistente. `flock` serializza i comandi. Per ogni mount viene installato un drop-in temporaneo systemd `Before=nas-usb.service`, affinché il servizio possa eseguire unmount e standby prima dell'arresto della relativa unità mount. **La correttezza dell'ordinamento effettivo va verificata in Ubuntu**, prima di abilitare l'avvio automatico. `ExecStopPost` esegue il cleanup anche dopo un avvio fallito. Samba è ordinato prima del cleanup nello shutdown normale, quando partecipa alla stessa transazione; l'arresto manuale e le dipendenze di Samba dovranno essere integrati separatamente. Il servizio non esegue umount lazy o forzati, né sync globale; umount effettua il flush del filesystem. Gli errori di un disco non impediscono di tentare gli altri, ma impediscono lo standby del disco con unmount fallito. Systemd continua lo shutdown anche quando ExecStopPost fallisce. Timeout per singolo comando 45s (+3s per terminazione), timeout unità 900s. I timeout non risolvono necessariamente I/O bloccato nel kernel. Lo stato stopped della VM non certifica l'integrità dei dischi.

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

`sh -n` sugli script, test con Dash (68 casi della 0.3.2 più 21 nuovi casi di lifecycle; BusyBox non è un ambiente supportato) con sysfs simulato e mock delle operazioni di I/O. La unità systemd è invariata rispetto alla 0.2.1. I test automatici non eseguono mount o hdparm reali, né avvio/arresto della VM. La 0.4.0 ha superato il collaudo funzionale sulla VM di riferimento il 20 dicembre 2026, inclusi i cicli start/stop e lo shutdown/startup completo con politica PCI. Vedi [evidenze e limiti delle osservazioni hardware](docs/hardware-shutdown.md#v040--reference-vm-validation-2026-12-20). I test possono essere ripetuti senza root con `sh test-nas-usb.sh`.

## Correzione 0.2.1

`volumes()` conserva il nome del disco padre e il suo `diskseq` prima di sostituire i parametri posizionali con l'elenco delle partizioni. La versione 0.2.0 passava invece i nomi delle partizioni al controllo di identità, impedendo il mount. Aggiunti tre test di regressione: una partizione, due partizioni, filesystem direttamente sul disco. Nessun cambiamento alle politiche di mount, ai flag delle partizioni o alla configurazione.


## Novità 0.3.0: hard sleep

Le modalità sono indipendenti dall'effettiva rotazione dei piatti:

| Modalità | Mount | Connessione USB | Risveglio ordinario |
|---|---|---|---|
| Enabled | RO/RW | Attiva | Sì, se in standby ATA |
| Disabled | No | Attiva | Possibile tramite block device |
| Hard sleep | No | Disattivata | Non tramite I/O ordinario |
| Recovery required | No (non rimontare automaticamente) | Parziale o riattivata | Stato incerto |

Il timer hdparm rimane invariato. Hard sleep usa gli attributi sysfs `disable` della porta foglia e dell'eventuale `peer` reciproco, senza uhubctl. Il programma valida il controller, l'hub padre e la porta, rifiuta bridge con più dischi, dispositivi compositi, peer occupati o non coerenti, e registra la prenotazione prima di disattivare la porta. Non opera sulle porte di cascata degli hub. Disabilita prima il peer vuoto, poi la porta del disco per ridurre il rischio di fallback USB. Per la riattivazione tenta prima il lato SuperSpeed. Se il kernel non espone un peer viene gestita soltanto la porta rilevata: su hardware con topologia incompleta non si garantisce l'isolamento dell'altra connessione. La disconnessione logica non garantisce il distacco VBUS né l'effettivo stato dei piatti; una volta disconnesso il disco lo stato ATA è sconosciuto. Il firmware del bridge può reagire diversamente da quello del disco WD provato.

La prenotazione in `/run/nas-usb/hard/` contiene i percorsi delle porte, il precedente nome kernel e un fingerprint (VID/PID, seriale USB, geometria, modello e UUID disponibili in cache udev). Dopo la riattivazione si attende il riconoscimento del disco sulla porta o sul suo peer, si verifica il fingerprint e si usa il nuovo diskseq. Il confronto non costituisce una prova crittografica di identità; identificatori clonati possono essere indistinguibili. Prima di sostituire un disco in hard sleep, rilasciare esplicitamente la prenotazione con `release usb:PORT`; non sostituire hub con prenotazioni aperte. Non sono previste mappature statiche o configurazioni per disco.

Se una porta non risponde, il dispositivo non ricompare entro `wake_timeout`, o l'identità non coincide, la prenotazione viene conservata (`recovery-required` o `unavailable`). Rescan non monta dischi su porte riservate. Riprovare esplicitamente `wake`/`enable` dopo aver risolto il problema, non forzare il mount. Se un disco diverso è stato collegato al posto di quello atteso, non viene autorizzato: ripristinare il disco originale oppure usare `release usb:PORT` per rinunciare esplicitamente alla prenotazione; se la topologia è cambiata, arrestare ordinatamente la VM e fare un ciclo di alimentazione dell'hub. Non cancellare manualmente i record runtime. I dischi in hard sleep non sono interrogati durante shutdown; eventuali dischi ancora connessi su una porta riservata vengono lasciati intatti e il servizio segnala l'errore. Gli errori non impediscono a systemd di proseguire lo shutdown. Il ciclo di alimentazione dell'hub è anche la procedura di ripristino se un reset lascia porte disabilitate senza inventario runtime. Nessuna garanzia di persistenza dello stato delle porte dopo reset del controller.

### Collaudo incrementale 0.3.0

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

Dopo `wake` il disco è connesso e risvegliato, ma smontato e disabled. È possibile riutilizzare lo stesso target USB per `enable` o `disable`, anche se cambia il nome kernel. Provare poi un secondo ciclo hard sleep con `enable usb:9-1.3` al posto di `wake`: deve montare nuovamente in RO. Testare anche la porta USB3, un hub in cascata, due dischi contemporaneamente, un filesystem occupato, e lo shutdown ordinato da Proxmox con un disco in hard sleep. Non abilitare lo startup automatico fino al collaudo di systemd e dell'intero ciclo di alimentazione. Non integrare Samba e Jellyfin prima di aver completato queste verifiche.

La 0.3.0 non aggiunge dipendenze runtime né modifica il file di unità systemd. Il codice applicativo, l'installer e i test rimangono in POSIX shell. Le prove hardware del meccanismo sysfs sono state effettuate manualmente con il WD USB2 sulla VM; i nuovi comandi integrati non sono ancora collaudati su hardware reale.

## Correzioni 0.3.1

- `wake` usa `hdparm --read-sector 0` (sola lettura, output del settore scartato), al posto di `dd iflag=direct`, che falliva con uutils coreutils 0.10.0 sulla VM. Il comando hdparm è stato verificato manualmente sul WD USB2: standby → active/idle, exit status 0. Un bridge che non supporta la lettura restituisce errore; nessun mount implicito e nessun fallback alla cache.
- Gli identificativi `usb:` funzionano anche a disco connesso, compreso il peer reciproco e non ambiguo. Dopo un `wake` riuscito o una lettura fallita dopo la riconnessione, `enable usb:...` può essere invocato senza conoscere il nuovo nome kernel. Se la riconnessione o la verifica di identità fallisce, la prenotazione resta attiva.
- Nessuna modifica a configurazione, installer, unità systemd o dipendenze. I comandi integrati della 0.3.1 sono stati successivamente collaudati sulla VM con i dischi USB2 e USB3.

## Novità 0.3.2: recovery manuale

La 0.3.1 è la baseline funzionale collaudata su USB 2.0 e 3.0, hub in cascata, tre dischi, FAT/NTFS/exFAT, RO/RW, filesystem occupati, label duplicate e shutdown/riavvio Proxmox. Il comportamento energetico delle porte dell'hub dopo lo shutdown non è necessariamente identico: nessuna modifica a standby, wake, startup, shutdown, politica delle label, installer, unità o dipendenze.

`release usb:PORT` rinuncia esplicitamente alla prenotazione di un disco in hard sleep o recovery-required. Accetta anche l'identificativo peer non ambiguo. Verifica controller, porta foglia e peer reciproco prima di riabilitare le porte; non richiede che il disco originale sia collegato, non verifica l'identità di un eventuale sostituto e non monta, smonta o invia comandi ATA. Il record viene eliminato solo dopo il successo di entrambe le riabilitazioni. In caso di errore rimane disponibile per un nuovo tentativo; se la topologia è cambiata, non aggira i controlli, e può essere necessario il ciclo di alimentazione dell'hub a VM spenta. Non opera su porte prive di prenotazione. Una porta rilasciata torna disponibile per la normale scoperta; attendere la comparsa del nuovo dispositivo in `list`/`lsblk` prima di `rescan` o `enable`. Un eventuale flag disabled valido della stessa istanza rimane in vigore: usare `enable` per riattivarla. Il comando è utilizzabile anche a servizio fermo.

`release --stale` rimuove esclusivamente i record di proprietà dei mount quando non esiste alcun mount sul percorso o sotto di esso, e i flag disabled relativi a dischi scomparsi o a diskseq non più corrispondenti. Non rimuove directory, mount attivi (anche estranei), flag disabled dell'istanza corrente, prenotazioni hard sleep o drop-in systemd. Non modifica file sui dischi. Opera nella stessa mount namespace di NAS-USB e può essere eseguito anche a servizio fermo. Nessuna pulizia automatica: l'operatore sceglie quando intervenire, dopo aver verificato lo stato ed escluso operazioni concorrenti. In caso di mount residuo occorre prima risolverlo con gli strumenti ordinari; non forzare l'unmount. La politica dei nomi rimane identica alla 0.3.1: è responsabilità dell'utente adottare label univoche per avere percorsi stabili.

### Collaudo recovery

Con un disco di prova, sostituire `usb:9-1.3` con la porta effettiva:

```sh
sudo nas-usb disable usb:9-1.3 --hard
sudo nas-usb release usb:9-1.3
sudo nas-usb list
# Attendere che la porta e il nuovo device siano visibili; nessun mount implicito.
sudo nas-usb rescan
sudo nas-usb list
```

Ripetere lasciando la porta vuota oppure sostituendo il disco mentre la porta è disabilitata (solo su dischi di prova, già smontati e in hard sleep). Verificare che `wake`/`enable` del disco sostituito rifiutino l'identità diversa e che `rescan` non lo monti finché la prenotazione è attiva. Usare quindi `release` e il normale `rescan`. Controllare che gli altri dischi non cambino stato. Per la pulizia dei record usare `sudo nas-usb release --stale`, verificando che mount e flag validi restino invariati. Non simulare disconnessioni con filesystem RW attivi. Le nuove funzioni richiedono ancora collaudo hardware; i test automatici utilizzano sysfs e I/O simulati.

## Novità 0.4.0 — procedure di lifecycle

Vedi anche [mappatura e prove hardware](docs/hardware-shutdown.md). La politica delle label, mount RO/RW, hard sleep individuale, wake, recovery, release, installer e unità systemd restano quelli della 0.3.2. Non sono introdotti interpreti o dipendenze aggiuntive.

Le sole configurazioni nuove sono `on_start` e `on_stop`: sequenze non vuote di nomi di procedure separate da spazi, eseguite nell'ordine indicato. Sono dati, mai codice shell; nomi sconosciuti o espressioni vengono rifiutati prima di eseguire qualsiasi procedura. Default (anche nei file di configurazione precedenti):

```ini
on_start=none
on_stop=standby-all
```

Start esegue la sequenza prima della normale attesa, discovery, mount RO e impostazione del timer. Se fallisce una procedura, lo startup non procede al mount. Stop esegue lo smontaggio sicuro e poi le procedure; se lo smontaggio non riesce, non esegue la sequenza opzionale. Il singolo default `standby-all` conserva esattamente il precedente cleanup per disco (unmount/standby con best effort sugli altri dischi); non è cambiato il suo comportamento in caso di errore. Con `on_stop=none` si esegue comunque il cleanup dei filesystem, senza standby aggiuntivo. Systemd continua lo shutdown anche quando il servizio segnala un errore, come prima. Una procedura fallita interrompe le successive della stessa sequenza, senza rollback automatico. I dischi già in hard sleep non sono riattivati durante lo stop.

| Procedura | Effetto |
|---|---|
| `none` | Nessuna operazione opzionale |
| `standby-all` | Standby ATA dei dischi gestiti, solo se non montati, senza holder/swap |
| `hard-sleep-all` | Hard sleep per ogni disco gestito con l'implementazione esistente (unmount, standby, fingerprint, prenotazione, porte/peer) |
| `wake-all` | Riconnessione delle prenotazioni con verifica identità e wake ATA dei dischi gestiti; non monta, conserva eventuale soft-disable fino a enable/start |
| `usb-root-disable` | Disabilita le porte dei root hub appartenenti al controller configurato, inclusi peer |
| `usb-root-enable` | Riabilita le stesse porte |
| `pci-unbind` | Scollega il driver xhci_hcd dal controller PCI configurato |
| `pci-bind` | Ricollega il driver xhci_hcd al controller PCI configurato |

Hard sleep/wake non sono sinonimi di scrittura raw su porte USB: includono i controlli di identità e recovery e, rispettivamente, standby e wake ATA. Per questo i nomi restano distinti. Non vengono aggiunte procedure raw sulle porte foglia già gestite da hard sleep/wake, né configurazioni statiche di porta o disco.

Le operazioni root hub/PCI sono deliberatamente controller-wide, per un controller dedicato. Ricavano le porte a runtime dal PCI configurato, non dagli indirizzi USB della macchina di prova. Disabilitazione/riabilitazione root hub eseguita SuperSpeed prima, poi USB2, verificando i peer esposti e il valore sysfs. PCI bind/unbind supporta il driver xHCI collaudato, senza reset PCI o scritture negli stati energetici. Se già nello stato richiesto, il comando non ripete la transizione. In caso di errore parziale il nuovo stato resta osservabile e la transizione può essere ritentata dopo la diagnosi.

Per una transizione controller-wide effettiva non devono essere presenti mount residui, mount/swap/holder sui dispositivi del controller, dispositivi a blocchi non gestiti o interfacce USB diverse da hub/storage. Le prenotazioni hard sleep devono essere risolte con wake/release prima di una transizione controller-wide: non è sicuro reenumerare tutto il controller mentre i record contengono i vecchi percorsi. Non combinare hard-sleep-all con root/PCI disconnect nella stessa sequenza; scegliere il livello di isolamento adatto. In particolare non estendere il guard delle porte foglia alle porte di cascata. Non operare su un controller condiviso con periferiche essenziali. Il lock già esistente serializza le procedure, ma non elimina race con processi esterni o hotplug; verificare il controller dedicato e non eseguire operazioni esterne concorrenti.

Esempi di strategie alternative, non cumulative:

```ini
# Per-disk hard sleep (utile anche a stop/start nello stesso boot).
on_start=wake-all
on_stop=hard-sleep-all
# OPPURE: isolamento root hub.
on_start=usb-root-enable
on_stop=standby-all usb-root-disable
# OPPURE: isolamento xHCI.
on_start=pci-bind
on_stop=standby-all pci-unbind
```

È possibile eseguire una singola procedura senza parametri, anche a servizio fermo:

```sh
sudo nas-usb procedure standby-all
sudo nas-usb procedure usb-root-disable
sudo nas-usb procedure usb-root-enable
sudo nas-usb procedure pci-unbind
sudo nas-usb procedure pci-bind
```

Questi comandi sono esempi delle singole operazioni, non una sequenza da eseguire alla cieca. Per le operazioni globali prima smontare i dischi in modo ordinato e verificare lo stato. Dopo riabilitazione/bind attendere l'enumerazione prima di rescan, oppure usare il normale start. La procedura non modifica lo stato systemd o monta dischi. La disconnessione logica non garantisce il distacco elettrico VBUS; il risultato sui piatti dipende dall'hardware.

### Collaudo incrementale 0.4.0

Eseguire `sh -n nas-usb` e `dash test-nas-usb.sh` prima dell'installazione. Mantenere la 0.3.2 disponibile per rollback. Verificare default e `none`, poi la strategia hard sleep (stop/start stesso boot e VM shutdown), poi root e PCI separatamente: start/stop, dispositivi e mount, peer e driver, piatti dopo VM shutdown con hub alimentato; riconnessione allo startup e normale mount RO. Provare anche un filesystem occupato: nessuna disconnessione globale deve avvenire se il cleanup non è riuscito. Non forzare lo shutdown o il mount. I test simulati non dimostrano il comportamento elettrico né il risultato della nuova integrazione sulla VM.
