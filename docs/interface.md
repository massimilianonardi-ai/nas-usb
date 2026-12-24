# NAS-USB — riferimento delle interfacce v0.5.9

Stato: gestione da stato Linux corrente; collaudo reale da completare.
Baseline fisicamente validata: v0.4.0, commit c0734202e3a150e557fac78877dc16a68d2465a7.
Questo documento descrive l'interfaccia effettivamente implementata, non nuove funzionalità.
Il [README](../README.md) contiene installazione, architettura e indicazioni operative; le [prove hardware](hardware-shutdown.md) documentano la topologia e le evidenze sperimentali.

## 1. CLI

Sintassi generale: `nas-usb COMANDO [ARGOMENTI]`. Tutti i comandi operativi richiedono root; `-h`, `--help` e `--version` no. Il controller configurato delimita la gestione dei dischi dietro hub esterni; non vengono inclusi dischi virtuali, dischi direttamente collegati al controller o altri controller. Le operazioni root hub/PCI hanno invece ambito controller-wide e richiedono un controller dedicato.

### Servizio e inventario

| Comando | Comportamento |
|---|---|
| `start` | Wrapper di systemctl start nas-usb.service. Esegue on_start, attende startup_wait, recupera le porte disabilitate degli hub esterni del controller dalla topologia corrente, rimuove i flag soft-disabled dopo recupero riuscito, sincronizza udev, scopre i dischi, monta i filesystem supportati in RO e imposta il timer ATA per i dischi attivati. Un errore di procedura interrompe lo startup prima del mount; gli errori di scan sono registrati, ma non rendono necessariamente fallito lo start. |
| `stop` | Wrapper di systemctl stop nas-usb.service. Smonta in modo ordinato e applica on_stop. Default: cleanup e standby per disco, best effort sugli altri. Non arresta la VM. |
| `status` | Mostra ActiveState systemd, dischi, diskseq, indirizzi USB, modalità e percorsi di mount, disabilitazioni e stato corrente delle porte hard sleep/recovery. Con servizio inattivo mostra service-inactive per i dischi connessi. |
| `list` | Inventario come status, senza riga ActiveState, con proprietà ID_FS_TYPE, ID_FS_LABEL e ID_FS_UUID in cache udev. Non è una scansione di nuove partizioni né un mount. |
| `isbusy [TARGET]` | Diagnosi dei riferimenti di processo tramite lsfd, PID host/UID/associazione/accesso/file, cgroup/namespace e holder sysfs. Senza target: tutti i dischi connessi gestiti; USB/disco: tutti i nodi; nome/UUID/partizione di volume: singolo nodo. Richiamabile anche a servizio fermo; lsfd è dipendenza opzionale solo per la diagnosi. Istantanea, non garanzia di smontabilità. |
| `controllers` | Elenca nome kernel, diskseq e indirizzo PCI dei dischi dietro hub esterni, senza richiedere un controller già configurato. Non è un elenco generale dei controller PCI USB. |
| `rescan` | Attende udev, scopre i dischi del controller configurato, monta RO i filesystem supportati non montati, applica il timer; esclude dischi soft-disabled e porte disabilitate o parziali. Può rimontare volumi smontati manualmente. Hotplug automatico su evento add dalla 0.5.0. |

### Dischi e stato energetico

