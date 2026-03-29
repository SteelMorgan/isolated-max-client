#!/usr/bin/env bash
set -euo pipefail

MAX_USER="${MAX_USER:-max}"
MAX_HOME="${MAX_HOME:-/data/home}"
NETWORK_MODE="${NETWORK_MODE:-learn}"
XPRA_PORT="${XPRA_PORT:-14500}"
XPRA_BIND_ADDRESS="${XPRA_BIND_ADDRESS:-0.0.0.0}"
XPRA_PASSWORD="${XPRA_PASSWORD:-}"
XPRA_EXTRA_ARGS="${XPRA_EXTRA_ARGS:-}"
MAX_ALLOW_HOSTS="${MAX_ALLOW_HOSTS:-download.max.ru,max.ru,web.max.ru,platform-api.max.ru,botapi.max.ru}"
MAX_ALLOW_IPS="${MAX_ALLOW_IPS:-}"
ALLOW_DNS="${ALLOW_DNS:-1}"
ALLOW_HTTPS="${ALLOW_HTTPS:-1}"
ALLOW_HTTP="${ALLOW_HTTP:-0}"
ALLOW_UDP_443="${ALLOW_UDP_443:-0}"

find_max_command() {
    if command -v max >/dev/null 2>&1; then
        command -v max
        return 0
    fi

    if [[ -f /usr/share/applications/max.desktop ]]; then
        sed -n 's/^Exec=//p' /usr/share/applications/max.desktop | head -n 1 | sed 's/ *%[fFuUdDnNickvm]//g'
        return 0
    fi

    find /opt /usr -maxdepth 4 -type f \( -name 'max' -o -name 'MAX' -o -name 'max-desktop' \) 2>/dev/null | head -n 1
}

resolve_ipv4_list() {
    local item
    for item in "$@"; do
        [[ -z "$item" ]] && continue
        if [[ "$item" == *'*'* ]]; then
            echo "Wildcards are not supported in MAX_ALLOW_HOSTS: $item" >&2
            exit 1
        fi
        if [[ "$item" =~ ^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
            printf '%s\n' "$item"
            continue
        fi
        getent ahostsv4 "$item" | awk '{print $1}' || true
    done | awk 'NF' | sort -u
}

csv_to_array() {
    local raw="$1"
    raw="${raw//,/ }"
    read -r -a CSV_ITEMS <<<"$raw"
    printf '%s\n' "${CSV_ITEMS[@]}"
}

build_rules_file() {
    local rules_file="$1"
    local host_line="$2"
    local dns_line="$3"
    local output_policy

    case "$NETWORK_MODE" in
        learn)
            output_policy="accept"
            ;;
        enforce)
            output_policy="drop"
            ;;
        *)
            echo "Unsupported NETWORK_MODE: $NETWORK_MODE" >&2
            exit 1
            ;;
    esac

    cat >"$rules_file" <<EOF
flush ruleset
table inet maxbox {
    chain input {
        type filter hook input priority 0;
        policy drop;
        iif "lo" accept
        ct state established,related accept
        tcp dport ${XPRA_PORT} accept
    }

    chain output {
        type filter hook output priority 0;
        policy ${output_policy};
        oif "lo" accept
        ct state established,related accept
EOF

    if [[ "$NETWORK_MODE" == "learn" ]]; then
        cat >>"$rules_file" <<'EOF'
        ct state new log prefix "maxbox-out " flags all counter accept
EOF
    fi

    cat >>"$rules_file" <<'EOF'
    }
}
EOF

    if [[ -n "$dns_line" ]]; then
        cat >>"$rules_file" <<EOF
add rule inet maxbox output ip daddr "{ ${dns_line} }" udp dport 53 accept
add rule inet maxbox output ip daddr "{ ${dns_line} }" tcp dport 53 accept
EOF
    fi

    if [[ "$ALLOW_HTTPS" == "1" ]]; then
        cat >>"$rules_file" <<EOF
