# hznchk

Sorveglia un servizio web e, in caso di downtime prolungato del MASTER, sposta un
Failover IP Hetzner (Robot API) sullo SLAVE (o viceversa).

- Dipendenze: `sh` POSIX (busybox ash / dash) e `curl`.
- Prima dello switch verifica la rete locale (URL esterni → IP esterni → default gateway)
  e che il server di destinazione risponda.
- Dopo lo switch esegue gli hook in `/etc/hznchk.d/` (env: `FAILOVER_IP`, `FROM_IP`, `TO_IP`).
- Log: `/var/log/hznchk.log`.

## Installazione (Alpine Linux)

```sh
apk add curl logrotate
install -m 0755 hznchk.sh           /usr/local/bin/hznchk.sh
install -m 0600 hznchk.conf.example /etc/hznchk.conf   # poi modificarlo
install -m 0755 hznchk.initd        /etc/init.d/hznchk
install -m 0644 hznchk.logrotate    /etc/logrotate.d/hznchk
mkdir -p /etc/hznchk.d
rc-update add hznchk default
rc-service hznchk start
```

Lo script va eseguito su un host diverso dal MASTER (idealmente un terzo host).
