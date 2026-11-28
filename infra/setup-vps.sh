#!/usr/bin/env bash
# One-time (and re-runnable) setup of the Verlium server on an Ubuntu VPS, e.g. an Oracle Cloud
# Always Free AMD micro VM (1 GB RAM, 1 OCPU). Run as the default sudo user (ubuntu):
#
#   curl -fsSL https://raw.githubusercontent.com/vendouple/Verlium/main/infra/setup-vps.sh -o setup-vps.sh
#   sudo DOMAIN=140-245-117-48.sslip.io bash setup-vps.sh
#
# DOMAIN is the HTTPS name Caddy gets a certificate for. Without your own domain, use
# <ip-with-dashes>.sslip.io, which resolves to that IP with no DNS setup.
# Afterwards: put server/.env in place (see docs/SETUP.md §4) and run `sudo systemctl restart verlium`.
set -euo pipefail

DOMAIN="${DOMAIN:?set DOMAIN, e.g. DOMAIN=140-245-117-48.sslip.io}"
REPO="${REPO:-https://github.com/vendouple/Verlium.git}"
BRANCH="${BRANCH:-main}"
APP_DIR=/opt/verlium
SWAP_GB="${SWAP_GB:-2}"

[ "$(id -u)" -eq 0 ] || { echo "Run with sudo"; exit 1; }

echo "== Swap (${SWAP_GB} GB): 1 GB of RAM is not enough for PDF parsing and pip installs without it"
if ! swapon --show | grep -q /swapfile; then
  fallocate -l "${SWAP_GB}G" /swapfile
  chmod 600 /swapfile
  mkswap /swapfile
  swapon /swapfile
  grep -q '^/swapfile' /etc/fstab || echo '/swapfile none swap sw 0 0' >> /etc/fstab
fi
sysctl -q vm.swappiness=20
echo 'vm.swappiness=20' > /etc/sysctl.d/90-verlium.conf

echo "== Packages"
export DEBIAN_FRONTEND=noninteractive
apt-get update -q
apt-get install -y -q git curl ffmpeg debian-keyring debian-archive-keyring apt-transport-https gnupg \
  iptables-persistent
if ! command -v caddy >/dev/null; then
  curl -1sLf 'https://dl.cloudsmith.io/public/caddy/stable/gpg.key' | gpg --dearmor --yes -o /usr/share/keyrings/caddy-stable-archive-keyring.gpg
  curl -1sLf 'https://dl.cloudsmith.io/public/caddy/stable/debian.deb.txt' > /etc/apt/sources.list.d/caddy-stable.list
  apt-get update -q
  apt-get install -y -q caddy
fi

echo "== Service user and code in ${APP_DIR}"
id verlium >/dev/null 2>&1 || useradd --system --create-home --home-dir /home/verlium --shell /bin/bash verlium
if [ ! -d "${APP_DIR}/.git" ]; then
  git clone --branch "${BRANCH}" "${REPO}" "${APP_DIR}"
fi
chown -R verlium:verlium "${APP_DIR}"

echo "== Python 3.12 venv (uv, because Ubuntu 22.04 ships 3.10)"
sudo -u verlium -H bash -lc '
  set -e
  command -v uv >/dev/null || curl -LsSf https://astral.sh/uv/install.sh | sh
  export PATH="$HOME/.local/bin:$PATH"
  cd /opt/verlium/server
  [ -x .venv/bin/python ] || uv venv --python 3.12 .venv
  uv pip install --python .venv/bin/python -e .
'

echo "== systemd: API service, plus the updater behind the app's Update server button"
for unit in verlium.service verlium-update.path verlium-update.service; do
  install -m 644 "${APP_DIR}/infra/$unit" "/etc/systemd/system/$unit"
done
systemctl daemon-reload
systemctl enable verlium
systemctl enable --now verlium-update.path
[ -f "${APP_DIR}/server/.env" ] && systemctl restart verlium || echo "!! ${APP_DIR}/server/.env is missing: the service starts once it exists"

echo "== Caddy (HTTPS for ${DOMAIN})"
sed "s/__DOMAIN__/${DOMAIN}/" "${APP_DIR}/infra/Caddyfile" > /etc/caddy/Caddyfile
systemctl enable caddy
systemctl reload caddy || systemctl restart caddy

echo "== Firewall: Oracle's Ubuntu image rejects everything but SSH in iptables"
for port in 80 443; do
  iptables -C INPUT -p tcp --dport "$port" -m state --state NEW -j ACCEPT 2>/dev/null ||
    iptables -I INPUT 5 -p tcp --dport "$port" -m state --state NEW -j ACCEPT
done
netfilter-persistent save

echo "== Keep-alive cron (stops Oracle reclaiming an idle Always Free VM)"
chmod +x "${APP_DIR}/infra/keepalive.sh" "${APP_DIR}/infra/deploy.sh"
echo "*/10 * * * * root ${APP_DIR}/infra/keepalive.sh >/dev/null 2>&1" > /etc/cron.d/verlium-keepalive

echo
echo "Done. Also open TCP 80 and 443 in the OCI subnet's security list (Console > Networking > VCN)."
echo "Check: curl https://${DOMAIN}/health"
