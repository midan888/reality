#!/usr/bin/env bash
#
# reality-users.sh — manage Reality users (add / list / revoke / uri)
#
# Companion to reality-init.sh. Reads all server params from /etc/xray-reality/.env
# so it's portable across machines — no hardcoded IPs or ports.
#
# Usage:
#   sudo reality-users add    <name>   # generate UUID, add user, print URI + QR
#   sudo reality-users list            # show all configured users
#   sudo reality-users revoke <name>   # remove user by name (drops connection)
#   sudo reality-users uri    <name>   # re-print URI + QR for existing user
#
# <name> is just a label (the "email" field in Xray config). Use anything:
#   alice, mika-iphone, work-laptop, etc.

set -euo pipefail

CONFIG="/usr/local/etc/xray/config.json"
ENV_FILE="/etc/xray-reality/.env"

if [[ $EUID -ne 0 ]]; then
  echo "Run as root (sudo)." >&2
  exit 1
fi

# ---- deps ------------------------------------------------------------------
need_install=()
command -v jq       >/dev/null 2>&1 || need_install+=(jq)
command -v qrencode >/dev/null 2>&1 || need_install+=(qrencode)
if [[ ${#need_install[@]} -gt 0 ]]; then
  echo "Installing: ${need_install[*]}"
  DEBIAN_FRONTEND=noninteractive apt-get update -qq
  DEBIAN_FRONTEND=noninteractive apt-get install -y -qq "${need_install[@]}"
fi

# ---- sanity ----------------------------------------------------------------
[[ -f "$CONFIG"   ]] || { echo "Xray config not found at $CONFIG. Run reality-init.sh first."; exit 1; }
[[ -f "$ENV_FILE" ]] || { echo "Reality env not found at $ENV_FILE. Run reality-init.sh first."; exit 1; }
# shellcheck disable=SC1090
source "$ENV_FILE"
: "${PUBLIC_KEY:?PUBLIC_KEY missing from $ENV_FILE}"
: "${SHORT_ID:?SHORT_ID missing from $ENV_FILE}"
: "${PUBLIC_IP:?PUBLIC_IP missing from $ENV_FILE}"
: "${LISTEN_PORT:?LISTEN_PORT missing from $ENV_FILE}"
: "${DEST_HOST:?DEST_HOST missing from $ENV_FILE}"

# ---- helpers ---------------------------------------------------------------
build_uri() {
  local uuid="$1" name="$2"
  printf 'vless://%s@%s:%s?encryption=none&flow=xtls-rprx-vision&security=reality&sni=%s&fp=chrome&pbk=%s&sid=%s&type=tcp#%s' \
    "$uuid" "$PUBLIC_IP" "$LISTEN_PORT" "$DEST_HOST" "$PUBLIC_KEY" "$SHORT_ID" "$name"
}

# Atomic config replace that preserves perms/owner so Xray (running as
# "nobody") can still read it after edits.
replace_config() {
  local new="$1"
  chmod --reference="$CONFIG" "$new"
  chown --reference="$CONFIG" "$new"
  mv "$new" "$CONFIG"
}

reload_xray() {
  if ! xray -test -config "$CONFIG" >/dev/null 2>&1; then
    echo "Xray config validation failed — NOT restarting. Run:" >&2
    echo "  xray -test -config $CONFIG" >&2
    exit 1
  fi
  systemctl restart xray
  sleep 1
  if ! systemctl is-active --quiet xray; then
    echo "Xray failed to start. Recent logs:" >&2
    journalctl -u xray -n 20 --no-pager >&2
    exit 1
  fi
}

backup_config() {
  cp -p "$CONFIG" "$CONFIG.bak.$(date +%s)"
}

# ---- commands --------------------------------------------------------------
cmd_list() {
  echo "Server: $PUBLIC_IP:$LISTEN_PORT  (SNI: $DEST_HOST)"
  echo
  printf "  %-30s  %s\n" "NAME" "UUID"
  printf "  %-30s  %s\n" "----" "----"
  jq -r '.inbounds[0].settings.clients[] | "\(.email // "<no-name>")\t\(.id)"' "$CONFIG" \
    | awk -F'\t' '{ printf "  %-30s  %s\n", $1, $2 }'
}

cmd_add() {
  local name="${1:-}"
  [[ -n "$name" ]] || { echo "Usage: $0 add <name>"; exit 1; }

  if jq -e --arg n "$name" '.inbounds[0].settings.clients[] | select(.email == $n)' "$CONFIG" >/dev/null; then
    echo "User '$name' already exists. Use a different name, or revoke first."
    exit 1
  fi

  local new_uuid
  new_uuid=$(xray uuid)

  backup_config
  tmp=$(mktemp)
  jq --arg id "$new_uuid" --arg email "$name" \
    '.inbounds[0].settings.clients += [{"id": $id, "flow": "xtls-rprx-vision", "email": $email}]' \
    "$CONFIG" > "$tmp"
  replace_config "$tmp"

  reload_xray

  local uri
  uri=$(build_uri "$new_uuid" "$name")

  echo
  echo "User added: $name"
  echo "UUID:       $new_uuid"
  echo
  echo "Import URI:"
  echo "  $uri"
  echo
  echo "QR code:"
  qrencode -t ANSIUTF8 "$uri"
}

cmd_revoke() {
  local name="${1:-}"
  [[ -n "$name" ]] || { echo "Usage: $0 revoke <name>"; exit 1; }

  if ! jq -e --arg n "$name" '.inbounds[0].settings.clients[] | select(.email == $n)' "$CONFIG" >/dev/null; then
    echo "No user named '$name' found."
    echo
    cmd_list
    exit 1
  fi

  local count
  count=$(jq '.inbounds[0].settings.clients | length' "$CONFIG")
  if [[ "$count" -le 1 ]]; then
    echo "Refusing to revoke last remaining user. Add another user first."
    exit 1
  fi

  backup_config
  tmp=$(mktemp)
  jq --arg n "$name" \
    '.inbounds[0].settings.clients |= map(select(.email != $n))' \
    "$CONFIG" > "$tmp"
  replace_config "$tmp"

  reload_xray
  echo "Revoked user: $name"
}

cmd_uri() {
  local name="${1:-}"
  [[ -n "$name" ]] || { echo "Usage: $0 uri <name>"; exit 1; }

  local uuid
  uuid=$(jq -r --arg n "$name" \
    '.inbounds[0].settings.clients[] | select(.email == $n) | .id' "$CONFIG")
  [[ -n "$uuid" && "$uuid" != "null" ]] || { echo "No user '$name' found."; exit 1; }

  local uri
  uri=$(build_uri "$uuid" "$name")
  echo "$uri"
  echo
  qrencode -t ANSIUTF8 "$uri"
}

# ---- dispatch --------------------------------------------------------------
case "${1:-}" in
  add)    shift; cmd_add    "$@" ;;
  list)   shift; cmd_list   "$@" ;;
  revoke) shift; cmd_revoke "$@" ;;
  uri)    shift; cmd_uri    "$@" ;;
  *)
    cat <<EOF
Usage: $0 <command> [args]

Commands:
  add    <name>   Generate UUID, add user, print import URI + QR
  list            List all configured users
  revoke <name>   Remove user by name (drops their connection)
  uri    <name>   Print the import URI + QR for an existing user

Examples:
  sudo $0 add alice
  sudo $0 list
  sudo $0 uri alice
  sudo $0 revoke alice
EOF
    exit 1
    ;;
esac
