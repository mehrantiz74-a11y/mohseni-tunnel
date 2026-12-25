#!/bin/bash
# =============================================================================
#  MOHSENI TUNNEL  -  AmneziaWG + Backhaul failover tunnel installer
#  تونل ایران <-> سرور خارج با مسیر اصلی AmneziaWG و مسیر پشتیبان Backhaul
#
#  Iran side    : clients connect here. TCP ports are forwarded to the foreign
#                 server, primary over the AmneziaWG tunnel (kernel DNAT, the
#                 real client IP is kept), fallback over Backhaul wssmux/TLS.
#  Foreign side : the exit. Runs the AmneziaWG listener and the Backhaul
#                 clients that dial the Iran server.
#
#  Target: Ubuntu 22.04 / 24.04, root.  No keys or IPs are bundled.
# =============================================================================
set -uo pipefail

VERSION="1.0.0"
export LC_ALL=C.UTF-8

MT_DIR=/etc/mohseni-tunnel
CONF="$MT_DIR/tunnel.conf"
PORTS="$MT_DIR/ports.list"
AWG_DIR=/etc/amnezia/amneziawg
AWG_CONF="$AWG_DIR/awg0.conf"
BH_DIR=/etc/backhaul
UNIT_DIR=/etc/systemd/system
SBIN=/usr/local/sbin
SELF="$SBIN/mohseni-tunnel"
BACKUP_DIR=/root/mohseni-tunnel-backups
MARK_FILE="$MT_DIR/.installed"

AWG_GO_TAG="v3.1.20261116"
AWG_TOOLS_TAG="v3.1.20260812"
BACKHAUL_TAG="v0.7.2"

YES=0

# ---------------------------------------------------------------- output ----
if [ -t 1 ]; then
  C_R=$'\e[1;31m'; C_G=$'\e[1;32m'; C_Y=$'\e[1;33m'; C_B=$'\e[1;36m'; C_M=$'\e[1;35m'; C_0=$'\e[0m'
else
  C_R=""; C_G=""; C_Y=""; C_B=""; C_M=""; C_0=""
fi
info() { echo "${C_B}»${C_0} $*"; }
ok()   { echo "${C_G}✔${C_0} $*"; }
warn() { echo "${C_Y}!${C_0} $*"; }
err()  { echo "${C_R}✘${C_0} $*" >&2; }
die()  { err "$*"; exit 1; }
explain() { echo "${C_M}توضیح:${C_0} $*"; }

banner() {
  echo "${C_B}"
  cat <<'EOF'
 ███╗   ███╗ ██████╗ ██╗  ██╗███████╗███████╗███╗   ██╗██╗
 ████╗ ████║██╔═══██╗██║  ██║██╔════╝██╔════╝████╗  ██║██║
 ██╔████╔██║██║   ██║███████║███████╗█████╗  ██╔██╗ ██║██║
 ██║╚██╔╝██║██║   ██║██╔══██║╚════██║██╔══╝  ██║╚██╗██║██║
 ██║ ╚═╝ ██║╚██████╔╝██║  ██║███████║███████╗██║ ╚████║██║
 ╚═╝     ╚═╝ ╚═════╝ ╚═╝  ╚═╝╚══════╝╚══════╝╚═╝  ╚═══╝╚═╝
 ████████╗██╗   ██╗███╗   ██╗███╗   ██╗███████╗██╗
 ╚══██╔══╝██║   ██║████╗  ██║████╗  ██║██╔════╝██║
    ██║   ██║   ██║██╔██╗ ██║██╔██╗ ██║█████╗  ██║
    ██║   ██║   ██║██║╚██╗██║██║╚██╗██║██╔══╝  ██║
    ██║   ╚██████╔╝██║ ╚████║██║ ╚████║███████╗███████╗
    ╚═╝    ╚═════╝ ╚═╝  ╚═══╝╚═╝  ╚═══╝╚══════╝╚══════╝
EOF
  echo "${C_0}        Mohseni Tunnel  v${VERSION}   |   ایران  <->  سرور خارج"
  echo
}

ask() {  # ask "prompt" "default" -> REPLY_VAL
  local p="$1" d="${2:-}" a
  if [ "$YES" = 1 ]; then REPLY_VAL="$d"; return; fi
  if [ -n "$d" ]; then read -r -p "$p [$d]: " a || a=""; else read -r -p "$p: " a || a=""; fi
  REPLY_VAL="${a:-$d}"
}
confirm() {  # confirm "prompt" -> 0 yes
  local a
  [ "$YES" = 1 ] && return 0
  read -r -p "$1 (y/n) [y]: " a || a=""
  case "${a:-y}" in y|Y|yes|بله) return 0;; *) return 1;; esac
}
pause() { [ "$YES" = 1 ] && return 0; read -r -p "برای برگشت به منو Enter بزنید..." _ || true; }

need_root() { [ "$(id -u)" = 0 ] || die "این دستور باید با root اجرا شود:  sudo bash $0"; }

valid_port() { [[ "$1" =~ ^[0-9]+$ ]] && [ "$1" -ge 1 ] && [ "$1" -le 65535 ]; }
valid_ip()   { [[ "$1" =~ ^([0-9]{1,3}\.){3}[0-9]{1,3}$ ]]; }

# ---------------------------------------------------------------- config ----
# tunnel.conf keys (KEY=VALUE):
#   ROLE=foreign|iran  NIC=eth0  PUBLIC_IP=  IRAN_IP=  FOREIGN_IP=
#   AWG_PORT=56243  FB_PORT=8443  PRI_BH_PORT=3080
#   TUN_NET=10.66.0  (foreign 10.66.0.1, iran 10.66.0.2)
#   FOREIGN_PRIV FOREIGN_PUB IRAN_PRIV IRAN_PUB PSK
#   JC JMIN JMAX S1 S2 H1 H2 H3 H4
#   TOKEN_PRI TOKEN_FB
#   RELAY_PORT=8448  RELAY_ENABLE=0|1   (optional local relay on Iran, e.g. SS2022 Xray)
#   MANUAL=auto|primary|fallback
# ports.list lines:  PROTO IRAN_PORT FOREIGN_PORT     PROTO = tcp | udp | tcpudp

cfg_get() { local v; v=$(grep -E "^$1=" "$CONF" 2>/dev/null | tail -1 | cut -d= -f2-); echo "$v"; }
cfg_set() {
  mkdir -p "$MT_DIR"; touch "$CONF"; chmod 600 "$CONF"
  if grep -qE "^$1=" "$CONF"; then
    local esc; esc=$(printf '%s' "$2" | sed -e 's/[\/&|]/\\&/g')
    sed -i "s|^$1=.*|$1=$esc|" "$CONF"
  else
    echo "$1=$2" >> "$CONF"
  fi
}
role() { cfg_get ROLE; }
installed() { [ -f "$CONF" ] && [ -n "$(role)" ]; }

load_defaults() {
  NIC=$(cfg_get NIC); [ -n "$NIC" ] || NIC=$(detect_nic)
  TUN_NET=$(cfg_get TUN_NET); TUN_NET=${TUN_NET:-10.66.0}
  F_TUN="$TUN_NET.1"; I_TUN="$TUN_NET.2"
  AWG_PORT=$(cfg_get AWG_PORT); AWG_PORT=${AWG_PORT:-56243}
  FB_PORT=$(cfg_get FB_PORT); FB_PORT=${FB_PORT:-8443}
  PRI_BH_PORT=$(cfg_get PRI_BH_PORT); PRI_BH_PORT=${PRI_BH_PORT:-3080}
  RELAY_PORT=$(cfg_get RELAY_PORT); RELAY_PORT=${RELAY_PORT:-8448}
  RELAY_ENABLE=$(cfg_get RELAY_ENABLE); RELAY_ENABLE=${RELAY_ENABLE:-0}
}
detect_nic() { ip -o -4 route show default 2>/dev/null | awk '{print $5}' | head -1; }
detect_public_ip() {
  local ip
  for u in https://api.ipify.org https://ifconfig.me https://icanhazip.com; do
    ip=$(curl -4 -fsS --max-time 8 "$u" 2>/dev/null | tr -d '[:space:]')
    valid_ip "$ip" && { echo "$ip"; return; }
  done
  ip -o -4 route get 1.1.1.1 2>/dev/null | awk '{for(i=1;i<=NF;i++) if($i=="src") print $(i+1)}' | head -1
}

