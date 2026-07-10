#!/bin/bash
set -euo pipefail
exec > >(tee -a /tmp/pnm-fix.log) 2>&1

echo "==> docker compose ps"
cd /opt/plugNmeet
docker compose ps -a
echo "==> livekit logs"
docker compose logs --tail=80 livekit || true
echo "==> plugnmeet logs"
docker compose logs --tail=80 plugnmeet || true
echo "==> systemctl"
systemctl status plugnmeet --no-pager -l || true
echo "==> ports"
ss -tlnp | grep -E '8082|7880|8222|9001|3306|6379' || true

# Fix SSL path to certbot -0001 lineage
CERT_DIR=/etc/letsencrypt/live/meet.zenleader.xyz-0001
if [[ -f "$CERT_DIR/fullchain.pem" ]]; then
  echo "==> Fix nginx SSL to $CERT_DIR"
  sed -i "s|/etc/letsencrypt/live/meet.zenleader.xyz/|$CERT_DIR/|g" /etc/nginx/sites-available/plugnmeet
  # Also update livekit cert paths if present
  if grep -q cert_file livekit.yaml; then
    sed -i "s|/etc/letsencrypt/live/meet.zenleader.xyz/|$CERT_DIR/|g" livekit.yaml
  else
    if grep -q "domain: turn.zenleader.xyz" livekit.yaml; then
      sed -i "/domain: turn.zenleader.xyz/a\\  cert_file: $CERT_DIR/fullchain.pem\\n  key_file: $CERT_DIR/privkey.pem" livekit.yaml
    fi
  fi
  nginx -t && systemctl reload nginx
fi

echo "==> livekit.yaml turn section"
grep -A20 '^turn:' livekit.yaml || true
echo "==> config client port"
grep -n "port:" config.yaml | head -5
grep -A5 "redis_info:" config.yaml | head -10
grep -A8 "database_info:" config.yaml | head -12

echo "==> try compose up"
docker compose up -d
sleep 8
docker compose ps -a
docker compose logs --tail=40 livekit || true
docker compose logs --tail=40 plugnmeet || true
