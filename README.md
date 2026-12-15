# hznchk

Sorveglia un servizio web e, in caso di downtime prolungato del MASTER, sposta un
Failover IP Hetzner (Robot API) sullo SLAVE (o viceversa).

- Dipendenze: `sh` POSIX (busybox ash / dash) e `curl`.
- Prima dello switch verifica la rete locale (URL esterni → IP esterni → default gateway)
  e che il server di destinazione risponda.
- Dopo lo switch esegue gli hook in `/etc/hznchk.d/` (env: `FAILOVER_IP`, `FROM_IP`, `TO_IP`).
- Log: `/var/log/hznchk.log`.

## Installazione (Alpine Linux / Debian)

```sh
git clone https://github.com/verderam/hznchk && cd hznchk
sudo sh install.sh     # oppure come root
```

`install.sh` rileva il sistema da `/etc/os-release`, installa le dipendenze mancanti e
installa il servizio corretto: OpenRC (`hznchk.initd`) su Alpine, systemd
(`hznchk.service`) su Debian. Se `/etc/hznchk.conf` non esiste copia l'esempio e non avvia
il servizio: modificare la configurazione, poi `rc-service hznchk start` (Alpine) o
`systemctl start hznchk` (Debian).

Lo script va eseguito su un host diverso dal MASTER (idealmente un terzo host).
