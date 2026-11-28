#!/usr/bin/env bash
# Pull the latest code from GitHub (public repo, no credentials) and restart. Run on the VPS:
#   sudo /opt/verlium/infra/deploy.sh
# The app's "Update server" button runs this too, through verlium-update.path.
# Secrets live only in /opt/verlium/server/.env, which git ignores and this script never touches.
set -euo pipefail
cd /opt/verlium
rm -f /opt/verlium/.update-request
before=$(sudo -u verlium git rev-parse HEAD)
sudo -u verlium git pull --ff-only
after=$(sudo -u verlium git rev-parse HEAD)
echo "Updating ${before:0:7} -> ${after:0:7}"
sudo -u verlium -H bash -lc '
  set -e
  export PATH="$HOME/.local/bin:$PATH"
  cd /opt/verlium/server
  uv pip install --python .venv/bin/python -e .
  .venv/bin/python -m verlium.migrate
'
# Pick up changes to the unit files themselves.
for unit in verlium.service verlium-update.path verlium-update.service; do
  install -m 644 "infra/$unit" "/etc/systemd/system/$unit"
done
systemctl daemon-reload
systemctl restart verlium
for _ in $(seq 1 30); do
  if curl -fsS http://127.0.0.1:8000/health >/dev/null 2>&1; then echo "healthy on ${after:0:7}"; exit 0; fi
  sleep 2
done
echo "!! not healthy after restart: journalctl -u verlium -n 100" >&2
exit 1