| Comando | Comportamento |
|---|---|
| `enable DISK` | Riabilita una porta disabilitata o parziale e accetta il disco attualmente enumerato, anche sostituito; se resta vuota la lascia disponibile per hotplug. Elimina il flag disabled dell'istanza corrente, attiva i filesystem supportati in RO se non già montati e imposta il timer. Non cambia la modalità di un mount esistente. |
| `disable DISK` | Smonta i filesystem del disco, verifica assenza di mount, holder e swap, esegue hdparm -y, registra il soft-disable. USB resta attiva. Rescan non riattiva il disco fino a enable o start del servizio. |
| `disable DISK --hard` | Identifica disco, porta foglia e peer reciproco, verifica bridge semplice e identità corrente, smonta, esegue standby, registra il flag disabled prima di disabilitare il peer vuoto e poi la porta del disco, attende la scomparsa e rimuove il flag dell'istanza scomparsa. Nessun registro hard sleep; una transizione parziale resta visibile in sysfs e il flag resta fino al recupero. |
| `standby DISK` | hdparm -y sul disco connesso, solo se tutti i suoi nodi sono inutilizzati (mount, swap, holder). Non smonta, non cambia flag disabled, non disconnette USB. |
| `wake DISK` | Se in hard sleep, equivale a enable sulla porta: riabilita porta e peer, attende il disco attuale e lo attiva. Porta vuota: rimane disponibile per hotplug. Per disco già connesso esegue solo hdparm --read-sector 0, preservando soft-disable. |
| `power DISK` | hdparm -C per disco connesso. Per porta disabilitata o parziale riporta hard-sleep, recovery-required o unavailable e stato ATA sconosciuto. Non esegue wake esplicito; il comportamento del bridge può variare. |

| Operazione | Mount | USB | ATA | Flag logico |
|---|---|---|---|---|
| enable | attiva RO se non montato | attiva | timer | enabled |
| disable | smonta | attiva | standby | disabled |
| disable --hard | smonta | disattiva porta e peer | standby prima della disconnessione | disabled fino a scomparsa del dispositivo |
| standby | invariato (deve essere smontato) | invariata | standby | invariato |
| wake | RO se da hard sleep, altrimenti invariato | riattiva se disabilitata o parziale | timer se riattivato, altrimenti lettura settore 0 | enabled se da hard sleep, altrimenti invariato |

### Filesystem

| Comando | Comportamento |
|---|---|
| `mount VOLUME` | Monta in RO un singolo filesystem supportato. Rifiuta disco disabilitato o mount estraneo. Può essere una partizione o un filesystem direttamente sul disco senza tabella partizioni. |
| `unmount VOLUME` | Smonta un singolo filesystem gestito; rimuove con rmdir il mountpoint vuoto appena smontato, indipendentemente dal creatore della directory. Non esegue standby né cambia flag disabled. |
| `mount usb:PORT` | Monta tutti i filesystem supportati del disco collegato in RO, preservando mount esistenti e flag; nessun wake/enable o comando ATA implicito. |
| `unmount usb:PORT` | Tenta lo smontaggio di tutti i nodi del disco collegato con gli stessi controlli del singolo volume; nessuno standby o cambio flag. |
| `remount VOLUME ro\|rw` | Smonta e rimonta con la modalità richiesta, sul medesimo percorso; se fallisce tenta il ripristino della modalità precedente. |
| `remount DISK ro\|rw` | Applica la modalità a tutti i filesystem supportati del disco; verifica prima che tutti siano già montati entro il perimetro NAS-USB. Non è atomico tra volumi. |

Mount sotto /srv/nas: label sanificata, altrimenti UUID o nome kernel; collisioni risolte con suffisso UUID/nome kernel. Nessuna modifica alla politica dei nomi. Il mount è gestito in base al dispositivo verificato e al mountinfo: un solo mount del filesystem supportato, dalla sua radice, direttamente sotto /srv/nas, senza sovrapposizioni, indipendentemente da chi lo ha eseguito. Unmount rifiuta anche mount annidati. Nessun registro di proprietà. Directory preparate mode 000. Dalla 0.5.2, dopo unmount riuscito (anche disable, hard sleep, stop), rmdir elimina il solo mountpoint vuoto del mount NAS-USB appena smontato, indipendentemente dal creatore della directory. Nessun registro separato. Per la pulizia generale non ricorsiva delle directory vuote non montate usare la procedura opzionale `cleanup-empty`. Se lo stato dei mount non è verificabile, non tenta la rimozione. Directory non vuote o non rimovibili restano; un errore di sola pulizia non blocca lo standby dopo unmount riuscito. Remount conserva il percorso anche durante il rollback. Supporto ext2/3/4, XFS, NTFS (ntfs3), exFAT, FAT. RO iniziale, ext3/4 noload e XFS norecovery; nessun fsck, formattazione, lazy/force unmount. Mount RO non è protezione hardware contro le scritture.

### Recovery e manutenzione

