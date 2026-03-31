#!/usr/bin/env bash
set -euo pipefail

ENV_FILE="/etc/max-box/max-box.env"
if [[ -f "$ENV_FILE" ]]; then
    # shellcheck disable=SC1091
    source "$ENV_FILE"
fi

MAX_USER="${MAX_USER:-seed}"
MAX_HOME="${MAX_HOME:-/home/seed}"
MAX_HOSTNAME="${MAX_HOSTNAME:-max-box}"
NETWORK_MODE="${NETWORK_MODE:-learn}"
XPRA_PORT="${XPRA_PORT:-14500}"
XPRA_BIND_ADDRESS="${XPRA_BIND_ADDRESS:-0.0.0.0}"
XPRA_PASSWORD="${XPRA_PASSWORD:-}"
XPRA_START_DESKTOP="${XPRA_START_DESKTOP:-/usr/bin/openbox}"
MAX_ALLOW_HOSTS="${MAX_ALLOW_HOSTS:-download.max.ru,max.ru,web.max.ru,platform-api.max.ru,botapi.max.ru}"
MAX_ALLOW_IPS="${MAX_ALLOW_IPS:-}"
ALLOW_DNS="${ALLOW_DNS:-1}"
ALLOW_HTTP="${ALLOW_HTTP:-0}"
ALLOW_HTTPS="${ALLOW_HTTPS:-1}"
ALLOW_UDP_443="${ALLOW_UDP_443:-0}"
MAX_LOG_DIR="${MAX_LOG_DIR:-/var/log/max-box}"
LANG="${LANG:-C.UTF-8}"
LC_ALL="${LC_ALL:-C.UTF-8}"
TZ="${TZ:-Europe/Moscow}"
HTTP_PROXY="${HTTP_PROXY:-}"
HTTPS_PROXY="${HTTPS_PROXY:-}"
NO_PROXY="${NO_PROXY:-127.0.0.1,localhost}"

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

csv_to_lines() {
    local raw="$1"
    raw="${raw//,/ }"
    read -r -a items <<<"$raw"
    printf '%s\n' "${items[@]}"
}

resolve_ipv4_list() {
    local item
    for item in "$@"; do
        [[ -z "$item" ]] && continue
        if [[ "$item" == *'*'* ]]; then
            echo "Wildcards are not supported: $item" >&2
            exit 1
        fi
        if [[ "$item" =~ ^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+(/[0-9]+)?$ ]]; then
            printf '%s\n' "$item"
            continue
        fi
        getent ahostsv4 "$item" | awk '{print $1}' || true
    done | awk 'NF' | sort -u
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
        ip saddr 192.168.251.0/24 tcp dport 22 accept
        ip saddr 192.168.251.0/24 tcp dport ${XPRA_PORT} accept
        icmp type echo-request accept
    }

    chain output {
        type filter hook output priority 0;
        policy ${output_policy};
        oif "lo" accept
        ct state established,related accept
EOF

    if [[ -n "$dns_line" ]]; then
        cat >>"$rules_file" <<EOF
        ip daddr { ${dns_line} } udp dport 53 accept
        ip daddr { ${dns_line} } tcp dport 53 accept
EOF
    fi

    if [[ "$ALLOW_HTTPS" == "1" ]]; then
        cat >>"$rules_file" <<EOF
        ip daddr { ${host_line} } tcp dport 443 accept
EOF
    fi

    if [[ "$ALLOW_HTTP" == "1" ]]; then
        cat >>"$rules_file" <<EOF
        ip daddr { ${host_line} } tcp dport 80 accept
EOF
    fi

    if [[ "$ALLOW_UDP_443" == "1" ]]; then
        cat >>"$rules_file" <<EOF
        ip daddr { ${host_line} } udp dport 443 accept
EOF
    fi

    if [[ "$NETWORK_MODE" == "learn" ]]; then
        cat >>"$rules_file" <<'EOF'
        ct state new log prefix "maxbox-out " flags all counter accept
EOF
    fi

    cat >>"$rules_file" <<'EOF'
    }
}
EOF
}

