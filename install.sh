#!/usr/bin/env bash
# One-shot Shadowsocks deploy: asks for password/port, starts the container,
# and prints a QR code you can scan with Shadowrocket.
set -euo pipefail

DEFAULT_PORT=8388
DEFAULT_PASSWORD='supersecurepassword'
METHOD='aes-256-gcm'

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
cd "$SCRIPT_DIR"

# ---------- helpers ----------
c_green=$'\033[32m'; c_yellow=$'\033[33m'; c_red=$'\033[31m'; c_bold=$'\033[1m'; c_off=$'\033[0m'
info() { printf '%s==>%s %s\n' "$c_green" "$c_off" "$*"; }
warn() { printf '%s[!]%s %s\n' "$c_yellow" "$c_off" "$*"; }
die()  { printf '%s[x]%s %s\n' "$c_red" "$c_off" "$*" >&2; exit 1; }

# Read from the terminal even if the script is piped (curl ... | bash)
ask() { local prompt="$1" var; read -r -p "$prompt" var </dev/tty || true; printf '%s' "$var"; }

SUDO=''
if [ "$(id -u)" -ne 0 ]; then
  command -v sudo >/dev/null 2>&1 || die "Please run as root or install sudo."
  SUDO='sudo'
fi

pkg_install() {
  if   command -v apt-get >/dev/null 2>&1; then $SUDO apt-get update -qq && $SUDO apt-get install -y -qq "$@"
  elif command -v dnf     >/dev/null 2>&1; then $SUDO dnf install -y -q "$@"
  elif command -v yum     >/dev/null 2>&1; then $SUDO yum install -y -q epel-release >/dev/null 2>&1 || true; $SUDO yum install -y -q "$@"
  elif command -v apk     >/dev/null 2>&1; then $SUDO apk add --no-cache "$@"
  elif command -v pacman  >/dev/null 2>&1; then $SUDO pacman -Sy --noconfirm "$@"
  else die "No supported package manager found. Install manually: $*"
  fi
}

# ---------- dependencies ----------
command -v curl >/dev/null 2>&1 || pkg_install curl

if ! command -v docker >/dev/null 2>&1; then
  info "Docker not found, installing via get.docker.com ..."
  curl -fsSL https://get.docker.com | $SUDO sh
  $SUDO systemctl enable --now docker >/dev/null 2>&1 || true
else
  info "Docker already installed ($(docker --version | cut -d, -f1)), skipping."
fi

# Make sure the daemon is actually running (e.g. installed but stopped)
if ! $SUDO docker info >/dev/null 2>&1; then
  info "Starting Docker service ..."
  $SUDO systemctl enable --now docker >/dev/null 2>&1 || $SUDO service docker start >/dev/null 2>&1 || true
  $SUDO docker info >/dev/null 2>&1 || die "Docker is installed but not running. Start it and re-run."
fi

if $SUDO docker compose version >/dev/null 2>&1; then
  COMPOSE="$SUDO docker compose"
elif command -v docker-compose >/dev/null 2>&1; then
  COMPOSE="$SUDO docker-compose"
else
  info "Installing docker compose plugin ..."
  pkg_install docker-compose-plugin || die "Could not install docker compose."
  COMPOSE="$SUDO docker compose"
fi

command -v qrencode >/dev/null 2>&1 || { info "Installing qrencode ..."; pkg_install qrencode; }

# ---------- settings ----------
PORT="$DEFAULT_PORT"
PASSWORD="$DEFAULT_PASSWORD"

echo
echo "${c_bold}Shadowsocks setup${c_off}"
echo "  Default port:     $DEFAULT_PORT"
echo "  Default password: $DEFAULT_PASSWORD"
echo "  Cipher:           $METHOD"
echo

ans="$(ask 'Change password or port? [y/N]: ')"
if [[ "$ans" =~ ^[Yy] ]]; then
  while :; do
    p="$(ask "Port [$DEFAULT_PORT]: ")"
    p="${p:-$DEFAULT_PORT}"
    if [[ "$p" =~ ^[0-9]+$ ]] && [ "$p" -ge 1 ] && [ "$p" -le 65535 ]; then
      PORT="$p"; break
    fi
    warn "Port must be a number between 1 and 65535."
  done

  while :; do
    pw="$(ask 'Password (leave blank to generate a random one): ')"
    if [ -z "$pw" ]; then
      pw="$(tr -dc 'A-Za-z0-9' </dev/urandom | head -c 24 || true)"
      info "Generated password: $pw"
    fi
    if [[ "$pw" == *"'"* ]]; then
      warn "Password cannot contain a single quote ('). Try again."
      continue
    fi
    PASSWORD="$pw"; break
  done