| Comando | Comportamento |
|---|---|
| `release usb:PORT` | Verifica la topologia e riabilita porta e peer, anche se non c'è un disco. Idempotente quando già abilitati. Non attende l'enumerazione, non monta direttamente e non invia comandi ATA. |
| `release --stale` | Rimuove solo flag disabled di dischi scomparsi o con diskseq diverso. Preserva mount attivi, directory, flag validi e stato delle porte. Non modifica dati dei dischi. |

### Procedure e informazioni

| Comando | Comportamento |
|---|---|
| `procedure NAME` | Esegue esattamente una delle nove procedure della sezione 2, senza argomenti aggiuntivi, anche a servizio fermo. Non modifica lo stato systemd e non monta direttamente. |
| `-h`, `--help` | Mostra la sintassi CLI. |
| `--version` | Stampa la versione. |

`_start`, `_stop` e `_hotplug VOLUME-DISKSEQ` sono entrypoint interni systemd, non comandi pubblici. La regola udev 90-nas-usb.rules avvia nas-usb-hotplug@.service su evento add USB con filesystem riconosciuto. Il servizio verifica stato active sotto lock, scope, diskseq, disabilitazioni logiche e stato delle porte; monta solo il nuovo volume RO e imposta il timer ATA. I mount esistenti non vengono sondati. Nessun avvio implicito di NAS-USB. Rescan resta disponibile. Il comando release non monta direttamente, ma una nuova enumerazione può innescare automount.

### Identificatori

- Nome kernel (es. sdb o sdb1) o device path (/dev/sdb, /dev/sdb1): riservati alla ricerca esatta, con ambito disco/volume già previsto.
- Nome breve del mountpoint (es. Movie, Movie--UUID): se il mount corrente esiste e risulta gestito, prevale sulla label/UUID omonima. Se non esiste si cerca la label/UUID univoca in cache udev. Il percorso completo /srv/nas/NAME richiede invece un mount gestito attivo, senza fallback.
- Mount estranei, sovrapposti, non verificabili o con stato mountinfo sconosciuto sono rifiutati, senza scelta arbitraria. Una directory vuota non identifica un volume. Nomi brevi di mount non sono identità persistenti: possono cambiare associazione al riavvio.
- Label/UUID univoci (incluse partizioni) identificano un volume; per i comandi su disco si risale al disco padre, deduplicando più corrispondenze sullo stesso disco. Ambiguità tra dischi o tra volumi, secondo l'ambito, rifiutata prima delle operazioni. Nessun nuovo probe di dischi estranei per la risoluzione.
- USB identifica la posizione, non l'identità permanente del disco; peer reciproco accettato se non ambiguo. Per porte disabilitate senza disco usare USB per wake/enable/power/release. I numeri dei bus possono cambiare dopo PCI bind/reboot.
- Mount/unmount/remount tramite USB operano su tutti i filesystem del disco connesso (unmount verifica tutti i nodi, rifiuta mount estranei; remount richiede tutti i supportati già montati). Operazioni bulk non atomiche, errori aggregati, nessuno smontaggio forzato; mount/unmount non modificano flag né inviano comandi ATA. Per mount/unmount senza USB resta il singolo filesystem.

### Disponibilità

| Comandi | Servizio attivo | Servizio fermo |
|---|---|---|
| start, stop, controllers, list, status, power, isbusy, release, procedure | sì | sì |
| enable, disable, standby, wake, mount, unmount, remount, rescan | sì | no |
| help, version | sì | sì |

Verifica fisica v0.4.0: con un filesystem occupato, `nas-usb stop` (wrapper di `systemctl stop`) ha restituito 0 mentre `ExecStopPost` ha restituito 1 e il servizio è entrato in stato `failed`. Il solo exit status dello stop non certifica il cleanup: controllare `nas-usb status`, `systemctl show nas-usb.service -p ActiveState -p Result` e il journal. In caso di cleanup incompleto non vengono eseguite le procedure di isolamento configurate.

Start/stop delegano a systemctl; controllers non richiede config valida. Gli altri comandi operativi richiedono configurazione valida, root /srv/nas conforme e lock runtime. La sintassi errata è generalmente rifiutata con stato 2; errori operativi non-zero. I log di operazione/errori sono su stderr o journal systemd. I comandi non costituiscono un'API di output strutturato.

