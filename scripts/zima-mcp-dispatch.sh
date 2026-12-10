#!/bin/sh
# zima-mcp-dispatch.sh: server-side gate for zima-mcp's SSH key. Install it on the box and lock the key
# to it in ~/.ssh/authorized_keys:
#
#   restrict,from="<client-ip>",command="/path/zima-mcp-dispatch.sh --restart-allow immich-server" ssh-ed25519 AAAA... zima-mcp
#
# sshd then runs this script instead of whatever the client asked for, with the request in
# $SSH_ORIGINAL_COMMAND. Only the exact command lines zima-mcp sends are accepted (byte for byte, with
# bounded numbers and container names checked against Docker's name rules). Anything else - extra
# words, ; && | $( ) backticks, newlines, an interactive login - is refused. The request is never handed
# to a shell: each allowed shape runs a fixed command written out below.
#
# Options (put them in command="..." so the box enforces them even if the client is compromised):
#   --restart-allow a,b   containers that may be restarted. Without it, every restart is refused.
#   --logs-allow a,b      containers whose logs may be read. Without it, any container's logs.
#
# Each request is logged (allowed or denied) with `logger -t zima-mcp` when logger exists.
#
# Caveat: docker access is root-equivalent. This script limits what *this key* can do; it does not make
# the account itself safe. Keep the account's other keys and password away from agents.

LC_ALL=C
export LC_ALL
TAB=$(printf '\t')

restart_allow=""
restart_set=0
logs_allow=""
logs_set=0
while [ $# -gt 0 ]; do
    case "$1" in
        --restart-allow) restart_allow=${2-}; restart_set=1; shift 2 || exit 2 ;;
        --logs-allow) logs_allow=${2-}; logs_set=1; shift 2 || exit 2 ;;
        *) echo "zima-mcp-dispatch: unknown option: $1" >&2; exit 2 ;;
    esac
done

cmd=${SSH_ORIGINAL_COMMAND-}

log() {
    # $1 = allowed|denied, $2 = reason. Control characters are replaced so one request is one log line.
    if command -v logger >/dev/null 2>&1; then
        safe=$(printf '%s' "$cmd" | tr -c '[:print:]' '?' | cut -c1-200)
        from=$(printf '%s' "${SSH_CLIENT%% *}" | tr -c '[:print:]' '?' | cut -c1-64)
        logger -t zima-mcp "$1 ($2) from=${from:-?} cmd=$safe" 2>/dev/null || true
    fi
}

deny() {
    log denied "$1"
    echo "zima-mcp-dispatch: refused: $1" >&2
    exit 126
}

# Docker container name: [A-Za-z0-9][A-Za-z0-9_.-]*, at most 128 characters (same rule as server.py).
valid_name() {
    case "$1" in
        ''|*[!A-Za-z0-9_.-]*) return 1 ;;
        [A-Za-z0-9]*) ;;
        *) return 1 ;;
    esac
    [ "${#1}" -le 128 ]
}

# Decimal integer lo..hi, no sign, no leading zero, at most 3 digits (keeps $(( )) out of trouble).
bounded_int() {
    case "$1" in
        ''|*[!0-9]*|0*) return 1 ;;
    esac
    [ "${#1}" -le 3 ] && [ "$1" -ge "$2" ] && [ "$1" -le "$3" ]
}

# Is $1 in the comma-separated list $2?
in_list() {
    case ",$2," in
        *",$1,"*) return 0 ;;
    esac
    return 1
}

PS_FMT="table {{.Names}}${TAB}{{.Status}}${TAB}{{.Image}}"
STATS_FMT="table {{.Name}}${TAB}{{.CPUPerc}}${TAB}{{.MemUsage}}${TAB}{{.MemPerc}}"

[ -n "$cmd" ] || deny "no command (interactive login is not allowed)"

case "$cmd" in
    "uptime")
        log allowed uptime
        exec uptime
        ;;
    "df -h")
        log allowed df
        exec df -h
        ;;
    "docker ps --format '$PS_FMT'")
        log allowed docker-ps
        exec docker ps --format "$PS_FMT"
        ;;
    "docker stats --no-stream --format '$STATS_FMT'")
        log allowed docker-stats
        exec docker stats --no-stream --format "$STATS_FMT"
        ;;
    "top -b -n1 -o %CPU | head -n "*)
        n=${cmd#"top -b -n1 -o %CPU | head -n "}
        bounded_int "$n" 8 47 || deny "top: bad line count"
        log allowed top
        top -b -n1 -o %CPU | head -n "$n"
        exit $?
        ;;
    "docker logs --tail "*" 2>&1")
        rest=${cmd#"docker logs --tail "}
        rest=${rest%" 2>&1"}
        n=${rest%% *}
        name=${rest#* }
        [ "$n" != "$rest" ] || deny "logs: malformed"
        bounded_int "$n" 1 500 || deny "logs: bad line count"
        valid_name "$name" || deny "logs: bad container name"
        if [ "$logs_set" -eq 1 ] && ! in_list "$name" "$logs_allow"; then
            deny "logs: container not in --logs-allow"
        fi
        log allowed logs
        exec docker logs --tail "$n" "$name" 2>&1
        ;;
    "docker restart "*)
        name=${cmd#"docker restart "}
        valid_name "$name" || deny "restart: bad container name"
        [ "$restart_set" -eq 1 ] || deny "restart: no --restart-allow configured on the box"
        in_list "$name" "$restart_allow" || deny "restart: container not in --restart-allow"
        log allowed restart
        exec docker restart "$name"
        ;;
esac

deny "not one of zima-mcp's commands"
