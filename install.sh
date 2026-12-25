#!/bin/bash
# Mohseni Tunnel - one-line bootstrap. Downloads the menu script and opens it.
set -euo pipefail
URL="https://raw.githubusercontent.com/mehrantiz74-a11y/mohseni-tunnel/main/scripts/mohseni-tunnel.sh"
[ "$(id -u)" = 0 ] || { echo "لطفاً با root اجرا کنید: sudo bash install.sh"; exit 1; }
tmp=$(mktemp)
curl -fsSL --max-time 60 -o "$tmp" "$URL"
bash -n "$tmp"
install -m755 "$tmp" /usr/local/sbin/mohseni-tunnel
rm -f "$tmp"
ln -sf /usr/local/sbin/mohseni-tunnel /usr/local/bin/mtunnel
exec /usr/local/sbin/mohseni-tunnel menu
