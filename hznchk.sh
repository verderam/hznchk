#!/bin/sh
# hznchk.sh - sorveglia un servizio web e, in caso di downtime
# prolungato, sposta un Failover IP Hetzner (Robot API) sull'altro server.
# Dipendenze: sh POSIX (busybox ash / dash), curl.
#   Alpine: apk add curl      Debian: apt install curl
set -u

CONF="${1:-/etc/hznchk.conf}"
[ -r "$CONF" ] || { echo "config non leggibile: $CONF" >&2; exit 1; }
# shellcheck disable=SC1090
. "$CONF"

: "${ROBOT_USER:?}" "${ROBOT_PASS:?}" "${FAILOVER_IP:?}" "${MASTER:?}" "${SLAVE:?}" "${CHECK_URL:?}"
INTERVAL="${INTERVAL:-10}"          # secondi tra un check e l'altro
TIMEOUT="${TIMEOUT:-5}"             # timeout del singolo check
DOWN_AFTER="${DOWN_AFTER:-60}"      # secondi di down continuativo prima del failover
COOLDOWN="${COOLDOWN:-900}"         # pausa dopo uno switch (anti-flapping)
HOOK_DIR="${HOOK_DIR:-/etc/hznchk.d}"
LOG_FILE="${LOG_FILE:-/var/log/hznchk.log}"
PING_PROBES="${PING_PROBES:-}"      # IP esterni da pingare, separati da spazio
: "${WEB_PROBES:?definire WEB_PROBES (URL esterni separati da spazio)}"
ROBOT_URL="https://robot-ws.your-server.de/failover/$FAILOVER_IP"

# host e porta del servizio, per testare il server di destinazione via --resolve
CHECK_HOST=$(printf '%s' "$CHECK_URL" | sed -E 's#^[a-zA-Z]+://([^/:]+).*#\1#')
CHECK_PORT=$(printf '%s' "$CHECK_URL" | sed -nE 's#^[a-zA-Z]+://[^/:]+:([0-9]+).*#\1#p')
[ -n "$CHECK_PORT" ] || case "$CHECK_URL" in https:*) CHECK_PORT=443 ;; *) CHECK_PORT=80 ;; esac

log() {
    line="$(date '+%F %T') $*"
    printf '%s\n' "$line" >>"$LOG_FILE" 2>/dev/null || printf '%s\n' "$line" >&2
    [ -t 2 ] && printf '%s\n' "$line" >&2
    return 0
}

# Default gateway IPv4 letto da /proc/net/route (nessuna dipendenza da iproute2)
default_gw() {
    hex=$(awk '$2 == "00000000" && $3 != "00000000" { print $3; exit }' /proc/net/route 2>/dev/null)
    [ -n "$hex" ] || return 1
    # /proc/net/route usa hex little-endian: 0102A8C0 -> 192.168.2.1
    set -- $(printf '%s' "$hex" | sed 's/\(..\)\(..\)\(..\)\(..\)/\4 \3 \2 \1/')
    printf '%d.%d.%d.%d' "0x$1" "0x$2" "0x$3" "0x$4"
}

ping_ok() { ping -c 2 -i 1 -W 2 "$1" >/dev/null 2>&1; }

# $1 opzionale: IP su cui forzare la risoluzione (test diretto di un server)
check() {
    if [ -n "${1:-}" ]; then
        curl -fsS -o /dev/null --max-time "$TIMEOUT" --resolve "$CHECK_HOST:$CHECK_PORT:$1" "$CHECK_URL"
    else
        curl -fsS -o /dev/null --max-time "$TIMEOUT" "$CHECK_URL"
    fi 2>/dev/null
}

