#!/usr/bin/env bash
# Proton VPN NAT-PMP -> qBittorrent Automatic Port Sync
# Source: https://wallmama.github.io/tools/proton-port-sync/
# Full setup guide: https://www.vpnjust.com/proton-vpn-port-forwarding/
#
# Dependencies: natpmpc (libnatpmp), curl
# Usage:
#   QBIT_URL="http://127.0.0.1:8080" QBIT_USER="admin" QBIT_PASS="yourpass" ./proton-qb-port-sync.sh
#   ./proton-qb-port-sync.sh --once

set -euo pipefail

PROTON_GATEWAY="${PROTON_GATEWAY:-10.2.0.1}"
LEASE_TTL="${LEASE_TTL:-60}"
RENEW_INTERVAL="${RENEW_INTERVAL:-45}"
QBIT_URL="${QBIT_URL:-http://127.0.0.1:8080}"
QBIT_USER="${QBIT_USER:-}"
QBIT_PASS="${QBIT_PASS:-}"
RUN_ONCE=0

if [[ "${1:-}" == "--once" ]]; then
  RUN_ONCE=1
fi

if ! command -v natpmpc >/dev/null 2>&1; then
  echo "[ERROR] natpmpc not found. Install via: apt install natpmpc (Linux) or brew install libnatpmp (macOS)" >&2
  exit 1
fi

if ! command -v curl >/dev/null 2>&1; then
  echo "[ERROR] curl not found. Please install curl." >&2
  exit 1
fi

COOKIE_JAR="$(mktemp /tmp/proton-qb-cookie.XXXXXX)"
trap 'rm -f "$COOKIE_JAR"; echo "[INFO] Exiting port sync."; exit 0' INT TERM EXIT

LAST_PORT=""

sync_qbittorrent_port() {
  local new_port="$1"
  local base_url="${QBIT_URL%/}"

  if [[ -n "$QBIT_USER" ]]; then
    local login_resp
    login_resp="$(curl -fsS -c "$COOKIE_JAR" \
      --data-urlencode "username=${QBIT_USER}" \
      --data-urlencode "password=${QBIT_PASS}" \
      "${base_url}/api/v2/auth/login" || true)"
    if [[ "$login_resp" != "Ok." ]]; then
      echo "[WARN] qBittorrent login failed (response: ${login_resp:-empty}). Check QBIT_USER/QBIT_PASS or localhost auth bypass." >&2
      return 1
    fi
  fi

  local payload
  payload="$(printf '{"listen_port":%s,"upnp":false,"random_port":false}' "$new_port")"

  if curl -fsS -b "$COOKIE_JAR" \
    --data-urlencode "json=${payload}" \
    "${base_url}/api/v2/app/setPreferences" >/dev/null; then
    echo "[OK] Updated qBittorrent listen_port -> ${new_port} (UPnP disabled)"
    return 0
  else
    echo "[WARN] Failed to update qBittorrent at ${base_url}. Is WebUI enabled?" >&2
    return 1
  fi
}

request_proton_port() {
  local udp_out tcp_out udp_port tcp_port

  if ! udp_out="$(natpmpc -a 1 0 udp "${LEASE_TTL}" -g "${PROTON_GATEWAY}" 2>&1)"; then
    echo "[WARN] UDP NAT-PMP failed: ${udp_out}" >&2
    return 1
  fi
  if ! tcp_out="$(natpmpc -a 1 0 tcp "${LEASE_TTL}" -g "${PROTON_GATEWAY}" 2>&1)"; then
    echo "[WARN] TCP NAT-PMP failed: ${tcp_out}" >&2
    return 1
  fi

  udp_port="$(printf '%s\n' "$udp_out" | sed -nE 's/.*Mapped public port ([0-9]+).*/\1/p' | head -n 1)"
  tcp_port="$(printf '%s\n' "$tcp_out" | sed -nE 's/.*Mapped public port ([0-9]+).*/\1/p' | head -n 1)"

  if [[ -z "$udp_port" || "$udp_port" != "$tcp_port" ]]; then
    echo "[WARN] Unexpected NAT-PMP mapping (UDP=${udp_port:-none}, TCP=${tcp_port:-none})" >&2
    return 1
  fi

  printf '%s' "$udp_port"
}

echo "[INFO] Starting Proton VPN NAT-PMP sync (gateway=${PROTON_GATEWAY}, renew=${RENEW_INTERVAL}s, qBit=${QBIT_URL})"

while true; do
  if CURRENT_PORT="$(request_proton_port)"; then
    if [[ "$CURRENT_PORT" != "$LAST_PORT" ]]; then
      echo "[INFO] Active Proton forwarded port: ${CURRENT_PORT} (previous: ${LAST_PORT:-none})"
      if sync_qbittorrent_port "$CURRENT_PORT"; then
        LAST_PORT="$CURRENT_PORT"
      fi
    fi
  fi

  if [[ "$RUN_ONCE" -eq 1 ]]; then
    break
  fi
  sleep "$RENEW_INTERVAL"
done