## 2. Procedure senza parametri

| Nome | Livello | Descrizione |
|---|---|---|
| none | nessuno | Nessuna operazione opzionale. Start e stop conservano discovery/mount e unmount. |
| cleanup-empty | directory | Rimuove con rmdir le sole directory vuote immediatamente sotto /srv/nas, incluse nascoste, indipendentemente dal creatore. Nessuna ricorsione; conserva file, symlink, directory non vuote, mount e directory contenenti mount. Se root montato o mountinfo sconosciuto, salta la pulizia. Best effort: log delle rimozioni/ritenzioni, successo anche se directory conservate; non interrompe le successive procedure energetiche. |
| standby-all | ATA | Esegue standby_disk su tutti i dischi gestiti e connessi, verificando identità e assenza di mount/swap/holder. Non smonta direttamente e non cambia i flag. Salta i dischi già disconnessi e rifiuta i dispositivi connessi su porte disabilitate o parziali. |
| hard-sleep-all | disco/USB | Riutilizza hard_disable per ciascun disco gestito connesso: unmount, standby, flag disabled, disabilitazione porta foglia e peer, verifica scomparsa. Non disabilita porte foglia estranee ai dischi gestiti, né porte di cascata; il peer vuoto di ciascun disco viene invece disabilitato. |
| wake-all | disco/USB + ATA | Recupera le porte disabilitate degli hub esterni dalla topologia corrente, poi esegue wake ATA sui dischi gestiti connessi. Non monta direttamente e non cancella i flag soft-disabled validi; nuovi eventi possono innescare automount. |
| usb-root-disable | root hub | Individua le porte root del PCI configurato, verifica peer esposti e sicurezza globale, scrive disable=1 prima sulle porte SuperSpeed e poi sulle restanti. Disconnette gli hub e i dispositivi sottostanti, lasciando controller e root hub presenti. Nessuno standby/unmount implicito. |
| usb-root-enable | root hub | Inverso: disable=0 con preferenza SuperSpeed; permette enumerazione degli hub/dischi, senza mount o lettura ATA esplicita. |
| pci-unbind | PCI/xHCI | Scrive il BDF configurato in /sys/bus/pci/drivers/xhci_hcd/unbind; verifica scomparsa del collegamento al driver. Root hub e sottotopologia scompaiono. Non rimuove il PCI, non effettua reset o transizioni D3 esplicite. |
| pci-bind | PCI/xHCI | Scrive il BDF configurato in /sys/bus/pci/drivers/xhci_hcd/bind e verifica il driver; il kernel può enumerare di nuovo i bus. Nessun mount implicito. |

Le procedure bulk tentano i diversi dischi anche se uno fallisce e restituiscono errore aggregato. Le operazioni controller-wide che cambiano stato richiedono assenza di mount residui, mount/swap/holder, dischi non gestiti, interfacce non hub/storage; le porte completamente disabilitate e senza dispositivo non impediscono la disconnessione; stati parziali o non verificabili sì. Anche un mount residuo sotto /srv/nas senza dispositivo presente impedisce l'isolamento. La riattivazione non richiede la vecchia topologia. Root e PCI sono idempotenti quando già nello stato richiesto; eventuali transizioni parziali restano osservabili. Non implicano interruzione elettrica VBUS verificata.

### Ambito dell'isolamento

| Elemento | standby-all | hard-sleep-all | usb-root-disable | pci-unbind |
|---|---|---|---|---|
| Dischi interessati connessi | sì | no | no | no |
| Hub esterni connessi | sì | sì | no | no |
| Root hub presenti | sì | sì | sì | no |
| Driver PCI collegato | sì | sì | sì | no |
| PCI presente | sì | sì | sì | sì |
| Standby ATA esplicito | sì | sì | no | no |
| Registro persistente di porte/dischi | no | no | no | no |

### Eventi e sequenze

Solo start e stop. I valori on_start e on_stop sono sequenze non vuote di nomi noti, separate da spazi, validate come dati prima dell'esecuzione. Nessun parametro per le procedure, nessun eval o codice shell. L'errore di una procedura interrompe la sequenza; non esiste rollback automatico.