# Verifica la connettività locale prima dello switch.
# 1) curl agli URL esterni: se risponde la maggioranza -> rete ok, si procede.
# 2) altrimenti diagnostica (IP esterni, poi gateway), errore nel log, nessuno switch.
network_ok() {
    ok=0; tot=0
    for u in $WEB_PROBES; do
        tot=$((tot + 1))
        if curl -sS -o /dev/null --max-time "$TIMEOUT" "$u" 2>/dev/null; then ok=$((ok + 1)); else log "probe web KO: $u"; fi
    done
    log "probe web: $ok/$tot ok"
    [ $((ok * 2)) -gt "$tot" ] && return 0

    pok=0; ptot=0
    for ip in $PING_PROBES; do
        ptot=$((ptot + 1))
        if ping_ok "$ip"; then pok=$((pok + 1)); else log "probe ping KO: $ip"; fi
    done
    gw=$(default_gw) || gw=""
    if [ -z "$gw" ]; then gws="ASSENTE"; elif ping_ok "$gw"; then gws="OK"; else gws="KO"; fi

    # se gli IP esterni rispondono il gateway funziona anche se filtra l'ICMP
    if [ "$ptot" -gt 0 ] && [ $((pok * 2)) -gt "$ptot" ]; then
        cause="connettività IP ok ma HTTP/DNS KO"
    elif [ "$gws" != "OK" ]; then
        cause="rete locale/gateway irraggiungibile"
    else
        cause="gateway ok, uplink/routing verso l'esterno KO"
    fi
    log "ERRORE RETE: $cause (web $ok/$tot, ping esterni $pok/$ptot, gateway ${gw:-n/d} $gws)"
    return 1
}

active_ip() {
    curl -fsS --max-time 15 -u "$ROBOT_USER:$ROBOT_PASS" "$ROBOT_URL" \
        | sed -nE 's/.*"active_server_ip":"?([^",}]*)"?.*/\1/p'
}

switch_to() {
    # Lo switch richiede ~90-110 s lato Hetzner; la API risponde a routing completato.
    out=$(curl -sS --max-time 180 -w '\n%{http_code}' -u "$ROBOT_USER:$ROBOT_PASS" \
        -d "active_server_ip=$1" "$ROBOT_URL")
    code=$(printf '%s' "$out" | tail -n1)
    case "$code" in
        200) return 0 ;;
        409) log "già instradato su $1 (409)"; return 0 ;;
        *)   log "switch fallito HTTP $code: $(printf '%s' "$out" | head -n1)"; return 1 ;;
    esac
}

run_hooks() {
    [ -d "$HOOK_DIR" ] || return 0
    for h in "$HOOK_DIR"/*; do
        [ -f "$h" ] && [ -x "$h" ] || continue
        log "hook: $h"
        FAILOVER_IP="$FAILOVER_IP" FROM_IP="$1" TO_IP="$2" "$h" \
            || log "hook $h terminato con errore $?"
    done
}

failover() {
    if ! network_ok; then
        log "switch annullato per errore di rete locale"
        return 1
    fi
    cur=$(active_ip)
    case "$cur" in
        "$MASTER") target="$SLAVE" ;;
        "$SLAVE") target="$MASTER" ;;
        "") log "impossibile leggere active_server_ip dalla Robot API"; return 1 ;;
        *)  log "active_server_ip=$cur non è né MASTER né SLAVE: non tocco nulla"; return 1 ;;
    esac
    if ! check "$target"; then
        log "destinazione $target non risponde: switch annullato"; return 1
    fi
    log "FAILOVER $FAILOVER_IP: $cur -> $target"
    switch_to "$target" || return 1
    run_hooks "$cur" "$target"
}

log "avvio: url=$CHECK_URL ip=$FAILOVER_IP MASTER=$MASTER SLAVE=$SLAVE down_after=${DOWN_AFTER}s"
down_since=0
while :; do
    if check; then
        [ "$down_since" -ne 0 ] && log "servizio di nuovo UP"
        down_since=0
    else
        now=$(date +%s)
        if [ "$down_since" -eq 0 ]; then down_since=$now; log "servizio DOWN"; fi
        if [ $((now - down_since)) -ge "$DOWN_AFTER" ]; then
            if failover; then
                log "cooldown ${COOLDOWN}s"; sleep "$COOLDOWN"
            fi
            down_since=0
        fi
    fi
    sleep "$INTERVAL"
done