add rule inet maxbox output ip daddr "{ ${host_line} }" tcp dport 443 accept
EOF
    fi

    if [[ "$ALLOW_HTTP" == "1" ]]; then
        cat >>"$rules_file" <<EOF
add rule inet maxbox output ip daddr "{ ${host_line} }" tcp dport 80 accept
EOF
    fi

    if [[ "$ALLOW_UDP_443" == "1" ]]; then
        cat >>"$rules_file" <<EOF
add rule inet maxbox output ip daddr "{ ${host_line} }" udp dport 443 accept
EOF
    fi
}

setup_firewall() {
    local -a host_items ip_items dns_servers allowed_ips
    local host_line dns_line rules_file

    mapfile -t host_items < <(csv_to_array "$MAX_ALLOW_HOSTS")
    mapfile -t ip_items < <(csv_to_array "$MAX_ALLOW_IPS")
    mapfile -t dns_servers < <(awk '/^nameserver / {print $2}' /etc/resolv.conf | awk '/^[0-9.]+$/')
    mapfile -t allowed_ips < <(resolve_ipv4_list "${host_items[@]}" "${ip_items[@]}")

    if [[ "${#allowed_ips[@]}" -eq 0 ]]; then
        echo "No egress destinations resolved. Check MAX_ALLOW_HOSTS / MAX_ALLOW_IPS." >&2
        exit 1
    fi

    host_line="$(printf '%s, ' "${allowed_ips[@]}")"
    host_line="${host_line%, }"

    dns_line=""
    if [[ "$ALLOW_DNS" == "1" && "${#dns_servers[@]}" -gt 0 ]]; then
        dns_line="$(printf '%s, ' "${dns_servers[@]}")"
        dns_line="${dns_line%, }"
    fi

    rules_file="$(mktemp)"
    build_rules_file "$rules_file" "$host_line" "$dns_line"
    nft -c -f "$rules_file"
    nft -f "$rules_file"
    rm -f "$rules_file"
}

ensure_home() {
    mkdir -p "$MAX_HOME"
    chown -R "${MAX_USER}:${MAX_USER}" "$MAX_HOME"
}

configure_xpra_auth() {
    if [[ -z "$XPRA_PASSWORD" || "$XPRA_PASSWORD" == "change-me-before-start" ]]; then
        echo "XPRA_PASSWORD must be set to a non-default secret before start." >&2
        exit 1
    fi

    install -d -m 0700 -o "$MAX_USER" -g "$MAX_USER" "$MAX_HOME/.xpra"
    install -m 0600 -o "$MAX_USER" -g "$MAX_USER" /dev/null "$MAX_HOME/.xpra/passwd"
    printf '%s\n' "$XPRA_PASSWORD" > "$MAX_HOME/.xpra/passwd"
}

main() {
    local app_cmd
    local bind_target

    ensure_home
    configure_xpra_auth
    setup_firewall

    app_cmd="$(find_max_command)"
    if [[ -z "$app_cmd" ]]; then
        echo "Unable to find MAX executable after installation." >&2
        exit 1
    fi

    export HOME="$MAX_HOME"
    export XDG_CONFIG_HOME="$MAX_HOME/.config"
    export XDG_CACHE_HOME="$MAX_HOME/.cache"
    export XDG_DATA_HOME="$MAX_HOME/.local/share"

    bind_target="${XPRA_BIND_ADDRESS}:${XPRA_PORT},auth=file:filename=${MAX_HOME}/.xpra/passwd"

    exec gosu "$MAX_USER" dbus-run-session -- \
        xpra start :100 \
            --daemon=no \
            --bind-tcp="${bind_target}" \
            --html=off \
            --exit-with-children=yes \
            --pulseaudio=no \
            --notifications=no \
            --bell=no \
            --printing=no \
            --file-transfer=no \
            --open-files=no \
            --open-url=no \
            --webcam=no \
            --speaker=off \
            --microphone=off \
            --clipboard=no \
            --mdns=no \
            --start=/usr/bin/openbox \
            --start-child="$app_cmd" \
            $XPRA_EXTRA_ARGS
}

main "$@"