setup_firewall() {
    local -a host_items ip_items dns_servers allowed_ips
    local host_line dns_line rules_file

    mapfile -t host_items < <(csv_to_lines "$MAX_ALLOW_HOSTS")
    mapfile -t ip_items < <(csv_to_lines "$MAX_ALLOW_IPS")

    # Wait for systemd-resolved to populate upstream DNS config (may lag on boot)
    local _dns_wait
    for _dns_wait in 1 2 3 5 5; do
        if [[ -s /run/systemd/resolve/resolv.conf ]] \
           && grep -q '^nameserver' /run/systemd/resolve/resolv.conf 2>/dev/null; then
            break
        fi
        echo "Waiting for systemd-resolved upstream config..." >&2
        sleep "$_dns_wait"
    done

    # Collect DNS servers: stub (127.0.0.53) + real upstream servers.
    mapfile -t dns_servers < <({
        awk '/^nameserver / {print $2}' /etc/resolv.conf
        awk '/^nameserver / {print $2}' /run/systemd/resolve/resolv.conf 2>/dev/null
    } | awk '/^[0-9.]+$/' | sort -u)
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

prepare_user() {
    mkdir -p "$MAX_HOME"
    chown -R "${MAX_USER}:${MAX_USER}" "$MAX_HOME"
    install -d -m 0750 -o root -g root "$MAX_LOG_DIR"

    install -d -m 0700 -o "$MAX_USER" -g "$MAX_USER" "$MAX_HOME/.xpra"
    if [[ -z "$XPRA_PASSWORD" || "$XPRA_PASSWORD" == "change-me-before-start" ]]; then
        echo "XPRA_PASSWORD must be set to a non-default secret before start." >&2
        exit 1
    fi
    install -m 0600 -o "$MAX_USER" -g "$MAX_USER" /dev/null "$MAX_HOME/.xpra/passwd"
    printf '%s\n' "$XPRA_PASSWORD" > "$MAX_HOME/.xpra/passwd"
}

main() {
    local app_cmd bind_target

    hostnamectl set-hostname "$MAX_HOSTNAME"
    export LANG LC_ALL TZ HTTP_PROXY HTTPS_PROXY NO_PROXY

    prepare_user
    setup_firewall

    app_cmd="$(find_max_command)"
    if [[ -z "$app_cmd" ]]; then
        echo "Unable to find MAX executable." >&2
        exit 1
    fi

    # MAX bundles Qt6 and other libs in lib64/ next to bin/
    max_real="$(readlink -f "$app_cmd")"
    max_lib_dir="$(dirname "$(dirname "$max_real")")/lib64"

    bind_target="${XPRA_BIND_ADDRESS}:${XPRA_PORT}"

    # MAX requires D-Bus Secret Service (libsecret).
    # xpra creates its own D-Bus session for child processes, so we must
    # start gnome-keyring-daemon INSIDE xpra's session via --start.
    # A helper script unlocks the keyring with an empty password.
    local uid
    uid="$(id -u "$MAX_USER")"
    local xdg_runtime="/run/user/${uid}"
    mkdir -p "$xdg_runtime"
    chown "$MAX_USER:$MAX_USER" "$xdg_runtime"
    chmod 700 "$xdg_runtime"

    # Ensure keyring directory exists; unlock with empty password on every start.
    # On first run this creates a new keyring; on subsequent runs it unlocks the existing one.
    install -d -m 0700 -o "$MAX_USER" -g "$MAX_USER" "${MAX_HOME}/.local"
    install -d -m 0700 -o "$MAX_USER" -g "$MAX_USER" "${MAX_HOME}/.local/share"
    install -d -m 0700 -o "$MAX_USER" -g "$MAX_USER" "${MAX_HOME}/.local/share/keyrings"

    # Wrapper script: start gnome-keyring-daemon with --replace to take over
    # any auto-activated instance, unlock it, then start MAX.
    # The daemon runs in background for the entire session.
    local max_wrapper="${MAX_HOME}/.xpra/start-max-with-keyring.sh"
    cat > "$max_wrapper" <<WREOF
#!/bin/sh
# Kill any existing keyring daemon on this bus, start ours with --replace
echo "" | gnome-keyring-daemon --replace --unlock --components=secrets,pkcs11 --foreground &
KEYRING_PID=\$!
sleep 2
${app_cmd}
MAX_EXIT=\$?
kill \$KEYRING_PID 2>/dev/null
exit \$MAX_EXIT
WREOF
    chmod +x "$max_wrapper"
    chown "$MAX_USER:$MAX_USER" "$max_wrapper"

    exec runuser -u "$MAX_USER" -- env \
        HOME="$MAX_HOME" \
        XDG_CONFIG_HOME="$MAX_HOME/.config" \
        XDG_CACHE_HOME="$MAX_HOME/.cache" \
        XDG_DATA_HOME="$MAX_HOME/.local/share" \
        XDG_RUNTIME_DIR="$xdg_runtime" \
        LD_LIBRARY_PATH="$max_lib_dir" \
        LIBGL_ALWAYS_SOFTWARE=1 \
        QT_OPENGL=software \
        LANG="$LANG" \
        LC_ALL="$LC_ALL" \
        TZ="$TZ" \
        HTTP_PROXY="$HTTP_PROXY" \
        HTTPS_PROXY="$HTTPS_PROXY" \
        NO_PROXY="$NO_PROXY" \
        xpra start-desktop :100 \
            --daemon=no \
            --bind-tcp="${bind_target}" \
            --tcp-auth="file:filename=${MAX_HOME}/.xpra/passwd" \
            --resize-display=1024x768 \
            --html=off \
            --exit-with-children=yes \
            --pulseaudio=yes \
            --notifications=no \
            --bell=no \
            --printing=no \
            --file-transfer=no \
            --open-files=no \
            --open-url=no \
            --webcam=no \
            --speaker=on \
            --microphone=off \
            --clipboard=yes \
            --clipboard-direction=to-client \
            --mdns=no \
            --start="setxkbmap -layout ru,us -option grp:alt_shift_toggle" \
            --start="${XPRA_START_DESKTOP}" \
            --start-child="${max_wrapper}"
}

main "$@"