else
  warn "Keeping the default password. It's published in this repo, so anyone"
  warn "who finds your server could use it. Re-run and change it if this server is public."
fi

# Warn if the port is already taken by something other than our container
if command -v ss >/dev/null 2>&1 && ss -lntu 2>/dev/null | awk '{print $5}' | grep -E "[:.]$PORT\$" >/dev/null; then
  if ! $SUDO docker ps --format '{{.Ports}}' | grep ":$PORT->" >/dev/null; then
    warn "Port $PORT already seems to be in use; the container may fail to start."
  fi
fi

# Single quotes keep compose from interpreting $, !, ~ etc. in the password
cat > .env <<EOF
SS_PORT=$PORT
SS_METHOD=$METHOD
SS_PASSWORD='$PASSWORD'
EOF
chmod 600 .env

# ---------- start ----------
info "Starting Shadowsocks on port $PORT ..."
$COMPOSE -f compose.yml up -d --force-recreate

# Open the firewall if ufw / firewalld is active
if command -v ufw >/dev/null 2>&1 && $SUDO ufw status 2>/dev/null | grep 'Status: active' >/dev/null; then
  $SUDO ufw allow "$PORT"/tcp >/dev/null && $SUDO ufw allow "$PORT"/udp >/dev/null
  info "Opened $PORT/tcp+udp in ufw."
elif command -v firewall-cmd >/dev/null 2>&1 && $SUDO firewall-cmd --state >/dev/null 2>&1; then
  $SUDO firewall-cmd -q --permanent --add-port="$PORT"/tcp --add-port="$PORT"/udp && $SUDO firewall-cmd -q --reload
  info "Opened $PORT/tcp+udp in firewalld."
fi

# ---------- server address ----------
# Detected automatically. To use a domain or a specific IP instead, run:
#   SERVER_ADDR=my.domain.com bash install.sh
is_ipv4() { [[ "$1" =~ ^([0-9]{1,3}\.){3}[0-9]{1,3}$ ]]; }

SERVER_IP="${SERVER_ADDR:-}"
if [ -z "$SERVER_IP" ]; then
  info "Detecting server public IP ..."
  for url in https://api.ipify.org https://ifconfig.me/ip https://icanhazip.com https://ipinfo.io/ip; do
    candidate="$(curl -4 -fsS --max-time 5 "$url" 2>/dev/null | tr -d '[:space:]' || true)"
    if is_ipv4 "$candidate"; then SERVER_IP="$candidate"; break; fi
  done
fi
if [ -z "$SERVER_IP" ]; then
  # Offline fallback: the IPv4 address of the default outbound interface
  candidate="$(ip -4 route get 1.1.1.1 2>/dev/null | awk '{for(i=1;i<=NF;i++) if($i=="src"){print $(i+1); exit}}' || true)"
  if is_ipv4 "$candidate"; then
    SERVER_IP="$candidate"
    warn "Couldn't reach an IP lookup service; using local address $SERVER_IP."
    warn "If this server is behind NAT, re-run with SERVER_ADDR=<public IP> bash install.sh"
  fi
fi
[ -n "$SERVER_IP" ] || die "Could not detect the server IP. Re-run with: SERVER_ADDR=<public IP> bash install.sh"
info "Server address: $SERVER_IP"

# ---------- QR code (SIP002 ss:// link, works with Shadowrocket) ----------
USERINFO="$(printf '%s:%s' "$METHOD" "$PASSWORD" | base64 | tr -d '\n=' | tr '+/' '-_')"
TAG="Shadowsocks-$SERVER_IP"
SS_URI="ss://${USERINFO}@${SERVER_IP}:${PORT}#${TAG}"

qrencode -o shadowsocks-qr.png -s 8 "$SS_URI"

echo
echo "${c_bold}Scan this with Shadowrocket (tap the scan icon, top-left):${c_off}"
echo
qrencode -t ANSIUTF8 "$SS_URI"
echo
echo "${c_bold}Server:${c_off}   $SERVER_IP"
echo "${c_bold}Port:${c_off}     $PORT"
echo "${c_bold}Password:${c_off} $PASSWORD"
echo "${c_bold}Cipher:${c_off}   $METHOD"
echo "${c_bold}Link:${c_off}     $SS_URI"
echo
info "QR also saved to $SCRIPT_DIR/shadowsocks-qr.png"
warn "If you're on a cloud VPS, also open port $PORT (TCP+UDP) in your provider's security group."
