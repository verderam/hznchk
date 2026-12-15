#!/bin/sh
# install.sh - installa hznchk su Alpine Linux (OpenRC) o Debian (systemd).
# Uso: sh install.sh   (come root, dalla cartella del repository)
set -eu

SRC=$(cd "$(dirname "$0")" && pwd)
BIN=/usr/local/bin/hznchk.sh
CONF=/etc/hznchk.conf
HOOKS=/etc/hznchk.d
LOG=/var/log/hznchk.log

die() { echo "errore: $*" >&2; exit 1; }
msg() { echo ">> $*"; }

[ "$(id -u)" -eq 0 ] || die "eseguire come root"
for f in hznchk.sh hznchk.conf.example hznchk.initd hznchk.service hznchk.logrotate; do
    [ -f "$SRC/$f" ] || die "file mancante: $SRC/$f"
done

# --- rilevamento sistema --------------------------------------------------
[ -r /etc/os-release ] || die "/etc/os-release non trovato"
. /etc/os-release
case " ${ID:-} ${ID_LIKE:-} " in
    *" alpine "*) OS=alpine ;;
    *" debian "*) OS=debian ;;
    *) die "sistema non supportato: ${PRETTY_NAME:-sconosciuto}" ;;
esac
if [ "$OS" = alpine ]; then
    command -v openrc-run >/dev/null 2>&1 || die "OpenRC non trovato"
else
    [ -d /run/systemd/system ] || die "systemd non attivo (sysvinit non supportato)"
fi
msg "sistema: ${PRETTY_NAME:-$OS}"

# --- dipendenze -----------------------------------------------------------
if [ "$OS" = alpine ]; then
    apk add --no-cache curl logrotate >/dev/null    # ping e awk: busybox
else
    export DEBIAN_FRONTEND=noninteractive
    missing=""
    command -v curl >/dev/null 2>&1 || missing="$missing curl"
    command -v ping >/dev/null 2>&1 || missing="$missing iputils-ping"
    command -v logrotate >/dev/null 2>&1 || missing="$missing logrotate"
    if [ -n "$missing" ]; then
        apt-get update -qq && apt-get install -y -qq $missing >/dev/null
    fi
fi
msg "dipendenze ok"

# --- file comuni ----------------------------------------------------------
install -m 0755 "$SRC/hznchk.sh" "$BIN"
mkdir -p "$HOOKS"
touch "$LOG" && chmod 0640 "$LOG"
install -m 0644 "$SRC/hznchk.logrotate" /etc/logrotate.d/hznchk
if [ -f "$CONF" ]; then
    msg "$CONF già presente: non modificato"
    NEW_CONF=0
else
    install -m 0600 "$SRC/hznchk.conf.example" "$CONF"
    NEW_CONF=1
fi

# --- servizio -------------------------------------------------------------
if [ "$OS" = alpine ]; then
    install -m 0755 "$SRC/hznchk.initd" /etc/init.d/hznchk
    rc-update add hznchk default >/dev/null
    rc-update add crond default >/dev/null 2>&1 || true   # per logrotate
    rc-service crond start >/dev/null 2>&1 || true
    START="rc-service hznchk restart"
else
    install -m 0644 "$SRC/hznchk.service" /etc/systemd/system/hznchk.service
    systemctl daemon-reload
    systemctl enable hznchk >/dev/null 2>&1
    START="systemctl restart hznchk"
fi
msg "servizio abilitato all'avvio"

if [ "$NEW_CONF" -eq 1 ]; then
    msg "configurazione d'esempio copiata in $CONF: modificarla, poi avviare con:"
    echo "   $START"
else
    $START
    msg "servizio (ri)avviato. Log: $LOG"
fi