# ports.list helpers -----------------------------------------------------------
ports_default() {
  cat > "$PORTS" <<'EOF'
# PROTO IRAN_PORT FOREIGN_PORT
tcp 443 443
tcp 2096 2096
tcp 80 80
tcp 8080 8080
EOF
  chmod 600 "$PORTS"
}
ports_each() { grep -vE '^\s*(#|$)' "$PORTS" 2>/dev/null; }
port_exists() { ports_each | awk -v p="$2" -v pr="$1" '$2==p && ($1==pr || $1=="tcpudp" || pr=="tcpudp"){f=1} END{exit !f}'; }

# index -> local backhaul listen ports on Iran
pri_local() { echo $(( 30000 + $1 )); }   # primary pool (tcp over awg), used by relay upstream
fb_local()  { echo $(( 31000 + $1 )); }   # fallback wssmux

# ------------------------------------------------------------- packages -----
apt_install() {
  export DEBIAN_FRONTEND=noninteractive
  info "نصب پیش‌نیازها (apt)..."
  apt-get update -q >/dev/null 2>&1 || warn "apt-get update ناموفق بود، ادامه می‌دهیم."
  apt-get install -y -q "$@" >/dev/null 2>&1 || die "نصب بسته‌ها ناموفق بود: $*"
}

install_awg() {
  if command -v awg >/dev/null && command -v awg-quick >/dev/null && command -v amneziawg-go >/dev/null; then
    ok "AmneziaWG از قبل نصب است."; return
  fi
  local arch tmp; arch=$(uname -m)
  [ "$arch" = "x86_64" ] || die "فعلاً فقط x86_64 پشتیبانی می‌شود (این سرور: $arch)."
  apt_install curl ca-certificates unzip git build-essential iptables iproute2 openssl python3
  tmp=$(mktemp -d)
  info "دریافت ابزارهای AmneziaWG ($AWG_TOOLS_TAG)..."
  curl -fsSL --max-time 120 -o "$tmp/tools.zip" \
    "https://github.com/amnezia-vpn/amneziawg-tools/releases/download/${AWG_TOOLS_TAG}/ubuntu-22.04-amneziawg-tools.zip" \
    || die "دانلود amneziawg-tools ناموفق بود."
  ( cd "$tmp" && unzip -qo tools.zip ) || die "باز کردن بسته ابزارها ناموفق بود."
  local d="$tmp/ubuntu-22.04-amneziawg-tools"
  if [ -f "$d/awg.sha256" ]; then
    ( cd "$d" && echo "$(awk '{print $1}' awg.sha256)  awg" | sha256sum -c --quiet ) || die "اثر انگشت فایل awg درست نیست."
  fi
  install -m755 "$d/awg" /usr/bin/awg
  install -m755 "$d/awg-quick" /usr/bin/awg-quick

  info "ساخت amneziawg-go ($AWG_GO_TAG) از سورس، چند دقیقه طول می‌کشد..."
  apt_install golang-go
  ( cd "$tmp" && git clone -q --depth 1 --branch "$AWG_GO_TAG" https://github.com/amnezia-vpn/amneziawg-go ) \
    || die "دریافت سورس amneziawg-go ناموفق بود."
  ( cd "$tmp/amneziawg-go" && go build -o amneziawg-go . ) >/dev/null 2>&1 || die "ساخت amneziawg-go ناموفق بود."
  install -m755 "$tmp/amneziawg-go/amneziawg-go" /usr/bin/amneziawg-go
  rm -rf "$tmp"

  cat > "$UNIT_DIR/awg-quick@.service" <<'EOF'
[Unit]
Description=AmneziaWG via awg-quick for %I
After=network-online.target nss-lookup.target
Wants=network-online.target

[Service]
Type=oneshot
RemainAfterExit=yes
ExecStart=/usr/bin/awg-quick up %i
ExecStop=/usr/bin/awg-quick down %i
Environment=WG_ENDPOINT_RESOLUTION_RETRIES=infinity

[Install]
WantedBy=multi-user.target
EOF
  systemctl daemon-reload
  ok "AmneziaWG نصب شد."
}

install_backhaul() {
  if [ -x /usr/local/bin/backhaul ] && /usr/local/bin/backhaul -v 2>/dev/null | grep -q "${BACKHAUL_TAG#v}"; then
    ok "Backhaul از قبل نصب است."; return
  fi
  local arch tmp name
  case "$(uname -m)" in x86_64) name=backhaul_linux_amd64;; aarch64) name=backhaul_linux_arm64;; *) die "معماری پشتیبانی نمی‌شود.";; esac
  arch=$name
  apt_install curl ca-certificates tar
  tmp=$(mktemp -d)
  info "دریافت Backhaul ($BACKHAUL_TAG)..."
  curl -fsSL --max-time 180 -o "$tmp/$arch.tar.gz" \
    "https://github.com/Musixal/Backhaul/releases/download/${BACKHAUL_TAG}/${arch}.tar.gz" || die "دانلود Backhaul ناموفق بود."
  if curl -fsSL --max-time 60 -o "$tmp/checksums.txt" "https://github.com/Musixal/Backhaul/releases/download/${BACKHAUL_TAG}/checksums.txt"; then
    local want; want=$(grep " ${arch}.tar.gz\$" "$tmp/checksums.txt" | awk '{print $1}')
    [ -n "$want" ] && { echo "$want  $tmp/$arch.tar.gz" | sha256sum -c --quiet || die "اثر انگشت Backhaul درست نیست."; }
  fi
  tar -xzf "$tmp/$arch.tar.gz" -C "$tmp" || die "باز کردن Backhaul ناموفق بود."
  install -m755 "$tmp/backhaul" /usr/local/bin/backhaul
  rm -rf "$tmp"
  ok "Backhaul نصب شد."
}

tune_sysctl() {
  cat > /etc/sysctl.d/99-mohseni-tunnel.conf <<'EOF'
net.core.default_qdisc = fq
net.ipv4.tcp_congestion_control = bbr
net.core.rmem_max = 33554432
net.core.wmem_max = 33554432
net.ipv4.ip_forward = 1
EOF
  echo nf_conntrack > /etc/modules-load.d/mohseni-conntrack.conf
  modprobe nf_conntrack 2>/dev/null || true
  sysctl --system >/dev/null 2>&1 || true
}

save_self() {
  local src; src=$(readlink -f "$0")
  mkdir -p "$SBIN"
  if [ "$src" != "$SELF" ]; then install -m755 "$src" "$SELF"; fi
  ln -sf "$SELF" /usr/local/bin/mtunnel
  touch "$MARK_FILE"
}

snapshot_before() {
  local d
  d="/root/mohseni-before-install-$(date +%Y%m%dT%H%M%S)"
  mkdir -p "$d"
  iptables-save > "$d/iptables-save.txt" 2>/dev/null || true
  ip6tables-save > "$d/ip6tables-save.txt" 2>/dev/null || true
  cp -a /etc/sysctl.d "$d/" 2>/dev/null || true
  echo "$d"
}

# ------------------------------------------------------------ key / obfs ----
rand_range() { echo $(( $1 + RANDOM % ($2 - $1 + 1) )); }
gen_obfs() {
  # AmneziaWG obfuscation: junk packets, padding, random header ranges (non overlapping)
  cfg_set JC "$(rand_range 4 10)"
  cfg_set JMIN 50
  cfg_set JMAX "$(rand_range 80 120)"
  cfg_set S1 "$(rand_range 15 60)"
  local s2; s2=$(rand_range 15 60)
  # S1 + 56 must not equal S2, otherwise AmneziaWG rejects the config
  while [ $(( $(cfg_get S1) + 56 )) -eq "$s2" ]; do s2=$(rand_range 15 60); done
  cfg_set S2 "$s2"
  local b1 b2 b3 b4
  b1=$(( 100000000 + RANDOM * 8000 )); b2=$(( b1 + 400000000 ))
  b3=$(( b2 + 400000000 )); b4=$(( b3 + 400000000 ))
  cfg_set H1 "$b1-$((b1 + 20000000))"
  cfg_set H2 "$b2-$((b2 + 20000000))"
  cfg_set H3 "$b3-$((b3 + 20000000))"
  cfg_set H4 "$b4-$((b4 + 20000000))"
}
obfs_lines() {
  cat <<EOF
Jc = $(cfg_get JC)
Jmin = $(cfg_get JMIN)
Jmax = $(cfg_get JMAX)
S1 = $(cfg_get S1)
S2 = $(cfg_get S2)
H1 = $(cfg_get H1)
H2 = $(cfg_get H2)
H3 = $(cfg_get H3)
H4 = $(cfg_get H4)
EOF
}