- Start: on_start -> startup_wait -> recupero porte hub esterni dalla topologia corrente -> reset soft-disable -> udev settle/discovery -> mount RO -> timer. I mount vengono tentati disco per disco; un errore dello scan viene registrato. Un errore di on_start o di recupero porte (anche root hub assente) blocca il mount. Le porte root restano responsabilità delle procedure configurate.
- Stop: unmount e verifica cleanup -> on_stop. Se cleanup incompleto non esegue la sequenza personalizzata. Caso particolare del default standby-all: preserva la sequenza originale unmount/standby per disco e tenta anche gli altri dischi in caso di errore. Un errore del servizio non impedisce necessariamente lo shutdown della VM. ExecStopPost può essere eseguito anche dopo startup fallito.
- Manuale: procedure NAME esegue solo la procedura richiesta, non le operazioni implicite dell'evento. Ad esempio standby-all rifiuta un disco ancora montato.

Strategie alternative:

| Strategia | on_start | on_stop |
|---|---|---|
| Default | none | standby-all |
| Nessuna procedura energetica aggiuntiva | none | none |
| Hard sleep per disco | wake-all | hard-sleep-all |
| Isolamento root hub | usb-root-enable | standby-all usb-root-disable |
| Isolamento PCI | pci-bind | standby-all pci-unbind |
| Isolamento PCI con pulizia | cleanup-empty pci-bind | cleanup-empty standby-all pci-unbind |

La seconda strategia continua a montare/smontare i dischi; non equivale a servizio NAS-USB totalmente disabilitato. Il timer automatico resta configurato separatamente.

## 3. Configurazione

File /etc/nas-usb/nas-usb.conf, formato key=value, non eseguito come shell. Le chiavi sconosciute vengono rifiutate; righe vuote e commenti che iniziano con # sono ignorati. L'installer non sovrascrive un file già presente.

| Chiave | Default | Valori e significato |
|---|---|---|
| controller | nessuno, obbligatorio | BDF PCI USB nel guest (es. 0000:01:00.0); classe 0x0c03. PCI bind/unbind specifico per xHCI. |
| startup_wait | 15 | 0–60 secondi dopo on_start, prima della discovery; segue udev settle. |
| standby_minutes | 30 | 0 (timer automatico disabilitato), 1–20, 30, 60, 90, 120 minuti. Non disabilita standby esplicito. Firmware/bridge possono avere comportamento diverso. |
| gid (obsoleta) | 0 | Accettata per compatibilità (0–2147483647), senza effetto sui mount. Può essere omessa. |
| wake_timeout | 30 | 1–300 secondi di polling per ricomparsa/scomparsa hard sleep, non durata totale dell'operazione. |
| on_start | none | Sequenza della sezione 2. |
| on_stop | standby-all | Sequenza della sezione 2. |

Esempio default per la VM di riferimento:

```ini
controller=0000:01:00.0
startup_wait=15
standby_minutes=30
wake_timeout=30
on_start=none
on_stop=standby-all
```

Gli ultimi due parametri possono essere omessi nei file di configurazione precedenti: valgono i default.

### Costanti interne (non sono parametri)

