#!/usr/bin/env bash
# Oracle may reclaim an Always Free VM whose CPU, network AND memory stay below 20% (95th percentile)
# for 7 days. Run from cron every 10 minutes (setup-vps.sh installs /etc/cron.d/verlium-keepalive):
#   */10 * * * * root /opt/verlium/infra/keepalive.sh >/dev/null 2>&1
# 90 s of one-core work per 10 min puts 15% of samples at full load, so the 95th percentile stays high.
# It runs at the lowest priority, so on a 1-OCPU VM the API still gets the CPU first.
timeout 90 nice -n 19 sh -c 'while :; do :; done'
curl -fsS http://127.0.0.1:8000/health >/dev/null || systemctl restart verlium