# ------------------------------------------------------- connection code ----
make_code() {
  {
    echo "MTCODE1"
    echo "FOREIGN_IP=$(cfg_get PUBLIC_IP)"
    echo "AWG_PORT=$AWG_PORT"
    echo "FB_PORT=$FB_PORT"
    echo "PRI_BH_PORT=$PRI_BH_PORT"
    echo "TUN_NET=$TUN_NET"
    echo "FOREIGN_PUB=$(cfg_get FOREIGN_PUB)"
    echo "IRAN_PRIV=$(cfg_get IRAN_PRIV)"
    echo "IRAN_PUB=$(cfg_get IRAN_PUB)"
    echo "PSK=$(cfg_get PSK)"
    for k in JC JMIN JMAX S1 S2 H1 H2 H3 H4; do echo "$k=$(cfg_get $k)"; done
    echo "TOKEN_PRI=$(cfg_get TOKEN_PRI)"
    echo "TOKEN_FB=$(cfg_get TOKEN_FB)"
    echo "PORTS=$(ports_each | tr '\n' ',' | sed 's/,$//' | tr ' ' ':')"
  } | base64 -w0
}
parse_code() {  # parse_code CODE -> writes keys into conf
  local txt; txt=$(printf '%s' "$1" | tr -d '[:space:]' | base64 -d 2>/dev/null) || return 1
  [ "$(echo "$txt" | head -1)" = "MTCODE1" ] || return 1
  local line k v
  while IFS= read -r line; do
    k=${line%%=*}; v=${line#*=}
    case "$k" in
      FOREIGN_IP|AWG_PORT|FB_PORT|PRI_BH_PORT|TUN_NET|FOREIGN_PUB|IRAN_PRIV|IRAN_PUB|PSK|JC|JMIN|JMAX|S1|S2|H1|H2|H3|H4|TOKEN_PRI|TOKEN_FB)
        cfg_set "$k" "$v";;
      PORTS)
        { echo "# PROTO IRAN_PORT FOREIGN_PORT"; echo "$v" | tr ',' '\n' | tr ':' ' '; } | grep -v '^$' > "$PORTS"
        chmod 600 "$PORTS";;
    esac
  done <<< "$txt"
  [ -n "$(cfg_get FOREIGN_IP)" ] && [ -n "$(cfg_get IRAN_PRIV)" ] && [ -n "$(cfg_get FOREIGN_PUB)" ]
}

# --------------------------------------------------------- foreign side -----
write_foreign_awg() {
  mkdir -p "$AWG_DIR"; chmod 700 "$AWG_DIR"
  local iran_ip; iran_ip=$(cfg_get IRAN_IP)
  {
    echo "[Interface]"
    echo "# Mohseni Tunnel - foreign exit"
    echo "Address = $F_TUN/32"
    echo "ListenPort = $AWG_PORT"
    echo "PrivateKey = $(cfg_get FOREIGN_PRIV)"
    echo "MTU = 1400"
    echo "Table = off"
    obfs_lines
    # Replies to connections that arrived through the tunnel leave through the tunnel again.
    echo "PostUp = ip addr replace $F_TUN/32 dev lo; ip route replace default dev %i table 166; ip rule add from $F_TUN lookup 166 prio 100; iptables -t mangle -A PREROUTING -i %i -m conntrack --ctstate NEW -j CONNMARK --set-mark 0x166; iptables -t mangle -A PREROUTING -j CONNMARK --restore-mark; iptables -t mangle -A OUTPUT -j CONNMARK --restore-mark; sysctl -q -w net.ipv4.tcp_fwmark_accept=1; sysctl -q -w net.ipv4.conf.%i.rp_filter=2; ip route replace $TUN_NET.0/30 dev %i"
    echo "PostDown = ip rule del from $F_TUN lookup 166 prio 100; ip route flush table 166; iptables -t mangle -D PREROUTING -i %i -m conntrack --ctstate NEW -j CONNMARK --set-mark 0x166; iptables -t mangle -D PREROUTING -j CONNMARK --restore-mark; iptables -t mangle -D OUTPUT -j CONNMARK --restore-mark; ip addr del $F_TUN/32 dev lo"
    echo
    echo "[Peer]"
    echo "# Iran relay"
    echo "PublicKey = $(cfg_get IRAN_PUB)"
    echo "PresharedKey = $(cfg_get PSK)"
    echo "AllowedIPs = $I_TUN/32"
    if valid_ip "$iran_ip"; then echo "Endpoint = $iran_ip:$AWG_PORT"; fi
    echo "PersistentKeepalive = 25"
  } > "$AWG_CONF"
  chmod 600 "$AWG_CONF"
}

bh_ports_primary() {
  # primary pool carries only the relay upstream and the health check
  echo "  \"$(pri_local 99)=$F_TUN:$RELAY_PORT\","
  echo "  \"30999=$F_TUN:18999\","
}
bh_ports_fallback() {
  local i=0 proto ip fp
  while read -r proto ip fp; do
    i=$((i+1))
    case "$proto" in tcp|tcpudp) echo "  \"$(fb_local "$i")=$F_TUN:$fp\",";; esac
  done < <(ports_each)
  echo "  \"$(fb_local 99)=$F_TUN:$RELAY_PORT\","
  echo "  \"31999=$F_TUN:18999\","
}