| Elemento | Valore |
|---|---|
| Mount root | /srv/nas, root:root, 0755 |
| Runtime | /run/nas-usb (disabled, lock) |
| Mount iniziale | RO |
| NTFS/FAT/exFAT | uid=0,gid=0,fmask=0111,dmask=0000 (file nominali 0666, directory 0777; attributi/ACL possono limitare l'accesso) |
| Ext2/3/4, XFS | Proprietà e permessi nativi invariati |
| Opzioni comuni | nosuid,nodev,noexec,noatime |
| Timeout singolo comando run | 45 s, kill grace 3 s |
| Timeout systemd start/stop | 900 s ciascuno |
| Lock | Stop: 60 s; hotplug: 600 s; altre operazioni: attesa massima 5 s |
| udev settle | 20 s |
| Persistenza | solo soft-disable per istanza fino a enable/start; mount e porte interrogati a runtime |

### Ordinamento systemd

NAS-USB conserva After=local-fs.target; i mount locali hanno normalmente Before=local-fs.target. Allo shutdown comune le unità vengono arrestate in ordine inverso: prima i consumer ordinati After=nas-usb.service, poi NAS-USB, quindi le unità mount locali. Non si installano drop-in NAS-USB e il runtime non invoca daemon-reload. L'installer elimina i precedenti drop-in generati con contenuto originale e i registri runtime obsoleti solo a servizio fermo e senza mount NAS. Un file modificato dall'operatore resta intatto. Verificare tutte le dipendenze effettive e lo shutdown sulla VM. Il grafo osservato senza drop-in per un mount non dimostra l'esito dello shutdown.

## 4. Decisione di consolidamento

L'operatore ha confermato il mantenimento dei nomi della 0.4.0. Le rinomine esplorate (power-status, cleanup, disks-*, pci_controller, startup_wait_seconds, mount_gid, usb_timeout_seconds) non sono approvate né implementate. Non sono alias o chiavi accettate. La 0.5.0 aggiunge l'automount su evento add approvato; la 0.5.2 rimuove il mountpoint vuoto appena smontato senza un registro separato delle directory. La 0.5.4 elimina i registri dei mount e delle porte hard sleep e i drop-in dinamici, mantenendo la disabilitazione logica e il lock. Release riabilita porte correnti e release --stale pulisce solo i flag obsoleti. La 0.5.5 aggiunge `cleanup-empty` alle procedure di lifecycle, senza cambiare i default. La 0.5.6 estende gli identificatori e le operazioni bulk USB e introduce una breve attesa del lock, senza nuovo stato o configurazione.

## 5. Riferimento di validazione

La suite Dash del commit di riferimento ha superato 89/89 casi su GitHub Actions Ubuntu 26.04 ([run 50643079119](https://github.com/massimilianonardi-ai/nas-usb/actions/runs/50643079119)): 68 precedenti + 21 lifecycle, sysfs/I/O simulati. La suite ha superato 89/89 anche sulla VM di riferimento, con hash dei sorgenti verificati. Il collaudo funzionale fisico del 20 dicembre 2026 ha confermato le procedure, le protezioni e lo shutdown/startup completo con politica PCI. Per esiti, configurazione effettiva e limiti delle osservazioni energetiche vedere [hardware-shutdown.md](hardware-shutdown.md). BusyBox non è un requisito.

### Diagnosi `isbusy`

Il comando riutilizza i resolver attuali e il lock ordinario, valida i numeri major:minor e la generazione prima e dopo una sola scansione lsfd (timeout del normale wrapper `run`). Il target USB senza dispositivo connesso viene rifiutato, non risvegliato. Non analizza direttamente dispositivi disconnessi né ricostruisce dipendenze transitive di device mapper; stampa gli holder diretti. Non invia segnali, non cambia flag, mount o stato energetico intenzionalmente. Il PID è del namespace host; cgroup e namespace sono riletti dopo l'istantanea e possono non essere più disponibili. Output destinato all'operatore, non API per ejection automatica. Esito zero significa che la diagnosi è terminata, non che il disco è libero. Errori di risoluzione, backend mancante/fallito, generazione mutata o mountinfo non disponibile danno errore nonzero; nessun risultato vuoto simulato. Possibili riferimenti non visibili o I/O indiretto durante l'ispezione: non usare durante il collaudo di inattività. Su Ubuntu `lsfd` è in `util-linux-extra`; non richiesto per gli altri comandi.

Diagnostica automatica: dopo un fallimento nativo di mount/unmount, un conflitto di mount nello smontaggio, o un rifiuto del controllo di utilizzo (mount, holder, swap), riutilizza il report sul nodo e diskseq già selezionati, sotto il lock originale, con output su stderr/journal. Il fallimento nativo non implica necessariamente EBUSY. Non modifica l'esito originale né ripete l'operazione; lsfd mancante o fallito è segnalato e non aggira alcun controllo. Nessuna scansione aggiuntiva quando le operazioni riescono. `isbusy` non è un predicato booleano di sicurezza: zero indica diagnosi completata, anche in presenza di riferimenti.
