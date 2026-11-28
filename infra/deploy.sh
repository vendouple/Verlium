#!/usr/bin/env bash
# Pull the latest code and restart. Run on the VPS:  sudo /opt/verlium/infra/deploy.sh
set -euo pipefail
cd /opt/verlium
sudo -u verlium git pull --ff-only
sudo -u verlium -H bash -lc '
  set -e
  export PATH="$HOME/.local/bin:$PATH"
  cd /opt/verlium/server
  uv pip install --python .venv/bin/python -e .
  .venv/bin/python -m verlium.migrate
'
systemctl restart verlium
sleep 3
curl -fsS http://127.0.0.1:8000/health && echo " <- healthy"