write_foreign_backhaul() {
  mkdir -p "$BH_DIR"; chmod 700 "$BH_DIR"
  local iran_ip; iran_ip=$(cfg_get IRAN_IP)
  cat > "$BH_DIR/client-pri.toml" <<EOF
# Mohseni Tunnel - PRIMARY client (tcp pool over AmneziaWG) -> Iran $I_TUN:$PRI_BH_PORT
[client]
remote_addr = "$I_TUN:$PRI_BH_PORT"
transport = "tcp"
token = "$(cfg_get TOKEN_PRI)"
connection_pool = 8
keepalive_period = 40
dial_timeout = 10
retry_interval = 3
nodelay = true
sniffer = false
web_port = 0
log_level = "warn"
EOF
  if valid_ip "$iran_ip"; then
    cat > "$BH_DIR/client-fb.toml" <<EOF
# Mohseni Tunnel - FALLBACK client (wssmux/TLS over public internet) -> Iran $iran_ip:$FB_PORT
[client]
remote_addr = "$iran_ip:$FB_PORT"
transport = "wssmux"
token = "$(cfg_get TOKEN_FB)"
connection_pool = 4
keepalive_period = 30
dial_timeout = 10
retry_interval = 3
nodelay = true
mux_version = 1
mux_framesize = 32768
mux_recievebuffer = 4194304
mux_streambuffer = 65536
sniffer = false
web_port = 0
log_level = "warn"
skip_optz = true
EOF
  fi
  chmod 600 "$BH_DIR"/*.toml
  cat > "$UNIT_DIR/mt-backhaul-pri.service" <<'EOF'
[Unit]
Description=Mohseni Tunnel - Backhaul PRIMARY client (tcp pool over AmneziaWG)
After=network-online.target awg-quick@awg0.service
Wants=network-online.target
[Service]
ExecStart=/usr/local/bin/backhaul -c /etc/backhaul/client-pri.toml
Restart=always
RestartSec=3
LimitNOFILE=1048576
[Install]
WantedBy=multi-user.target
EOF
  cat > "$UNIT_DIR/mt-backhaul-fb.service" <<'EOF'
[Unit]
Description=Mohseni Tunnel - Backhaul FALLBACK client (wssmux/TLS)
After=network-online.target
Wants=network-online.target
[Service]
ExecStart=/usr/local/bin/backhaul -c /etc/backhaul/client-fb.toml
Restart=always
RestartSec=3
LimitNOFILE=1048576
[Install]
WantedBy=multi-user.target
EOF
  # health echo: answers "BHOK" so the Iran failover watcher can test each path
  cat > "$UNIT_DIR/mt-health.socket" <<EOF
[Unit]
Description=Mohseni Tunnel - health echo socket ($F_TUN:18999)
[Socket]
ListenStream=$F_TUN:18999
FreeBind=yes
Accept=yes
[Install]
WantedBy=sockets.target
EOF
  cat > "$UNIT_DIR/mt-health@.service" <<'EOF'
[Unit]
Description=Mohseni Tunnel - health echo
[Service]
ExecStart=/bin/bash -c 'printf BHOK'
StandardInput=socket
StandardOutput=socket
EOF
}

foreign_firewall() {
  # Keep SSH and tunnel port reachable; nothing else is changed on the foreign side.
  iptables -C INPUT -p udp --dport "$AWG_PORT" -j ACCEPT 2>/dev/null || iptables -I INPUT -p udp --dport "$AWG_PORT" -j ACCEPT
}

apply_foreign() {
  load_defaults
  write_foreign_awg
  write_foreign_backhaul
  systemctl daemon-reload
  systemctl enable awg-quick@awg0 >/dev/null 2>&1
  systemctl restart awg-quick@awg0 || warn "راه‌اندازی awg0 ناموفق بود: journalctl -u awg-quick@awg0"
  systemctl enable --now mt-health.socket >/dev/null 2>&1
  systemctl enable mt-backhaul-pri >/dev/null 2>&1
  systemctl restart mt-backhaul-pri || true
  if [ -f "$BH_DIR/client-fb.toml" ]; then
    systemctl enable mt-backhaul-fb >/dev/null 2>&1
    systemctl restart mt-backhaul-fb || true
  else
    warn "IP سرور ایران هنوز وارد نشده؛ مسیر پشتیبان بعد از وارد کردن آن فعال می‌شود (ابزارها > تنظیم IP ایران)."
  fi
  foreign_firewall
}

install_foreign() {
  need_root
  explain "سرور خارج (خروجی) را آماده می‌کند: AmneziaWG و Backhaul نصب می‌شوند، کلیدها ساخته می‌شوند و در پایان یک «کد اتصال» چاپ می‌شود که باید روی سرور ایران وارد کنید."
  if installed; then confirm "این سرور قبلاً به عنوان «$(role)» نصب شده. دوباره نصب شود؟ کلیدها عوض می‌شوند و سرور ایران باید کد جدید را بگیرد." || return; fi
  local snap; snap=$(snapshot_before); info "نسخه پشتیبان قبل از نصب: $snap"
  mkdir -p "$MT_DIR"; chmod 700 "$MT_DIR"
  cfg_set ROLE foreign
  load_defaults

  local pub; pub=$(detect_public_ip)
  ask "IP عمومی این سرور خارج" "$pub"; valid_ip "$REPLY_VAL" || die "IP نامعتبر: $REPLY_VAL"
  cfg_set PUBLIC_IP "$REPLY_VAL"
  ask "IP عمومی سرور ایران (برای مسیر پشتیبان؛ اگر هنوز ندارید خالی بگذارید)" "$(cfg_get IRAN_IP)"
  if [ -n "$REPLY_VAL" ]; then valid_ip "$REPLY_VAL" || die "IP نامعتبر: $REPLY_VAL"; cfg_set IRAN_IP "$REPLY_VAL"; fi
  ask "پورت UDP تونل AmneziaWG" "$AWG_PORT"; valid_port "$REPLY_VAL" || die "پورت نامعتبر"; cfg_set AWG_PORT "$REPLY_VAL"
  ask "کارت شبکه" "$NIC"; cfg_set NIC "$REPLY_VAL"
  if [ ! -f "$PORTS" ]; then
    ports_default
    if [ "$YES" != 1 ]; then
      explain "پورت‌هایی که روی سرور ایران باز می‌شوند و به همین پورت روی سرور خارج فرستاده می‌شوند. پیش‌فرض: 443 2096 80 8080 (TCP)."
      ask "پورت‌های TCP (با فاصله)" "443 2096 80 8080"
      { echo "# PROTO IRAN_PORT FOREIGN_PORT"; for p in $REPLY_VAL; do valid_port "$p" && echo "tcp $p $p"; done; } > "$PORTS"
    fi
  fi
  load_defaults

  install_awg
  install_backhaul
  tune_sysctl

  info "ساخت کلیدها..."
  umask 077
  cfg_set FOREIGN_PRIV "$(awg genkey)"; cfg_set FOREIGN_PUB "$(cfg_get FOREIGN_PRIV | awg pubkey)"
  cfg_set IRAN_PRIV "$(awg genkey)";    cfg_set IRAN_PUB "$(cfg_get IRAN_PRIV | awg pubkey)"
  cfg_set PSK "$(awg genpsk)"
  cfg_set TOKEN_PRI "$(openssl rand -hex 24)"
  cfg_set TOKEN_FB "$(openssl rand -hex 24)"
  gen_obfs
  cfg_set MANUAL auto
  umask 022

  apply_foreign
  save_self
  echo
  ok "سرور خارج نصب شد."
  echo
  echo "${C_Y}کد اتصال برای سرور ایران (کل این خط را کپی کنید):${C_0}"
  echo
  make_code
  echo
  echo "روی سرور ایران همین اسکریپت را اجرا کنید، گزینه ۲ را بزنید و این کد را بچسبانید."
  echo "مدیریت بعدی:  mtunnel"
}

# ------------------------------------------------------------ iran side -----
write_iran_awg() {
  mkdir -p "$AWG_DIR"; chmod 700 "$AWG_DIR"
  {
    echo "[Interface]"
    echo "# Mohseni Tunnel - Iran relay"
    echo "Address = $I_TUN/30"
    echo "PrivateKey = $(cfg_get IRAN_PRIV)"
    echo "MTU = 1400"
    echo "Table = off"
    obfs_lines
    echo "PostUp = ip route replace $F_TUN/32 dev %i"
    echo
    echo "[Peer]"
    echo "# Foreign exit"
    echo "PublicKey = $(cfg_get FOREIGN_PUB)"
    echo "PresharedKey = $(cfg_get PSK)"
    echo "AllowedIPs = $F_TUN/32"
    echo "Endpoint = $(cfg_get FOREIGN_IP):$AWG_PORT"
    echo "PersistentKeepalive = 25"
  } > "$AWG_CONF"
  chmod 600 "$AWG_CONF"
}

write_iran_backhaul() {
  mkdir -p "$BH_DIR/tls"; chmod 700 "$BH_DIR"
  if [ ! -f "$BH_DIR/tls/fb.crt" ]; then
    openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -nodes -days 3650 \
      -subj "/CN=www.microsoft.com" -keyout "$BH_DIR/tls/fb.key" -out "$BH_DIR/tls/fb.crt" >/dev/null 2>&1 \
      || die "ساخت گواهی TLS ناموفق بود."
    chmod 600 "$BH_DIR/tls/fb.key"
  fi
  {
    echo "# Mohseni Tunnel - PRIMARY server (tcp pool over AmneziaWG)"
    echo "[server]"
    echo "bind_addr = \"$I_TUN:$PRI_BH_PORT\""
    echo "transport = \"tcp\""
    echo "accept_udp = false"
    echo "token = \"$(cfg_get TOKEN_PRI)\""
    echo "keepalive_period = 40"
    echo "nodelay = true"
    echo "heartbeat = 20"
    echo "channel_size = 4096"
    echo "sniffer = false"
    echo "web_port = 0"
    echo "log_level = \"warn\""
    echo "ports = ["
    bh_ports_primary
    echo "]"
  } > "$BH_DIR/server-pri.toml"
  {
    echo "# Mohseni Tunnel - FALLBACK server (wssmux/TLS)"
    echo "[server]"
    echo "bind_addr = \"0.0.0.0:$FB_PORT\""
    echo "transport = \"wssmux\""
    echo "token = \"$(cfg_get TOKEN_FB)\""
    echo "keepalive_period = 30"
    echo "nodelay = true"
    echo "heartbeat = 20"
    echo "channel_size = 2048"
    echo "mux_con = 8"
    echo "mux_version = 1"
    echo "mux_framesize = 32768"
    echo "mux_recievebuffer = 4194304"
    echo "mux_streambuffer = 65536"
    echo "sniffer = false"
    echo "web_port = 0"
    echo "tls_cert = \"$BH_DIR/tls/fb.crt\""
    echo "tls_key = \"$BH_DIR/tls/fb.key\""
    echo "log_level = \"warn\""
    echo "ports = ["
    bh_ports_fallback
    echo "]"
  } > "$BH_DIR/server-fb.toml"
  chmod 600 "$BH_DIR"/*.toml

  cat > "$UNIT_DIR/mt-backhaul-pri.service" <<EOF
[Unit]
Description=Mohseni Tunnel - Backhaul PRIMARY server (tcp pool over AmneziaWG)
After=network-online.target awg-quick@awg0.service
Wants=network-online.target
[Service]
ExecStart=/usr/local/bin/backhaul -c $BH_DIR/server-pri.toml
Restart=always
RestartSec=2
LimitNOFILE=1048576
[Install]
WantedBy=multi-user.target
EOF
  cat > "$UNIT_DIR/mt-backhaul-fb.service" <<'EOF'
[Unit]
Description=Mohseni Tunnel - Backhaul FALLBACK server (wssmux/TLS)
After=network-online.target
Wants=network-online.target
[Service]
ExecStart=/usr/local/bin/backhaul -c /etc/backhaul/server-fb.toml
Restart=always
RestartSec=2
LimitNOFILE=1048576
[Install]
WantedBy=multi-user.target
EOF
}

write_iran_fw_scripts() {
  cat > "$SBIN/mt-tun-fw" <<'EOF'
#!/bin/bash
# Mohseni Tunnel - Iran firewall + NAT.  usage: mt-tun-fw [primary|fallback]
# Public TCP ports -> foreign over awg0 (DNAT, client IP kept) or -> local Backhaul fallback ports.
# Public UDP ports -> foreign over awg0 (UDP has no fallback).
# Optional relay upstream: local process on Iran -> F_TUN:RELAY_PORT is REDIRECTed to the Backhaul pool.
MT_DIR=/etc/mohseni-tunnel
cfgval() { grep -E "^$1=" "$MT_DIR/tunnel.conf" 2>/dev/null | tail -1 | cut -d= -f2-; }
CFG_TUN_NET=$(cfgval TUN_NET); CFG_NIC=$(cfgval NIC); CFG_RELAY_PORT=$(cfgval RELAY_PORT)
CFG_RELAY_ENABLE=$(cfgval RELAY_ENABLE); CFG_RELAY_LISTEN=$(cfgval RELAY_LISTEN)
CFG_FB_PORT=$(cfgval FB_PORT); CFG_FOREIGN_IP=$(cfgval FOREIGN_IP); CFG_AWG_PORT=$(cfgval AWG_PORT)
TUN_NET=${CFG_TUN_NET:-10.66.0}; F_TUN="$TUN_NET.1"
NIC=${CFG_NIC:-$(ip -o -4 route show default | awk '{print $5}' | head -1)}
RELAY_PORT=${CFG_RELAY_PORT:-8448}; RELAY_ENABLE=${CFG_RELAY_ENABLE:-0}
FB_PORT=${CFG_FB_PORT:-8443}; FOREIGN_IP=${CFG_FOREIGN_IP:-}
mode=${1:-$(cat /run/mt-active 2>/dev/null || echo primary)}
manual=$(cat "$MT_DIR/manual" 2>/dev/null || echo auto)
[ "$manual" != auto ] && [ -z "${1:-}" ] && mode=$manual

tcp_ports=(); udp_ports=(); prim_rules=""; fb_rules=""; i=0
while read -r proto ip fp; do
  case "$proto" in ''|'#'*) continue;; esac
  i=$((i+1))
  case "$proto" in
    tcp|tcpudp) tcp_ports+=("$ip")
      prim_rules+="-A MT_TCP -p tcp --dport $ip -j DNAT --to-destination $F_TUN:$fp"$'\n'
      fb_rules+="-A MT_TCP -p tcp --dport $ip -j REDIRECT --to-ports $((31000+i))"$'\n';;
  esac
  case "$proto" in udp|tcpudp) udp_ports+=("$ip");; esac
done < "$MT_DIR/ports.list"
join() { local IFS=,; echo "$*"; }

# keeps F_TUN dialable while awg0 is down (REDIRECT then sends it to the fallback pool)
ip route replace "$TUN_NET.0/30" dev lo metric 999 2>/dev/null || true

if [ "$mode" = fallback ]; then rules=$fb_rules; relay_to=$((31000+99)); else rules=$prim_rules; relay_to=$((30000+99)); fi

{
echo "*nat"
echo ":PREROUTING ACCEPT [0:0]"
echo ":INPUT ACCEPT [0:0]"
echo ":OUTPUT ACCEPT [0:0]"
echo ":POSTROUTING ACCEPT [0:0]"
echo ":MT_TCP - [0:0]"
echo ":MT_UDP - [0:0]"
echo ":MT_OUT - [0:0]"
[ ${#tcp_ports[@]} -gt 0 ] && echo "-A PREROUTING -i $NIC -p tcp -m multiport --dports $(join "${tcp_ports[@]}") -j MT_TCP"
printf '%s' "$rules"
[ ${#udp_ports[@]} -gt 0 ] && echo "-A PREROUTING -i $NIC -p udp -m multiport --dports $(join "${udp_ports[@]}") -j MT_UDP"
i=0
while read -r proto ip fp; do
  case "$proto" in ''|'#'*) continue;; esac
  i=$((i+1))
  case "$proto" in udp|tcpudp) echo "-A MT_UDP -p udp --dport $ip -j DNAT --to-destination $F_TUN:$fp";; esac
done < "$MT_DIR/ports.list"
if [ "$RELAY_ENABLE" = 1 ]; then
  echo "-A OUTPUT -d $F_TUN/32 -p tcp -j MT_OUT"
  echo "-A MT_OUT -p tcp -d $F_TUN --dport $RELAY_PORT -j REDIRECT --to-ports $relay_to"
fi
echo "COMMIT"
echo "*filter"
echo ":INPUT DROP [0:0]"
echo ":FORWARD DROP [0:0]"
echo ":OUTPUT ACCEPT [0:0]"
echo "-A INPUT -i lo -j ACCEPT"
echo "-A INPUT -m conntrack --ctstate ESTABLISHED,RELATED -j ACCEPT"
echo "-A INPUT -m conntrack --ctstate INVALID -j DROP"
echo "-A INPUT -p tcp --dport 22 -j ACCEPT"
echo "-A INPUT -p icmp --icmp-type echo-request -m limit --limit 5/s -j ACCEPT"
echo "-A INPUT -p icmp ! --icmp-type echo-request -j ACCEPT"
echo "-A INPUT -p udp --dport ${CFG_AWG_PORT:-56243} -j ACCEPT"
[ ${#tcp_ports[@]} -gt 0 ] && echo "-A INPUT -i $NIC -p tcp -m multiport --dports $(join "${tcp_ports[@]}") -j ACCEPT"
[ ${#udp_ports[@]} -gt 0 ] && echo "-A INPUT -i $NIC -p udp -m multiport --dports $(join "${udp_ports[@]}") -j ACCEPT"
if [ -n "$CFG_RELAY_LISTEN" ]; then
  echo "-A INPUT -i $NIC -p tcp -m multiport --dports $CFG_RELAY_LISTEN -j ACCEPT"
  echo "-A INPUT -i $NIC -p udp -m multiport --dports $CFG_RELAY_LISTEN -j ACCEPT"
fi
if [ -n "$FOREIGN_IP" ]; then echo "-A INPUT -s $FOREIGN_IP/32 -p tcp --dport $FB_PORT -j ACCEPT"
else echo "-A INPUT -p tcp --dport $FB_PORT -j ACCEPT"; fi
echo "-A INPUT -i awg0 -j ACCEPT"
# fallback / relay pool ports are local Backhaul listeners reached via REDIRECT
echo "-A INPUT -p tcp --dport 30000:32000 -j ACCEPT"
echo "-A FORWARD -m conntrack --ctstate ESTABLISHED,RELATED -j ACCEPT"
echo "-A FORWARD -i $NIC -o awg0 -m conntrack --ctstate DNAT -d $F_TUN/32 -j ACCEPT"
echo "-A OUTPUT -o lo -d $TUN_NET.0/30 -p udp -j REJECT"
echo "COMMIT"
} > /run/mt-fw.rules
iptables-restore < /run/mt-fw.rules || { logger -t mt-tun-fw "iptables-restore failed"; exit 1; }

ip6tables-restore <<R6
*filter
:INPUT DROP [0:0]
:FORWARD DROP [0:0]
:OUTPUT ACCEPT [0:0]
-A INPUT -i lo -j ACCEPT
-A INPUT -m conntrack --ctstate ESTABLISHED,RELATED -j ACCEPT
-A INPUT -p ipv6-icmp -j ACCEPT
-A INPUT -p tcp --dport 22 -j ACCEPT
COMMIT
R6
echo "$mode" > /run/mt-active
EOF
  chmod 755 "$SBIN/mt-tun-fw"

  cat > "$SBIN/mt-failover" <<'EOF'
#!/bin/bash
# Mohseni Tunnel - failover watcher (Iran).
# primary health: 127.0.0.1:30999 (Backhaul pool over AmneziaWG)   fallback health: 127.0.0.1:31999 (wssmux)
# 2 misses in a row -> fallback (if fallback answers). 15 good checks (~30s) -> back to primary.
check() { local r; r=$(timeout 2 bash -c "exec 3<>/dev/tcp/$1/$2 && head -c4 <&3" 2>/dev/null); [ "$r" = "BHOK" ]; }
setp() { /usr/local/sbin/mt-tun-fw "$1" >/dev/null 2>&1; echo "$1" > /run/mt-active; logger -t mt-failover "ACTIVE PATH -> $1"; }
cur=$(cat /run/mt-active 2>/dev/null || echo primary); pf=0; pok=0
while true; do
  manual=$(cat /etc/mohseni-tunnel/manual 2>/dev/null || echo auto)
  if [ "$manual" != auto ]; then
    [ "$cur" != "$manual" ] && { /usr/local/sbin/mt-tun-fw "$manual" >/dev/null 2>&1; cur=$manual; logger -t mt-failover "MANUAL PATH -> $manual"; }
    sleep 2; continue
  fi
  if check 127.0.0.1 30999; then pok=$((pok+1)); pf=0; else pf=$((pf+1)); pok=0; fi
  if [ "$cur" = primary ] && [ $pf -ge 2 ] && check 127.0.0.1 31999; then setp fallback; cur=fallback; fi
  if [ "$cur" = fallback ] && [ $pok -ge 15 ]; then setp primary; cur=primary; fi
  if [ "$cur" = fallback ] && [ $pok -ge 1 ] && ! check 127.0.0.1 31999; then setp primary; cur=primary; fi
  sleep 2
done
EOF
  chmod 755 "$SBIN/mt-failover"

  cat > "$SBIN/mt-fw-revert" <<'EOF'
#!/bin/bash
iptables -P INPUT ACCEPT; iptables -P FORWARD ACCEPT; iptables -F
ip6tables -P INPUT ACCEPT; ip6tables -F
logger -t mt-fw-revert "firewall reverted (safety timer)"
EOF
  chmod 755 "$SBIN/mt-fw-revert"

  cat > "$UNIT_DIR/mt-tun-fw.service" <<'EOF'
[Unit]
Description=Mohseni Tunnel - Iran relay firewall/NAT
Before=network-pre.target
Wants=network-pre.target
DefaultDependencies=no
[Service]
Type=oneshot
ExecStart=/usr/local/sbin/mt-tun-fw
RemainAfterExit=yes
[Install]
WantedBy=multi-user.target
EOF
  cat > "$UNIT_DIR/mt-failover.service" <<'EOF'
[Unit]
Description=Mohseni Tunnel - failover (AmneziaWG primary / Backhaul wssmux fallback)
After=mt-tun-fw.service awg-quick@awg0.service mt-backhaul-fb.service
Requires=mt-tun-fw.service
[Service]
ExecStart=/usr/local/sbin/mt-failover
Restart=always
RestartSec=2
[Install]
WantedBy=multi-user.target
EOF
  # keep policy routing rules across systemd-networkd restarts
  mkdir -p /etc/systemd/networkd.conf.d
  printf '[Network]\nManageForeignRoutingPolicyRules=no\nManageForeignRoutes=no\n' > /etc/systemd/networkd.conf.d/90-mohseni-tunnel.conf
}

apply_iran() {
  load_defaults
  write_iran_awg
  write_iran_backhaul
  write_iran_fw_scripts
  systemctl daemon-reload
  systemctl enable awg-quick@awg0 >/dev/null 2>&1
  systemctl restart awg-quick@awg0 || warn "راه‌اندازی awg0 ناموفق بود: journalctl -u awg-quick@awg0"
  systemctl enable mt-backhaul-pri mt-backhaul-fb >/dev/null 2>&1
  systemctl restart mt-backhaul-pri mt-backhaul-fb || true
  # safety: if the firewall locks us out, it reverts after 5 minutes unless confirmed
  systemctl stop mt-fw-safety.timer 2>/dev/null || true
  systemd-run --quiet --unit=mt-fw-safety --on-active=300 "$SBIN/mt-fw-revert" 2>/dev/null || true
  systemctl enable mt-tun-fw >/dev/null 2>&1
  "$SBIN/mt-tun-fw" || warn "اعمال فایروال ناموفق بود."
  systemctl enable mt-failover >/dev/null 2>&1
  systemctl restart mt-failover || true
}

install_iran() {
  need_root
  explain "سرور ایران (ورودی مشتری‌ها) را آماده می‌کند. کد اتصالی را که سرور خارج چاپ کرده اینجا بچسبانید؛ کلیدها و تنظیمات خودکار اعمال می‌شوند."
  if installed; then confirm "این سرور قبلاً به عنوان «$(role)» نصب شده. دوباره نصب شود؟" || return; fi
  local code="${1:-}"
  if [ -z "$code" ]; then
    echo "کد اتصال سرور خارج را بچسبانید و Enter بزنید:"
    read -r code || true
  fi
  mkdir -p "$MT_DIR"; chmod 700 "$MT_DIR"
  local snap; snap=$(snapshot_before); info "نسخه پشتیبان قبل از نصب: $snap"
  cfg_set ROLE iran
  parse_code "$code" || die "کد اتصال نامعتبر است. کل خط کد را بدون کم و زیاد بچسبانید."
  ok "کد اتصال خوانده شد. سرور خارج: $(cfg_get FOREIGN_IP)"
  load_defaults
  ask "کارت شبکه" "$NIC"; cfg_set NIC "$REPLY_VAL"
  local pip; pip=$(detect_public_ip); cfg_set PUBLIC_IP "$pip"
  load_defaults

  install_awg
  install_backhaul
  apt_install iptables iproute2 openssl python3
  tune_sysctl
  echo auto > "$MT_DIR/manual"
  apply_iran
  save_self
  echo
  ok "سرور ایران نصب شد."
  if [ -n "$pip" ]; then
    echo "اگر روی سرور خارج IP ایران را وارد نکرده‌اید، آنجا از «ابزارها > تنظیم IP ایران» مقدار $pip را وارد کنید تا مسیر پشتیبان فعال شود."
  fi
  warn "فایروال جدید تا ۵ دقیقه دیگر اگر ارتباط SSH قطع شد خودکار برمی‌گردد. اگر SSH سالم است لازم نیست کاری کنید."
  echo "مدیریت بعدی:  mtunnel"
  echo
  show_status
}

# -------------------------------------------------------------- status ------
svc_state() { local s; s=$(systemctl is-active "$1" 2>/dev/null); case "$s" in active) echo "${C_G}فعال${C_0}";; *) echo "${C_R}${s:-نامشخص}${C_0}";; esac; }
show_status() {
  installed || { warn "هنوز نصبی انجام نشده."; return; }
  load_defaults
  local r; r=$(role)
  echo "${C_B}نقش این سرور:${C_0} $([ "$r" = foreign ] && echo 'خارج (خروجی)' || echo 'ایران (ورودی مشتری‌ها)')"
  echo "کارت شبکه: $NIC    IP عمومی: $(cfg_get PUBLIC_IP)"
  printf 'awg0: %b\n' "$(svc_state awg-quick@awg0)"
  if [ "$r" = foreign ]; then
    printf 'Backhaul اصلی: %b    Backhaul پشتیبان: %b    health: %b\n' "$(svc_state mt-backhaul-pri)" "$(svc_state mt-backhaul-fb)" "$(svc_state mt-health.socket)"
  else
    printf 'Backhaul اصلی: %b    Backhaul پشتیبان: %b    فایروال: %b    failover: %b\n' "$(svc_state mt-backhaul-pri)" "$(svc_state mt-backhaul-fb)" "$(svc_state mt-tun-fw)" "$(svc_state mt-failover)"
    echo "مسیر فعال: $(cat /run/mt-active 2>/dev/null || echo نامشخص)    حالت دستی: $(cat $MT_DIR/manual 2>/dev/null || echo auto)"
  fi
  local hs; hs=$(awg show awg0 latest-handshakes 2>/dev/null | awk '{print $2}' | head -1)
  if [ -n "${hs:-}" ] && [ "$hs" != 0 ]; then
    echo "آخرین handshake تونل: $(( $(date +%s) - hs )) ثانیه پیش"
  else
    echo "آخرین handshake تونل: هنوز انجام نشده"
  fi
  echo "پینگ داخل تونل تا طرف مقابل: $(ping -c 2 -W 2 "$([ "$r" = foreign ] && echo "$I_TUN" || echo "$F_TUN")" 2>/dev/null | awk -F/ '/rtt|round-trip/{print $5" ms"}' || true)"
  if [ "$r" = iran ]; then
    echo "پورت‌های فوروارد شده:"
    ports_each | awk '{printf "  %-6s ایران %-6s -> خارج %s\n", $1, $2, $3}'
    [ "$RELAY_ENABLE" = 1 ] && echo "  رله محلی -> خارج $RELAY_PORT (از pool بک‌هال)"
  fi
}

# --------------------------------------------------------------- ports ------
push_ports_note() {
  if [ "$(role)" = foreign ]; then
    echo
    echo "${C_Y}کد اتصال جدید (روی سرور ایران لازم نیست دوباره نصب کنید؛ فقط پورت را آنجا هم اضافه/حذف کنید):${C_0}"
    make_code; echo
  fi
}
sync_ports_apply() {
  if [ "$(role)" = iran ]; then
    write_iran_backhaul; systemctl daemon-reload; systemctl restart mt-backhaul-pri mt-backhaul-fb 2>/dev/null
    "$SBIN/mt-tun-fw" || warn "اعمال فایروال ناموفق بود."
  fi
}
add_port() {
  need_root; installed || die "اول نصب کنید."
  explain "یک پورت جدید روی سرور ایران باز می‌کند و آن را به پورتی روی سرور خارج می‌فرستد. این کار را روی هر دو سرور انجام دهید."
  local proto ip fp
  ask "پروتکل (tcp / udp / tcpudp)" "tcp"; proto="$REPLY_VAL"
  [[ "$proto" =~ ^(tcp|udp|tcpudp)$ ]] || die "پروتکل نامعتبر."
  ask "پورت روی سرور ایران" ""; ip="$REPLY_VAL"; valid_port "$ip" || die "پورت نامعتبر."
  ask "پورت مقصد روی سرور خارج" "$ip"; fp="$REPLY_VAL"; valid_port "$fp" || die "پورت نامعتبر."
  port_exists "$proto" "$ip" && die "پورت $ip قبلاً ثبت شده."
  [ "$(ports_each | wc -l)" -ge 90 ] && die "حداکثر ۹۰ پورت."
  echo "$proto $ip $fp" >> "$PORTS"
  sync_ports_apply
  ok "پورت $proto $ip -> $fp اضافه شد."
  push_ports_note
}
remove_port() {
  need_root; installed || die "اول نصب کنید."
  explain "پورتی را که قبلاً فوروارد شده حذف می‌کند. روی هر دو سرور انجام دهید."
  ports_each | awk '{printf "  %-6s ایران %-6s -> خارج %s\n", $1, $2, $3}'
  ask "پورتی که روی سرور ایران حذف شود" ""; local ip="$REPLY_VAL"; valid_port "$ip" || die "پورت نامعتبر."
  ports_each | awk -v p="$ip" '$2==p{f=1} END{exit !f}' || die "پورت $ip در لیست نیست."
  awk -v p="$ip" '/^\s*#/ || NF==0 || $2!=p' "$PORTS" > "$PORTS.tmp" && mv "$PORTS.tmp" "$PORTS"
  sync_ports_apply
  ok "پورت $ip حذف شد."
}

# ------------------------------------------------------------- restart ------
restart_all() {
  need_root; installed || die "اول نصب کنید."
  explain "همه سرویس‌های تونل را دوباره راه می‌اندازد. اتصال مشتری‌ها چند ثانیه قطع می‌شود."
  confirm "ری‌استارت انجام شود؟" || return
  systemctl restart awg-quick@awg0 2>/dev/null
  systemctl restart mt-backhaul-pri 2>/dev/null
  systemctl restart mt-backhaul-fb 2>/dev/null
  if [ "$(role)" = iran ]; then
    "$SBIN/mt-tun-fw" 2>/dev/null; systemctl restart mt-failover 2>/dev/null
  else
    systemctl restart mt-health.socket 2>/dev/null
  fi
  ok "ری‌استارت انجام شد."
  show_status
}

# --------------------------------------------------------------- tools ------
tool_logs() {
  explain "آخرین گزارش‌های سرویس‌های تونل."
  journalctl -u 'awg-quick@awg0' -u 'mt-*' --no-pager -n 80 2>/dev/null
}
tool_speed() {
  explain "پینگ و سرعت داخل تونل را اندازه می‌گیرد."
  load_defaults
  local peer; [ "$(role)" = foreign ] && peer=$I_TUN || peer=$F_TUN
  ping -c 5 -W 2 "$peer" || warn "پینگ داخل تونل جواب نداد."
  if command -v iperf3 >/dev/null; then
    if [ "$(role)" = foreign ]; then
      info "iperf3 روی $F_TUN به مدت ۶۰ ثانیه اجرا می‌شود. روی سرور ایران همین گزینه را بزنید."
      timeout 60 iperf3 -s -B "$F_TUN" -1 || true
    else
      iperf3 -c "$F_TUN" -t 10 || warn "تست سرعت ناموفق بود. اول روی سرور خارج همین گزینه را اجرا کنید."
    fi
  else
    if confirm "iperf3 نصب نیست. نصب شود؟"; then apt_install iperf3; tool_speed; fi
  fi
}
tool_switch() {
  need_root; [ "$(role)" = iran ] || die "تعویض مسیر فقط روی سرور ایران انجام می‌شود."
  explain "مسیر را دستی روی اصلی (AmneziaWG) یا پشتیبان (Backhaul) قفل می‌کند، یا به حالت خودکار برمی‌گرداند."
  echo "  1) خودکار (پیشنهادی)   2) فقط مسیر اصلی   3) فقط مسیر پشتیبان"
  ask "انتخاب" "1"
  case "$REPLY_VAL" in
    1) echo auto > "$MT_DIR/manual";;
    2) echo primary > "$MT_DIR/manual"; "$SBIN/mt-tun-fw" primary;;
    3) echo fallback > "$MT_DIR/manual"; "$SBIN/mt-tun-fw" fallback;;
    *) warn "انتخاب نامعتبر.";;
  esac
  ok "حالت مسیر: $(cat $MT_DIR/manual)"
}
tool_backup() {
  need_root; installed || die "اول نصب کنید."
  explain "از تنظیمات و کلیدهای تونل یک فایل پشتیبان می‌سازد."
  mkdir -p "$BACKUP_DIR"; chmod 700 "$BACKUP_DIR"
  local f
  f="$BACKUP_DIR/mohseni-$(role)-$(date +%Y%m%d-%H%M%S).tar.gz"
  tar -czpf "$f" -C / etc/mohseni-tunnel etc/amnezia/amneziawg etc/backhaul 2>/dev/null
  chmod 600 "$f"
  ok "پشتیبان ساخته شد: $f"
}
tool_restore() {
  need_root
  explain "یک فایل پشتیبان قبلی را برمی‌گرداند و سرویس‌ها را دوباره راه می‌اندازد."
  ls -1 "$BACKUP_DIR"/*.tar.gz 2>/dev/null || { warn "فایل پشتیبانی پیدا نشد."; return; }
  ask "مسیر فایل پشتیبان" "$(ls -1t "$BACKUP_DIR"/*.tar.gz | head -1)"
  [ -f "$REPLY_VAL" ] || die "فایل پیدا نشد."
  confirm "تنظیمات فعلی با این پشتیبان جایگزین شود؟" || return
  tar -xzpf "$REPLY_VAL" -C / || die "بازگردانی ناموفق بود."
  if [ "$(role)" = iran ]; then apply_iran; else apply_foreign; fi
  ok "بازگردانی انجام شد."
}
tool_rotate() {
  need_root; installed || die "اول نصب کنید."
  [ "$(role)" = foreign ] || die "تعویض کلید فقط روی سرور خارج انجام می‌شود؛ بعد کد جدید را روی ایران وارد کنید."
  explain "کلیدهای AmneziaWG و توکن‌های Backhaul را عوض می‌کند و کد اتصال جدید می‌دهد."
  confirm "کلیدها عوض شوند؟ تا وقتی کد جدید روی ایران وارد نشده تونل قطع است." || return
  tool_backup >/dev/null
  umask 077
  cfg_set FOREIGN_PRIV "$(awg genkey)"; cfg_set FOREIGN_PUB "$(cfg_get FOREIGN_PRIV | awg pubkey)"
  cfg_set IRAN_PRIV "$(awg genkey)";    cfg_set IRAN_PUB "$(cfg_get IRAN_PRIV | awg pubkey)"
  cfg_set PSK "$(awg genpsk)"
  cfg_set TOKEN_PRI "$(openssl rand -hex 24)"
  cfg_set TOKEN_FB "$(openssl rand -hex 24)"
  gen_obfs
  umask 022
  apply_foreign
  ok "کلیدها عوض شد."
  echo "${C_Y}کد اتصال جدید:${C_0}"; echo; make_code; echo
  echo "روی سرور ایران: ابزارها > وارد کردن کد اتصال جدید."
}
tool_import_code() {
  need_root; [ "$(role)" = iran ] || die "این گزینه فقط روی سرور ایران است."
  explain "کد اتصال جدید سرور خارج (مثلاً بعد از تعویض کلید) را وارد می‌کند. لیست پورت‌های فعلی ایران حفظ می‌شود."
  echo "کد جدید را بچسبانید:"; local code; read -r code || true
  cp -a "$PORTS" "$PORTS.keep" 2>/dev/null
  parse_code "$code" || die "کد نامعتبر."
  [ -f "$PORTS.keep" ] && mv "$PORTS.keep" "$PORTS"
  apply_iran
  ok "کد جدید اعمال شد."
}
tool_set_iran_ip() {
  need_root; [ "$(role)" = foreign ] || die "این گزینه فقط روی سرور خارج است."
  explain "IP عمومی سرور ایران را ثبت می‌کند تا کلاینت مسیر پشتیبان به آن وصل شود."
  ask "IP عمومی سرور ایران" "$(cfg_get IRAN_IP)"; valid_ip "$REPLY_VAL" || die "IP نامعتبر."
  cfg_set IRAN_IP "$REPLY_VAL"
  apply_foreign
  ok "IP ایران ثبت شد و مسیر پشتیبان فعال شد."
}
tool_relay() {
  need_root; [ "$(role)" = iran ] || die "این گزینه فقط روی سرور ایران است."
  explain "اگر روی سرور ایران یک رله محلی (مثلاً Xray برای Shadowsocks) دارید که خودش به سرور خارج وصل می‌شود، این گزینه ترافیک خروجی آن به پورت رله روی سرور خارج را از pool بک‌هال و مسیر پشتیبان رد می‌کند."
  ask "فعال شود؟ (1 بله / 0 خیر)" "$(cfg_get RELAY_ENABLE)"; cfg_set RELAY_ENABLE "$REPLY_VAL"
  ask "پورت رله روی سرور خارج" "$(cfg_get RELAY_PORT)"; cfg_set RELAY_PORT "$REPLY_VAL"
  ask "پورت‌هایی که رله روی ایران گوش می‌دهد (TCP/UDP، با کاما، خالی = هیچ)" "$(cfg_get RELAY_LISTEN)"; cfg_set RELAY_LISTEN "$REPLY_VAL"
  sync_ports_apply
  ok "تنظیم رله ذخیره شد."
}
tool_show_code() {
  [ "$(role)" = foreign ] || die "کد اتصال فقط روی سرور خارج ساخته می‌شود."
  explain "کد اتصال فعلی را دوباره نشان می‌دهد."
  echo; make_code; echo
}
tool_update() {
  need_root
  explain "آخرین نسخه اسکریپت را از گیت‌هاب می‌گیرد و جایگزین می‌کند. تنظیمات دست نمی‌خورد."
  local url tmp; url="https://raw.githubusercontent.com/mehrantiz74-a11y/mohseni-tunnel/main/scripts/mohseni-tunnel.sh"
  tmp=$(mktemp)
  curl -fsSL --max-time 60 -o "$tmp" "$url" || die "دانلود نسخه جدید ناموفق بود."
  bash -n "$tmp" || die "فایل دانلود شده خراب است."
  grep -q "MOHSENI TUNNEL" "$tmp" || die "فایل دانلود شده اسکریپت Mohseni Tunnel نیست."
  install -m755 "$tmp" "$SELF"; rm -f "$tmp"
  ok "اسکریپت به‌روز شد: $("$SELF" version)"
}

tools_menu() {
  while true; do
    echo
    echo "${C_B}ابزارها${C_0}"
    echo "  1) گزارش‌ها (logs)"
    echo "  2) تست پینگ و سرعت داخل تونل"
    echo "  3) تعویض دستی مسیر اصلی / پشتیبان (ایران)"
    echo "  4) پشتیبان‌گیری"
    echo "  5) بازگردانی پشتیبان"
    echo "  6) تعویض کلیدها (خارج)"
    echo "  7) وارد کردن کد اتصال جدید (ایران)"
    echo "  8) تنظیم IP ایران (خارج)"
    echo "  9) نمایش دوباره کد اتصال (خارج)"
    echo " 10) رله محلی روی ایران (اختیاری)"
    echo " 11) به‌روزرسانی اسکریپت"
    echo "  0) برگشت"
    read -r -p "انتخاب: " t || return
    case "$t" in
      1) tool_logs;; 2) tool_speed;; 3) tool_switch;; 4) tool_backup;; 5) tool_restore;;
      6) tool_rotate;; 7) tool_import_code;; 8) tool_set_iran_ip;; 9) tool_show_code;;
      10) tool_relay;; 11) tool_update;;
      0) return;; *) warn "انتخاب نامعتبر.";;
    esac
  done
}

# ----------------------------------------------------------- uninstall ------
uninstall_all() {
  need_root; installed || die "نصبی پیدا نشد."
  explain "سرویس‌های تونل، تنظیمات و قوانین فایروال ساخته شده توسط این اسکریپت را حذف می‌کند. AmneziaWG و Backhaul حذف نمی‌شوند."
  confirm "حذف کامل انجام شود؟" || return
  tool_backup >/dev/null
  systemctl disable --now mt-failover mt-tun-fw mt-backhaul-pri mt-backhaul-fb mt-health.socket awg-quick@awg0 2>/dev/null
  "$SBIN/mt-fw-revert" 2>/dev/null || true
  rm -f "$UNIT_DIR"/mt-*.service "$UNIT_DIR"/mt-*.socket "$UNIT_DIR/awg-quick@.service"
  rm -f "$SBIN"/mt-tun-fw "$SBIN"/mt-failover "$SBIN"/mt-fw-revert "$SELF" /usr/local/bin/mtunnel
  rm -f /etc/sysctl.d/99-mohseni-tunnel.conf /etc/systemd/networkd.conf.d/90-mohseni-tunnel.conf
  rm -rf "$MT_DIR" "$AWG_CONF" "$BH_DIR"/client-*.toml "$BH_DIR"/server-*.toml
  systemctl daemon-reload
  ok "حذف انجام شد. پشتیبان در $BACKUP_DIR ماند."
}

# ---------------------------------------------------------------- menu ------
main_menu() {
  while true; do
    echo
    banner
    installed && echo "  وضعیت: نصب شده به عنوان $([ "$(role)" = foreign ] && echo 'سرور خارج' || echo 'سرور ایران')"
    echo "  1) نصب سرور خارج"
    echo "  2) نصب سرور ایران"
    echo "  3) وضعیت"
    echo "  4) افزودن پورت"
    echo "  5) حذف پورت"
    echo "  6) ری‌استارت"
    echo "  7) ابزارها"
    echo "  8) حذف کامل"
    echo "  0) خروج"
    echo
    read -r -p "انتخاب: " c || exit 0
    case "$c" in
      1) install_foreign; pause;;
      2) install_iran; pause;;
      3) explain "وضعیت سرویس‌ها، تونل، مسیر فعال و پورت‌ها را نشان می‌دهد."; show_status; pause;;
      4) add_port; pause;;
      5) remove_port; pause;;
      6) restart_all; pause;;
      7) tools_menu;;
      8) uninstall_all; pause;;
      0) exit 0;;
      *) warn "انتخاب نامعتبر.";;
    esac
  done
}

usage() {
  cat <<EOF
Mohseni Tunnel v$VERSION
استفاده:
  sudo bash mohseni-tunnel.sh              منوی متنی
  sudo mtunnel                             باز کردن منو بعد از نصب
  sudo mtunnel status                      وضعیت
  sudo mtunnel install-foreign             نصب سرور خارج
  sudo mtunnel install-iran <CODE>         نصب سرور ایران با کد اتصال
  sudo mtunnel add-port | remove-port      افزودن / حذف پورت
  sudo mtunnel restart | uninstall
گزینه سراسری:  --yes   بدون پرسیدن (با مقادیر پیش‌فرض)
EOF
}

args=()
for a in "$@"; do case "$a" in --yes|-y) YES=1;; *) args+=("$a");; esac; done
set -- "${args[@]+"${args[@]}"}"

case "${1:-menu}" in
  menu) need_root; main_menu;;
  status) show_status;;
  install-foreign) install_foreign;;
  install-iran) shift; install_iran "${1:-}";;
  add-port) add_port;;
  remove-port) remove_port;;
  restart) restart_all;;
  uninstall) uninstall_all;;
  code) tool_show_code;;
  version) echo "$VERSION";;
  help|-h|--help) usage;;
  *) usage; exit 1;;
esac
